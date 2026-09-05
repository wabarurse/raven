// WAB-179: the `twozero://` custom URL scheme.
//
// The Google OAuth callback page (backend/internal/connections/handler.go)
// hands the user back to the desktop app with `twozero://connected/google`.
// macOS delivers it through `app.on('open-url')`; Windows/Linux start a second
// process with the URL in argv, which the single-instance lock forwards to the
// running one as `second-instance`. Both paths end up in the pure helpers below
// so the parsing is unit-testable without Electron.

export const DEEP_LINK_SCHEME = 'twozero'

/** A parsed, recognised deep link. Unknown hosts/paths parse to `null`. */
export type DeepLink = { kind: 'connected'; application: string }

const DEEP_LINK_RE = new RegExp(`^${DEEP_LINK_SCHEME}:\\/\\/([^/?#]*)\\/?([^?#]*)`, 'i')

/** True when `arg` looks like one of our URLs (`twozero://…`). */
export function isDeepLinkUrl(arg: string): boolean {
  return arg.toLowerCase().startsWith(`${DEEP_LINK_SCHEME}://`)
}

/**
 * Parse `twozero://connected/google` → `{ kind: 'connected', application: 'google' }`.
 * Returns `null` for anything else (wrong scheme, unknown host, missing app).
 */
export function parseDeepLink(url: string): DeepLink | null {
  const m = DEEP_LINK_RE.exec(url.trim())
  if (!m) return null
  const host = m[1].toLowerCase()
  const path = m[2].replace(/\/+$/, '')
  if (host === 'connected') {
    const application = decodeURIComponent(path.split('/')[0] ?? '').toLowerCase()
    return application ? { kind: 'connected', application } : null
  }
  return null
}

/**
 * Pick the deep-link URL out of a process argv (cold start on Windows/Linux,
 * or the `second-instance` argv). The URL is the last argument the OS appends;
 * scanning from the end also skips Electron/Chromium switches.
 */
export function findDeepLinkArg(argv: readonly string[]): string | null {
  for (let i = argv.length - 1; i >= 0; i--) {
    if (isDeepLinkUrl(argv[i])) return argv[i]
  }
  return null
}
