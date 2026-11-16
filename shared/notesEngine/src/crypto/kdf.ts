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

/**
 * Unicode White_Space (UCD PropList.txt), listed so every port trims the same
 * set. Not U+FEFF (JavaScript's trim() strips it; it isn't White_Space).
 */
export const WHITE_SPACE: ReadonlySet<number> = new Set([
  0x09, 0x0a, 0x0b, 0x0c, 0x0d, 0x20, 0x85, 0xa0, 0x1680,
  0x2000, 0x2001, 0x2002, 0x2003, 0x2004, 0x2005, 0x2006, 0x2007, 0x2008, 0x2009, 0x200a,
  0x2028, 0x2029, 0x202f, 0x205f, 0x3000,
])

export function trimWhiteSpace(s: string): string {
  const cps = [...s]
  let a = 0
  let b = cps.length
  while (a < b && WHITE_SPACE.has(cps[a].codePointAt(0)!)) a++
  while (b > a && WHITE_SPACE.has(cps[b - 1].codePointAt(0)!)) b--
  return cps.slice(a, b).join('')
}

const UNSTABLE = /[\p{Cn}\p{Cs}]/u

/**
 * Refuse unassigned code points and lone surrogates, trim Unicode White_Space at both ends, then NFKD, then UTF-8 (SPEC.md §2.1;
 * the order 1Password uses). Empty → `bad_password`.
 */
export function preparePassword(password: string): Uint8Array {
  // §2.1 step 0: an unassigned code point (Cn, noncharacters included) or a lone surrogate (Cs) could
  // normalise differently on a platform with newer Unicode data, so it is refused, never derived.
  if (UNSTABLE.test(password)) fail('bad_password', 'unassigned code point or lone surrogate')
  const p = trimWhiteSpace(password).normalize('NFKD')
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
