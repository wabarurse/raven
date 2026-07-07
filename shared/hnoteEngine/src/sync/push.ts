import { fetch as expoFetch } from 'expo/fetch'
import { File } from 'expo-file-system'
import { apiFetch } from '../apiFetch'
import * as blobs from '../local/blobStore'
import { getDb, getSyncState, setSyncState } from '../local/db'
import type { SyncResult } from './types'

/**
 * Push-only sync (single writer): upload dirty blobs first, then commit one
 * full-state manifest. The manifest deliberately contains EVERY live row, not
 * just dirty ones — partial manifests would break server-side derivations
 * that look across rows (the hnote cover key comes from page 0, positions
 * must be a complete sequence). Row JSON is tiny; the expensive part (blob
 * uploads) stays gated by the dirty flags. Fully idempotent: a retried push
 * after a lost response converges to the same server state.
 */

type HnoteRow = {
  id: string
  title: string | null
  is_pinned: number
  preview_path: string | null
  created_at: string
  updated_at: string
  dirty: number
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

type TombstoneRow = {
  entity: 'hnote' | 'page' | 'image'
  id: string
  hnote_id: string | null
  page_id: string | null
}

async function putBlob(baseUrl: string, urlPath: string, rel: string): Promise<void> {
  const file = new File(blobs.blobUri(rel))
  if (!file.exists) return // row says dirty but blob vanished — nothing to upload
  // expo/fetch streams native bodies; RN's global fetch can't PUT raw bytes.
  const response = await expoFetch(`${baseUrl}${urlPath}`, {
    method: 'PUT',
    body: await file.bytes(),
    headers: { 'Content-Type': 'application/octet-stream' },
  })
  if (!response.ok) {
    throw new Error(`Blob upload failed (${response.status}): ${urlPath}`)
  }
}

let inFlight: Promise<SyncResult> | null = null

/** Single-flight push; concurrent callers share the running attempt. */
export function push(baseUrl: string): Promise<SyncResult> {
  if (inFlight) return inFlight
  inFlight = doPush(baseUrl).finally(() => {
    inFlight = null
  })
  return inFlight
}

export function isPushing(): boolean {
  return inFlight !== null
}

export function countPendingChanges(): number {
  const db = getDb()
  const row = db.getFirstSync<{ n: number }>(
    `SELECT
      (SELECT COUNT(*) FROM hnotes WHERE dirty = 1)
      + (SELECT COUNT(*) FROM hnote_pages WHERE dirty = 1 OR drawing_dirty = 1 OR background_dirty = 1)
      + (SELECT COUNT(*) FROM hnote_page_images WHERE dirty = 1 OR image_dirty = 1)
      + (SELECT COUNT(*) FROM tombstones) AS n`,
  )
  return row?.n ?? 0
}

export function lastPushAt(): string | null {
  return getSyncState('last_push_at')
}

async function doPush(baseUrl: string): Promise<SyncResult> {
  const db = getDb()

  // Snapshot state up front: rows written *during* the push keep their dirty
  // flags because the clear step below compares updated_at to this snapshot.
  const hnotes = db.getAllSync<HnoteRow>('SELECT * FROM hnotes')
  const pages = db.getAllSync<PageRow>('SELECT * FROM hnote_pages')
  const images = db.getAllSync<ImageRow>(
    `SELECT i.*, p.hnote_id FROM hnote_page_images i
     JOIN hnote_pages p ON p.id = i.hnote_page_id`,
  )
  const tombstones = db.getAllSync<TombstoneRow>('SELECT * FROM tombstones')

  const anythingDirty =
    tombstones.length > 0 ||
    hnotes.some((h) => h.dirty) ||
    pages.some((p) => p.dirty || p.drawing_dirty || p.background_dirty) ||
    images.some((i) => i.dirty || i.image_dirty)
  if (!anythingDirty) return { pushed: false, reason: 'nothing-dirty' }

  // 1. Dirty blobs first (individually retryable; orphans on failure are
  // harmless — deterministic keys get overwritten on the next attempt).
  for (const page of pages) {
    const base = `/api/hnotes/${page.hnote_id}/pages/${page.id}/blobs`
    if (page.drawing_dirty && page.drawing_path) {
      await putBlob(baseUrl, `${base}/drawing`, page.drawing_path)
      if (page.preview_path) await putBlob(baseUrl, `${base}/preview`, page.preview_path)
    }
    if (page.background_dirty && page.background_path) {
      await putBlob(baseUrl, `${base}/background`, page.background_path)
    }
  }
  for (const image of images) {
    if (!image.image_dirty) continue
    await putBlob(
      baseUrl,
      `/api/hnotes/${image.hnote_id}/pages/${image.hnote_page_id}/blobs/images/${image.id}`,
      image.image_path,
    )
  }

  // 2. Full-state manifest.
  const manifest = {
    clientTime: new Date().toISOString(),
    hnotes: hnotes.map((h) => ({
      id: h.id,
      title: h.title,
      isPinned: h.is_pinned === 1,
      hasPreview: h.preview_path !== null,
      createdAt: h.created_at,
      updatedAt: h.updated_at,
    })),
    pages: pages.map((p) => ({
      id: p.id,
      hnoteId: p.hnote_id,
      position: p.position,
      hasDrawing: p.drawing_path !== null,
      hasPreview: p.preview_path !== null,
      hasBackground: p.background_path !== null,
      template: p.template ?? 'blank',
      createdAt: p.created_at,
      updatedAt: p.updated_at,
    })),
    images: images.map((i) => ({
      id: i.id,
      hnoteId: i.hnote_id,
      pageId: i.hnote_page_id,
      x: i.x,
      y: i.y,
      width: i.width,
      height: i.height,
      rotation: i.rotation,
      createdAt: i.created_at,
      updatedAt: i.updated_at,
    })),
    deletes: {
      hnotes: tombstones.filter((t) => t.entity === 'hnote').map((t) => t.id),
      pages: tombstones
        .filter((t) => t.entity === 'page')
        .map((t) => ({ id: t.id, hnoteId: t.hnote_id })),
      images: tombstones
        .filter((t) => t.entity === 'image')
        .map((t) => ({ id: t.id, hnoteId: t.hnote_id, pageId: t.page_id })),
    },
  }

  const response = await apiFetch<{ serverTime: string }>(baseUrl, '/api/hnotes/sync/push', {
    method: 'POST',
    body: JSON.stringify(manifest),
  })

  // 3. Success — clear flags, but only on rows unchanged since the snapshot.
  db.withTransactionSync(() => {
    for (const h of hnotes) {
      db.runSync(
        'UPDATE hnotes SET dirty = 0 WHERE id = ? AND updated_at = ?',
        h.id,
        h.updated_at,
      )
    }
    for (const p of pages) {
      db.runSync(
        'UPDATE hnote_pages SET dirty = 0, drawing_dirty = 0, background_dirty = 0 WHERE id = ? AND updated_at = ?',
        p.id,
        p.updated_at,
      )
    }
    for (const i of images) {
      db.runSync(
        'UPDATE hnote_page_images SET dirty = 0, image_dirty = 0 WHERE id = ? AND updated_at = ?',
        i.id,
        i.updated_at,
      )
    }
    for (const t of tombstones) {
      db.runSync('DELETE FROM tombstones WHERE entity = ? AND id = ?', t.entity, t.id)
    }
    setSyncState('last_push_at', response.serverTime)
  })

  return { pushed: true, serverTime: response.serverTime }
}
