/**
 * Two-secret key derivation (SPEC.md §4), after 1Password's 2SKD:
 *
 *   pSalt = HKDF-SHA256(ikm=salt, salt=accountId, info="raven 2skd v1 salt", 32)
 *   p     = PBKDF2-HMAC-SHA256(password, pSalt, iterations, 32)
 *   s     = HKDF-SHA256(ikm=secretKey, salt=accountId, info="raven 2skd v1 secret key", 32)
 *   AUK   = p XOR s
 *
 * Neither secret alone yields the Account Unlock Key.
 */
import { fail } from './errors'
import { utf8, xor } from './bytes'
import { hkdf, pbkdf2 } from './primitives'
import type { SecretKey } from './secretKey'

export const KDF_ALG = 'pbkdf2-sha256'
/** D1: what writers use. */
export const PBKDF2_ITERATIONS = 650_000
/** What readers accept (a server can't make a client derive with fewer, or hang it with more). */
export const PBKDF2_MIN_ITERATIONS = 650_000
export const PBKDF2_MAX_ITERATIONS = 10_000_000
export const KDF_SALT_LEN = 16

// Unicode White_Space (UCD PropList.txt), listed so every port trims the same set.
const WS = '[\\u0009-\\u000D\\u0020\\u0085\\u00A0\\u1680\\u2000-\\u200A\\u2028\\u2029\\u202F\\u205F\\u3000]'
const TRIM = new RegExp(`^${WS}+|${WS}+$`, 'gu')

/** NFKD, then trim Unicode White_Space at both ends, then UTF-8 (SPEC.md §2.1). Empty → `bad_password`. */
export function preparePassword(password: string): Uint8Array {
  const p = password.normalize('NFKD').replace(TRIM, '')
  if (p.length === 0) fail('bad_password', 'empty password')
  return utf8(p)
}

export type AukParts = { preparedPassword: Uint8Array; pSalt: Uint8Array; p: Uint8Array; s: Uint8Array; auk: Uint8Array }

/** Every intermediate, so vectors can pin each step. Use `deriveAuk` in app code. */
export async function deriveAukParts(password: string, sk: SecretKey, salt: Uint8Array, iterations: number): Promise<AukParts> {
  if (salt.length !== KDF_SALT_LEN) fail('invalid_argument', 'kdf salt must be 16 bytes')
  if (!Number.isInteger(iterations) || iterations < 1) fail('invalid_argument', 'iterations')
  const preparedPassword = preparePassword(password)
  const acct = utf8(sk.accountId)
  const pSalt = await hkdf(salt, acct, utf8('raven 2skd v1 salt'), 32)
  const p = await pbkdf2(preparedPassword, pSalt, iterations, 32)
  const s = await hkdf(sk.bytes, acct, utf8('raven 2skd v1 secret key'), 32)
  return { preparedPassword, pSalt, p, s, auk: xor(p, s) }
}

export async function deriveAuk(password: string, sk: SecretKey, salt: Uint8Array, iterations: number): Promise<Uint8Array> {
  return (await deriveAukParts(password, sk, salt, iterations)).auk
}
