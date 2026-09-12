import { useMutation, useQuery, useQueryClient } from '@tanstack/react-query'
import { apiFetch } from '../apiFetch'
import { useEngineBaseUrl } from '../context'
import type { Hnote, HnotePage, HnotePageImage } from '../types'

export const hnoteKeys = {
  all: ['hnotes'] as const,
  detail: (id: string) => ['hnotes', 'detail', id] as const,
  pages: (hnoteId: string) => ['hnotes', 'pages', hnoteId] as const,
}

export function useHnotes(options: { enabled?: boolean; throwOnError?: boolean } = {}) {
  const base = useEngineBaseUrl()
  return useQuery({
    ...options,
    queryKey: hnoteKeys.all,
    queryFn: () => apiFetch<Hnote[]>(base, '/api/hnotes'),
    // Desktop is a view-only mirror of the iPad's pushes. Keep it short so
    // returning to the window after a sync refetches and picks up new covers;
    // previewUrl carries a ?v=updatedAt buster so unchanged images stay cached.
    staleTime: 30_000,
    refetchOnWindowFocus: true,
  })
}

export function useHnote(id: string) {
  const base = useEngineBaseUrl()
  return useQuery({
    queryKey: hnoteKeys.detail(id),
    queryFn: () => apiFetch<Hnote>(base, `/api/hnotes/${id}`),
    staleTime: 60 * 60_000,
    enabled: !!id,
  })
}

export function useCreateHnote() {
  const base = useEngineBaseUrl()
  const qc = useQueryClient()
  return useMutation({
    mutationFn: (body: { title?: string | null; is_pinned?: boolean }) =>
      apiFetch<Hnote>(base, '/api/hnotes', {
        method: 'POST',
        body: JSON.stringify(body),
      }),
    onSuccess: () => qc.invalidateQueries({ queryKey: ['hnotes'] }),
  })
}

export function useUpdateHnote() {
  const base = useEngineBaseUrl()
  const qc = useQueryClient()
  return useMutation({
    mutationFn: ({
      id,
      body,
    }: {
      id: string
      body: { title?: string | null; is_pinned?: boolean }
    }) =>
      apiFetch<Hnote>(base, `/api/hnotes/${id}`, {
        method: 'PATCH',
        body: JSON.stringify(body),
      }),
    onSuccess: () => qc.invalidateQueries({ queryKey: ['hnotes'] }),
  })
}

export function useDeleteHnote() {
  const base = useEngineBaseUrl()
  const qc = useQueryClient()
  return useMutation({
    mutationFn: (id: string) =>
      apiFetch<{ id: string }>(base, `/api/hnotes/${id}`, { method: 'DELETE' }),
    onSuccess: () => qc.invalidateQueries({ queryKey: ['hnotes'] }),
  })
}

export function useHnotePages(hnoteId: string) {
  const base = useEngineBaseUrl()
  return useQuery({
    queryKey: hnoteKeys.pages(hnoteId),
    queryFn: () => apiFetch<HnotePage[]>(base, `/api/hnotes/${hnoteId}/pages`),
    // Short + refetch-on-focus so an iPad sync shows up when you return to the
    // desktop; the ?v=updatedAt buster on each page's previewUrl reloads only
    // the images that actually changed.
    staleTime: 30_000,
    refetchOnWindowFocus: true,
    enabled: !!hnoteId,
  })
}

export function useCreateHnotePage(hnoteId: string) {
  const base = useEngineBaseUrl()
  const qc = useQueryClient()
  return useMutation({
    mutationFn: () =>
      apiFetch<HnotePage>(base, `/api/hnotes/${hnoteId}/pages`, { method: 'POST' }),
    onSuccess: () => qc.invalidateQueries({ queryKey: hnoteKeys.pages(hnoteId) }),
  })
}

export function useDeleteHnotePage(hnoteId: string) {
  const base = useEngineBaseUrl()
  const qc = useQueryClient()
  return useMutation({
    mutationFn: (pageId: string) =>
      apiFetch<{ id: string }>(base, `/api/hnotes/${hnoteId}/pages/${pageId}`, {
        method: 'DELETE',
      }),
    onSuccess: () => qc.invalidateQueries({ queryKey: hnoteKeys.pages(hnoteId) }),
  })
}

export function useUploadPageDrawing(hnoteId: string) {
  const base = useEngineBaseUrl()
  const qc = useQueryClient()
  return useMutation({
    mutationFn: ({ pageId, formData }: { pageId: string; formData: FormData }) =>
      apiFetch<HnotePage>(base, `/api/hnotes/${hnoteId}/pages/${pageId}/drawing`, {
        method: 'PUT',
        body: formData,
      }),
    onSuccess: () => {
      qc.invalidateQueries({ queryKey: hnoteKeys.pages(hnoteId) })
      qc.invalidateQueries({ queryKey: ['hnotes'] }) // cover preview may have changed
    },
  })
}

/** Rasterizes every page of a PDF and appends one new hnote page per PDF page, each with that page's image set as a drawable backdrop. */
export function useImportPdf(hnoteId: string) {
  const base = useEngineBaseUrl()
  const qc = useQueryClient()
  return useMutation({
    mutationFn: (formData: FormData) =>
      apiFetch<HnotePage[]>(base, `/api/hnotes/${hnoteId}/import-pdf`, {
        method: 'POST',
        body: formData,
      }),
    onSuccess: () => qc.invalidateQueries({ queryKey: hnoteKeys.pages(hnoteId) }),
  })
}

/** Adds a movable, resizable image layer to a page, distinct from the PencilKit drawing strokes. */
export function useAddPageImage(hnoteId: string, pageId: string) {
  const base = useEngineBaseUrl()
  const qc = useQueryClient()
  return useMutation({
    mutationFn: (formData: FormData) =>
      apiFetch<HnotePageImage>(base, `/api/hnotes/${hnoteId}/pages/${pageId}/images`, {
        method: 'POST',
        body: formData,
      }),
    onSuccess: () => qc.invalidateQueries({ queryKey: hnoteKeys.pages(hnoteId) }),
  })
}

/** Persists a moved/resized/rotated image layer's normalized geometry (x/y/width/height/rotation). */
export function useUpdatePageImage(hnoteId: string, pageId: string) {
  const base = useEngineBaseUrl()
  const qc = useQueryClient()
  return useMutation({
    mutationFn: ({
      imageId,
      body,
    }: {
      imageId: string
      body: Partial<Pick<HnotePageImage, 'x' | 'y' | 'width' | 'height' | 'rotation'>>
    }) =>
      apiFetch<HnotePageImage>(
        base,
        `/api/hnotes/${hnoteId}/pages/${pageId}/images/${imageId}`,
        {
          method: 'PATCH',
          body: JSON.stringify(body),
        },
      ),
    onSuccess: () => qc.invalidateQueries({ queryKey: hnoteKeys.pages(hnoteId) }),
  })
}

export function useDeletePageImage(hnoteId: string, pageId: string) {
  const base = useEngineBaseUrl()
  const qc = useQueryClient()
  return useMutation({
    mutationFn: (imageId: string) =>
      apiFetch<{ id: string }>(
        base,
        `/api/hnotes/${hnoteId}/pages/${pageId}/images/${imageId}`,
        { method: 'DELETE' },
      ),
    onSuccess: () => qc.invalidateQueries({ queryKey: hnoteKeys.pages(hnoteId) }),
  })
}
