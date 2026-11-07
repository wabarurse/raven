import { ApiTokenRejectedError, authHeadersFor } from '@notes-engine/apiFetch'
import { apiBaseUrl } from './config'

// An `<img src>` cannot carry the api token, so an image the server hands us
// on our own API origin (hnote page previews/backgrounds and covers,
// `/api/hnotes/…/blobs/preview?v=…`) is fetched with the header and shown as
// an object URL. Anything else (blob:, twozero-blob:, data:, a presigned
// object-store URL) is left to the plain `<img>` — and never gets the token.

/** True when `url` is on our API origin (`apiBaseUrl()`), i.e. a request the token guard sees. */
export function isApiUrl(url: string, base: string = apiBaseUrl()): boolean {
  if (!base) return false
  const origin = base.replace(/\/+$/, '')
  return url === origin || url.startsWith(origin + '/') || url.startsWith(origin + '?')
}

/**
 * Fetch an API image with the api token and return an object URL for it
 * (the caller revokes it). The URL goes to the network as given — its `?v=`
 * buster keeps the HTTP cache honest exactly as it did for `<img>`. A 401 is
 * the typed "api token rejected" error; any other non-2xx fails plainly.
 */
export async function fetchApiImage(url: string, signal?: AbortSignal, base: string = apiBaseUrl()): Promise<string> {
  const res = await fetch(url, { headers: authHeadersFor(url, base), signal })
  if (res.status === 401) throw new ApiTokenRejectedError(url)
  if (!res.ok) throw new Error(`image failed (${res.status}): ${url}`)
  return URL.createObjectURL(await res.blob())
}
