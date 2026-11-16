/**
 * The setup QR payload (SPEC.md §8, plan D9): server URL + API token + Secret
 * Key, never the password or a vault key.
 *
 *   raven-setup:v1?server=<pct>&token=<pct>&sk=<formatted Secret Key>
 */
import { fail } from './errors'
import { formatSecretKey, parseSecretKey, type SecretKey } from './secretKey'

export const SETUP_PREFIX = 'raven-setup:v1?'

export type SetupPayload = { server: string; token: string; secretKey: SecretKey }

/** Percent-encode every UTF-8 byte outside RFC 3986 unreserved (A–Z a–z 0–9 - . _ ~), upper-case hex. */
export function pctEncode(s: string): string {
  return encodeURIComponent(s).replace(/[!'()*]/g, (c) => '%' + c.charCodeAt(0).toString(16).toUpperCase())
}

/** `%XX` in either case → byte; `+` stays a literal plus; the bytes must be UTF-8. */
function pctDecode(s: string): string {
  if (/%(?![0-9A-Fa-f]{2})/.test(s)) fail('malformed', 'bad percent-encoding')
  try {
    return decodeURIComponent(s)
  } catch {
    return fail('malformed', 'percent-encoding is not UTF-8')
  }
}

const isLoopback = (host: string): boolean => {
  if (host === 'localhost' || host === '[::1]') return true
  const m = /^127\.(\d{1,3})\.(\d{1,3})\.(\d{1,3})$/.exec(host)
  return !!m && m.slice(1).every((o) => Number(o) <= 255)
}

/**
 * §8 server rule: `https://` + host, or `http://` only for a loopback host
 * (localhost, 127.0.0.0/8, [::1]); printable ASCII, no userinfo, optional port.
 * `code` is what a syntax problem reports (malformed on read, invalid_argument on write).
 */
export function checkServerUrl(url: string, code: 'malformed' | 'invalid_argument'): void {
  if (!/^[\x21-\x7e]+$/.test(url)) fail(code, 'server must be printable ASCII without spaces')
  const m = /^(https?):\/\/([^/?#]*)/.exec(url)
  if (!m) fail(code, 'server must start with https:// or http://')
  const authority = m[2]
  if (authority.includes('@')) fail(code, 'server must not carry user info')
  const hp = /^(\[[0-9A-Fa-f:.]+\]|[^:[\]]+)(?::(\d{1,5}))?$/.exec(authority)
  if (!hp) fail(code, 'server host')
  const host = hp[1].replace(/[A-Z]/g, (c) => c.toLowerCase())
  if (m[1] === 'http' && !isLoopback(host)) fail('insecure_server', 'http:// is only allowed for a loopback server')
}

export async function formatSetupQr(p: SetupPayload): Promise<string> {
  checkServerUrl(p.server, 'invalid_argument')
  return `${SETUP_PREFIX}server=${pctEncode(p.server)}&token=${pctEncode(p.token)}&sk=${await formatSecretKey(p.secretKey)}`
}

/** Parse a scanned setup code (§8). Unknown fields are ignored; duplicates and missing fields are `malformed`. */
export async function parseSetupQr(input: string): Promise<SetupPayload> {
  if (!input.startsWith(SETUP_PREFIX)) {
    if (/^raven-setup:v\d+\?/.test(input)) fail('unsupported_version', 'setup QR version')
    fail('malformed', 'not a raven setup code')
  }
  const fields = new Map<string, string>()
  for (const part of input.slice(SETUP_PREFIX.length).split('&')) {
    const eq = part.indexOf('=')
    if (eq < 0) fail('malformed', 'setup QR field without =')
    const k = part.slice(0, eq)
    if (fields.has(k)) fail('malformed', `duplicate ${k}`)
    fields.set(k, pctDecode(part.slice(eq + 1)))
  }
  const server = fields.get('server')
  const token = fields.get('token')
  const sk = fields.get('sk')
  if (server === undefined || token === undefined || sk === undefined) fail('malformed', 'setup QR needs server, token and sk')
  checkServerUrl(server, 'malformed')
  return { server, token, secretKey: await parseSecretKey(sk) }
}
