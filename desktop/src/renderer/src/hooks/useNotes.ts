import { useMutation, useQuery, useQueryClient } from '@tanstack/react-query'
import { apiFetch } from '../lib/api/client'
import type { Note } from '../lib/api/types'

export const noteKeys = {
  all: (categoryId?: string) => ['notes', categoryId ?? ''] as const,
}

export function useNotes(categoryId?: string) {
  const params = categoryId ? `?category_id=${categoryId}` : ''
  return useQuery({
    queryKey: noteKeys.all(categoryId),
    queryFn: () => apiFetch<Note[]>(`/api/notes${params}`),
  })
}

export function useCreateNote() {
  const qc = useQueryClient()
  return useMutation({
    mutationFn: (body: {
      content?: string
      category_id?: string | null
      subcategory_id?: string | null
      is_pinned?: boolean
    }) =>
      apiFetch<Note>('/api/notes', {
        method: 'POST',
        body: JSON.stringify(body),
      }),
    onSuccess: () => qc.invalidateQueries({ queryKey: ['notes'] }),
  })
}

export function useUpdateNote() {
  const qc = useQueryClient()
  return useMutation({
    mutationFn: ({
      id,
      body,
    }: {
      id: string
      body: {
        content?: string
        category_id?: string | null
        subcategory_id?: string | null
        is_pinned?: boolean
      }
    }) =>
      apiFetch<Note>(`/api/notes/${id}`, {
        method: 'PATCH',
        body: JSON.stringify(body),
      }),
    onSuccess: () => qc.invalidateQueries({ queryKey: ['notes'] }),
  })
}

export function useDeleteNote() {
  const qc = useQueryClient()
  return useMutation({
    mutationFn: (id: string) =>
      apiFetch<{ id: string }>(`/api/notes/${id}`, { method: 'DELETE' }),
    onSuccess: () => qc.invalidateQueries({ queryKey: ['notes'] }),
  })
}
