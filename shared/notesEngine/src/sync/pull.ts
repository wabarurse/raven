import { nextTitleSql } from '../local/titles'
import { isApiTokenRejected } from '../apiFetch'
import { syncFetch } from './request'
import {
  getBaseUrl,
  getBlobs,
  getSql,
  getSyncState,
  notifyRemoteChange,
  setSyncState,
} from '../local/adapter'
import { originalRel, thumbnailRel } from '../local/repo'
import { setSyncProgress, setSyncStatus } from './statusStore'
import type { PullResponse } from './wire'

const CURSOR_KEY = 'revision_cursor'

let inFlight: Promise<boolean> | null = null

/** Single-flight delta pull; concurrent callers share the running attempt. */
export function pull(): Promise<boolean> {
  if (inFlight) return inFlight
  inFlight = doPull().finally(() => {
    inFlight = null
  })
  return inFlight
}

async function localDirty(table: 'notes' | 'files', id: string): Promise<boolean> {
  const row = await getSql().get<{ dirty: number }>(`SELECT dirty FROM ${table} WHERE id = ?`, [id])
  return row?.dirty === 1
}

async function doPull(): Promise<boolean> {
  const cursor = (await getSyncState(CURSOR_KEY)) ?? '0'
  setSyncStatus('pulling')
  try {
    const resp = await syncFetch<PullResponse>(
      getBaseUrl(),
      `/api/sync/pull?cursor=${encodeURIComponent(cursor)}`,
    )

    // Publish how big this delta is so the UI can show "Syncing… 24/126"
    // instead of an unqualified spinner over an empty list.
    const metaTotal = resp.notes.length + resp.files.length
    setSyncProgress({ done: 0, total: metaTotal })

    const ops: { sql: string; params: (string | number | null)[] }[] = []
    let changed = false

    // --- Notes: local dirty rows win (their edits are still un-pushed). ---
    for (const n of resp.notes) {
      if (await localDirty('notes', n.id)) continue
      changed = true
      ops.push({
        sql: `INSERT INTO notes (id, title, content, is_pinned, is_public, is_deleted, created_at, updated_at, base_updated_at, dirty)
              VALUES (?, COALESCE(?, (SELECT title FROM notes WHERE id = ?), ${nextTitleSql('note')}), ?, ?, ?, ?, ?, ?, ?, 0)
              ON CONFLICT(id) DO UPDATE SET
                title = excluded.title, content = excluded.content, is_pinned = excluded.is_pinned,
                is_public = excluded.is_public,
                is_deleted = excluded.is_deleted, updated_at = excluded.updated_at, base_updated_at = excluded.base_updated_at, dirty = 0
              WHERE notes.dirty = 0`,
        params: [
          n.id,
          n.title?.trim() || null,
          n.id,
          n.content,
          n.isPinned ? 1 : 0,
          n.isPublic ? 1 : 0,
          n.isDeleted ? 1 : 0,
          n.createdAt,
          n.updatedAt,
          n.updatedAt,
        ],
      })
    }

    // --- Files: metadata rows now; blobs downloaded after the batch. ---
    const blobsToFetch: { id: string; ext: string; url: string; thumbnailUrl: string | null }[] = []
    const blobsToDrop: { id: string; ext: string }[] = []
    for (const f of resp.files) {
      if (await localDirty('files', f.id)) continue
      changed = true
      const ext = extFromUrl(f.url)
      ops.push({
        sql: `INSERT INTO files (id, name, ext, mime_type, size_bytes, has_thumbnail, is_pinned, is_deleted, storage_cached, created_at, updated_at, dirty, blob_dirty)
              VALUES (?, ?, ?, ?, ?, ?, ?, ?, 0, ?, ?, 0, 0)
              ON CONFLICT(id) DO UPDATE SET
                name = excluded.name, ext = excluded.ext, mime_type = excluded.mime_type,
                size_bytes = excluded.size_bytes, has_thumbnail = excluded.has_thumbnail,
                is_pinned = excluded.is_pinned, is_deleted = excluded.is_deleted,
                updated_at = excluded.updated_at, dirty = 0, blob_dirty = 0
              WHERE files.dirty = 0 AND files.blob_dirty = 0`,
        params: [
          f.id,
          f.name,
          ext,
          f.mimeType,
          f.sizeBytes,
          f.thumbnailUrl ? 1 : 0,
          f.isPinned ? 1 : 0,
          f.isDeleted ? 1 : 0,
          f.createdAt,
          f.updatedAt,
        ],
      })
      if (f.isDeleted) {
        blobsToDrop.push({ id: f.id, ext })
      } else {
        blobsToFetch.push({ id: f.id, ext, url: f.url, thumbnailUrl: f.thumbnailUrl })
      }
    }

    if (ops.length > 0) await getSql().batch(ops)
    setSyncProgress({ done: metaTotal, total: metaTotal })

    // Best-effort blob cache maintenance (failures just leave storage_cached=0,
    // so the UI falls back to the stable proxy URL — still works online).
    // Retry uncached attachments even when there is no new server delta. A
    // failed download must not be stranded behind an advanced metadata cursor.
    const uncached = await getSql().all<{ id: string; ext: string; has_thumbnail: number }>('SELECT id, ext, has_thumbnail FROM files WHERE storage_cached = 0 AND is_deleted = 0 AND dirty = 0 AND blob_dirty = 0')
    for (const file of uncached) if (!blobsToFetch.some(b => b.id === file.id)) blobsToFetch.push({ id: file.id, ext: file.ext, url: `${getBaseUrl()}/api/files/${file.id}/content`, thumbnailUrl: file.has_thumbnail ? `${getBaseUrl()}/api/files/${file.id}/thumbnail` : null })
    const blobs = getBlobs()
    // Blob downloads dominate a cold start; count each one.
    let done = metaTotal
    const total = metaTotal + blobsToFetch.length
    setSyncProgress({ done, total })
    for (const b of blobsToDrop) {
      if (await localDirty('files', b.id)) continue
      await blobs.remove(originalRel(b.id, b.ext)).catch(() => {})
      await blobs.remove(thumbnailRel(b.id)).catch(() => {})
    }
    for (const b of blobsToFetch) {
      setSyncProgress({ done: done++, total })
      if (await localDirty('files', b.id)) continue
      const originalPath = originalRel(b.id, b.ext)
      if (!(await blobs.has(originalPath))) {
        try {
          await blobs.downloadFromUrl(b.url, originalPath)
          changed = true
          if (b.thumbnailUrl) await blobs.downloadFromUrl(b.thumbnailUrl, thumbnailRel(b.id))
          await getSql().run('UPDATE files SET storage_cached = 1 WHERE id = ? AND dirty = 0', [b.id])
        } catch {
          // leave uncached; retried on the next pull
        }
      } else {
        await getSql().run('UPDATE files SET storage_cached = 1 WHERE id = ? AND dirty = 0', [b.id])
      }
    }

    // A local edit may have arrived while the request or SQLite batch was in
    // flight. Replay this delta after uploading it instead of losing its remote
    // counterpart. Older servers omit cursor: request full hydration on retry.
    const pending = await getSql().get<{ n: number }>('SELECT (SELECT COUNT(*) FROM notes WHERE dirty = 1) + (SELECT COUNT(*) FROM files WHERE dirty = 1 OR blob_dirty = 1) AS n')
    if (!pending?.n && resp.cursor) await setSyncState(CURSOR_KEY, resp.cursor)
    setSyncProgress({ done: total, total })
    if (changed) notifyRemoteChange()
    return changed
  }
  catch (err) { setSyncStatus('error', isApiTokenRejected(err) ? 'token' : 'other'); throw err }
}

// The proxy content URL has no extension; recover it from a MinIO-style URL if
// present, else default to 'bin' (only affects the local cache filename).
function extFromUrl(url: string): string {
  const m = /original\.([a-z0-9]+)/i.exec(url)
  return m ? m[1].toLowerCase() : 'bin'
}
