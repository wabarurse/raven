// Two-secret key derivation (SPEC.md §4), after 1Password's 2SKD:
//   pSalt = HKDF-SHA256(ikm = salt, salt = accountId, info = "raven 2skd v1 salt", 32)
//   p     = PBKDF2-HMAC-SHA256(preparedPassword, pSalt, iterations, 32)
//   s     = HKDF-SHA256(ikm = secretKey, salt = accountId, info = "raven 2skd v1 secret key", 32)
//   AUK   = p XOR s

public let KDF_ALG = "pbkdf2-sha256"
/// D1: what writers use.
public let PBKDF2_ITERATIONS = 650_000
public let PBKDF2_MIN_ITERATIONS = 650_000
public let PBKDF2_MAX_ITERATIONS = 10_000_000
public let KDF_SALT_LEN = 16

/// Every intermediate, so vectors can pin each step. App code uses `KDF.deriveAuk`.
public struct AukParts: CustomStringConvertible, CustomReflectable {
    public let preparedPassword: [UInt8]
    public let pSalt: [UInt8]
    public let p: [UInt8]
    public let s: [UInt8]
    public let auk: [UInt8]
    public var description: String { "AukParts([redacted])" }
    public var customMirror: Mirror { Mirror(self, children: [:]) }
}

public enum KDF {
    public static func deriveAukParts(password: String, secretKey sk: SecretKey, salt: [UInt8], iterations: Int) throws -> AukParts {
        guard salt.count == KDF_SALT_LEN else { throw fail(.invalidArgument, "kdf salt must be 16 bytes") }
        guard iterations >= 1 else { throw fail(.invalidArgument, "iterations") }
        let prepared = try Password.prepare(password)
        let acct = Array(sk.accountId.utf8)
        let pSalt = try Primitives.hkdfSHA256(ikm: salt, salt: acct, info: Array("raven 2skd v1 salt".utf8), length: 32)
        let p = try Primitives.pbkdf2SHA256(password: prepared, salt: pSalt, iterations: iterations, length: 32)
        let s = try Primitives.hkdfSHA256(ikm: sk.bytes, salt: acct, info: Array("raven 2skd v1 secret key".utf8), length: 32)
        let auk = zip(p, s).map { $0 ^ $1 }
        return AukParts(preparedPassword: prepared, pSalt: pSalt, p: p, s: s, auk: auk)
    }

    /// The Account Unlock Key.
    public static func deriveAuk(password: String, secretKey: SecretKey, salt: [UInt8], iterations: Int) throws -> [UInt8] {
        try deriveAukParts(password: password, secretKey: secretKey, salt: salt, iterations: iterations).auk
    }
}
