import { nextTitleSql } from './titles'
import type { FileAsset, Note } from '../types'
import { getBaseUrl, getBlobs, getSql, newUUID, nowISO } from './adapter'
import { buildNoteIndex, renameReferences } from '../knowledge'

/**
 * Local-first repository: every read and write hits on-device SQLite (+ the
 * blob cache for file bytes) — no network anywhere. Writes bump updated_at and
 * set dirty=1; deletes are soft (is_deleted=1). The sync workers (../sync/)
 * scan these flags; nothing here talks to the server.
 */

type NoteRow = {
  id: string
  title: string
  content: string
  is_pinned: number
  is_public: number
  is_deleted: number
  created_at: string
  updated_at: string
}

type FileRow = {
  id: string
  name: string
  ext: string
  mime_type: string
  size_bytes: number
  has_thumbnail: number
  is_pinned: number
  is_deleted: number
  storage_cached: number
  created_at: string
  updated_at: string
}

/**
 * Write shape for a note. `is_bookmarked` is the WAB-233 name for what the
 * table still stores in `is_pinned` (see Note.isBookmarked).
 */
export type NoteWrite = { title?: string | null; content?: string; is_bookmarked?: boolean; is_public?: boolean }

function toNote(row: NoteRow): Note {
  return {
    id: row.id,
    title: row.title,
    content: row.content,
    isBookmarked: row.is_pinned === 1,
    isPublic: row.is_public === 1,
    createdAt: row.created_at,
    updatedAt: row.updated_at,
  }
}

// Canonical blob paths (mirror the server's MinIO keys).
export const originalRel = (id: string, ext: string): string => `files/${id}/original.${ext || 'bin'}`
export const thumbnailRel = (id: string): string => `files/${id}/thumbnail.png`

function toFileAsset(row: FileRow): FileAsset {
  const base = getBaseUrl()
  // Always the STABLE proxy URL — this is what gets embedded in note markdown,
  // so it must resolve on every device (a device-local file:// URI would break
  // the embed once the note syncs elsewhere). The local blob cache is kept for
  // push uploads and for optional offline resolution at render time.
  const url = `${base}/api/files/${row.id}/content`
  const thumbnailUrl = row.has_thumbnail === 1 ? `${base}/api/files/${row.id}/thumbnail` : null
  return {
    id: row.id,
    name: row.name,
    mimeType: row.mime_type,
    sizeBytes: row.size_bytes,
    url,
    thumbnailUrl,
    isBookmarked: row.is_pinned === 1,
    createdAt: row.created_at,
    updatedAt: row.updated_at,
  }
}

// --- Notes -----------------------------------------------------------------

export async function listNotes(): Promise<Note[]> {
  const rows = await getSql().all<NoteRow>(
    'SELECT * FROM notes WHERE is_deleted = 0 ORDER BY is_pinned DESC, created_at DESC',
  )
  return rows.map(toNote)
}

export async function getNote(id: string): Promise<Note | null> {
  const row = await getSql().get<NoteRow>(
    'SELECT * FROM notes WHERE id = ? AND is_deleted = 0',
    [id],
  )
  return row ? toNote(row) : null
}

export async function createNote(body: NoteWrite): Promise<Note> {
  const id = newUUID()
  const ts = nowISO()
  await getSql().run(
    `INSERT INTO notes (id, title, content, is_pinned, is_deleted, created_at, updated_at, dirty) VALUES (?, COALESCE(?, ${nextTitleSql('note')}), ?, ?, 0, ?, ?, 1)`,
    [id, body.title?.trim() || null, body.content ?? '', body.is_bookmarked ? 1 : 0, ts, ts],
  )
  return (await getNote(id))!
}

export async function updateNote(id: string, body: NoteWrite): Promise<Note | null> {
  const referenceWrites: { sql: string; params: (string | number | null)[] }[] = []
  if (body.title !== undefined) {
    const all = await listNotes()
    const current = all.find(note => note.id === id)
    const title = body.title?.trim() || (await getSql().get<{ title: string }>(`SELECT ${nextTitleSql('note')} AS title`))!.title
    body = { ...body, title }
    if (current && current.title !== title) {
      const index = buildNoteIndex(all.map(note => note.id === id && body.content !== undefined ? { ...note, content: body.content } : note))
      for (const change of renameReferences(index, id, title)) {
        if (change.id === id) body.content = change.content
        else referenceWrites.push({ sql: 'UPDATE notes SET content = ?, updated_at = ?, dirty = 1 WHERE id = ? AND content = ? AND is_deleted = 0', params: [change.content, nowISO(), change.id, all.find(note => note.id === change.id)!.content] })
      }
    }
  }
  const sets: string[] = []
  const args: (string | number | null)[] = []
  if (body.title !== undefined) {
    sets.push(`title = COALESCE(?, ${nextTitleSql('note')})`)
    args.push(body.title?.trim() || null)
  }
  if ('content' in body && body.content !== undefined) {
    sets.push('content = ?')
    args.push(body.content)
  }
  if (body.is_bookmarked !== undefined) {
    sets.push('is_pinned = ?')
    args.push(body.is_bookmarked ? 1 : 0)
  }
  if (body.is_public !== undefined) {
    sets.push('is_public = ?')
    args.push(body.is_public ? 1 : 0)
  }
  if (sets.length === 0) return getNote(id)
  await getSql().batch([{ sql: `UPDATE notes SET ${sets.join(', ')}, updated_at = ?, dirty = 1 WHERE id = ?`, params: [...args, nowISO(), id] }, ...referenceWrites])
  return getNote(id)
}

export async function deleteNote(id: string): Promise<void> {
  await getSql().run('UPDATE notes SET is_deleted = 1, updated_at = ?, dirty = 1 WHERE id = ?', [
    nowISO(),
    id,
  ])
}

/** Notes currently in the trash (soft-deleted), most-recently-trashed first. */
export async function listTrashedNotes(): Promise<Note[]> {
  const rows = await getSql().all<NoteRow>(
    'SELECT * FROM notes WHERE is_deleted = 1 ORDER BY updated_at DESC',
  )
  return rows.map(toNote)
}

/** Bring a trashed note back into the active list (pushes as an un-delete). */
export async function restoreNote(id: string): Promise<void> {
  await getSql().run('UPDATE notes SET is_deleted = 0, updated_at = ?, dirty = 1 WHERE id = ?', [
    nowISO(),
    id,
  ])
}

/**
 * Permanently remove a note from the local mirror. This is a hard local delete
 * (no server round-trip). Because the row has already synced its soft-delete,
 * the pull cursor has moved past it, so it will not reappear on this device.
 */
export async function hardDeleteNote(id: string): Promise<void> {
  await getSql().run('DELETE FROM notes WHERE id = ?', [id])
}

// --- Files -----------------------------------------------------------------

export async function listFiles(): Promise<FileAsset[]> {
  const rows = await getSql().all<FileRow>(
    'SELECT * FROM files WHERE is_deleted = 0 ORDER BY is_pinned DESC, created_at DESC',
  )
  return rows.map(toFileAsset)
}

export async function getFile(id: string): Promise<FileAsset | null> {
  const row = await getSql().get<FileRow>('SELECT * FROM files WHERE id = ? AND is_deleted = 0', [id])
  return row ? toFileAsset(row) : null
}

function extractExtension(name: string): string {
  const idx = name.lastIndexOf('.')
  if (idx === -1 || idx === name.length - 1) return 'bin'
  const ext = name.slice(idx + 1).toLowerCase()
  return /^[a-z0-9]{1,8}$/.test(ext) ? ext : 'bin'
}

/**
 * Create a file locally from raw bytes: write the blob into the cache, insert a
 * dirty row (blob_dirty so push uploads the bytes). Returns the FileAsset with
 * a local URI so the caller can embed it immediately, offline.
 */
export async function createFileFromBytes(
  name: string,
  mimeType: string,
  bytes: Uint8Array,
): Promise<FileAsset> {
  const id = newUUID()
  const ext = extractExtension(name)
  const ts = nowISO()
  await getBlobs().writeBytes(originalRel(id, ext), bytes)
  await getSql().run(
    `INSERT INTO files (id, name, ext, mime_type, size_bytes, has_thumbnail, is_pinned, is_deleted, storage_cached, created_at, updated_at, dirty, blob_dirty)
     VALUES (?, ?, ?, ?, ?, 0, 0, 0, 1, ?, ?, 1, 1)`,
    [id, name, ext, mimeType || 'application/octet-stream', bytes.length, ts, ts],
  )
  return (await getFile(id))!
}

export async function deleteFile(id: string): Promise<void> {
  await getSql().run('UPDATE files SET is_deleted = 1, updated_at = ?, dirty = 1 WHERE id = ?', [
    nowISO(),
    id,
  ])
}

/** Renaming metadata does not move the original bytes or change its stable ID. */
export async function renameFile(id: string, name: string): Promise<FileAsset> {
  const trimmed = name.trim()
  if (!trimmed || /[\x00-\x1f/\\]/.test(trimmed)) throw new Error('use a file name without slashes or control characters.')
  await getSql().run('UPDATE files SET name = ?, updated_at = ?, dirty = 1 WHERE id = ? AND is_deleted = 0', [trimmed, nowISO(), id])
  const file = await getFile(id)
  if (!file) throw new Error('this attachment is unavailable.')
  return file
}
