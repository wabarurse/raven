/**
 * Thin wrappers over WebCrypto. AES-256-GCM always uses a 96-bit nonce and a
 * 128-bit tag, laid out nonce‖ciphertext‖tag where a "sealed box" is stored
 * (SPEC.md §1). A tag failure surfaces as `decrypt_failed` (callers re-map it).
 */
import { fail } from './errors'
import { concat } from './bytes'
import { subtle } from './provider'

export const NONCE_LEN = 12
export const TAG_LEN = 16
export const KEY_LEN = 32

const bs = (b: Uint8Array): BufferSource => b as BufferSource

export async function aesKey(raw: Uint8Array, extractable = false): Promise<CryptoKey> {
  if (raw.length !== KEY_LEN) fail('invalid_argument', 'AES-256 key must be 32 bytes')
  return subtle().importKey('raw', bs(raw), { name: 'AES-GCM' }, extractable, ['encrypt', 'decrypt'])
}

/** AES-256-GCM encrypt; returns ciphertext‖tag (no nonce). */
export async function gcmEncrypt(key: CryptoKey, nonce: Uint8Array, plaintext: Uint8Array, aad: Uint8Array): Promise<Uint8Array> {
  if (nonce.length !== NONCE_LEN) fail('invalid_argument', 'nonce must be 12 bytes')
  const ct = await subtle().encrypt({ name: 'AES-GCM', iv: bs(nonce), additionalData: bs(aad), tagLength: 128 }, key, bs(plaintext))
  return new Uint8Array(ct)
}

/** AES-256-GCM decrypt of ciphertext‖tag; a tag failure throws `decrypt_failed`. */
export async function gcmDecrypt(key: CryptoKey, nonce: Uint8Array, ctAndTag: Uint8Array, aad: Uint8Array): Promise<Uint8Array> {
  if (nonce.length !== NONCE_LEN) fail('invalid_argument', 'nonce must be 12 bytes')
  if (ctAndTag.length < TAG_LEN) fail('malformed', 'ciphertext shorter than the tag')
  try {
    const pt = await subtle().decrypt({ name: 'AES-GCM', iv: bs(nonce), additionalData: bs(aad), tagLength: 128 }, key, bs(ctAndTag))
    return new Uint8Array(pt)
  } catch {
    return fail('decrypt_failed')
  }
}

/** Sealed box = nonce‖ciphertext‖tag. */
export async function seal(key: CryptoKey, nonce: Uint8Array, plaintext: Uint8Array, aad: Uint8Array): Promise<Uint8Array> {
  return concat(nonce, await gcmEncrypt(key, nonce, plaintext, aad))
}

export async function open(key: CryptoKey, box: Uint8Array, aad: Uint8Array): Promise<Uint8Array> {
  if (box.length < NONCE_LEN + TAG_LEN) fail('malformed', 'sealed box too short')
  return gcmDecrypt(key, box.subarray(0, NONCE_LEN), box.subarray(NONCE_LEN), aad)
}

export async function hkdf(ikm: Uint8Array, salt: Uint8Array, info: Uint8Array, length: number): Promise<Uint8Array> {
  const k = await subtle().importKey('raw', bs(ikm), 'HKDF', false, ['deriveBits'])
  const bits = await subtle().deriveBits({ name: 'HKDF', hash: 'SHA-256', salt: bs(salt), info: bs(info) }, k, length * 8)
  return new Uint8Array(bits)
}

export async function pbkdf2(password: Uint8Array, salt: Uint8Array, iterations: number, length: number): Promise<Uint8Array> {
  const k = await subtle().importKey('raw', bs(password), 'PBKDF2', false, ['deriveBits'])
  const bits = await subtle().deriveBits({ name: 'PBKDF2', hash: 'SHA-256', salt: bs(salt), iterations }, k, length * 8)
  return new Uint8Array(bits)
}

export async function sha256(data: Uint8Array): Promise<Uint8Array> {
  return new Uint8Array(await subtle().digest('SHA-256', bs(data)))
}
