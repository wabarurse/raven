import { nextTitleSql } from '../local/titles'
import { apiFetch } from '../apiFetch'
import {
  getBaseUrl,
  getBlobs,
  getSql,
  getSyncState,
  notifyRemoteChange,
  setSyncState,
} from '../local/adapter'
import { originalRel, thumbnailRel } from '../local/repo'
import { setSyncStatus } from './status'
import type { PullResponse } from './wire'

const CURSOR_KEY = 'delta_cursor'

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
  const since = (await getSyncState(CURSOR_KEY)) ?? ''
  setSyncStatus('pulling')
  try {
    const resp = await apiFetch<PullResponse>(
      getBaseUrl(),
      `/api/sync/pull?since=${encodeURIComponent(since)}`,
    )

    const ops: { sql: string; params: (string | number | null)[] }[] = []
    let changed = false

    // --- Notes: local dirty rows win (their edits are still un-pushed). ---
    for (const n of resp.notes) {
      if (await localDirty('notes', n.id)) continue
      changed = true
      ops.push({
        sql: `INSERT INTO notes (id, title, content, is_pinned, is_deleted, created_at, updated_at, dirty)
              VALUES (?, COALESCE(?, (SELECT title FROM notes WHERE id = ?), ${nextTitleSql('note')}), ?, ?, ?, ?, ?, 0)
              ON CONFLICT(id) DO UPDATE SET
                title = excluded.title, content = excluded.content, is_pinned = excluded.is_pinned,
                is_deleted = excluded.is_deleted, updated_at = excluded.updated_at, dirty = 0`,
        params: [
          n.id,
          n.title?.trim() || null,
          n.id,
          n.content,
          n.isPinned ? 1 : 0,
          n.isDeleted ? 1 : 0,
          n.createdAt,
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
                updated_at = excluded.updated_at, dirty = 0, blob_dirty = 0`,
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

    // Best-effort blob cache maintenance (failures just leave storage_cached=0,
    // so the UI falls back to the stable proxy URL — still works online).
    const blobs = getBlobs()
    for (const b of blobsToDrop) {
      await blobs.remove(originalRel(b.id, b.ext)).catch(() => {})
      await blobs.remove(thumbnailRel(b.id)).catch(() => {})
    }
    for (const b of blobsToFetch) {
      const originalPath = originalRel(b.id, b.ext)
      if (!(await blobs.has(originalPath))) {
        try {
          await blobs.downloadFromUrl(b.url, originalPath)
          if (b.thumbnailUrl) await blobs.downloadFromUrl(b.thumbnailUrl, thumbnailRel(b.id))
          await getSql().run('UPDATE files SET storage_cached = 1 WHERE id = ? AND dirty = 0', [b.id])
        } catch {
          // leave uncached; retried on the next pull
        }
      } else {
        await getSql().run('UPDATE files SET storage_cached = 1 WHERE id = ? AND dirty = 0', [b.id])
      }
    }

    await setSyncState(CURSOR_KEY, resp.serverTime)
    if (changed) notifyRemoteChange()
    return changed
  } finally {
    setSyncStatus('idle')
  }
}

// The proxy content URL has no extension; recover it from a MinIO-style URL if
// present, else default to 'bin' (only affects the local cache filename).
function extFromUrl(url: string): string {
  const m = /original\.([a-z0-9]+)/i.exec(url)
  return m ? m[1].toLowerCase() : 'bin'
}
