import { nextTitleSql } from '@notes-engine'
import type { Hnote, HnotePage, HnotePageImage } from '../types'
import * as blobs from './blobStore'
import { getDb } from './db'
import { randomUUID } from './uuid'

/**
 * Local-first repository: every read and write hits on-device SQLite + the
 * file blob store synchronously — no network anywhere. Rows are returned in
 * the exact DTO shapes the server API used (`Hnote`/`HnotePage`/
 * `HnotePageImage`), with file:// URIs in the url fields, so the engine and
 * native views consume them unchanged.
 *
 * Sync bookkeeping: every write bumps updated_at and sets the relevant dirty
 * flag(s); hard deletes leave a tombstone. The sync engine (src/sync/) scans
 * these — nothing here talks to the server.
 */

type HnoteRow = {
  id: string
  title: string | null
  is_pinned: number
  preview_path: string | null
  created_at: string
  updated_at: string
}

type PageRow = {
  id: string
  hnote_id: string
  position: number
  drawing_path: string | null
  preview_path: string | null
  background_path: string | null
  template: string
  created_at: string
  updated_at: string
}

type ImageRow = {
  id: string
  hnote_page_id: string
  image_path: string
  x: number
  y: number
  width: number
  height: number
  rotation: number
  created_at: string
  updated_at: string
}

function now(): string {
  return new Date().toISOString()
}

function toHnote(row: HnoteRow): Hnote {
  return {
    id: row.id,
    title: row.title,
    previewUrl: row.preview_path ? blobs.blobUrl(row.preview_path, row.updated_at) : null,
    isPinned: row.is_pinned === 1,
    createdAt: row.created_at,
    updatedAt: row.updated_at,
  }
}

function toImage(row: ImageRow): HnotePageImage {
  return {
    id: row.id,
    x: row.x,
    y: row.y,
    width: row.width,
    height: row.height,
    rotation: row.rotation,
    // Image bytes are immutable once created — no cache-buster needed.
    url: blobs.blobUri(row.image_path),
    createdAt: row.created_at,
    updatedAt: row.updated_at,
  }
}

function toPage(row: PageRow, images: HnotePageImage[]): HnotePage {
  return {
    id: row.id,
    hnoteId: row.hnote_id,
    position: row.position,
    drawingUrl: row.drawing_path ? blobs.blobUrl(row.drawing_path, row.updated_at) : null,
    previewUrl: row.preview_path ? blobs.blobUrl(row.preview_path, row.updated_at) : null,
    backgroundUrl: row.background_path
      ? blobs.blobUrl(row.background_path, row.created_at)
      : null,
    template: row.template ?? 'blank',
    images,
    createdAt: row.created_at,
    updatedAt: row.updated_at,
  }
}

// ---------------------------------------------------------------------------
// Hnotes

export function listHnotes(): Hnote[] {
  const rows = getDb().getAllSync<HnoteRow>(
    'SELECT * FROM hnotes ORDER BY is_pinned DESC, updated_at DESC',
  )
  return rows.map(toHnote)
}

export function getHnote(id: string): Hnote | null {
  const row = getDb().getFirstSync<HnoteRow>('SELECT * FROM hnotes WHERE id = ?', id)
  return row ? toHnote(row) : null
}

export function createHnote(body: { title?: string | null; is_pinned?: boolean }): Hnote {
  const id = randomUUID()
  const ts = now()
  getDb().runSync(
    `INSERT INTO hnotes (id, title, is_pinned, created_at, updated_at, dirty) VALUES (?, COALESCE(?, ${nextTitleSql('hnote')}), ?, ?, ?, 1)`,
    id,
    body.title?.trim() || null,
    body.is_pinned ? 1 : 0,
    ts,
    ts,
  )
  return getHnote(id)!
}

export function updateHnote(
  id: string,
  body: { title?: string | null; is_pinned?: boolean },
): Hnote | null {
  const sets: string[] = []
  const args: (string | number | null)[] = []
  if ('title' in body) {
    sets.push(`title = COALESCE(?, ${nextTitleSql('hnote')})`)
    args.push(body.title?.trim() || null)
  }
  if ('is_pinned' in body) {
    sets.push('is_pinned = ?')
    args.push(body.is_pinned ? 1 : 0)
  }
  if (sets.length === 0) return getHnote(id)
  getDb().runSync(
    `UPDATE hnotes SET ${sets.join(', ')}, updated_at = ?, dirty = 1 WHERE id = ?`,
    ...args,
    now(),
    id,
  )
  return getHnote(id)
}

export function deleteHnote(id: string): void {
  const db = getDb()
  db.withTransactionSync(() => {
    db.runSync('DELETE FROM hnotes WHERE id = ?', id) // pages/images cascade
    // Page/image tombstones are unnecessary: the server soft-deletes the whole
    // hnote, which hides its pages from every reader.
    db.runSync('DELETE FROM tombstones WHERE hnote_id = ?', id)
    db.runSync(
      "INSERT OR REPLACE INTO tombstones (entity, id, deleted_at) VALUES ('hnote', ?, ?)",
      id,
      now(),
    )
  })
  blobs.deleteDir(blobs.hnoteDirRel(id))
}

// ---------------------------------------------------------------------------
// Pages

export function listPages(hnoteId: string): HnotePage[] {
  const db = getDb()
  const pageRows = db.getAllSync<PageRow>(
    'SELECT * FROM hnote_pages WHERE hnote_id = ? ORDER BY position',
    hnoteId,
  )
  if (pageRows.length === 0) return []
  const imageRows = db.getAllSync<ImageRow>(
    `SELECT i.* FROM hnote_page_images i
     JOIN hnote_pages p ON p.id = i.hnote_page_id
     WHERE p.hnote_id = ? ORDER BY i.created_at`,
    hnoteId,
  )
  const imagesByPage = new Map<string, HnotePageImage[]>()
  for (const row of imageRows) {
    const list = imagesByPage.get(row.hnote_page_id) ?? []
    list.push(toImage(row))
    imagesByPage.set(row.hnote_page_id, list)
  }
  return pageRows.map((row) => toPage(row, imagesByPage.get(row.id) ?? []))
}

function getPageRow(pageId: string): PageRow | null {
  return getDb().getFirstSync<PageRow>('SELECT * FROM hnote_pages WHERE id = ?', pageId)
}

function getPage(pageId: string): HnotePage | null {
  const row = getPageRow(pageId)
  if (!row) return null
  const imageRows = getDb().getAllSync<ImageRow>(
    'SELECT * FROM hnote_page_images WHERE hnote_page_id = ? ORDER BY created_at',
    pageId,
  )
  return toPage(row, imageRows.map(toImage))
}

/** Renumber a document's pages 0..n-1, marking only shifted rows dirty. */
function resequencePages(hnoteId: string): void {
  const db = getDb()
  const rows = db.getAllSync<{ id: string; position: number }>(
    'SELECT id, position FROM hnote_pages WHERE hnote_id = ? ORDER BY position',
    hnoteId,
  )
  rows.forEach((row, index) => {
    if (row.position !== index) {
      db.runSync(
        'UPDATE hnote_pages SET position = ?, updated_at = ?, dirty = 1 WHERE id = ?',
        index,
        now(),
        row.id,
      )
    }
  })
}

/** Keep the hnote's cover preview in lockstep with its first page. */
function refreshCoverPreview(hnoteId: string): void {
  const db = getDb()
  const first = db.getFirstSync<{ preview_path: string | null }>(
    'SELECT preview_path FROM hnote_pages WHERE hnote_id = ? ORDER BY position LIMIT 1',
    hnoteId,
  )
  db.runSync(
    'UPDATE hnotes SET preview_path = ?, updated_at = ?, dirty = 1 WHERE id = ?',
    first?.preview_path ?? null,
    now(),
    hnoteId,
  )
}

export function createPage(hnoteId: string, atPosition?: number, template?: string): HnotePage {
  const db = getDb()
  const id = randomUUID()
  const ts = now()
  db.withTransactionSync(() => {
    const maxRow = db.getFirstSync<{ max: number | null }>(
      'SELECT MAX(position) AS max FROM hnote_pages WHERE hnote_id = ?',
      hnoteId,
    )
    const endPosition = (maxRow?.max ?? -1) + 1
    const position = atPosition === undefined ? endPosition : Math.min(atPosition, endPosition)
    if (position < endPosition) {
      db.runSync(
        'UPDATE hnote_pages SET position = position + 1, updated_at = ?, dirty = 1 WHERE hnote_id = ? AND position >= ?',
        ts,
        hnoteId,
        position,
      )
    }
    db.runSync(
      'INSERT INTO hnote_pages (id, hnote_id, position, template, created_at, updated_at, dirty) VALUES (?, ?, ?, ?, ?, ?, 1)',
      id,
      hnoteId,
      position,
      template ?? 'blank',
      ts,
      ts,
    )
  })
  return getPage(id)!
}

export function deletePage(pageId: string): void {
  const row = getPageRow(pageId)
  if (!row) return
  const db = getDb()
  db.withTransactionSync(() => {
    db.runSync('DELETE FROM hnote_pages WHERE id = ?', pageId) // images cascade
    db.runSync(
      "INSERT OR REPLACE INTO tombstones (entity, id, hnote_id, deleted_at) VALUES ('page', ?, ?, ?)",
      pageId,
      row.hnote_id,
      now(),
    )
    resequencePages(row.hnote_id)
    refreshCoverPreview(row.hnote_id)
  })
  blobs.deleteDir(blobs.pageDirRel(row.hnote_id, pageId))
}

/**
 * Persist a page's drawing + preview from freshly exported temp files (moved,
 * not copied, into the blob store). The write happens on disk first, then the
 * row flips dirty — a crash in between just re-exports on the next save.
 */
export function savePageDrawing(pageId: string, drawingTmpUri: string, previewTmpUri: string): void {
  const row = getPageRow(pageId)
  if (!row) return
  const drawingPath = blobs.drawingRel(row.hnote_id, pageId)
  const previewPath = blobs.previewRel(row.hnote_id, pageId)
  blobs.moveIntoStore(drawingTmpUri, drawingPath)
  blobs.moveIntoStore(previewTmpUri, previewPath)
  const db = getDb()
  db.withTransactionSync(() => {
    db.runSync(
      'UPDATE hnote_pages SET drawing_path = ?, preview_path = ?, updated_at = ?, dirty = 1, drawing_dirty = 1 WHERE id = ?',
      drawingPath,
      previewPath,
      now(),
      pageId,
    )
    if (row.position === 0) refreshCoverPreview(row.hnote_id)
  })
}

/** Attach an on-device rasterized PDF page (or any image) as the page backdrop. */
export function setPageBackground(pageId: string, srcUri: string): void {
  const row = getPageRow(pageId)
  if (!row) return
  const backgroundPath = blobs.backgroundRel(row.hnote_id, pageId)
  blobs.moveIntoStore(srcUri, backgroundPath)
  getDb().runSync(
    'UPDATE hnote_pages SET background_path = ?, updated_at = ?, dirty = 1, background_dirty = 1 WHERE id = ?',
    backgroundPath,
    now(),
    pageId,
  )
}

/** Set the page's procedural background template (blank/dark/grid/lined). */
export function setPageTemplate(pageId: string, template: string): void {
  const row = getPageRow(pageId)
  if (!row) return
  getDb().runSync(
    'UPDATE hnote_pages SET template = ?, updated_at = ?, dirty = 1 WHERE id = ?',
    template,
    now(),
    pageId,
  )
}

// ---------------------------------------------------------------------------
// Page images

export function addPageImage(
  pageId: string,
  srcUri: string,
  geom: { x: number; y: number; width: number; height: number; rotation?: number },
): HnotePageImage | null {
  const page = getPageRow(pageId)
  if (!page) return null
  const id = randomUUID()
  const imagePath = blobs.imageRel(page.hnote_id, pageId, id)
  blobs.copyIntoStore(srcUri, imagePath)
  const ts = now()
  getDb().runSync(
    `INSERT INTO hnote_page_images (id, hnote_page_id, image_path, x, y, width, height, rotation, created_at, updated_at, dirty, image_dirty)
     VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 1, 1)`,
    id,
    pageId,
    imagePath,
    geom.x,
    geom.y,
    geom.width,
    geom.height,
    geom.rotation ?? 0,
    ts,
    ts,
  )
  touchPage(pageId)
  const row = getDb().getFirstSync<ImageRow>(
    'SELECT * FROM hnote_page_images WHERE id = ?',
    id,
  )
  return row ? toImage(row) : null
}

export function updatePageImage(
  imageId: string,
  body: Partial<Pick<HnotePageImage, 'x' | 'y' | 'width' | 'height' | 'rotation'>>,
): void {
  const sets: string[] = []
  const args: number[] = []
  for (const key of ['x', 'y', 'width', 'height', 'rotation'] as const) {
    const value = body[key]
    if (value !== undefined) {
      sets.push(`${key} = ?`)
      args.push(value)
    }
  }
  if (sets.length === 0) return
  getDb().runSync(
    `UPDATE hnote_page_images SET ${sets.join(', ')}, updated_at = ?, dirty = 1 WHERE id = ?`,
    ...args,
    now(),
    imageId,
  )
}

export function deletePageImage(imageId: string): void {
  const db = getDb()
  const row = db.getFirstSync<ImageRow & { hnote_id: string }>(
    `SELECT i.*, p.hnote_id FROM hnote_page_images i
     JOIN hnote_pages p ON p.id = i.hnote_page_id WHERE i.id = ?`,
    imageId,
  )
  if (!row) return
  db.withTransactionSync(() => {
    db.runSync('DELETE FROM hnote_page_images WHERE id = ?', imageId)
    db.runSync(
      "INSERT OR REPLACE INTO tombstones (entity, id, hnote_id, page_id, deleted_at) VALUES ('image', ?, ?, ?, ?)",
      imageId,
      row.hnote_id,
      row.hnote_page_id,
      now(),
    )
  })
  blobs.deleteBlob(row.image_path)
  touchPage(row.hnote_page_id)
}

function touchPage(pageId: string): void {
  getDb().runSync('UPDATE hnote_pages SET updated_at = ? WHERE id = ?', now(), pageId)
}

// ---------------------------------------------------------------------------
// Page-manager operations

/** Duplicate pages in place: each copy lands directly after its source. */
export function duplicatePages(hnoteId: string, pageIds: string[]): void {
  const db = getDb()
  const sources = db
    .getAllSync<PageRow>(
      'SELECT * FROM hnote_pages WHERE hnote_id = ? ORDER BY position',
      hnoteId,
    )
    .filter((row) => pageIds.includes(row.id))
  if (sources.length === 0) return

  db.withTransactionSync(() => {
    // Walk high→low so earlier insertions don't shift later source positions.
    for (const source of [...sources].reverse()) {
      const newId = randomUUID()
      const ts = now()
      db.runSync(
        'UPDATE hnote_pages SET position = position + 1, updated_at = ?, dirty = 1 WHERE hnote_id = ? AND position > ?',
        ts,
        hnoteId,
        source.position,
      )

      const copy = (srcRel: string | null, destRel: string): string | null =>
        srcRel && blobs.copyPageBlob(srcRel, destRel) ? destRel : null
      const drawingPath = copy(source.drawing_path, blobs.drawingRel(hnoteId, newId))
      const previewPath = copy(source.preview_path, blobs.previewRel(hnoteId, newId))
      const backgroundPath = copy(source.background_path, blobs.backgroundRel(hnoteId, newId))

      db.runSync(
        `INSERT INTO hnote_pages (id, hnote_id, position, template, drawing_path, preview_path, background_path, created_at, updated_at, dirty, drawing_dirty, background_dirty)
         VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, 1, ?, ?)`,
        newId,
        hnoteId,
        source.position + 1,
        source.template ?? 'blank',
        drawingPath,
        previewPath,
        backgroundPath,
        ts,
        ts,
        drawingPath ? 1 : 0,
        backgroundPath ? 1 : 0,
      )

      const images = db.getAllSync<ImageRow>(
        'SELECT * FROM hnote_page_images WHERE hnote_page_id = ?',
        source.id,
      )
      for (const image of images) {
        const newImageId = randomUUID()
        const imagePath = blobs.imageRel(hnoteId, newId, newImageId)
        if (!blobs.copyPageBlob(image.image_path, imagePath)) continue
        db.runSync(
          `INSERT INTO hnote_page_images (id, hnote_page_id, image_path, x, y, width, height, rotation, created_at, updated_at, dirty, image_dirty)
           VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 1, 1)`,
          newImageId,
          newId,
          imagePath,
          image.x,
          image.y,
          image.width,
          image.height,
          image.rotation,
          ts,
          ts,
        )
      }
    }
    resequencePages(hnoteId)
  })
}

/** Move pages to the end of another document (blob dirs relocate with them). */
export function movePages(pageIds: string[], targetHnoteId: string): void {
  const db = getDb()
  const rows = db
    .getAllSync<PageRow>(
      `SELECT * FROM hnote_pages WHERE id IN (${pageIds.map(() => '?').join(',')}) ORDER BY position`,
      ...pageIds,
    )
    .filter((row) => row.hnote_id !== targetHnoteId)
  if (rows.length === 0) return
  const sourceHnoteIds = Array.from(new Set<string>(rows.map((row) => row.hnote_id)))

  db.withTransactionSync(() => {
    const maxRow = db.getFirstSync<{ max: number | null }>(
      'SELECT MAX(position) AS max FROM hnote_pages WHERE hnote_id = ?',
      targetHnoteId,
    )
    let position = (maxRow?.max ?? -1) + 1
    for (const row of rows) {
      const remap = (rel: string | null, make: (h: string, p: string) => string) =>
        rel ? make(targetHnoteId, row.id) : null
      db.runSync(
        `UPDATE hnote_pages SET hnote_id = ?, position = ?, drawing_path = ?, preview_path = ?, background_path = ?,
         updated_at = ?, dirty = 1,
         drawing_dirty = CASE WHEN drawing_path IS NULL THEN drawing_dirty ELSE 1 END,
         background_dirty = CASE WHEN background_path IS NULL THEN background_dirty ELSE 1 END
         WHERE id = ?`,
        targetHnoteId,
        position++,
        remap(row.drawing_path, blobs.drawingRel),
        remap(row.preview_path, blobs.previewRel),
        remap(row.background_path, blobs.backgroundRel),
        now(),
        row.id,
      )
      db.runSync(
        `UPDATE hnote_page_images SET image_path = REPLACE(image_path, ?, ?), updated_at = ?, dirty = 1, image_dirty = 1
         WHERE hnote_page_id = ?`,
        blobs.pageDirRel(row.hnote_id, row.id),
        blobs.pageDirRel(targetHnoteId, row.id),
        now(),
        row.id,
      )
    }
    for (const hnoteId of sourceHnoteIds) {
      resequencePages(hnoteId)
      refreshCoverPreview(hnoteId)
    }
    refreshCoverPreview(targetHnoteId)
  })

  for (const row of rows) {
    blobs.movePageDir(row.hnote_id, targetHnoteId, row.id)
  }
}

export function reorderPage(pageId: string, newPosition: number): void {
  const row = getPageRow(pageId)
  if (!row || row.position === newPosition) return
  const db = getDb()
  db.withTransactionSync(() => {
    if (newPosition < row.position) {
      db.runSync(
        'UPDATE hnote_pages SET position = position + 1, updated_at = ?, dirty = 1 WHERE hnote_id = ? AND position >= ? AND position < ?',
        now(),
        row.hnote_id,
        newPosition,
        row.position,
      )
    } else {
      db.runSync(
        'UPDATE hnote_pages SET position = position - 1, updated_at = ?, dirty = 1 WHERE hnote_id = ? AND position > ? AND position <= ?',
        now(),
        row.hnote_id,
        row.position,
        newPosition,
      )
    }
    db.runSync(
      'UPDATE hnote_pages SET position = ?, updated_at = ?, dirty = 1 WHERE id = ?',
      newPosition,
      now(),
      pageId,
    )
    refreshCoverPreview(row.hnote_id)
  })
}
