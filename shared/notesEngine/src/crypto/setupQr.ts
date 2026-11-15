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

/** Percent-encode every UTF-8 byte outside RFC 3986 unreserved (A–Z a–z 0–9 - . _ ~). */
export function pctEncode(s: string): string {
  return encodeURIComponent(s).replace(/[!'()*]/g, (c) => '%' + c.charCodeAt(0).toString(16).toUpperCase())
}

export async function formatSetupQr(p: SetupPayload): Promise<string> {
  if (!/^https?:\/\/[^\s]+$/.test(p.server)) fail('invalid_argument', 'server must be an http(s) URL')
  return `${SETUP_PREFIX}server=${pctEncode(p.server)}&token=${pctEncode(p.token)}&sk=${await formatSecretKey(p.secretKey)}`
}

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
    let v: string
    try {
      v = decodeURIComponent(part.slice(eq + 1))
    } catch {
      return fail('malformed', 'bad percent-encoding')
    }
    if (fields.has(k)) fail('malformed', `duplicate ${k}`)
    fields.set(k, v)
  }
  const server = fields.get('server')
  const token = fields.get('token')
  const sk = fields.get('sk')
  if (server === undefined || token === undefined || sk === undefined) fail('malformed', 'setup QR needs server, token and sk')
  if (!/^https?:\/\/[^\s]+$/.test(server)) fail('malformed', 'server must be an http(s) URL')
  return { server, token, secretKey: await parseSecretKey(sk) }
}
