import { useMutation, useQuery, useQueryClient } from '@tanstack/react-query'
import { apiFetch } from '../lib/api/client'
import type { EntityType, Link } from '../lib/api/types'

export const linkKeys = {
  all: ['links'] as const,
  forEntity: (type: EntityType, id: string) => ['links', type, id] as const,
}

export function useLinks() {
  return useQuery({
    queryKey: linkKeys.all,
    queryFn: () => apiFetch<Link[]>('/api/links'),
  })
}

export function useLinksForEntity(entityType: EntityType, entityId: string) {
  return useQuery({
    queryKey: linkKeys.forEntity(entityType, entityId),
    queryFn: () =>
      apiFetch<Link[]>(`/api/links?entity_type=${entityType}&entity_id=${entityId}`),
    enabled: !!entityType && !!entityId,
  })
}

export function useCreateLink() {
  const qc = useQueryClient()
  return useMutation({
    mutationFn: (body: {
      entity_a_type: EntityType
      entity_a_id: string
      entity_b_type: EntityType
      entity_b_id: string
    }) =>
      apiFetch<Link>('/api/links', {
        method: 'POST',
        body: JSON.stringify(body),
      }),
    onSuccess: () => qc.invalidateQueries({ queryKey: linkKeys.all }),
  })
}

export function useDeleteLink() {
  const qc = useQueryClient()
  return useMutation({
    mutationFn: (id: string) => apiFetch<{ id: string }>(`/api/links/${id}`, { method: 'DELETE' }),
    onSuccess: () => qc.invalidateQueries({ queryKey: linkKeys.all }),
  })
}
