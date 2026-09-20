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
  trash: ['notes', 'trash'] as const,
  detail: (id: string) => ['notes', id] as const,
}

export function useNotes() {
  return useQuery({
    networkMode: 'always',
    queryKey: noteKeys.all,
    queryFn: () => repo.listNotes(),
  })
}

export function useNote(id: string | undefined) {
  return useQuery({
    networkMode: 'always',
    queryKey: noteKeys.detail(id ?? ''),
    queryFn: () => repo.getNote(id!),
    enabled: !!id,
  })
}

export function useCreateNote() {
  const qc = useQueryClient()
  return useMutation({
    networkMode: 'always',
    mutationFn: (body: { title?: string | null; content?: string; is_bookmarked?: boolean }) => repo.createNote(body),
    onSuccess: () => {
      qc.invalidateQueries({ queryKey: noteKeys.all })
      kickPush()
    },
  })
}

export function useUpdateNote() {
  const qc = useQueryClient()
  return useMutation({
    networkMode: 'always',
    mutationFn: ({ id, body }: { id: string; body: { title?: string | null; content?: string; is_bookmarked?: boolean; is_public?: boolean } }) =>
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
    networkMode: 'always',
    mutationFn: (id: string) => repo.deleteNote(id),
    onSuccess: () => {
      qc.invalidateQueries({ queryKey: noteKeys.all })
      kickPush()
    },
  })
}

/** Soft-deleted notes, for the trash view. */
export function useTrashedNotes() {
  return useQuery({
    networkMode: 'always',
    queryKey: noteKeys.trash,
    queryFn: () => repo.listTrashedNotes(),
  })
}

export function useRestoreNote() {
  const qc = useQueryClient()
  return useMutation({
    networkMode: 'always',
    mutationFn: (id: string) => repo.restoreNote(id),
    onSuccess: () => {
      qc.invalidateQueries({ queryKey: noteKeys.all })
      kickPush()
    },
  })
}

/** Permanently delete a note from the local mirror (no restore afterwards). */
export function useHardDeleteNote() {
  const qc = useQueryClient()
  return useMutation({
    networkMode: 'always',
    mutationFn: (id: string) => repo.hardDeleteNote(id),
    onSuccess: () => qc.invalidateQueries({ queryKey: noteKeys.all }),
  })
}
