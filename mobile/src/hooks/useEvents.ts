import { useMutation, useQuery, useQueryClient } from '@tanstack/react-query'
import { apiFetch } from '@/lib/api/client'
import type { Event } from '@/lib/api/types'

export const eventKeys = {
  all: ['events'] as const,
  detail: (id: string) => ['events', 'detail', id] as const,
}

export function useEvents(options: { enabled?: boolean; throwOnError?: boolean } = {}) {
  return useQuery({
    ...options,
    queryKey: eventKeys.all,
    queryFn: () => apiFetch<Event[]>('/api/events'),
  })
}

export function useEvent(id: string) {
  return useQuery({
    queryKey: eventKeys.detail(id),
    queryFn: () => apiFetch<Event>(`/api/events/${id}`),
  })
}

export function useCreateEvent() {
  const qc = useQueryClient()
  return useMutation({
    mutationFn: (body: {
      name: string
      start_date: string
      end_date?: string | null
      is_all_day?: boolean
      is_pinned?: boolean
    }) =>
      apiFetch<Event>('/api/events', {
        method: 'POST',
        body: JSON.stringify(body),
      }),
    onSuccess: () => qc.invalidateQueries({ queryKey: eventKeys.all }),
  })
}

export function useUpdateEvent() {
  const qc = useQueryClient()
  return useMutation({
    mutationFn: ({
      id,
      body,
    }: {
      id: string
      body: {
        name?: string
        start_date?: string
        end_date?: string | null
        is_all_day?: boolean
        is_pinned?: boolean
      }
    }) =>
      apiFetch<Event>(`/api/events/${id}`, {
        method: 'PATCH',
        body: JSON.stringify(body),
      }),
    onSuccess: () => qc.invalidateQueries({ queryKey: eventKeys.all }),
  })
}

export function useDeleteEvent() {
  const qc = useQueryClient()
  return useMutation({
    mutationFn: (id: string) =>
      apiFetch<{ id: string }>(`/api/events/${id}`, { method: 'DELETE' }),
    onSuccess: () => qc.invalidateQueries({ queryKey: eventKeys.all }),
  })
}
