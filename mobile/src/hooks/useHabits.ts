import { useMutation, useQuery, useQueryClient } from '@tanstack/react-query'
import { apiFetch } from '@/lib/api/client'
import type { Habit, HabitEntry } from '@/lib/api/types'

export const habitKeys = {
  all: ['habits'] as const,
  detail: (id: string) => ['habits', 'detail', id] as const,
  entries: (habitId: string) => ['habits', habitId, 'entries'] as const,
}

export function useHabits(options: { enabled?: boolean; throwOnError?: boolean } = {}) {
  return useQuery({
    ...options,
    queryKey: habitKeys.all,
    queryFn: () => apiFetch<Habit[]>('/api/habits'),
  })
}

export function useHabit(id: string) {
  return useQuery({
    queryKey: habitKeys.detail(id),
    queryFn: () => apiFetch<Habit>(`/api/habits/${id}`),
  })
}

export function useCreateHabit() {
  const qc = useQueryClient()
  return useMutation({
    mutationFn: (body: { name: string; target_days?: number[]; is_pinned?: boolean }) =>
      apiFetch<Habit>('/api/habits', {
        method: 'POST',
        body: JSON.stringify(body),
      }),
    onSuccess: () => qc.invalidateQueries({ queryKey: habitKeys.all }),
  })
}

export function useUpdateHabit() {
  const qc = useQueryClient()
  return useMutation({
    mutationFn: ({
      id,
      body,
    }: {
      id: string
      body: { name?: string; target_days?: number[]; is_pinned?: boolean }
    }) =>
      apiFetch<Habit>(`/api/habits/${id}`, {
        method: 'PATCH',
        body: JSON.stringify(body),
      }),
    onSuccess: () => qc.invalidateQueries({ queryKey: habitKeys.all }),
  })
}

export function useDeleteHabit() {
  const qc = useQueryClient()
  return useMutation({
    mutationFn: (id: string) =>
      apiFetch<{ id: string }>(`/api/habits/${id}`, { method: 'DELETE' }),
    onSuccess: () => qc.invalidateQueries({ queryKey: habitKeys.all }),
  })
}

export function useHabitEntries(habitId: string) {
  return useQuery({
    queryKey: habitKeys.entries(habitId),
    queryFn: () => apiFetch<HabitEntry[]>(`/api/habits/${habitId}/entries`),
    enabled: !!habitId,
  })
}

export function useCreateHabitEntry(habitId: string) {
  const qc = useQueryClient()
  return useMutation({
    mutationFn: (date: string) =>
      apiFetch<HabitEntry>(`/api/habits/${habitId}/entries`, {
        method: 'POST',
        body: JSON.stringify({ date }),
      }),
    onSuccess: () => {
      qc.invalidateQueries({ queryKey: habitKeys.entries(habitId) })
      qc.invalidateQueries({ queryKey: habitKeys.all })
      qc.invalidateQueries({ queryKey: habitKeys.detail(habitId) })
    },
  })
}

export function useDeleteHabitEntry(habitId: string) {
  const qc = useQueryClient()
  return useMutation({
    mutationFn: (date: string) =>
      apiFetch<{ date: string }>(`/api/habits/${habitId}/entries/${date}`, { method: 'DELETE' }),
    onSuccess: () => {
      qc.invalidateQueries({ queryKey: habitKeys.entries(habitId) })
      qc.invalidateQueries({ queryKey: habitKeys.all })
      qc.invalidateQueries({ queryKey: habitKeys.detail(habitId) })
    },
  })
}
