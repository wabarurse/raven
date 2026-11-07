// Which server a BUILD bakes in as `import.meta.env.VITE_API_URL`. Both apps'
// vite.config.ts resolve it through here (one source for the prod URL), and
// `config.ts` falls back to the same prod URL when a bundle has none baked.
//
// Pure on purpose: no node imports, so the desktop vitest suite can run it.
//
// History: the desktop used to fall back to http://localhost:8080 and only
// read VITE_API_URL from desktop/.env, which a fresh checkout does not have.
// An installed release built that way pointed at a server that was not
// there and silently never synced. Now it defaults to prod like mobile.

/** The production API, the server both apps talk to unless a build says otherwise. */
export const PROD_API_URL = 'https://twozero-api.wq0x2e82a.com'
/** The local dev backend (`make dev-backend` / the IS_DEV stack). */
export const LOCAL_API_URL = 'http://localhost:8080'

export type ApiUrlEnv = {
  /** An explicit server (desktop/.env, `make dev-*`, CI) — always wins. */
  VITE_API_URL?: string
  /** `IS_DEV=true` (desktop) / `VITE_IS_DEV=true` (mobile): the throwaway local stack. */
  IS_DEV?: string
}

/**
 * First match wins: an explicit VITE_API_URL → the local backend when IS_DEV
 * is `true` → production.
 */
export function resolveApiUrl(env: ApiUrlEnv): string {
  const explicit = env.VITE_API_URL?.trim()
  if (explicit) return explicit
  if (env.IS_DEV === 'true') return LOCAL_API_URL
  return PROD_API_URL
}

/** True for a localhost / 127.0.0.1 / [::1] http(s) origin (and for anything unparsable). */
export function isLoopbackUrl(url: string): boolean {
  try {
    const { hostname } = new URL(url)
    return hostname === 'localhost' || hostname === '127.0.0.1' || hostname === '[::1]' || hostname === '::1'
  } catch {
    return true
  }
}

/**
 * The banner a release build prints when the server it bakes in is loopback:
 * nobody can run that .app anywhere but on a machine with the dev backend up,
 * and it fails silently (the sync scheduler just keeps retrying).
 */
export function loopbackBuildWarning(url: string, app: string): string {
  const line = '!'.repeat(78)
  return [
    line,
    `!!  ${app}: this build bakes in ${url}`,
    '!!  That is a LOOPBACK address: the app will only ever sync on a machine running',
    '!!  the local dev backend and will silently fail everywhere else.',
    `!!  For a release, unset IS_DEV / VITE_API_URL (the default is ${PROD_API_URL})`,
    '!!  or set VITE_API_URL to the real server.',
    line,
  ].join('\n')
}
