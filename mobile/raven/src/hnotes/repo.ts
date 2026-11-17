// Local-first repository: every read and write hits on-device SQLite + the
// file blob store — no network anywhere. Rows come back in the server API's
// DTO shapes (`Hnote`/`HnotePage`/`HnotePageImage`) with file:// URLs in the
// url fields, so the native canvas consumes them unchanged. Blob writes
// land before the row that references them.
//
// Sync bookkeeping: every write bumps updated_at and sets the relevant dirty
// flag(s); hard deletes leave a tombstone. The sync engine (sync.ts) scans
// these — nothing here talks to the server.
import { nextTitleSql } from '@notes-engine/local/titles'
import type { SqlAdapter } from '@notes-engine/local/adapter'
import type { Hnote, HnoteLayout, HnotePage, HnotePageImage } from './types'
import { backgroundRel, blobUrl, drawingRel, hnoteDirRel, hnoteStore, imageRel, pageDirRel, previewRel } from './store'

type HnoteRow = { id: string; title: string | null; is_pinned: number; layout: string; preview_path: string | null; created_at: string; updated_at: string }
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

const now = () => new Date().toISOString()
const sql = () => hnoteStore().sql
const blobs = () => hnoteStore().blobs

function toHnote(row: HnoteRow): Hnote {
  return {
    id: row.id,
    title: row.title,
    previewUrl: row.preview_path ? blobUrl(row.preview_path, row.updated_at) : null,
    isPinned: Number(row.is_pinned) === 1,
    layout: row.layout === 'infinite' ? 'infinite' : 'pages',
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
    url: blobs().url(row.image_path),
    createdAt: row.created_at,
    updatedAt: row.updated_at,
  }
}

function toPage(row: PageRow, images: HnotePageImage[]): HnotePage {
  return {
    id: row.id,
    hnoteId: row.hnote_id,
    position: Number(row.position),
    drawingUrl: row.drawing_path ? blobUrl(row.drawing_path, row.updated_at) : null,
    previewUrl: row.preview_path ? blobUrl(row.preview_path, row.updated_at) : null,
    backgroundUrl: row.background_path ? blobUrl(row.background_path, row.created_at) : null,
    template: row.template ?? 'blank',
    images,
    createdAt: row.created_at,
    updatedAt: row.updated_at,
  }
}

// ── Hnotes ─────────────────────────────────────────────────────────────────

export async function listHnotes(): Promise<Hnote[]> {
  return (await sql().all<HnoteRow>('SELECT * FROM hnotes ORDER BY is_pinned DESC, updated_at DESC')).map(toHnote)
}

export async function getHnote(id: string): Promise<Hnote | null> {
  const row = await sql().get<HnoteRow>('SELECT * FROM hnotes WHERE id = ?', [id])
  return row ? toHnote(row) : null
}

/** `layout` is decided here, once: there is deliberately no update path for it (see `updateHnote`). */
export async function createHnote(body: { title?: string | null; is_pinned?: boolean; layout?: HnoteLayout }): Promise<Hnote> {
  const id = hnoteStore().randomUUID()
  const ts = now()
  await sql().run(
    `INSERT INTO hnotes (id, title, is_pinned, layout, created_at, updated_at, dirty) VALUES (?, COALESCE(?, ${nextTitleSql('hnote')}), ?, ?, ?, ?, 1)`,
    [id, body.title?.trim() || null, body.is_pinned ? 1 : 0, body.layout === 'infinite' ? 'infinite' : 'pages', ts, ts],
  )
  return (await getHnote(id))!
}

/** Title and pin only — a notebook's `layout` cannot change after creation. */
export async function updateHnote(id: string, body: { title?: string | null; is_pinned?: boolean }): Promise<Hnote | null> {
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
  await sql().tx(async (tx) => {
    await tx.run(`UPDATE hnotes SET ${sets.join(', ')}, updated_at = ?, dirty = 1 WHERE id = ?`, [...args, now(), id])
    if ('is_pinned' in body) await tx.run(
      `INSERT INTO hnote_bookmarks (hnote_id, value) SELECT id, ? FROM hnotes WHERE id = ?
       ON CONFLICT(hnote_id) DO UPDATE SET value = excluded.value, revision = revision + 1`, [body.is_pinned ? 1 : 0, id])
  })
  return getHnote(id)
}

export async function deleteHnote(id: string): Promise<void> {
  await sql().tx(async (tx) => {
    await tx.run('DELETE FROM hnotes WHERE id = ?', [id]) // pages/images cascade
    // Page/image tombstones are unnecessary: the server soft-deletes the whole
    // hnote, which hides its pages from every reader.
    await tx.run('DELETE FROM tombstones WHERE hnote_id = ?', [id])
    await tx.run("INSERT OR REPLACE INTO tombstones (entity, id, deleted_at) VALUES ('hnote', ?, ?)", [id, now()])
  })
  await blobs().remove(hnoteDirRel(id))
}

// ── Pages ──────────────────────────────────────────────────────────────────

export async function listPages(hnoteId: string): Promise<HnotePage[]> {
  const pageRows = await sql().all<PageRow>('SELECT * FROM hnote_pages WHERE hnote_id = ? ORDER BY position', [hnoteId])
  if (pageRows.length === 0) return []
  const imageRows = await sql().all<ImageRow>(
    `SELECT i.* FROM hnote_page_images i
     JOIN hnote_pages p ON p.id = i.hnote_page_id
     WHERE p.hnote_id = ? ORDER BY i.created_at`,
    [hnoteId],
  )
  const imagesByPage = new Map<string, HnotePageImage[]>()
  for (const row of imageRows) {
    const list = imagesByPage.get(row.hnote_page_id) ?? []
    list.push(toImage(row))
    imagesByPage.set(row.hnote_page_id, list)
  }
  return pageRows.map((row) => toPage(row, imagesByPage.get(row.id) ?? []))
}

const getPageRow = (pageId: string, db: SqlAdapter = sql()) => db.get<PageRow>('SELECT * FROM hnote_pages WHERE id = ?', [pageId])

async function getPage(pageId: string): Promise<HnotePage | null> {
  const row = await getPageRow(pageId)
  if (!row) return null
  const images = await sql().all<ImageRow>('SELECT * FROM hnote_page_images WHERE hnote_page_id = ? ORDER BY created_at', [pageId])
  return toPage(row, images.map(toImage))
}

/** Renumber a document's pages 0..n-1, marking only shifted rows dirty. */
async function resequencePages(db: SqlAdapter, hnoteId: string): Promise<void> {
  const rows = await db.all<{ id: string; position: number }>('SELECT id, position FROM hnote_pages WHERE hnote_id = ? ORDER BY position', [hnoteId])
  for (const [index, row] of rows.entries()) {
    if (Number(row.position) !== index) await db.run('UPDATE hnote_pages SET position = ?, updated_at = ?, dirty = 1 WHERE id = ?', [index, now(), row.id])
  }
}

/** Keep the hnote's cover preview in lockstep with its first page. */
async function refreshCoverPreview(db: SqlAdapter, hnoteId: string): Promise<void> {
  const first = await db.get<{ preview_path: string | null }>('SELECT preview_path FROM hnote_pages WHERE hnote_id = ? ORDER BY position LIMIT 1', [hnoteId])
  await db.run('UPDATE hnotes SET preview_path = ?, updated_at = ?, dirty = 1 WHERE id = ?', [first?.preview_path ?? null, now(), hnoteId])
}

export async function createPage(hnoteId: string, atPosition?: number, template?: string): Promise<HnotePage> {
  const id = hnoteStore().randomUUID()
  const ts = now()
  await sql().tx(async (tx) => {
    const maxRow = await tx.get<{ max: number | null }>('SELECT MAX(position) AS max FROM hnote_pages WHERE hnote_id = ?', [hnoteId])
    const endPosition = Number(maxRow?.max ?? -1) + 1
    const position = atPosition === undefined ? endPosition : Math.min(atPosition, endPosition)
    if (position < endPosition) {
      await tx.run('UPDATE hnote_pages SET position = position + 1, updated_at = ?, dirty = 1 WHERE hnote_id = ? AND position >= ?', [ts, hnoteId, position])
    }
    await tx.run(
      'INSERT INTO hnote_pages (id, hnote_id, position, template, created_at, updated_at, dirty) VALUES (?, ?, ?, ?, ?, ?, 1)',
      [id, hnoteId, position, template ?? 'blank', ts, ts],
    )
  })
  return (await getPage(id))!
}

export async function deletePage(pageId: string): Promise<void> {
  const row = await getPageRow(pageId)
  if (!row) return
  await sql().tx(async (tx) => {
    await tx.run('DELETE FROM hnote_pages WHERE id = ?', [pageId]) // images cascade
    await tx.run("INSERT OR REPLACE INTO tombstones (entity, id, hnote_id, deleted_at) VALUES ('page', ?, ?, ?)", [pageId, row.hnote_id, now()])
    await resequencePages(tx, row.hnote_id)
    await refreshCoverPreview(tx, row.hnote_id)
  })
  await blobs().remove(pageDirRel(row.hnote_id, pageId))
}

/**
 * Persist a page's drawing + preview from freshly exported temp files (moved,
 * not copied, into the blob store). The write happens on disk first, then the
 * row flips dirty — a crash in between just re-exports on the next save.
 */
export async function savePageDrawing(pageId: string, drawingTmpUrl: string, previewTmpUrl: string): Promise<void> {
  const row = await getPageRow(pageId)
  if (!row) return
  const drawingPath = drawingRel(row.hnote_id, pageId)
  const previewPath = previewRel(row.hnote_id, pageId)
  await blobs().importFile(drawingTmpUrl, drawingPath, false)
  await blobs().importFile(previewTmpUrl, previewPath, false)
  await sql().tx(async (tx) => {
    await tx.run(
      'UPDATE hnote_pages SET drawing_path = ?, preview_path = ?, updated_at = ?, dirty = 1, drawing_dirty = 1 WHERE id = ?',
      [drawingPath, previewPath, now(), pageId],
    )
    if (Number(row.position) === 0) await refreshCoverPreview(tx, row.hnote_id)
  })
}

/** Attach an on-device rasterized PDF page (or any image) as the page backdrop. */
export async function setPageBackground(pageId: string, srcUrl: string): Promise<void> {
  const row = await getPageRow(pageId)
  if (!row) return
  const backgroundPath = backgroundRel(row.hnote_id, pageId)
  await blobs().importFile(srcUrl, backgroundPath, false)
  await sql().run('UPDATE hnote_pages SET background_path = ?, updated_at = ?, dirty = 1, background_dirty = 1 WHERE id = ?', [backgroundPath, now(), pageId])
}

/** Set the page's procedural background template (blank/grid, light or dark). */
export async function setPageTemplate(pageId: string, template: string): Promise<void> {
  if (!(await getPageRow(pageId))) return
  await sql().run('UPDATE hnote_pages SET template = ?, updated_at = ?, dirty = 1 WHERE id = ?', [template, now(), pageId])
}

// ── Page images ────────────────────────────────────────────────────────────

export async function addPageImage(
  pageId: string,
  srcUrl: string,
  geom: { x: number; y: number; width: number; height: number; rotation?: number },
): Promise<HnotePageImage | null> {
  const page = await getPageRow(pageId)
  if (!page) return null
  const id = hnoteStore().randomUUID()
  const imagePath = imageRel(page.hnote_id, pageId, id)
  await blobs().importFile(srcUrl, imagePath, true)
  const ts = now()
  await sql().run(
    `INSERT INTO hnote_page_images (id, hnote_page_id, image_path, x, y, width, height, rotation, created_at, updated_at, dirty, image_dirty)
     VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 1, 1)`,
    [id, pageId, imagePath, geom.x, geom.y, geom.width, geom.height, geom.rotation ?? 0, ts, ts],
  )
  await touchPage(pageId)
  const row = await sql().get<ImageRow>('SELECT * FROM hnote_page_images WHERE id = ?', [id])
  return row ? toImage(row) : null
}

export async function updatePageImage(imageId: string, body: Partial<Pick<HnotePageImage, 'x' | 'y' | 'width' | 'height' | 'rotation'>>): Promise<void> {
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
  await sql().run(`UPDATE hnote_page_images SET ${sets.join(', ')}, updated_at = ?, dirty = 1 WHERE id = ?`, [...args, now(), imageId])
}

export async function deletePageImage(imageId: string): Promise<void> {
  const row = await sql().get<ImageRow & { hnote_id: string }>(
    `SELECT i.*, p.hnote_id FROM hnote_page_images i
     JOIN hnote_pages p ON p.id = i.hnote_page_id WHERE i.id = ?`,
    [imageId],
  )
  if (!row) return
  await sql().tx(async (tx) => {
    await tx.run('DELETE FROM hnote_page_images WHERE id = ?', [imageId])
    await tx.run(
      "INSERT OR REPLACE INTO tombstones (entity, id, hnote_id, page_id, deleted_at) VALUES ('image', ?, ?, ?, ?)",
      [imageId, row.hnote_id, row.hnote_page_id, now()],
    )
  })
  // Retain immutable bytes for session undo; deleting the page/notebook removes them.
  await touchPage(row.hnote_page_id)
}

/** Restore media from native undo. Deleted image bytes remain in this page's
 * directory, and are uploaded again if a previous deletion already synced. */
export async function restorePageImages(pageId: string, images: Pick<HnotePageImage, 'id' | 'x' | 'y' | 'width' | 'height' | 'rotation'>[]): Promise<void> {
  const page = await getPageRow(pageId)
  if (!page) return
  const before = await sql().all<ImageRow>('SELECT * FROM hnote_page_images WHERE hnote_page_id = ?', [pageId])
  const ids = new Set(images.map((image) => image.id))
  const ts = now()
  await sql().tx(async (tx) => {
    for (const image of before) if (!ids.has(image.id)) {
      await tx.run('DELETE FROM hnote_page_images WHERE id = ?', [image.id])
      await tx.run("INSERT OR REPLACE INTO tombstones (entity, id, hnote_id, page_id, deleted_at) VALUES ('image', ?, ?, ?, ?)", [image.id, page.hnote_id, pageId, ts])
    }
    for (const image of images) {
      await tx.run("DELETE FROM tombstones WHERE entity = 'image' AND id = ?", [image.id])
      await tx.run(`INSERT INTO hnote_page_images (id, hnote_page_id, image_path, x, y, width, height, rotation, created_at, updated_at, dirty, image_dirty)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 1, 1)
        ON CONFLICT(id) DO UPDATE SET x = excluded.x, y = excluded.y, width = excluded.width, height = excluded.height,
          rotation = excluded.rotation, updated_at = excluded.updated_at, dirty = 1, image_dirty = 1`,
        [image.id, pageId, imageRel(page.hnote_id, pageId, image.id), image.x, image.y, image.width, image.height, image.rotation, ts, ts])
    }
  })
  await touchPage(pageId)
}

const touchPage = (pageId: string) => sql().run('UPDATE hnote_pages SET updated_at = ? WHERE id = ?', [now(), pageId])

// ── Page-manager operations ────────────────────────────────────────────────

/** Duplicate pages in place: each copy lands directly after its source. */
export async function duplicatePages(hnoteId: string, pageIds: string[]): Promise<void> {
  const sources = (await sql().all<PageRow>('SELECT * FROM hnote_pages WHERE hnote_id = ? ORDER BY position', [hnoteId])).filter((row) => pageIds.includes(row.id))
  if (sources.length === 0) return
  const { randomUUID } = hnoteStore()

  // Blobs first (copies under fresh ids), rows in one transaction after.
  type Plan = { source: PageRow; newId: string; drawing: string | null; preview: string | null; background: string | null; images: { image: ImageRow; id: string; path: string }[] }
  const plans: Plan[] = []
  for (const source of sources) {
    const newId = randomUUID()
    const copy = async (srcRel: string | null, destRel: string) => (srcRel && (await blobs().copy(srcRel, destRel)) ? destRel : null)
    const plan: Plan = {
      source,
      newId,
      drawing: await copy(source.drawing_path, drawingRel(hnoteId, newId)),
      preview: await copy(source.preview_path, previewRel(hnoteId, newId)),
      background: await copy(source.background_path, backgroundRel(hnoteId, newId)),
      images: [],
    }
    for (const image of await sql().all<ImageRow>('SELECT * FROM hnote_page_images WHERE hnote_page_id = ?', [source.id])) {
      const id = randomUUID()
      const path = imageRel(hnoteId, newId, id)
      if (await blobs().copy(image.image_path, path)) plan.images.push({ image, id, path })
    }
    plans.push(plan)
  }

  await sql().tx(async (tx) => {
    // Walk high→low so earlier insertions don't shift later source positions.
    for (const { source, newId, drawing, preview, background, images } of [...plans].reverse()) {
      const ts = now()
      await tx.run('UPDATE hnote_pages SET position = position + 1, updated_at = ?, dirty = 1 WHERE hnote_id = ? AND position > ?', [ts, hnoteId, source.position])
      await tx.run(
        `INSERT INTO hnote_pages (id, hnote_id, position, template, drawing_path, preview_path, background_path, created_at, updated_at, dirty, drawing_dirty, background_dirty)
         VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, 1, ?, ?)`,
        [newId, hnoteId, Number(source.position) + 1, source.template ?? 'blank', drawing, preview, background, ts, ts, drawing ? 1 : 0, background ? 1 : 0],
      )
      for (const { image, id, path } of images) {
        await tx.run(
          `INSERT INTO hnote_page_images (id, hnote_page_id, image_path, x, y, width, height, rotation, created_at, updated_at, dirty, image_dirty)
           VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 1, 1)`,
          [id, newId, path, image.x, image.y, image.width, image.height, image.rotation, ts, ts],
        )
      }
    }
    await resequencePages(tx, hnoteId)
  })
}

/** Move pages to the end of another document (blob dirs relocate with them). */
export async function movePages(pageIds: string[], targetHnoteId: string): Promise<void> {
  // An infinite note is one canvas; refuse here too so no caller can grow it a page at a time.
  if ((await getHnote(targetHnoteId))?.layout === 'infinite') throw new Error('cannot move pages into an infinite note')
  const rows = (await sql().all<PageRow>(`SELECT * FROM hnote_pages WHERE id IN (${pageIds.map(() => '?').join(',')}) ORDER BY position`, pageIds))
    .filter((row) => row.hnote_id !== targetHnoteId)
  if (rows.length === 0) return
  const sourceHnoteIds = [...new Set(rows.map((row) => row.hnote_id))]

  await sql().tx(async (tx) => {
    const maxRow = await tx.get<{ max: number | null }>('SELECT MAX(position) AS max FROM hnote_pages WHERE hnote_id = ?', [targetHnoteId])
    let position = Number(maxRow?.max ?? -1) + 1
    for (const row of rows) {
      const remap = (rel: string | null, make: (h: string, p: string) => string) => (rel ? make(targetHnoteId, row.id) : null)
      await tx.run(
        `UPDATE hnote_pages SET hnote_id = ?, position = ?, drawing_path = ?, preview_path = ?, background_path = ?,
         updated_at = ?, dirty = 1,
         drawing_dirty = CASE WHEN drawing_path IS NULL THEN drawing_dirty ELSE 1 END,
         background_dirty = CASE WHEN background_path IS NULL THEN background_dirty ELSE 1 END
         WHERE id = ?`,
        [targetHnoteId, position++, remap(row.drawing_path, drawingRel), remap(row.preview_path, previewRel), remap(row.background_path, backgroundRel), now(), row.id],
      )
      await tx.run(
        `UPDATE hnote_page_images SET image_path = REPLACE(image_path, ?, ?), updated_at = ?, dirty = 1, image_dirty = 1
         WHERE hnote_page_id = ?`,
        [pageDirRel(row.hnote_id, row.id), pageDirRel(targetHnoteId, row.id), now(), row.id],
      )
    }
    for (const hnoteId of sourceHnoteIds) {
      await resequencePages(tx, hnoteId)
      await refreshCoverPreview(tx, hnoteId)
    }
    await refreshCoverPreview(tx, targetHnoteId)
  })

  for (const row of rows) await blobs().rename(pageDirRel(row.hnote_id, row.id), pageDirRel(targetHnoteId, row.id))
}

export async function reorderPage(pageId: string, newPosition: number): Promise<void> {
  const row = await getPageRow(pageId)
  if (!row || Number(row.position) === newPosition) return
  await sql().tx(async (tx) => {
    if (newPosition < row.position) {
      await tx.run('UPDATE hnote_pages SET position = position + 1, updated_at = ?, dirty = 1 WHERE hnote_id = ? AND position >= ? AND position < ?', [now(), row.hnote_id, newPosition, row.position])
    } else {
      await tx.run('UPDATE hnote_pages SET position = position - 1, updated_at = ?, dirty = 1 WHERE hnote_id = ? AND position > ? AND position <= ?', [now(), row.hnote_id, row.position, newPosition])
    }
    await tx.run('UPDATE hnote_pages SET position = ?, updated_at = ?, dirty = 1 WHERE id = ?', [newPosition, now(), pageId])
    await refreshCoverPreview(tx, row.hnote_id)
  })
}
