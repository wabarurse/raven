import { useMutation, useQuery, useQueryClient } from '@tanstack/react-query'
import { apiFetch } from '../lib/api/client'
import type { Hnote } from '../lib/api/types'

export const hnoteKeys = {
  all: ['hnotes'] as const,
}

export function useHnotes() {
  return useQuery({
    queryKey: hnoteKeys.all,
    queryFn: () => apiFetch<Hnote[]>('/api/hnotes'),
    // previewUrl is a 24h presigned MinIO URL — refetch hourly + on focus
    // so a long-open app never renders expired image URLs.
    staleTime: 60 * 60_000,
    refetchOnWindowFocus: true,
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
