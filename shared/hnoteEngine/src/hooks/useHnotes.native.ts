import { useMutation, useQuery, useQueryClient } from '@tanstack/react-query'
import type { Hnote, HnotePage, HnotePageImage } from '../types'
import * as repo from '../local/repo'

/**
 * Local-first variants of the hnote hooks. Metro resolves this file for
 * `./hooks/useHnotes` on mobile; Vite/desktop keeps the server-REST
 * `useHnotes.ts`. Every read and write here is synchronous on-device SQLite +
 * file blobs — the server is only ever touched by the sync engine
 * (`../sync/`).
 *
 * Query hooks share names/signatures with the server variants so app screens
 * work unchanged. Mutation hooks that were network-shaped (FormData uploads)
 * have local signatures instead; the engine imports this file explicitly
 * (`./hooks/useHnotes.native`) to get the right types.
 */

export const hnoteKeys = {
  all: ['hnotes'] as const,
  detail: (id: string) => ['hnotes', 'detail', id] as const,
  pages: (hnoteId: string) => ['hnotes', 'pages', hnoteId] as const,
}

// Local reads are cheap but not free — cache until a mutation invalidates.
const LOCAL = { staleTime: Infinity, refetchOnWindowFocus: false } as const

export function useHnotes() {
  return useQuery({
    queryKey: hnoteKeys.all,
    queryFn: () => repo.listHnotes(),
    ...LOCAL,
  })
}

export function useHnote(id: string) {
  return useQuery({
    queryKey: hnoteKeys.detail(id),
    queryFn: () => repo.getHnote(id),
    enabled: !!id,
    ...LOCAL,
  })
}

export function useCreateHnote() {
  const qc = useQueryClient()
  return useMutation({
    mutationFn: async (body: { title?: string | null; is_pinned?: boolean }): Promise<Hnote> =>
      repo.createHnote(body),
    onSuccess: () => qc.invalidateQueries({ queryKey: hnoteKeys.all }),
  })
}

export function useUpdateHnote() {
  const qc = useQueryClient()
  return useMutation({
    mutationFn: async ({
      id,
      body,
    }: {
      id: string
      body: { title?: string | null; is_pinned?: boolean }
    }): Promise<Hnote | null> => repo.updateHnote(id, body),
    onSuccess: (_data, { id }) => {
      qc.invalidateQueries({ queryKey: hnoteKeys.all })
      qc.invalidateQueries({ queryKey: hnoteKeys.detail(id) })
    },
  })
}

export function useDeleteHnote() {
  const qc = useQueryClient()
  return useMutation({
    mutationFn: async (id: string) => {
      repo.deleteHnote(id)
      return { id }
    },
    onSuccess: () => qc.invalidateQueries({ queryKey: hnoteKeys.all }),
  })
}

export function useHnotePages(hnoteId: string) {
  return useQuery({
    queryKey: hnoteKeys.pages(hnoteId),
    queryFn: () => repo.listPages(hnoteId),
    enabled: !!hnoteId,
    ...LOCAL,
  })
}

export function useCreateHnotePage(hnoteId: string) {
  const qc = useQueryClient()
  return useMutation({
    // Appends at the end; positional inserts go through repo.createPage directly.
    // A template may be passed to inherit the active page's template.
    mutationFn: async (template?: string): Promise<HnotePage> =>
      repo.createPage(hnoteId, undefined, template),
    onSuccess: () => qc.invalidateQueries({ queryKey: hnoteKeys.pages(hnoteId) }),
  })
}

export function useDeleteHnotePage(hnoteId: string) {
  const qc = useQueryClient()
  return useMutation({
    mutationFn: async (pageId: string) => {
      repo.deletePage(pageId)
      return { id: pageId }
    },
    onSuccess: () => {
      qc.invalidateQueries({ queryKey: hnoteKeys.pages(hnoteId) })
      qc.invalidateQueries({ queryKey: hnoteKeys.all }) // cover preview may change
    },
  })
}

/** Local replacement for the old multipart drawing upload. */
export function useUploadPageDrawing(hnoteId: string) {
  const qc = useQueryClient()
  return useMutation({
    mutationFn: async ({
      pageId,
      drawingTmpUri,
      previewTmpUri,
    }: {
      pageId: string
      drawingTmpUri: string
      previewTmpUri: string
    }) => {
      repo.savePageDrawing(pageId, drawingTmpUri, previewTmpUri)
    },
    onSuccess: () => {
      // Safe mid-drawing: the native page loads its drawing only into an EMPTY
      // canvas and only once per drawingUrl (see HnotePageView.setDrawingUrl),
      // so a pages refetch never reloads/stomps the live canvas.
      qc.invalidateQueries({ queryKey: hnoteKeys.pages(hnoteId) })
      qc.invalidateQueries({ queryKey: hnoteKeys.all }) // cover preview
    },
  })
}

/**
 * Local PDF import: caller rasterizes on-device first (native `rasterizePdf`),
 * then hands page image URIs here — one new page per PDF page, each with the
 * image as its drawable backdrop.
 */
export function useImportPdf(hnoteId: string) {
  const qc = useQueryClient()
  return useMutation({
    mutationFn: async (pageImageUris: string[]): Promise<HnotePage[]> => {
      const pages: HnotePage[] = []
      for (const uri of pageImageUris) {
        const page = repo.createPage(hnoteId)
        repo.setPageBackground(page.id, uri)
        pages.push(page)
      }
      return pages
    },
    onSuccess: () => qc.invalidateQueries({ queryKey: hnoteKeys.pages(hnoteId) }),
  })
}

/** Set the page's procedural background template (blank/dark/grid/lined). */
export function useSetPageTemplate(hnoteId: string) {
  const qc = useQueryClient()
  return useMutation({
    mutationFn: async ({ pageId, template }: { pageId: string; template: string }) =>
      repo.setPageTemplate(pageId, template),
    onSuccess: () => qc.invalidateQueries({ queryKey: hnoteKeys.pages(hnoteId) }),
  })
}

export function useAddPageImage(hnoteId: string) {
  const qc = useQueryClient()
  return useMutation({
    mutationFn: async ({
      pageId,
      srcUri,
      x,
      y,
      width,
      height,
      rotation,
    }: {
      pageId: string
      srcUri: string
      x: number
      y: number
      width: number
      height: number
      rotation?: number
    }): Promise<HnotePageImage | null> =>
      repo.addPageImage(pageId, srcUri, { x, y, width, height, rotation }),
    onSuccess: () => qc.invalidateQueries({ queryKey: hnoteKeys.pages(hnoteId) }),
  })
}

export function useUpdatePageImage(hnoteId: string, _pageId: string) {
  const qc = useQueryClient()
  return useMutation({
    mutationFn: async ({
      imageId,
      body,
    }: {
      imageId: string
      body: Partial<Pick<HnotePageImage, 'x' | 'y' | 'width' | 'height' | 'rotation'>>
    }) => {
      repo.updatePageImage(imageId, body)
    },
    // Transform events fire on gesture end, so refetching here never fights an
    // in-flight gesture; the re-applied geometry equals what's already shown.
    onSuccess: () => qc.invalidateQueries({ queryKey: hnoteKeys.pages(hnoteId) }),
  })
}

export function useDeletePageImage(hnoteId: string, _pageId: string) {
  const qc = useQueryClient()
  return useMutation({
    mutationFn: async (imageId: string) => {
      repo.deletePageImage(imageId)
      return { id: imageId }
    },
    onSuccess: () => qc.invalidateQueries({ queryKey: hnoteKeys.pages(hnoteId) }),
  })
}
