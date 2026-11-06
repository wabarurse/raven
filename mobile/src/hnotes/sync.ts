// Handwritten-note sync (the protocol backend/internal/hnotes/sync_service.go
// serves): hydrate on first launch, push dirty state afterwards.
//
// Hydration: on first launch (or reinstall) pull the full server snapshot into
// the local store. Per-hnote resumable — a failed hnote is rolled back locally
// and retried on the next launch; already-present ids are skipped (local state
// wins, since the device is the only writer).
//
// Push (single writer): upload dirty blobs first, then commit one full-state
// manifest. The manifest deliberately contains EVERY live row, not just dirty
// ones — partial manifests would break server-side derivations that look
// across rows (the cover key comes from page 0, positions must be a complete
// sequence). Fully idempotent: a retried push after a lost response converges.
import { apiFetch } from '@notes-engine/apiFetch'
import { nextTitleSql } from '@notes-engine/local/titles'
import { backgroundRel, drawingRel, getSyncState, hnoteDirRel, hnoteStore, imageRel, previewRel, setSyncState } from './store'
import type { SyncResult } from './types'

type SnapshotImage = { id: string; x: number; y: number; width: number; height: number; rotation: number; url: string; createdAt: string; updatedAt: string }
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
type SnapshotHnote = { id: string; title: string | null; isPinned: boolean; layout?: string; createdAt: string; updatedAt: string; pages: SnapshotPage[] }
type Snapshot = { serverTime: string; hnotes: SnapshotHnote[] }

export async function isHydrated(): Promise<boolean> {
  return (await getSyncState('hydrated')) === '1'
}

async function hydrateHnote(h: SnapshotHnote): Promise<void> {
  const { sql, blobs } = hnoteStore()
  // Blobs before rows: a crash mid-download leaves stray files (overwritten
  // on retry) but never a row pointing at a missing blob.
  type PagePaths = { drawing: string | null; preview: string | null; background: string | null }
  const pagePaths = new Map<string, PagePaths>()
  const imagePaths = new Map<string, string>()

  for (const page of h.pages) {
    const paths: PagePaths = { drawing: null, preview: null, background: null }
    if (page.drawingUrl) await blobs.download(page.drawingUrl, (paths.drawing = drawingRel(h.id, page.id)))
    if (page.previewUrl) await blobs.download(page.previewUrl, (paths.preview = previewRel(h.id, page.id)))
    if (page.backgroundUrl) await blobs.download(page.backgroundUrl, (paths.background = backgroundRel(h.id, page.id)))
    pagePaths.set(page.id, paths)
    for (const image of page.images) {
      const rel = imageRel(h.id, page.id, image.id)
      await blobs.download(image.url, rel)
      imagePaths.set(image.id, rel)
    }
  }

  const sortedPages = [...h.pages].sort((a, b) => a.position - b.position)
  const coverPath = sortedPages[0] ? pagePaths.get(sortedPages[0].id)?.preview ?? null : null

  await sql.tx(async (tx) => {
    await tx.run(
      `INSERT OR IGNORE INTO hnotes (id, title, is_pinned, layout, preview_path, created_at, updated_at, dirty)
       VALUES (?, COALESCE(?, ${nextTitleSql('hnote')}), ?, ?, ?, ?, ?, 0)`,
      [h.id, h.title?.trim() || null, h.isPinned ? 1 : 0, h.layout === 'infinite' ? 'infinite' : 'pages', coverPath, h.createdAt, h.updatedAt],
    )
    for (const page of h.pages) {
      const paths = pagePaths.get(page.id)!
      await tx.run(
        `INSERT OR IGNORE INTO hnote_pages
           (id, hnote_id, position, drawing_path, preview_path, background_path, template, created_at, updated_at, dirty, drawing_dirty, background_dirty)
         VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, 0, 0, 0)`,
        [page.id, h.id, page.position, paths.drawing, paths.preview, paths.background, page.template ?? 'blank', page.createdAt, page.updatedAt],
      )
      for (const image of page.images) {
        await tx.run(
          `INSERT OR IGNORE INTO hnote_page_images
             (id, hnote_page_id, image_path, x, y, width, height, rotation, created_at, updated_at, dirty, image_dirty)
           VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 0, 0)`,
          [image.id, page.id, imagePaths.get(image.id)!, image.x, image.y, image.width, image.height, image.rotation, image.createdAt, image.updatedAt],
        )
      }
    }
  })
}

let hydrating: Promise<boolean> | null = null

/**
 * Resolves true once the store is hydrated (now or previously). Failures are
 * per-hnote: successful hnotes stay, the flag is only set when every hnote
 * made it, so the next launch retries just the missing ones.
 */
export function hydrate(baseUrl: string): Promise<boolean> {
  return (hydrating ??= (async () => {
    if (await isHydrated()) return true
    return doHydrate(baseUrl)
  })().finally(() => { hydrating = null }))
}

async function doHydrate(baseUrl: string): Promise<boolean> {
  const snapshot = await apiFetch<Snapshot>(baseUrl, '/api/hnotes/sync/snapshot')
  const { sql, blobs } = hnoteStore()
  let allSucceeded = true
  for (const h of snapshot.hnotes) {
    if (await sql.get('SELECT id FROM hnotes WHERE id = ?', [h.id])) continue // device already has it — local state wins
    try {
      await hydrateHnote(h)
    } catch (err) {
      console.warn(`Hydration failed for hnote ${h.id}; will retry next launch`, err)
      // Roll back this hnote's partial rows + blobs, keep the others.
      await sql.run('DELETE FROM hnotes WHERE id = ?', [h.id])
      await blobs.remove(hnoteDirRel(h.id))
      allSucceeded = false
    }
  }
  if (allSucceeded) await setSyncState('hydrated', '1')
  return allSucceeded
}

// ── push ───────────────────────────────────────────────────────────────────

type HnoteRow = { id: string; title: string | null; is_pinned: number; layout: string; preview_path: string | null; created_at: string; updated_at: string; dirty: number }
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
  dirty: number
  drawing_dirty: number
  background_dirty: number
}
type ImageRow = {
  id: string
  hnote_page_id: string
  hnote_id: string
  image_path: string
  x: number
  y: number
  width: number
  height: number
  rotation: number
  created_at: string
  updated_at: string
  dirty: number
  image_dirty: number
}
type TombstoneRow = { entity: 'hnote' | 'page' | 'image'; id: string; hnote_id: string | null; page_id: string | null }

let pushing: Promise<SyncResult> | null = null

/** Single-flight push; concurrent callers share the running attempt. */
export function push(baseUrl: string): Promise<SyncResult> {
  return (pushing ??= (async () => {
    const result = await doPush(baseUrl)
    await syncBookmarks(baseUrl)
    return result
  })().finally(() => { pushing = null }))
}

export function isPushing(): boolean {
  return pushing !== null
}

export async function countPendingChanges(): Promise<number> {
  const row = await hnoteStore().sql.get<{ n: number }>(
    `SELECT
      (SELECT COUNT(*) FROM hnotes WHERE dirty = 1)
      + (SELECT COUNT(*) FROM hnote_pages WHERE dirty = 1 OR drawing_dirty = 1 OR background_dirty = 1)
      + (SELECT COUNT(*) FROM hnote_page_images WHERE dirty = 1 OR image_dirty = 1)
      + (SELECT COUNT(*) FROM tombstones)
      + (SELECT COUNT(*) FROM hnote_bookmarks) AS n`,
  )
  return Number(row?.n ?? 0)
}

export function lastPushAt(): Promise<string | null> {
  return getSyncState('last_push_at')
}

async function doPush(baseUrl: string): Promise<SyncResult> {
  const { sql, blobs } = hnoteStore()
  // Snapshot state up front: rows written *during* the push keep their dirty
  // flags because the clear step below compares updated_at to this snapshot.
  const hnotes = await sql.all<HnoteRow>('SELECT * FROM hnotes')
  const pages = await sql.all<PageRow>('SELECT * FROM hnote_pages')
  const images = await sql.all<ImageRow>('SELECT i.*, p.hnote_id FROM hnote_page_images i JOIN hnote_pages p ON p.id = i.hnote_page_id')
  const tombstones = await sql.all<TombstoneRow>('SELECT * FROM tombstones')
  const on = (flag: unknown) => Number(flag) === 1

  const anythingDirty =
    tombstones.length > 0 ||
    hnotes.some((h) => on(h.dirty)) ||
    pages.some((p) => on(p.dirty) || on(p.drawing_dirty) || on(p.background_dirty)) ||
    images.some((i) => on(i.dirty) || on(i.image_dirty))
  if (!anythingDirty) return { pushed: false, reason: 'nothing-dirty' }

  // 1. Dirty blobs first (individually retryable; orphans on failure are
  // harmless — deterministic keys get overwritten on the next attempt).
  for (const page of pages) {
    const base = `${baseUrl}/api/hnotes/${page.hnote_id}/pages/${page.id}/blobs`
    if (on(page.drawing_dirty) && page.drawing_path) {
      await blobs.upload(`${base}/drawing`, page.drawing_path)
      if (page.preview_path) await blobs.upload(`${base}/preview`, page.preview_path)
    }
    if (on(page.background_dirty) && page.background_path) await blobs.upload(`${base}/background`, page.background_path)
  }
  for (const image of images) {
    if (!on(image.image_dirty)) continue
    await blobs.upload(`${baseUrl}/api/hnotes/${image.hnote_id}/pages/${image.hnote_page_id}/blobs/images/${image.id}`, image.image_path)
  }

  // 2. Full-state manifest.
  const manifest = {
    clientTime: new Date().toISOString(),
    // `layout` rides along for the server's INSERT only — its upsert never changes an existing row's layout.
    hnotes: hnotes.map((h) => ({ id: h.id, title: h.title, isPinned: on(h.is_pinned), layout: h.layout ?? 'pages', hasPreview: h.preview_path !== null, createdAt: h.created_at, updatedAt: h.updated_at })),
    pages: pages.map((p) => ({
      id: p.id,
      hnoteId: p.hnote_id,
      position: Number(p.position),
      hasDrawing: p.drawing_path !== null,
      hasPreview: p.preview_path !== null,
      hasBackground: p.background_path !== null,
      template: p.template ?? 'blank',
      createdAt: p.created_at,
      updatedAt: p.updated_at,
    })),
    images: images.map((i) => ({ id: i.id, hnoteId: i.hnote_id, pageId: i.hnote_page_id, x: i.x, y: i.y, width: i.width, height: i.height, rotation: i.rotation, createdAt: i.created_at, updatedAt: i.updated_at })),
    deletes: {
      hnotes: tombstones.filter((t) => t.entity === 'hnote').map((t) => t.id),
      pages: tombstones.filter((t) => t.entity === 'page').map((t) => ({ id: t.id, hnoteId: t.hnote_id })),
      images: tombstones.filter((t) => t.entity === 'image').map((t) => ({ id: t.id, hnoteId: t.hnote_id, pageId: t.page_id })),
    },
  }

  const response = await apiFetch<{ serverTime: string }>(baseUrl, '/api/hnotes/sync/push', { method: 'POST', body: JSON.stringify(manifest) })

  // 3. Success — clear flags, but only on rows unchanged since the snapshot.
  await sql.tx(async (tx) => {
    for (const h of hnotes) await tx.run('UPDATE hnotes SET dirty = 0 WHERE id = ? AND updated_at = ?', [h.id, h.updated_at])
    for (const p of pages) await tx.run('UPDATE hnote_pages SET dirty = 0, drawing_dirty = 0, background_dirty = 0 WHERE id = ? AND updated_at = ?', [p.id, p.updated_at])
    for (const i of images) await tx.run('UPDATE hnote_page_images SET dirty = 0, image_dirty = 0 WHERE id = ? AND updated_at = ?', [i.id, i.updated_at])
    for (const t of tombstones) await tx.run('DELETE FROM tombstones WHERE entity = ? AND id = ?', [t.entity, t.id])
    await setSyncState('last_push_at', response.serverTime, tx)
  })
  return { pushed: true, serverTime: response.serverTime }
}

/** Explicit metadata writes win over stale ink manifests. Offline changes stay
 * in the outbox; a pull never overwrites a bookmark edited during the request. */
async function syncBookmarks(baseUrl: string): Promise<void> {
  const { sql } = hnoteStore()
  const pending = await sql.all<{ hnote_id: string; value: number; revision: number }>('SELECT * FROM hnote_bookmarks')
  for (const row of pending) {
    await apiFetch(baseUrl, `/api/hnotes/${row.hnote_id}`, { method: 'PATCH', body: JSON.stringify({ is_pinned: Number(row.value) === 1 }) })
    await sql.run('DELETE FROM hnote_bookmarks WHERE hnote_id = ? AND revision = ?', [row.hnote_id, row.revision])
  }
  const remote = await apiFetch<{ id: string; isPinned: boolean }[]>(baseUrl, '/api/hnotes')
  await sql.tx(async (tx) => {
    for (const h of remote) await tx.run(
      'UPDATE hnotes SET is_pinned = ? WHERE id = ? AND NOT EXISTS (SELECT 1 FROM hnote_bookmarks WHERE hnote_id = ?)',
      [h.isPinned ? 1 : 0, h.id, h.id])
  })
}

// ── schedule ───────────────────────────────────────────────────────────────
//
// Deliberately without background tasks: every edit is already durable
// on-device, so the server mirror only needs to catch up when the app is used:
//  - after every local write: a debounced push (data.svelte.ts, hnoteSync);
//  - on foreground: hydrate if never hydrated, push pending ink and pull bookmarks;
//  - on background: fire-and-forget push (iOS may kill it mid-flight —
//    harmless, the protocol is idempotent and the foreground rule catches up).

/** Run one lifecycle step; `onHydrated` fires when a pass actually pulled server data. */
export async function onAppState(active: boolean, baseUrl: string, onHydrated?: () => void): Promise<void> {
  try {
    if (active) {
      const wasHydrated = await isHydrated()
      const hydrated = await hydrate(baseUrl)
      if (hydrated && !wasHydrated) onHydrated?.()
      await push(baseUrl) // includes bookmark pulls even when this device has no ink edits
      onHydrated?.()
    } else {
      await push(baseUrl)
    }
  } catch (err) {
    console.warn(active ? 'Scheduled hnote sync failed; will retry' : 'Background hnote push failed; will retry', err)
  }
}
