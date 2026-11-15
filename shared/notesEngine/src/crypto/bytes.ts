/**
 * Byte helpers with the exact, strict encodings SPEC.md §1 requires. Hand
 * written (not atob/btoa) so non-canonical input is rejected the same way the
 * Rust and Swift ports reject it.
 */
import { fail } from './errors'

const enc = new TextEncoder()
const dec = new TextDecoder('utf-8', { fatal: true })

export const utf8 = (s: string): Uint8Array => enc.encode(s)

export function fromUtf8(b: Uint8Array): string {
  try {
    return dec.decode(b)
  } catch {
    return fail('malformed', 'plaintext is not valid UTF-8')
  }
}

export function concat(...parts: Uint8Array[]): Uint8Array {
  const out = new Uint8Array(parts.reduce((n, p) => n + p.length, 0))
  let o = 0
  for (const p of parts) {
    out.set(p, o)
    o += p.length
  }
  return out
}

export function xor(a: Uint8Array, b: Uint8Array): Uint8Array {
  if (a.length !== b.length) fail('invalid_argument', 'xor length mismatch')
  const out = new Uint8Array(a.length)
  for (let i = 0; i < a.length; i++) out[i] = a[i] ^ b[i]
  return out
}

export function equalBytes(a: Uint8Array, b: Uint8Array): boolean {
  if (a.length !== b.length) return false
  let d = 0
  for (let i = 0; i < a.length; i++) d |= a[i] ^ b[i]
  return d === 0
}

export function toHex(b: Uint8Array): string {
  let s = ''
  for (const x of b) s += x.toString(16).padStart(2, '0')
  return s
}

export function fromHex(h: string): Uint8Array {
  if (h.length % 2 !== 0 || !/^[0-9a-f]*$/.test(h)) fail('malformed', 'bad hex')
  const out = new Uint8Array(h.length / 2)
  for (let i = 0; i < out.length; i++) out[i] = parseInt(h.slice(i * 2, i * 2 + 2), 16)
  return out
}

const STD = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/'
const URL = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_'

function encode64(b: Uint8Array, alphabet: string, pad: boolean): string {
  let s = ''
  let i = 0
  for (; i + 2 < b.length; i += 3) {
    const n = (b[i] << 16) | (b[i + 1] << 8) | b[i + 2]
    s += alphabet[n >> 18] + alphabet[(n >> 12) & 63] + alphabet[(n >> 6) & 63] + alphabet[n & 63]
  }
  const rest = b.length - i
  if (rest === 1) {
    const n = b[i] << 16
    s += alphabet[n >> 18] + alphabet[(n >> 12) & 63] + (pad ? '==' : '')
  } else if (rest === 2) {
    const n = (b[i] << 16) | (b[i + 1] << 8)
    s += alphabet[n >> 18] + alphabet[(n >> 12) & 63] + alphabet[(n >> 6) & 63] + (pad ? '=' : '')
  }
  return s
}

function decode64(s: string, alphabet: string, pad: boolean): Uint8Array {
  let body = s
  if (pad) {
    if (s.length % 4 !== 0) fail('malformed', 'base64 length')
    if (s.endsWith('==')) body = s.slice(0, -2)
    else if (s.endsWith('=')) body = s.slice(0, -1)
  }
  if (body.length % 4 === 1) fail('malformed', 'base64 length')
  const vals = new Uint8Array(body.length)
  for (let i = 0; i < body.length; i++) {
    const v = alphabet.indexOf(body[i])
    if (v < 0) fail('malformed', 'base64 character')
    vals[i] = v
  }
  const full = Math.floor(body.length / 4)
  const rest = body.length % 4
  const out = new Uint8Array(full * 3 + (rest === 0 ? 0 : rest - 1))
  let o = 0
  for (let i = 0; i < full * 4; i += 4) {
    const n = (vals[i] << 18) | (vals[i + 1] << 12) | (vals[i + 2] << 6) | vals[i + 3]
    out[o++] = n >> 16
    out[o++] = (n >> 8) & 255
    out[o++] = n & 255
  }
  const i = full * 4
  if (rest === 2) {
    if (vals[i + 1] & 15) fail('malformed', 'non-canonical base64')
    out[o] = (vals[i] << 2) | (vals[i + 1] >> 4)
  } else if (rest === 3) {
    if (vals[i + 2] & 3) fail('malformed', 'non-canonical base64')
    const n = (vals[i] << 10) | (vals[i + 1] << 4) | (vals[i + 2] >> 2)
    out[o++] = n >> 8
    out[o] = n & 255
  }
  return out
}

/** RFC 4648 §4, with padding (keyset JSON). */
export const toBase64 = (b: Uint8Array): string => encode64(b, STD, true)
export const fromBase64 = (s: string): Uint8Array => decode64(s, STD, true)
/** RFC 4648 §5, no padding (envelopes). */
export const toBase64Url = (b: Uint8Array): string => encode64(b, URL, false)
export const fromBase64Url = (s: string): Uint8Array => decode64(s, URL, false)
