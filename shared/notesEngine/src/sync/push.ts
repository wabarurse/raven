import { isApiTokenRejected } from '../apiFetch'
import { syncFetch } from './request'
import { getBaseUrl, getBlobs, getSql, newUUID, notifyRemoteChange, nowISO, setSyncState } from '../local/adapter'
import { originalRel } from '../local/repo'
import { setSyncStatus } from './statusStore'
import type { PushRequest, PushResponse, SyncFilePushWire, SyncNoteWire } from './wire'

type DirtyNote = {
  id: string
  title: string
  content: string
  is_pinned: number
  is_public: number
  is_deleted: number
  created_at: string
  updated_at: string
  base_updated_at: string | null
}

type DirtyFile = {
  id: string
  name: string
  ext: string
  mime_type: string
  size_bytes: number
  has_thumbnail: number
  is_pinned: number
  is_deleted: number
  created_at: string
  updated_at: string
  dirty: number
  blob_dirty: number
}

let inFlight: Promise<boolean> | null = null

/** Single-flight push; concurrent callers share the running attempt. */
export function push(): Promise<boolean> {
  if (inFlight) return inFlight
  inFlight = doPush().finally(() => {
    inFlight = null
  })
  return inFlight
}

export async function countPending(): Promise<number> {
  const row = await getSql().get<{ n: number }>(
    `SELECT (SELECT COUNT(*) FROM notes WHERE dirty = 1)
          + (SELECT COUNT(*) FROM files WHERE dirty = 1 OR blob_dirty = 1) AS n`,
  )
  return row?.n ?? 0
}

async function doPush(): Promise<boolean> {
  const sql = getSql()
  const notes = await sql.all<DirtyNote>('SELECT * FROM notes WHERE dirty = 1')
  const files = await sql.all<DirtyFile>('SELECT * FROM files WHERE dirty = 1 OR blob_dirty = 1')
  if (notes.length === 0 && files.length === 0) return false

  setSyncStatus('pushing')
  try {
    const base = getBaseUrl()
    const blobs = getBlobs()

    // 1. Dirty file bytes first (blobs-first: an interrupted push leaves only
    //    orphaned objects at deterministic keys, overwritten on retry).
    for (const f of files) {
      if (f.blob_dirty === 1 && f.is_deleted === 0) {
        const rel = originalRel(f.id, f.ext)
        if (await blobs.has(rel)) {
          await blobs.uploadTo(
            `${base}/api/sync/files/${f.id}/blob?ext=${encodeURIComponent(f.ext)}&mime=${encodeURIComponent(f.mime_type)}`,
            rel,
            f.mime_type,
          )
        } else throw new Error('an attachment is missing from local storage. its upload is still pending.')
      }
    }

    // 2. Metadata manifest (LWW resolved server-side on updated_at).
    const req: PushRequest = {
      clientTime: nowISO(),
      notes: notes.map(
        (n): SyncNoteWire => ({
          id: n.id,
          title: n.title,
          content: n.content,
          isPinned: n.is_pinned === 1,
          isPublic: n.is_public === 1,
          isDeleted: n.is_deleted === 1,
          createdAt: n.created_at,
          updatedAt: n.updated_at,
          baseUpdatedAt: n.base_updated_at,
        }),
      ),
      files: files.map(
        (f): SyncFilePushWire => ({
          id: f.id,
          name: f.name,
          ext: f.ext,
          mimeType: f.mime_type,
          sizeBytes: f.size_bytes,
          // Deterministic: the server renders a thumbnail for PDFs on blob upload.
          hasThumbnail: f.mime_type === 'application/pdf',
          isPinned: f.is_pinned === 1,
          isDeleted: f.is_deleted === 1,
          createdAt: f.created_at,
          updatedAt: f.updated_at,
        }),
      ),
    }

    const response = await syncFetch<PushResponse>(base, '/api/sync/push', {
      method: 'POST',
      body: JSON.stringify(req),
    })

    // 3. Clear flags — but only on rows unchanged since the snapshot, so an edit
    //    made mid-push keeps its dirty flag and rides the next push.
    const ops: { sql: string; params: (string | number)[] }[] = []
    for (const n of notes) {
      const remote = response.notes?.find(row => row.id === n.id)
      if (remote) {
        // Keep the losing local text as a normal, syncable note. Never silently
        // discard simultaneous/offline edits, including edits versus deletion.
        const displaced = !n.is_deleted && (remote.content !== n.content || (remote.title && remote.title !== n.title) || remote.isDeleted)
        if (displaced) {
          const ts = nowISO()
          // is_public stays 0: a conflict copy is a new note and must not
          // inherit the original's public web page.
          ops.push({ sql: `INSERT INTO notes (id, title, content, is_pinned, is_public, is_deleted, created_at, updated_at, dirty)
            SELECT ?, ?, content, 0, 0, 0, ?, ?, 1 FROM notes WHERE id = ? AND updated_at = ?`,
            params: [newUUID(), n.title + ' (conflict copy ' + ts.replace(/[:.]/g, '-') + ')', ts, ts, n.id, n.updated_at] })
        }
        ops.push({ sql: 'UPDATE notes SET title = ?, content = ?, is_pinned = ?, is_public = ?, is_deleted = ?, updated_at = ?, base_updated_at = ?, dirty = 0 WHERE id = ? AND updated_at = ?',
          params: [remote.title || n.title, remote.content, remote.isPinned ? 1 : 0, remote.isPublic ? 1 : 0, remote.isDeleted ? 1 : 0, remote.updatedAt, remote.updatedAt, n.id, n.updated_at] })
        // The server now holds exactly what this device sent, so a keystroke made
        // mid-flight builds on that revision — record it (the row stays dirty) or
        // the next push would present the device's own text as a foreign
        // concurrent edit and the server would keep it as a "(conflict copy …)".
        // A displaced row keeps its old base: the competing text must still be
        // preserved when the local edit is retried (WAB-226).
        if (!displaced) ops.push({ sql: 'UPDATE notes SET base_updated_at = ? WHERE id = ? AND updated_at <> ?', params: [remote.updatedAt, n.id, n.updated_at] })
        continue
      }
      ops.push({
        sql: 'UPDATE notes SET dirty = 0, base_updated_at = updated_at WHERE id = ? AND updated_at = ?',
        params: [n.id, n.updated_at],
      })
    }
    for (const f of files) {
      ops.push({
        sql: 'UPDATE files SET dirty = 0, blob_dirty = 0, has_thumbnail = ? WHERE id = ? AND updated_at = ?',
        params: [f.mime_type === 'application/pdf' ? 1 : 0, f.id, f.updated_at],
      })
    }
    if (ops.length > 0) await sql.batch(ops)
    // Files (and legacy servers without canonical rows) need a replay when the
    // server rejected a stale write that predates our current pull cursor.
    if (response.applied?.files < files.length || (!response.notes && response.applied?.notes < notes.length)) await setSyncState('revision_cursor', '0')
    notifyRemoteChange()
    return true
  } catch (err) { setSyncStatus('error', isApiTokenRejected(err) ? 'token' : 'other'); throw err }
}
