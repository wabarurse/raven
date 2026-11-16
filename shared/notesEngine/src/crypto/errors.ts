/**
 * The closed set of failure codes from shared/crypto/SPEC.md §9. The Rust and
 * Swift ports map their errors to the same strings so the negative vectors
 * (`"error": "<code>"`) mean the same thing in every language.
 */
export type CryptoErrorCode =
  | 'bad_password' // empty after preparation (§2.1)
  | 'bad_secret_key' // Secret Key syntax, alphabet, padding or checksum (§3)
  | 'wrong_account' // the Secret Key's account id is not the keyset's
  | 'unlock_failed' // wrong password or wrong Secret Key: a keyset wrap failed its tag (§5)
  | 'bad_keyset' // keyset JSON is structurally invalid or out of range (§5)
  | 'unsupported_kdf' // keyset names a kdf this version doesn't implement
  | 'unsupported_version' // keyset format, envelope version byte or Secret Key version unknown
  | 'unknown_kid' // envelope names a vault key the keyset doesn't have
  | 'retired_item_key' // sealing with an item key opened from a retired kid / replaced by a re-key (§5.7)
  | 'item_key_mismatch' // an item's fields carry different item keys (§5.7)
  | 'rekey_incomplete' // dropping retired keys before every item was verified re-keyed (§5.7)
  | 'kid_exhausted' // no kid left (65535 used) for a rotation or re-key (§5.5)
  | 'retired_kid' // a write under a vault key retired by "lost a device" (§5.7)
  | 'keyset_rollback' // the server's keyset is older than one this device has seen (§5.8)
  | 'unknown_unlock_method' // refusing to rewrite a keyset with an unlock method this version doesn't know (§5.5)
  | 'plaintext_rejected' // a non-envelope value in an encrypted field after this device saw state "encrypted" (§6.4)
  | 'insecure_server' // setup QR server is http:// on a non-loopback host (§8)
  | 'malformed' // envelope / blob / QR syntax: prefix, base64, lengths, structure
  | 'decrypt_failed' // an AES-GCM tag failed: tampering, wrong item/type/field/kid, reordering, truncation
  | 'invalid_argument' // a caller passed a bad type/field pair, id or key length

export class CryptoError extends Error {
  readonly code: CryptoErrorCode
  constructor(code: CryptoErrorCode, message?: string) {
    super(message ? `${code}: ${message}` : code)
    this.name = 'CryptoError'
    this.code = code
  }
}

export function fail(code: CryptoErrorCode, message?: string): never {
  throw new CryptoError(code, message)
}
