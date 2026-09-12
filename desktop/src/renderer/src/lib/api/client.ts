import type { ApiError } from './types'

export const BASE_URL = window.testApiBaseUrl ?? (import.meta.env.VITE_API_URL as string | undefined) ?? 'http://localhost:8080'

export async function apiFetch<T>(path: string, options?: RequestInit): Promise<T> {
  const isFormData = options?.body instanceof FormData

  const res = await fetch(`${BASE_URL}${path}`, {
    ...options,
    headers: {
      ...(isFormData ? {} : { 'Content-Type': 'application/json' }),
      ...options?.headers,
    },
  })

  if (!res.ok) {
    const err: ApiError = await res.json()
    throw err
  }

  const body: { data: T } = await res.json()
  return body.data
}
