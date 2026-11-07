// Reads and writes the handwritten-notes screens make, on the shared query
// cache (shared/ui/src/lib/query.svelte.ts) — the Svelte counterpart of the
// Expo app's hooks/useHnotes.native.ts. Everything is local (repo.ts); the
// server is only touched by sync.ts, which every write now kicks (debounced),
// like notes — there is no manual Sync button. The list itself is the shared
// `useHnotes` (spotlight, link picker and graph read it too), pointed at the
// device in main.ts via configureHnoteSource.
import { isApiTokenRejected } from '@notes-engine/apiFetch'
import { hnoteKeys } from '@ui/lib/data.svelte'
import { createQuery, Mutation, queryCache } from '@ui/lib/query.svelte'
import { apiBaseUrl } from '@ui/lib/config'
import * as repo from './repo'
import { countPendingChanges, isPushing, lastPushAt, push } from './sync'
import type { Hnote, HnoteLayout, HnotePage, HnotePageImage, SyncStatus } from './types'

// Local reads are cheap but not free — cache until a write invalidates.
const LOCAL = { staleTime: Infinity } as const

export const useHnote = (id: () => string) =>
  createQuery<Hnote | null>(() => ({ key: hnoteKeys.detail(id()), enabled: !!id(), fn: () => repo.getHnote(id()), ...LOCAL }))

export const useHnotePages = (id: () => string) =>
  createQuery<HnotePage[]>(() => ({ key: hnoteKeys.pages(id()), enabled: !!id(), fn: () => repo.listPages(id()), ...LOCAL }))

/** Every hnote write refreshes the list (cover previews, updated_at order), details and pages. */
export const hnotesChanged = () => queryCache.invalidate(hnoteKeys.all)

// ── automatic sync ─────────────────────────────────────────────────────────

/** Quiet period after the last write before pushing (a drawing session saves every second). */
export const PUSH_DEBOUNCE_MS = 5_000

class HnoteSync {
  /** The last push attempt failed; edits are safe on the device and the next kick retries. */
  failed = $state(false)
  /** Why: a rejected api token is a Settings problem (retrying alone won't fix it), anything else is "other". */
  failure = $state<'token' | 'other' | null>(null)
  private timer: ReturnType<typeof setTimeout> | undefined

  /** Push soon (debounced) — after every local write and when the app comes back. */
  kick = (delay = PUSH_DEBOUNCE_MS): void => {
    clearTimeout(this.timer)
    this.timer = setTimeout(() => void this.now(), delay)
  }

  now = async (): Promise<void> => {
    clearTimeout(this.timer)
    void queryCache.invalidate(syncStatusKey)
    try {
      await push(apiBaseUrl())
      await hnotesChanged()
      this.failed = false
      this.failure = null
    } catch (err) {
      console.warn('Handwritten sync failed; will retry', err)
      this.failed = true
      this.failure = isApiTokenRejected(err) ? 'token' : 'other'
    } finally {
      void queryCache.invalidate(syncStatusKey)
    }
  }
}

export const hnoteSync = new HnoteSync()

const write = <A extends unknown[], R>(fn: (...args: A) => Promise<R>) =>
  new Mutation(async (...args: A) => {
    const result = await fn(...args)
    await hnotesChanged()
    hnoteSync.kick()
    return result
  })

/** `layout` ('pages' | 'infinite') is the one creation-only choice: no mutation here can change it later. */
export const createHnote = write((body: { title?: string | null; is_pinned?: boolean; layout?: HnoteLayout } = {}) => repo.createHnote(body))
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
export const restorePageImages = write(repo.restorePageImages)
export const deletePageImage = write((imageId: string) => repo.deletePageImage(imageId))
export const duplicatePages = write((hnoteId: string, pageIds: string[]) => repo.duplicatePages(hnoteId, pageIds))
export const movePages = write((pageIds: string[], targetHnoteId: string) => repo.movePages(pageIds, targetHnoteId))

// ── sync status ────────────────────────────────────────────────────────────

const syncStatusKey = ['hnotes', 'sync-status'] as const

/** Cheap local counts; polled so scheduler-triggered pushes surface too. */
export const useSyncStatus = () =>
  createQuery<SyncStatus>(() => ({
    key: syncStatusKey,
    staleTime: 0,
    refetchInterval: () => 10_000,
    fn: async () => ({ lastPushAt: await lastPushAt(), pendingChanges: await countPendingChanges(), syncing: isPushing() }),
  }))

/** One line for the list footer, worded like the notes SyncStatus. */
export function syncLabel(status: SyncStatus | undefined, failed: boolean, failure: 'token' | 'other' | null = failed ? 'other' : null): string {
  if (status?.syncing) return 'syncing…'
  if (failed) return failure === 'token' ? 'api token rejected · check settings' : 'saved locally · retry sync'
  return status && status.pendingChanges > 0 ? 'waiting to sync' : 'synced'
}
