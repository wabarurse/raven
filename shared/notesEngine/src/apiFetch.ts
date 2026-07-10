import type { ApiError } from './types'

export async function apiFetch<T>(baseUrl: string, path: string, options?: RequestInit): Promise<T> {
  const url = `${baseUrl}${path}`
  const isFormData = options?.body instanceof FormData

  let res: Response
  try {
    res = await fetch(url, {
      ...options,
      headers: {
        ...(isFormData ? {} : { 'Content-Type': 'application/json' }),
        ...options?.headers,
      },
    })
  } catch (e) {
    // Connection refused / DNS / CORS — surface the target URL so a wrong
    // baseUrl is obvious instead of a silent no-op.
    throw new Error(`[apiFetch] network error for ${url}: ${(e as Error).message}`)
  }

  if (!res.ok) {
    // Read as text first: error bodies aren't always JSON (chi's 404 is plain
    // text), and res.json() on those throws a SyntaxError that masks the status.
    const text = await res.text().catch(() => '')
    let parsed: ApiError | null = null
    try {
      parsed = text ? (JSON.parse(text) as ApiError) : null
    } catch {
      /* non-JSON error body */
    }
    if (parsed) throw parsed
    throw new Error(`[apiFetch] ${res.status} ${res.statusText} for ${url}: ${text.slice(0, 300)}`)
  }

  const body: { data: T } = await res.json()
  return body.data
}
