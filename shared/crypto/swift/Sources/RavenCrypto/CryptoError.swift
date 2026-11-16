// The closed set of failure codes (SPEC.md §9). Every port maps its errors onto these exact
// strings, so a negative vector's "error" means the same thing in TypeScript, Rust and Swift.

public enum ErrorCode: String, CaseIterable, Sendable {
    case badPassword = "bad_password"
    case badSecretKey = "bad_secret_key"
    case wrongAccount = "wrong_account"
    case unlockFailed = "unlock_failed"
    case badKeyset = "bad_keyset"
    case unsupportedKdf = "unsupported_kdf"
    case unsupportedVersion = "unsupported_version"
    case unknownKid = "unknown_kid"
    case retiredItemKey = "retired_item_key"
    case itemKeyMismatch = "item_key_mismatch"
    case rekeyIncomplete = "rekey_incomplete"
    case kidExhausted = "kid_exhausted"
    case retiredKid = "retired_kid"
    case keysetRollback = "keyset_rollback"
    case unknownUnlockMethod = "unknown_unlock_method"
    case plaintextRejected = "plaintext_rejected"
    case insecureServer = "insecure_server"
    case malformed = "malformed"
    case decryptFailed = "decrypt_failed"
    case invalidArgument = "invalid_argument"
}

/// A failure with its SPEC.md §9 code. The message never contains key material.
public struct CryptoError: Error, Equatable, CustomStringConvertible, Sendable {
    public let code: ErrorCode
    public let message: String

    public init(_ code: ErrorCode, _ message: String = "") {
        self.code = code
        self.message = message
    }

    public var description: String { message.isEmpty ? code.rawValue : "\(code.rawValue): \(message)" }
}

@inline(__always)
func fail(_ code: ErrorCode, _ message: String = "") -> CryptoError { CryptoError(code, message) }
