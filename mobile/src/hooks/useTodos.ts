import { useMutation, useQuery, useQueryClient } from '@tanstack/react-query'
import { apiFetch } from '@/lib/api/client'
import type { Todo } from '@/lib/api/types'

export const todoKeys = {
  all: ['todos'] as const,
  detail: (id: string) => ['todos', 'detail', id] as const,
}

export function useTodos(options: { enabled?: boolean; throwOnError?: boolean } = {}) {
  return useQuery({
    ...options,
    queryKey: todoKeys.all,
    queryFn: () => apiFetch<Todo[]>('/api/todos'),
  })
}

export function useTodo(id: string) {
  return useQuery({
    queryKey: todoKeys.detail(id),
    queryFn: () => apiFetch<Todo>(`/api/todos/${id}`),
  })
}

export function useCreateTodo() {
  const qc = useQueryClient()
  return useMutation({
    mutationFn: (body: { name: string; due_date?: string | null; is_pinned?: boolean }) =>
      apiFetch<Todo>('/api/todos', {
        method: 'POST',
        body: JSON.stringify(body),
      }),
    onSuccess: () => qc.invalidateQueries({ queryKey: todoKeys.all }),
  })
}

export function useUpdateTodo() {
  const qc = useQueryClient()
  return useMutation({
    mutationFn: ({
      id,
      body,
    }: {
      id: string
      body: {
        name?: string
        due_date?: string | null
        is_completed?: boolean
        is_pinned?: boolean
      }
    }) =>
      apiFetch<Todo>(`/api/todos/${id}`, {
        method: 'PATCH',
        body: JSON.stringify(body),
      }),
    onSuccess: () => qc.invalidateQueries({ queryKey: todoKeys.all }),
  })
}

export function useDeleteTodo() {
  const qc = useQueryClient()
  return useMutation({
    mutationFn: (id: string) => apiFetch<{ id: string }>(`/api/todos/${id}`, { method: 'DELETE' }),
    onSuccess: () => qc.invalidateQueries({ queryKey: todoKeys.all }),
  })
}
