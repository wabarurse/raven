// The API origin, fixed once at startup: the loopback override an automated
// run passes (TWOZERO_TEST_API_URL, via the native `app_config`), else the
// build-time VITE_API_URL, else the local dev backend.
let base = (import.meta.env.VITE_API_URL as string | undefined) ?? 'http://localhost:8080'

export function setApiBaseUrl(url: string | null | undefined): void {
  if (url) base = url
}

export function apiBaseUrl(): string {
  return base
}
