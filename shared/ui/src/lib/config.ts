import { setApiToken } from '@notes-engine/apiFetch'
import { PROD_API_URL } from './apiUrl'
import { readString, removeKey, writeString } from './storage'

// The API origin, fixed once at startup, first match wins:
//  1. the loopback override an automated run passes (RAVEN_TEST_API_URL);
//  2. the server chosen in Settings → Server (this device only);
//  3. VITE_API_URL baked in at build time — each app's vite.config.ts resolves
//     it through `resolveApiUrl` (explicit VITE_API_URL → localhost under
//     IS_DEV → production);
//  4. production, should a bundle have nothing baked in. Never localhost: an
//     installed app that quietly points at a dev server never syncs.
const SERVER_KEY = 'twozero.server'
export const BUILD_API_URL = (import.meta.env.VITE_API_URL as string | undefined) || PROD_API_URL
let base = BUILD_API_URL
let pinned = false

export function setApiBaseUrl(testUrl: string | null | undefined): void {
  // The api token travels with every API call, pinned run or not: the e2e
  // harnesses store one to prove it is sent, and a self-test against a
  // token-protected local server needs it too.
  setApiToken(readString(TOKEN_KEY))
  if (testUrl) { base = testUrl; pinned = true; return }
  base = readString(SERVER_KEY) || BUILD_API_URL
}

export function apiBaseUrl(): string {
  return base
}

/** True when an automated run fixed the URL (Settings can't change it). */
export function apiBaseUrlPinned(): boolean {
  return pinned
}

/** Normalise a typed server address to an origin, or throw a readable error. */
export function parseServerUrl(input: string): string {
  const url = new URL(input.trim())
  if (url.protocol !== 'http:' && url.protocol !== 'https:') throw new Error('use an http:// or https:// address.')
  return url.origin
}

/** Save (or clear, with null) the per-device server override. Takes effect on reload. */
export function saveServerUrl(url: string | null): void {
  if (url && url !== BUILD_API_URL) writeString(SERVER_KEY, url)
  else removeKey(SERVER_KEY)
}

// The api token (server env RAVEN_API_TOKEN), per device like the server
// address. Stored in the same per-device storage; the engine gets it through
// `setApiToken` so every apiFetch and blob transfer sends it at once — no
// reload, so an "api token rejected" sync recovers on the next run.
const TOKEN_KEY = 'twozero.apiToken'

export function apiToken(): string {
  return readString(TOKEN_KEY) ?? ''
}

/** Save (or clear, with '' / null) the per-device api token. Takes effect immediately. */
export function saveApiToken(token: string | null): void {
  const value = (token ?? '').trim()
  if (value) writeString(TOKEN_KEY, value)
  else removeKey(TOKEN_KEY)
  setApiToken(value)
}
