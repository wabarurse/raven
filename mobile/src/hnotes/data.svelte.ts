// Reads and writes the handwritten-notes screens make, on the shared query
// cache (shared/ui/src/lib/query.svelte.ts) — the Svelte counterpart of the
// Expo app's hooks/useHnotes.native.ts. Everything is local (repo.ts); the
// server is only touched by sync.ts. The list itself is the shared
// `useHnotes` (spotlight, link picker and graph read it too), pointed at the
// device in main.ts via configureHnoteSource.
import { hnoteKeys } from '@ui/lib/data.svelte'
import { createQuery, Mutation, queryCache } from '@ui/lib/query.svelte'
import { apiBaseUrl } from '@ui/lib/config'
import * as repo from './repo'
import { countPendingChanges, isPushing, lastPushAt, push } from './sync'
import type { Hnote, HnotePage, HnotePageImage, SyncResult, SyncStatus } from './types'

// Local reads are cheap but not free — cache until a write invalidates.
const LOCAL = { staleTime: Infinity } as const

export const useHnote = (id: () => string) =>
  createQuery<Hnote | null>(() => ({ key: hnoteKeys.detail(id()), enabled: !!id(), fn: () => repo.getHnote(id()), ...LOCAL }))

export const useHnotePages = (id: () => string) =>
  createQuery<HnotePage[]>(() => ({ key: hnoteKeys.pages(id()), enabled: !!id(), fn: () => repo.listPages(id()), ...LOCAL }))

/** Every hnote write refreshes the list (cover previews, updated_at order), details and pages. */
export const hnotesChanged = () => queryCache.invalidate(hnoteKeys.all)

const write = <A extends unknown[], R>(fn: (...args: A) => Promise<R>) =>
  new Mutation(async (...args: A) => {
    const result = await fn(...args)
    void hnotesChanged()
    return result
  })

export const createHnote = write((body: { title?: string | null; is_pinned?: boolean } = {}) => repo.createHnote(body))
export const updateHnote = write((id: string, body: { title?: string | null; is_pinned?: boolean }) => repo.updateHnote(id, body))
export const deleteHnote = write((id: string) => repo.deleteHnote(id))
/** Appends at the end; a template may be passed to inherit the active page's. */
export const createPage = write((hnoteId: string, template?: string) => repo.createPage(hnoteId, undefined, template))
export const deletePage = write((pageId: string) => repo.deletePage(pageId))
export const deletePages = write(async (pageIds: string[]) => { for (const id of pageIds) await repo.deletePage(id) })
/** Local replacement for the old multipart drawing upload: move native exports into the store. */
export const savePageDrawing = write((pageId: string, drawingTmpUrl: string, previewTmpUrl: string) => repo.savePageDrawing(pageId, drawingTmpUrl, previewTmpUrl))
export const setPageTemplate = write((pageId: string, template: string) => repo.setPageTemplate(pageId, template))
/** One new page per rasterized PDF page, each with the image as its drawable backdrop. */
export const importPdf = write(async (hnoteId: string, pageImageUrls: string[]) => {
  const pages: HnotePage[] = []
  for (const url of pageImageUrls) {
    const page = await repo.createPage(hnoteId)
    await repo.setPageBackground(page.id, url)
    pages.push(page)
  }
  return pages
})
export const addPageImage = write((pageId: string, srcUrl: string, geom: { x: number; y: number; width: number; height: number; rotation?: number }) => repo.addPageImage(pageId, srcUrl, geom))
// Transform events fire on gesture end, so refetching never fights an in-flight gesture.
export const updatePageImage = write((imageId: string, body: Partial<Pick<HnotePageImage, 'x' | 'y' | 'width' | 'height' | 'rotation'>>) => repo.updatePageImage(imageId, body))
export const deletePageImage = write((imageId: string) => repo.deletePageImage(imageId))
export const duplicatePages = write((hnoteId: string, pageIds: string[]) => repo.duplicatePages(hnoteId, pageIds))
export const movePages = write((pageIds: string[], targetHnoteId: string) => repo.movePages(pageIds, targetHnoteId))

// ── sync status / manual sync ──────────────────────────────────────────────

const syncStatusKey = ['hnotes', 'sync-status'] as const

/** Cheap local counts; polled so scheduler-triggered pushes surface too. */
export const useSyncStatus = () =>
  createQuery<SyncStatus>(() => ({
    key: syncStatusKey,
    staleTime: 0,
    refetchInterval: () => 10_000,
    fn: async () => ({ lastPushAt: await lastPushAt(), pendingChanges: await countPendingChanges(), syncing: isPushing() }),
  }))

export const syncHnotesNow = new Mutation((): Promise<SyncResult> => push(apiBaseUrl()).finally(() => void queryCache.invalidate(syncStatusKey)), { toastErrors: false })
