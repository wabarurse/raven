import type { ApiError } from './types'

export async function apiFetch<T>(baseUrl: string, path: string, options?: RequestInit): Promise<T> {
  const isFormData = options?.body instanceof FormData

  const res = await fetch(`${baseUrl}${path}`, {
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
