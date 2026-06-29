import { useMutation, useQuery, useQueryClient } from '@tanstack/react-query'
import { apiFetch } from '@/lib/api/client'
import type { Hnote, HnotePage, HnotePageImage } from '@/lib/api/types'

export const hnoteKeys = {
  all: ['hnotes'] as const,
  detail: (id: string) => ['hnotes', 'detail', id] as const,
  pages: (hnoteId: string) => ['hnotes', 'pages', hnoteId] as const,
}

export function useHnotes() {
  return useQuery({
    queryKey: hnoteKeys.all,
    queryFn: () => apiFetch<Hnote[]>('/api/hnotes'),
    // previewUrl is a 24h presigned MinIO URL — refetch hourly so expired URLs are refreshed
    staleTime: 60 * 60_000,
    refetchOnWindowFocus: true,
  })
}

export function useHnote(id: string) {
  return useQuery({
    queryKey: hnoteKeys.detail(id),
    queryFn: () => apiFetch<Hnote>(`/api/hnotes/${id}`),
    staleTime: 60 * 60_000,
  })
}

export function useCreateHnote() {
  const qc = useQueryClient()
  return useMutation({
    mutationFn: (body: { title?: string | null; is_pinned?: boolean }) =>
      apiFetch<Hnote>('/api/hnotes', {
        method: 'POST',
        body: JSON.stringify(body),
      }),
    onSuccess: () => qc.invalidateQueries({ queryKey: ['hnotes'] }),
  })
}

export function useUpdateHnote() {
  const qc = useQueryClient()
  return useMutation({
    mutationFn: ({
      id,
      body,
    }: {
      id: string
      body: { title?: string | null; is_pinned?: boolean }
    }) =>
      apiFetch<Hnote>(`/api/hnotes/${id}`, {
        method: 'PATCH',
        body: JSON.stringify(body),
      }),
    onSuccess: () => qc.invalidateQueries({ queryKey: ['hnotes'] }),
  })
}

export function useDeleteHnote() {
  const qc = useQueryClient()
  return useMutation({
    mutationFn: (id: string) =>
      apiFetch<{ id: string }>(`/api/hnotes/${id}`, { method: 'DELETE' }),
    onSuccess: () => qc.invalidateQueries({ queryKey: ['hnotes'] }),
  })
}

export function useHnotePages(hnoteId: string) {
  return useQuery({
    queryKey: hnoteKeys.pages(hnoteId),
    queryFn: () => apiFetch<HnotePage[]>(`/api/hnotes/${hnoteId}/pages`),
    staleTime: 60 * 60_000,
    enabled: !!hnoteId,
  })
}

export function useCreateHnotePage(hnoteId: string) {
  const qc = useQueryClient()
  return useMutation({
    mutationFn: () =>
      apiFetch<HnotePage>(`/api/hnotes/${hnoteId}/pages`, { method: 'POST' }),
    onSuccess: () => qc.invalidateQueries({ queryKey: hnoteKeys.pages(hnoteId) }),
  })
}

export function useDeleteHnotePage(hnoteId: string) {
  const qc = useQueryClient()
  return useMutation({
    mutationFn: (pageId: string) =>
      apiFetch<{ id: string }>(`/api/hnotes/${hnoteId}/pages/${pageId}`, { method: 'DELETE' }),
    onSuccess: () => qc.invalidateQueries({ queryKey: hnoteKeys.pages(hnoteId) }),
  })
}

export function useUploadPageDrawing(hnoteId: string) {
  const qc = useQueryClient()
  return useMutation({
    mutationFn: ({ pageId, formData }: { pageId: string; formData: FormData }) =>
      apiFetch<HnotePage>(`/api/hnotes/${hnoteId}/pages/${pageId}/drawing`, {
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
  const qc = useQueryClient()
  return useMutation({
    mutationFn: (formData: FormData) =>
      apiFetch<HnotePage[]>(`/api/hnotes/${hnoteId}/import-pdf`, {
        method: 'POST',
        body: formData,
      }),
    onSuccess: () => qc.invalidateQueries({ queryKey: hnoteKeys.pages(hnoteId) }),
  })
}

/** Adds a movable, resizable image layer to a page, distinct from the PencilKit drawing strokes. */
export function useAddPageImage(hnoteId: string, pageId: string) {
  const qc = useQueryClient()
  return useMutation({
    mutationFn: (formData: FormData) =>
      apiFetch<HnotePageImage>(`/api/hnotes/${hnoteId}/pages/${pageId}/images`, {
        method: 'POST',
        body: formData,
      }),
    onSuccess: () => qc.invalidateQueries({ queryKey: hnoteKeys.pages(hnoteId) }),
  })
}

/** Persists a moved/resized/rotated image layer's normalized geometry (x/y/width/height/rotation). */
export function useUpdatePageImage(hnoteId: string, pageId: string) {
  const qc = useQueryClient()
  return useMutation({
    mutationFn: ({
      imageId,
      body,
    }: {
      imageId: string
      body: Partial<Pick<HnotePageImage, 'x' | 'y' | 'width' | 'height' | 'rotation'>>
    }) =>
      apiFetch<HnotePageImage>(`/api/hnotes/${hnoteId}/pages/${pageId}/images/${imageId}`, {
        method: 'PATCH',
        body: JSON.stringify(body),
      }),
    onSuccess: () => qc.invalidateQueries({ queryKey: hnoteKeys.pages(hnoteId) }),
  })
}

export function useDeletePageImage(hnoteId: string, pageId: string) {
  const qc = useQueryClient()
  return useMutation({
    mutationFn: (imageId: string) =>
      apiFetch<{ id: string }>(`/api/hnotes/${hnoteId}/pages/${pageId}/images/${imageId}`, {
        method: 'DELETE',
      }),
    onSuccess: () => qc.invalidateQueries({ queryKey: hnoteKeys.pages(hnoteId) }),
  })
}
