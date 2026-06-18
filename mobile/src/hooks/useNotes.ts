import { useMutation, useQuery, useQueryClient } from '@tanstack/react-query'
import { apiFetch } from '@/lib/api/client'
import type { Note } from '@/lib/api/types'

export const noteKeys = {
  all: ['notes'] as const,
  detail: (id: string) => ['notes', 'detail', id] as const,
}

export function useNotes() {
  return useQuery({
    queryKey: noteKeys.all,
    queryFn: () => apiFetch<Note[]>('/api/notes'),
  })
}

export function useNote(id: string) {
  return useQuery({
    queryKey: noteKeys.detail(id),
    queryFn: () => apiFetch<Note>(`/api/notes/${id}`),
  })
}

export function useCreateNote() {
  const qc = useQueryClient()
  return useMutation({
    mutationFn: (body: { content?: string; is_pinned?: boolean }) =>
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
      body: { content?: string; is_pinned?: boolean }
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
