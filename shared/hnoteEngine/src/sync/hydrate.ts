import { nextTitleSql } from '@notes-engine'
import { File } from 'expo-file-system'
import { apiFetch } from '../apiFetch'
import * as blobs from '../local/blobStore'
import { getDb, getSyncState, setSyncState } from '../local/db'

/**
 * One-time hydration: on first launch (or reinstall) pull the full server
 * snapshot into the local store so the device starts with everything it had.
 * Per-hnote resumable — a failed hnote is rolled back locally and retried on
 * the next launch; already-present ids are skipped (local state wins, since
 * the device is the only writer).
 */

type SnapshotImage = {
  id: string
  x: number
  y: number
  width: number
  height: number
  rotation: number
  url: string
  createdAt: string
  updatedAt: string
}

type SnapshotPage = {
  id: string
  position: number
  drawingUrl: string | null
  previewUrl: string | null
  backgroundUrl: string | null
  template: string
  images: SnapshotImage[]
  createdAt: string
  updatedAt: string
}

type SnapshotHnote = {
  id: string
  title: string | null
  isPinned: boolean
  createdAt: string
  updatedAt: string
  pages: SnapshotPage[]
}

type Snapshot = {
  serverTime: string
  hnotes: SnapshotHnote[]
}

export function isHydrated(): boolean {
  return getSyncState('hydrated') === '1'
}

async function download(url: string, rel: string): Promise<void> {
  const dest = new File(blobs.blobUri(rel))
  const parent = dest.parentDirectory
  if (!parent.exists) parent.create({ intermediates: true })
  if (dest.exists) dest.delete()
  await File.downloadFileAsync(url, dest, { idempotent: true })
}

async function hydrateHnote(h: SnapshotHnote): Promise<void> {
  const db = getDb()

  // Blobs before rows: a crash mid-download leaves stray files (overwritten
  // on retry) but never a row pointing at a missing blob.
  type PagePaths = { drawing: string | null; preview: string | null; background: string | null }
  const pagePaths = new Map<string, PagePaths>()
  const imagePaths = new Map<string, string>()

  for (const page of h.pages) {
    const paths: PagePaths = { drawing: null, preview: null, background: null }
    if (page.drawingUrl) {
      paths.drawing = blobs.drawingRel(h.id, page.id)
      await download(page.drawingUrl, paths.drawing)
    }
    if (page.previewUrl) {
      paths.preview = blobs.previewRel(h.id, page.id)
      await download(page.previewUrl, paths.preview)
    }
    if (page.backgroundUrl) {
      paths.background = blobs.backgroundRel(h.id, page.id)
      await download(page.backgroundUrl, paths.background)
    }
    pagePaths.set(page.id, paths)
    for (const image of page.images) {
      const rel = blobs.imageRel(h.id, page.id, image.id)
      await download(image.url, rel)
      imagePaths.set(image.id, rel)
    }
  }

  const sortedPages = [...h.pages].sort((a, b) => a.position - b.position)
  const coverPath = sortedPages[0] ? pagePaths.get(sortedPages[0].id)?.preview ?? null : null

  db.withTransactionSync(() => {
    db.runSync(
      `INSERT OR IGNORE INTO hnotes (id, title, is_pinned, preview_path, created_at, updated_at, dirty)
       VALUES (?, COALESCE(?, ${nextTitleSql('hnote')}), ?, ?, ?, ?, 0)`,
      h.id,
      h.title?.trim() || null,
      h.isPinned ? 1 : 0,
      coverPath,
      h.createdAt,
      h.updatedAt,
    )
    for (const page of h.pages) {
      const paths = pagePaths.get(page.id)!
      db.runSync(
        `INSERT OR IGNORE INTO hnote_pages
           (id, hnote_id, position, drawing_path, preview_path, background_path, template, created_at, updated_at, dirty, drawing_dirty, background_dirty)
         VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, 0, 0, 0)`,
        page.id,
        h.id,
        page.position,
        paths.drawing,
        paths.preview,
        paths.background,
        page.template ?? 'blank',
        page.createdAt,
        page.updatedAt,
      )
      for (const image of page.images) {
        db.runSync(
          `INSERT OR IGNORE INTO hnote_page_images
             (id, hnote_page_id, image_path, x, y, width, height, rotation, created_at, updated_at, dirty, image_dirty)
           VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 0, 0)`,
          image.id,
          page.id,
          imagePaths.get(image.id)!,
          image.x,
          image.y,
          image.width,
          image.height,
          image.rotation,
          image.createdAt,
          image.updatedAt,
        )
      }
    }
  })
}

let inFlight: Promise<boolean> | null = null

/**
 * Returns true once the store is hydrated (now or previously). Failures are
 * per-hnote: successful hnotes stay, the flag is only set when every hnote
 * made it, so the next launch retries just the missing ones.
 */
export function hydrate(baseUrl: string): Promise<boolean> {
  if (isHydrated()) return Promise.resolve(true)
  if (inFlight) return inFlight
  inFlight = doHydrate(baseUrl).finally(() => {
    inFlight = null
  })
  return inFlight
}

async function doHydrate(baseUrl: string): Promise<boolean> {
  const snapshot = await apiFetch<Snapshot>(baseUrl, '/api/hnotes/sync/snapshot')
  const db = getDb()

  let allSucceeded = true
  for (const h of snapshot.hnotes) {
    const exists = db.getFirstSync<{ id: string }>('SELECT id FROM hnotes WHERE id = ?', h.id)
    if (exists) continue // device already has it — local state wins
    try {
      await hydrateHnote(h)
    } catch (err) {
      console.warn(`Hydration failed for hnote ${h.id}; will retry next launch`, err)
      // Roll back this hnote's partial rows + blobs, keep the others.
      db.runSync('DELETE FROM hnotes WHERE id = ?', h.id)
      blobs.deleteDir(blobs.hnoteDirRel(h.id))
      allSucceeded = false
    }
  }

  if (allSucceeded) setSyncState('hydrated', '1')
  return allSucceeded
}
