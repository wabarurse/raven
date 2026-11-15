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
