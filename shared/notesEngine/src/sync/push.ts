import { apiFetch } from '../apiFetch'
import { getBaseUrl, getBlobs, getSql, nowISO } from '../local/adapter'
import { originalRel } from '../local/repo'
import { setSyncStatus } from './status'
import type { PushRequest, PushResponse, SyncFilePushWire, SyncNoteWire } from './wire'

type DirtyNote = {
  id: string
  title: string
  content: string
  is_pinned: number
  is_deleted: number
  created_at: string
  updated_at: string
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
        }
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
          isDeleted: n.is_deleted === 1,
          createdAt: n.created_at,
          updatedAt: n.updated_at,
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

    await apiFetch<PushResponse>(base, '/api/sync/push', {
      method: 'POST',
      body: JSON.stringify(req),
    })

    // 3. Clear flags — but only on rows unchanged since the snapshot, so an edit
    //    made mid-push keeps its dirty flag and rides the next push.
    const ops: { sql: string; params: (string | number)[] }[] = []
    for (const n of notes) {
      ops.push({
        sql: 'UPDATE notes SET dirty = 0 WHERE id = ? AND updated_at = ?',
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
    return true
  } finally {
    setSyncStatus('idle')
  }
}
