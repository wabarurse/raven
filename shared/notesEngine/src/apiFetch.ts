import type { ApiError } from './types'

// The shared bearer token (server env RAVEN_API_TOKEN). The app reads it from
// its per-device storage at startup and after Settings changes it; the engine
// itself never touches storage. Empty = send nothing (open server).
let apiToken = ''

export function setApiToken(token: string | null | undefined): void {
  apiToken = (token ?? '').trim()
}

export function getApiToken(): string {
  return apiToken
}

/** The `Authorization` header for a request to our API, or nothing when no token is set. */
export function authHeaders(): Record<string, string> {
  return apiToken ? { Authorization: `Bearer ${apiToken}` } : {}
}

/**
 * `authHeaders()` only when `url` is on our API (`base`), so the token never
 * travels to a presigned object-store URL or anything else a response points at.
 */
export function authHeadersFor(url: string, base: string): Record<string, string> {
  if (!base) return {}
  const origin = base.replace(/\/+$/, '')
  return url === origin || url.startsWith(origin + '/') || url.startsWith(origin + '?') ? authHeaders() : {}
}

/** Error thrown for a 401: the server has RAVEN_API_TOKEN set and ours is missing or wrong. */
export class ApiTokenRejectedError extends Error implements ApiError {
  readonly code = 'UNAUTHORIZED'
  readonly status = 401
  constructor(url: string) {
    super(`api token rejected by ${url}`)
    this.name = 'ApiTokenRejectedError'
  }
}

/**
 * True for a 401 from any path a request takes: `apiFetch` (typed error), the
 * JSON envelope's `UNAUTHORIZED` code, or a native blob transfer's message
 * ("blob download failed (401): …" from blobs.rs / TwozeroNativePlugin).
 */
export function isApiTokenRejected(err: unknown): boolean {
  if (!err) return false
  if (err instanceof ApiTokenRejectedError) return true
  const e = err as { code?: unknown; status?: unknown; message?: unknown }
  if (e.code === 'UNAUTHORIZED' || e.status === 401) return true
  return typeof e.message === 'string' && /\(401\)/.test(e.message)
}

export async function apiFetch<T>(baseUrl: string, path: string, options?: RequestInit): Promise<T> {
  const url = `${baseUrl}${path}`
  const isFormData = options?.body instanceof FormData

  let res: Response
  try {
    res = await fetch(url, {
      ...options,
      headers: {
        ...(isFormData ? {} : { 'Content-Type': 'application/json' }),
        ...authHeaders(),
        ...options?.headers,
      },
    })
  } catch (e) {
    // Connection refused / DNS / CORS — surface the target URL so a wrong
    // baseUrl is obvious instead of a silent no-op.
    throw new Error(`[apiFetch] network error for ${url}: ${(e as Error).message}`)
  }

  if (!res.ok) {
    if (res.status === 401) throw new ApiTokenRejectedError(url)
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
