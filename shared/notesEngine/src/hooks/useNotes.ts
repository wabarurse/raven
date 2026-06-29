import { useMutation, useQuery, useQueryClient } from '@tanstack/react-query'
import { apiFetch } from '../apiFetch'
import { useEngineBaseUrl } from '../context'
import type { Note } from '../types'

export const noteKeys = {
  all: ['notes'] as const,
  detail: (id: string) => ['notes', id] as const,
}

export function useNotes() {
  const base = useEngineBaseUrl()
  return useQuery({
    queryKey: noteKeys.all,
    queryFn: () => apiFetch<Note[]>(base, '/api/notes'),
  })
}

export function useNote(id: string | undefined) {
  const base = useEngineBaseUrl()
  return useQuery({
    queryKey: noteKeys.detail(id ?? ''),
    queryFn: () => apiFetch<Note>(base, `/api/notes/${id}`),
    enabled: !!id,
  })
}

export function useCreateNote() {
  const base = useEngineBaseUrl()
  const qc = useQueryClient()
  return useMutation({
    mutationFn: (body: { content?: string; is_pinned?: boolean }) =>
      apiFetch<Note>(base, '/api/notes', {
        method: 'POST',
        body: JSON.stringify(body),
      }),
    onSuccess: () => qc.invalidateQueries({ queryKey: noteKeys.all }),
  })
}

export function useUpdateNote() {
  const base = useEngineBaseUrl()
  const qc = useQueryClient()
  return useMutation({
    mutationFn: ({ id, body }: { id: string; body: { content?: string; is_pinned?: boolean } }) =>
      apiFetch<Note>(base, `/api/notes/${id}`, {
        method: 'PATCH',
        body: JSON.stringify(body),
      }),
    onSuccess: () => qc.invalidateQueries({ queryKey: noteKeys.all }),
  })
}

export function useDeleteNote() {
  const base = useEngineBaseUrl()
  const qc = useQueryClient()
  return useMutation({
    mutationFn: (id: string) =>
      apiFetch<{ id: string }>(base, `/api/notes/${id}`, { method: 'DELETE' }),
    onSuccess: () => qc.invalidateQueries({ queryKey: noteKeys.all }),
  })
}
