import { useMutation, useQuery, useQueryClient } from '@tanstack/react-query'
import * as repo from '../local/repo'
import { kickPush } from '../sync/scheduler'

/**
 * Local-first note hooks. Reads/writes go straight to on-device SQLite via the
 * repo (instant, no network in the query path → no loading spinners). Mutations
 * mark rows dirty and kick a debounced background push; the pull worker feeds
 * fresh server rows in and invalidates these queries via onRemoteChange.
 */

export const noteKeys = {
  all: ['notes'] as const,
  detail: (id: string) => ['notes', id] as const,
}

export function useNotes() {
  return useQuery({
    queryKey: noteKeys.all,
    queryFn: () => repo.listNotes(),
  })
}

export function useNote(id: string | undefined) {
  return useQuery({
    queryKey: noteKeys.detail(id ?? ''),
    queryFn: () => repo.getNote(id!),
    enabled: !!id,
  })
}

export function useCreateNote() {
  const qc = useQueryClient()
  return useMutation({
    mutationFn: (body: { content?: string; is_pinned?: boolean }) => repo.createNote(body),
    onSuccess: () => {
      qc.invalidateQueries({ queryKey: noteKeys.all })
      kickPush()
    },
  })
}

export function useUpdateNote() {
  const qc = useQueryClient()
  return useMutation({
    mutationFn: ({ id, body }: { id: string; body: { content?: string; is_pinned?: boolean } }) =>
      repo.updateNote(id, body),
    onSuccess: (_data, { id }) => {
      qc.invalidateQueries({ queryKey: noteKeys.all })
      qc.invalidateQueries({ queryKey: noteKeys.detail(id) })
      kickPush()
    },
  })
}

export function useDeleteNote() {
  const qc = useQueryClient()
  return useMutation({
    mutationFn: (id: string) => repo.deleteNote(id),
    onSuccess: () => {
      qc.invalidateQueries({ queryKey: noteKeys.all })
      kickPush()
    },
  })
}
