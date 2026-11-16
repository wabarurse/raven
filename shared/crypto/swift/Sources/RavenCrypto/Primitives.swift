// Thin wrappers over the platform's audited libraries (SPEC.md §0): CryptoKit AES-256-GCM,
// HKDF-SHA256 and SHA-256; CommonCrypto PBKDF2-HMAC-SHA256; SecRandomCopyBytes; and libc's
// timingsafe_bcmp for constant-time comparison. Nothing here is a home-made primitive.
// A sealed box is nonce[12] ‖ ciphertext ‖ tag[16] (SPEC.md §1).
import CommonCrypto
import CryptoKit
import Foundation
import Security

public let NONCE_LEN = 12
public let TAG_LEN = 16
public let KEY_LEN = 32

public enum Primitives {
    /// `n` bytes from the OS CSPRNG.
    public static func randomBytes(_ n: Int) -> [UInt8] {
        var b = [UInt8](repeating: 0, count: n)
        if n > 0 {
            let status = SecRandomCopyBytes(kSecRandomDefault, n, &b)
            precondition(status == errSecSuccess, "the OS CSPRNG failed")
        }
        return b
    }

    static func key(_ raw: [UInt8]) throws -> SymmetricKey {
        guard raw.count == KEY_LEN else { throw fail(.invalidArgument, "AES-256 key must be 32 bytes") }
        return SymmetricKey(data: raw)
    }

    /// AES-256-GCM encrypt; returns ciphertext‖tag (no nonce).
    static func gcmEncrypt(_ key: SymmetricKey, nonce: [UInt8], plaintext: [UInt8], aad: [UInt8]) throws -> [UInt8] {
        guard nonce.count == NONCE_LEN else { throw fail(.invalidArgument, "nonce must be 12 bytes") }
        let box = try AES.GCM.seal(plaintext, using: key, nonce: AES.GCM.Nonce(data: nonce), authenticating: aad)
        return [UInt8](box.ciphertext) + [UInt8](box.tag)
    }

    /// AES-256-GCM decrypt of ciphertext‖tag; a tag failure is `decrypt_failed`.
    static func gcmDecrypt(_ key: SymmetricKey, nonce: [UInt8], ctAndTag: ArraySlice<UInt8>, aad: [UInt8]) throws -> [UInt8] {
        guard nonce.count == NONCE_LEN else { throw fail(.invalidArgument, "nonce must be 12 bytes") }
        guard ctAndTag.count >= TAG_LEN else { throw fail(.malformed, "ciphertext shorter than the tag") }
        let split = ctAndTag.endIndex - TAG_LEN
        do {
            let box = try AES.GCM.SealedBox(
                nonce: AES.GCM.Nonce(data: nonce), ciphertext: ctAndTag[ctAndTag.startIndex..<split], tag: ctAndTag[split...])
            return [UInt8](try AES.GCM.open(box, using: key, authenticating: aad))
        } catch {
            throw fail(.decryptFailed)
        }
    }

    /// Sealed box = nonce‖ciphertext‖tag.
    static func seal(_ key: [UInt8], nonce: [UInt8], plaintext: [UInt8], aad: [UInt8]) throws -> [UInt8] {
        nonce + (try gcmEncrypt(try Primitives.key(key), nonce: nonce, plaintext: plaintext, aad: aad))
    }

    static func open(_ key: [UInt8], _ sealed: ArraySlice<UInt8>, aad: [UInt8]) throws -> [UInt8] {
        guard sealed.count >= NONCE_LEN + TAG_LEN else { throw fail(.malformed, "sealed box too short") }
        let k = try Primitives.key(key)
        let s = sealed.startIndex
        return try gcmDecrypt(k, nonce: Array(sealed[s..<s + NONCE_LEN]), ctAndTag: sealed[(s + NONCE_LEN)...], aad: aad)
    }

    /// HKDF-SHA256 (RFC 5869).
    public static func hkdfSHA256(ikm: [UInt8], salt: [UInt8], info: [UInt8], length: Int) throws -> [UInt8] {
        guard length > 0, length <= 255 * 32 else { throw fail(.invalidArgument, "HKDF output length") }
        let k = HKDF<SHA256>.deriveKey(
            inputKeyMaterial: SymmetricKey(data: ikm), salt: salt, info: info, outputByteCount: length)
        return k.withUnsafeBytes { [UInt8]($0) }
    }

    /// PBKDF2-HMAC-SHA256 (CommonCrypto).
    public static func pbkdf2SHA256(password: [UInt8], salt: [UInt8], iterations: Int, length: Int) throws -> [UInt8] {
        guard iterations >= 1, iterations <= Int(UInt32.max) else { throw fail(.invalidArgument, "iterations") }
        guard length > 0 else { throw fail(.invalidArgument, "PBKDF2 output length") }
        var out = [UInt8](repeating: 0, count: length)
        let status = password.withUnsafeBytes { pw in
            salt.withUnsafeBufferPointer { sa in
                CCKeyDerivationPBKDF(
                    CCPBKDFAlgorithm(kCCPBKDF2),
                    pw.baseAddress?.assumingMemoryBound(to: Int8.self), password.count,
                    sa.baseAddress, salt.count,
                    CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), UInt32(iterations),
                    &out, length)
            }
        }
        guard status == kCCSuccess else { throw fail(.invalidArgument, "PBKDF2 failed (\(status))") }
        return out
    }

    public static func sha256(_ data: [UInt8]) -> [UInt8] { [UInt8](SHA256.hash(data: data)) }

    /// Constant-time equality (libc `timingsafe_bcmp`). Lengths are not secret.
    public static func constantTimeEqual(_ a: [UInt8], _ b: [UInt8]) -> Bool {
        guard a.count == b.count else { return false }
        if a.isEmpty { return true }
        return a.withUnsafeBytes { pa in b.withUnsafeBytes { pb in timingsafe_bcmp(pa.baseAddress!, pb.baseAddress!, a.count) == 0 } }
    }

    /// Best-effort wipe of a buffer that held key material.
    static func wipe(_ b: inout [UInt8]) {
        for i in b.indices { b[i] = 0 }
    }
}
