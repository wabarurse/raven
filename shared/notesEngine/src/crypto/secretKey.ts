/**
 * The Secret Key (SPEC.md §3): 128 random bits plus the 6-character public
 * account id, shown as `R1-AAAAAA-DDDDDD-DDDDD-DDDDD-DDDDD-DDDDD-CCCCC`
 * (26 data characters, then a 5-character checksum). Crockford base32,
 * case-insensitive on input.
 */
import { fail } from './errors'
import { utf8 } from './bytes'
import { sha256 } from './primitives'
import { randomBytes } from './provider'
import { WHITE_SPACE } from './kdf'

export const CROCKFORD = '0123456789ABCDEFGHJKMNPQRSTVWXYZ'
export const SECRET_KEY_VERSION = 'R1'
export const SECRET_KEY_BYTES = 16
export const ACCOUNT_ID_LEN = 6
const DATA_LEN = 26
const CHECK_LEN = 5

export type SecretKey = {
  /** 6 Crockford characters, upper case. Public; also stored in the keyset. */
  accountId: string
  /** The 128 secret bits. */
  bytes: Uint8Array
}

/** Encode bytes as Crockford base32, big-endian bit order, zero-padded to a 5-bit boundary. */
export function crockfordEncode(bytes: Uint8Array): string {
  let out = ''
  let acc = 0
  let bits = 0
  for (const b of bytes) {
    acc = (acc << 8) | b
    bits += 8
    while (bits >= 5) {
      out += CROCKFORD[(acc >> (bits - 5)) & 31]
      bits -= 5
    }
    acc &= (1 << bits) - 1
  }
  if (bits > 0) out += CROCKFORD[(acc << (5 - bits)) & 31]
  return out
}

/** Normalise one input character to the canonical alphabet, or null. */
function canonChar(c: string): string | null {
  // ASCII-only case folding: no locale rules (ı, ſ and friends stay invalid).
  const u = c >= 'a' && c <= 'z' ? String.fromCharCode(c.charCodeAt(0) - 32) : c
  if (u === 'O') return '0'
  if (u === 'I' || u === 'L') return '1'
  return CROCKFORD.includes(u) ? u : null
}

export function isAccountId(s: string): boolean {
  return s.length === ACCOUNT_ID_LEN && [...s].every((c) => CROCKFORD.includes(c))
}

export function generateAccountId(): string {
  // 256 is a multiple of 32, so `byte & 31` is uniform.
  return [...randomBytes(ACCOUNT_ID_LEN)].map((b) => CROCKFORD[b & 31]).join('')
}

/** A new Secret Key. Pass `accountId` to keep the account's id (a "new Secret Key" for the same account). */
export function generateSecretKey(accountId: string = generateAccountId()): SecretKey {
  if (!isAccountId(accountId)) fail('invalid_argument', 'account id')
  return { accountId, bytes: randomBytes(SECRET_KEY_BYTES) }
}

async function checksum(accountId: string, data: string): Promise<string> {
  const h = await sha256(utf8(SECRET_KEY_VERSION + accountId + data))
  // first 25 bits of the digest, as 5 Crockford characters
  const n = (h[0] << 17) | (h[1] << 9) | (h[2] << 1) | (h[3] >> 7)
  let s = ''
  for (let i = CHECK_LEN - 1; i >= 0; i--) s += CROCKFORD[(n >> (i * 5)) & 31]
  return s
}

/** `R1-AAAAAA-DDDDDD-DDDDD-DDDDD-DDDDD-DDDDD-CCCCC` (SPEC.md §3.2). */
export async function formatSecretKey(sk: SecretKey): Promise<string> {
  if (!isAccountId(sk.accountId)) fail('invalid_argument', 'account id')
  if (sk.bytes.length !== SECRET_KEY_BYTES) fail('invalid_argument', 'secret key must be 16 bytes')
  const data = crockfordEncode(sk.bytes)
  const tail = data + (await checksum(sk.accountId, data))
  const groups = [tail.slice(0, 6), tail.slice(6, 11), tail.slice(11, 16), tail.slice(16, 21), tail.slice(21, 26), tail.slice(26, 31)]
  return [SECRET_KEY_VERSION, sk.accountId, ...groups].join('-')
}

/**
 * Parse what a person typed or a QR carried: hyphens and whitespace ignored,
 * case-insensitive, O→0 and I/L→1. Throws `bad_secret_key` (syntax, padding,
 * checksum) or `unsupported_version` (a version other than R1).
 */
export async function parseSecretKey(input: string): Promise<SecretKey> {
  // Separators: '-' and the §2.1 White_Space set, nothing else (U+FEFF is not one).
  const compact = [...input].filter((c) => c !== '-' && !WHITE_SPACE.has(c.codePointAt(0)!)).join('')
  if (compact.length < 2) fail('bad_secret_key', 'too short')
  const version = (canonChar(compact[0]) ?? compact[0]) + compact[1]
  if (!/^R[0-9]$/.test(version)) fail('bad_secret_key', 'missing version')
  if (version !== SECRET_KEY_VERSION) fail('unsupported_version', `secret key ${version}`)
  const rest = compact.slice(2)
  if (rest.length !== ACCOUNT_ID_LEN + DATA_LEN + CHECK_LEN) fail('bad_secret_key', 'wrong length')
  let canon = ''
  for (const c of rest) {
    const k = canonChar(c)
    if (k === null) fail('bad_secret_key', 'character outside the alphabet')
    canon += k
  }
  const accountId = canon.slice(0, ACCOUNT_ID_LEN)
  const data = canon.slice(ACCOUNT_ID_LEN, ACCOUNT_ID_LEN + DATA_LEN)
  const check = canon.slice(ACCOUNT_ID_LEN + DATA_LEN)
  // 26 chars = 130 bits; the last 2 bits are padding and must be zero.
  if (CROCKFORD.indexOf(data[DATA_LEN - 1]) & 3) fail('bad_secret_key', 'non-zero padding bits')
  if ((await checksum(accountId, data)) !== check) fail('bad_secret_key', 'checksum')
  const bytes = new Uint8Array(SECRET_KEY_BYTES)
  let acc = 0
  let bits = 0
  let o = 0
  for (const c of data) {
    acc = (acc << 5) | CROCKFORD.indexOf(c)
    bits += 5
    if (bits >= 8) {
      if (o < SECRET_KEY_BYTES) bytes[o++] = (acc >> (bits - 8)) & 255
      bits -= 8
    }
    acc &= (1 << bits) - 1
  }
  return { accountId, bytes }
}
