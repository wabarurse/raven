// RVB1 blobs (SPEC.md §7): files, drawings, previews, page backgrounds and page photos. A STREAM
// construction over AES-256-GCM: fixed 1 MiB plaintext chunks, nonce = u88-be counter ‖ last flag.
//   "RVB1" ‖ salt[32] ‖ chunk₀ ‖ … ‖ chunkₙ₋₁
//   blobKey = HKDF-SHA256(ikm = IK, salt, info = "raven blob v1|<type>|<itemId>|<blobId>|<kind>", 32)
//   chunkᵢ  = AES-256-GCM(blobKey, nonce = u88be(i) ‖ last, plain[i·2²⁰ …], aad = "")
// `Blobs.encrypt` / `Blobs.decrypt` work on whole buffers and follow §7.2's error order exactly.
// `RVB1Encryptor` / `RVB1Decryptor` stream: no chunk's plaintext is released before its tag
// verifies, and a stream that ends without a chunk marked last fails.
import CryptoKit
import Foundation

public let RVB1_MAGIC: [UInt8] = Array("RVB1".utf8)
public let BLOB_SALT_LEN = 32
public let RVB1_HEADER_LEN = 36
/// 1 MiB of plaintext per chunk.
public let CHUNK_SIZE = 1 << 20
private let SEGMENT = CHUNK_SIZE + TAG_LEN

public enum BlobKind: String, Sendable {
    case original, drawing, preview, background, image

    /// An unknown kind is `invalid_argument`.
    public static func parse(_ s: String) throws -> BlobKind {
        guard let k = BlobKind(rawValue: s) else { throw fail(.invalidArgument, "blob kind") }
        return k
    }
}

/// Which item a blob belongs to. Files: item id = blob id = file id. Hnote pages: item id =
/// notebook, blob id = page (or image) id.
public struct BlobRef: Equatable, Sendable {
    public let type: ItemType
    public let itemId: String
    public let blobId: String
    public let kind: BlobKind
    public init(type: ItemType, itemId: String, blobId: String, kind: BlobKind) {
        self.type = type
        self.itemId = itemId
        self.blobId = blobId
        self.kind = kind
    }
}

public enum Blobs {
    /// HKDF info; only `file` and `hnote` own blobs (§7.1).
    static func info(_ r: BlobRef) throws -> [UInt8] {
        guard r.type != .note else { throw fail(.invalidArgument, "blob type must be file or hnote") }
        return Array("raven blob v1|\(r.type.rawValue)|\(try Envelopes.canonicalId(r.itemId))|\(try Envelopes.canonicalId(r.blobId))|\(r.kind.rawValue)".utf8)
    }

    static func key(_ ik: [UInt8], _ salt: ArraySlice<UInt8>, _ info: [UInt8]) throws -> SymmetricKey {
        SymmetricKey(data: try Primitives.hkdfSHA256(ikm: ik, salt: Array(salt), info: info, length: KEY_LEN))
    }

    static func nonce(_ i: UInt64, last: Bool) -> [UInt8] {
        var n = [UInt8](repeating: 0, count: NONCE_LEN)
        for b in 0..<8 { n[3 + b] = UInt8((i >> UInt64(8 * (7 - b))) & 0xff) }  // u88-be: bytes 0..3 stay zero
        n[11] = last ? 1 : 0
        return n
    }

    static func checkIk(_ ik: [UInt8]) throws {
        guard ik.count == KEY_LEN else { throw fail(.invalidArgument, "item key must be 32 bytes") }
    }

    public static func isRVB1(_ b: [UInt8]) -> Bool { b.count >= 4 && Array(b[0..<4]) == RVB1_MAGIC }

    /// `36 + len + 16·max(1, ⌈len / 2^20⌉)`.
    public static func encryptedLength(_ len: Int) -> Int {
        RVB1_HEADER_LEN + len + TAG_LEN * max(1, (len + CHUNK_SIZE - 1) / CHUNK_SIZE)
    }

    /// Encrypt a whole buffer under its item's key. Goes through the vault like `seal`, so a
    /// retired item key (§5.7.1) is `retired_item_key`. `salt` is for the vectors only.
    public static func encrypt(_ vault: Vault, ik: [UInt8], ref: BlobRef, plaintext: [UInt8]) throws -> [UInt8] {
        try encryptFixed(vault, ik: ik, ref: ref, plaintext: plaintext, salt: nil)
    }

    /// `encrypt` with a fixed salt (test vectors only, internal).
    static func encryptFixed(_ vault: Vault, ik: [UInt8], ref: BlobRef, plaintext: [UInt8], salt: [UInt8]?) throws -> [UInt8] {
        let e = try RVB1Encryptor(vault, ik: ik, ref: ref, fixedSalt: salt)
        var out = try e.update(plaintext)
        out += try e.finish()
        return out
    }

    /// Decrypt a whole buffer: structural checks first (`malformed`), then each chunk's tag
    /// (`decrypt_failed`), in the order SPEC.md §7.2 lists.
    public static func decrypt(ik: [UInt8], ref: BlobRef, data: [UInt8]) throws -> [UInt8] {
        let info = try info(ref)
        try checkIk(ik)
        guard isRVB1(data) else { throw fail(.malformed, "not an RVB1 blob") }
        guard data.count >= RVB1_HEADER_LEN + TAG_LEN else { throw fail(.malformed, "RVB1 blob too short") }
        let body = data.count - RVB1_HEADER_LEN
        let n = (body + SEGMENT - 1) / SEGMENT
        let lastLen = body - (n - 1) * SEGMENT
        guard lastLen >= TAG_LEN else { throw fail(.malformed, "final chunk shorter than a tag") }
        guard !(n > 1 && lastLen == TAG_LEN) else { throw fail(.malformed, "empty final chunk after a full one") }
        let k = try key(ik, data[4..<RVB1_HEADER_LEN], info)
        var out = [UInt8]()
        out.reserveCapacity(body - n * TAG_LEN)
        for i in 0..<n {
            let start = RVB1_HEADER_LEN + i * SEGMENT
            let seg = data[start..<min(data.count, start + SEGMENT)]
            out += try Primitives.gcmDecrypt(k, nonce: nonce(UInt64(i), last: i == n - 1), ctAndTag: seg, aad: [])
        }
        return out
    }

    /// "Lost a device", blob step (SPEC.md §7.3): decrypt under the old item key, encrypt under
    /// the new one with a fresh salt.
    public static func rekey(_ vault: Vault, oldIk: [UInt8], newIk: [UInt8], ref: BlobRef, data: [UInt8]) throws -> [UInt8] {
        try rekeyFixed(vault, oldIk: oldIk, newIk: newIk, ref: ref, data: data, salt: nil)
    }

    /// `rekey` with a fixed salt (test vectors only, internal).
    static func rekeyFixed(_ vault: Vault, oldIk: [UInt8], newIk: [UInt8], ref: BlobRef, data: [UInt8], salt: [UInt8]?) throws -> [UInt8] {
        var plain = try decrypt(ik: oldIk, ref: ref, data: data)
        defer { Primitives.wipe(&plain) }
        return try encryptFixed(vault, ik: newIk, ref: ref, plaintext: plain, salt: salt)
    }

    /// How many leading bytes `checkKey` needs: the header plus the first chunk (or all of a shorter blob).
    public static func keyCheckLength(_ totalLength: Int) -> Int { min(totalLength, RVB1_HEADER_LEN + SEGMENT) }

    /// SPEC.md §7.4: does this blob open under `ik`? Authenticates only the first chunk, from the
    /// blob's first `keyCheckLength(totalLength)` bytes. Structural errors are `malformed`, a wrong
    /// key (or a tampered first chunk) `decrypt_failed`.
    public static func checkKey(ik: [UInt8], ref: BlobRef, head: [UInt8], totalLength: Int) throws {
        let info = try info(ref)
        try checkIk(ik)
        guard head.count == keyCheckLength(totalLength) else { throw fail(.invalidArgument, "head must be keyCheckLength(totalLength) bytes") }
        if totalLength <= RVB1_HEADER_LEN + SEGMENT {
            _ = try decrypt(ik: ik, ref: ref, data: head)
            return
        }
        guard isRVB1(head) else { throw fail(.malformed, "not an RVB1 blob") }
        let body = totalLength - RVB1_HEADER_LEN
        let n = (body + SEGMENT - 1) / SEGMENT
        guard body - (n - 1) * SEGMENT > TAG_LEN else { throw fail(.malformed, "bad final chunk length") }
        let k = try key(ik, head[4..<RVB1_HEADER_LEN], info)
        _ = try Primitives.gcmDecrypt(k, nonce: nonce(0, last: false), ctAndTag: head[RVB1_HEADER_LEN...], aad: [])
    }
}

/// Streaming encryption: concatenating every returned buffer gives the blob. After `finish()` the
/// encryptor is spent: any further `update` or `finish` throws `invalid_argument` instead of
/// sealing under the final chunk's nonce a second time.
public final class RVB1Encryptor {
    private let key: SymmetricKey
    private var header: [UInt8]?
    private var buf = [UInt8]()
    private var counter: UInt64 = 0
    private var finished = false

    /// A fresh random salt. A retired item key (§5.7.1) is `retired_item_key`.
    public convenience init(_ vault: Vault, ik: [UInt8], ref: BlobRef) throws {
        try self.init(vault, ik: ik, ref: ref, fixedSalt: nil)
    }

    /// A fixed salt (test vectors only, internal).
    init(_ vault: Vault, ik: [UInt8], ref: BlobRef, fixedSalt salt: [UInt8]?) throws {
        let info = try Blobs.info(ref)
        try Blobs.checkIk(ik)
        if vault.isRetiredItemKey(Envelopes.fingerprint(ik)) {
            throw fail(.retiredItemKey, "this item key predates a lost-device re-key")
        }
        let s = try Keysets.randomOr(salt, BLOB_SALT_LEN)
        key = try Blobs.key(ik, s[...], info)
        header = RVB1_MAGIC + s
    }

    /// Emits the header and every full chunk known not to be the last.
    public func update(_ data: [UInt8]) throws -> [UInt8] {
        guard !finished else { throw fail(.invalidArgument, "the encryptor is finished; start a new one") }
        var out = header ?? []
        header = nil
        buf += data
        // A full chunk is sealed only once another byte exists, so the last chunk is never empty
        // unless the whole blob is.
        var offset = 0
        while buf.count - offset > CHUNK_SIZE {
            out += try Primitives.gcmEncrypt(key, nonce: Blobs.nonce(counter, last: false),
                                             plaintext: Array(buf[offset..<offset + CHUNK_SIZE]), aad: [])
            offset += CHUNK_SIZE
            counter += 1
        }
        if offset > 0 { buf.removeFirst(offset) }
        return out
    }

    /// Seals the final chunk (marked last).
    public func finish() throws -> [UInt8] {
        guard !finished else { throw fail(.invalidArgument, "the encryptor is finished; start a new one") }
        finished = true
        var out = header ?? []
        header = nil
        out += try Primitives.gcmEncrypt(key, nonce: Blobs.nonce(counter, last: true), plaintext: buf, aad: [])
        Primitives.wipe(&buf)
        buf = []
        return out
    }
}

/// Streaming decryption: every buffer `update` returns is verified plaintext.
///
/// The §7.2 structural errors that depend on the total length (a final segment under 16 bytes,
/// an empty final chunk after a full one) only show at `finish`, so for input that is both
/// tampered early and structurally broken at the end a stream reports `decrypt_failed` where
/// `Blobs.decrypt` reports `malformed`.
public final class RVB1Decryptor {
    private let ik: [UInt8]
    private let info: [UInt8]
    private var key: SymmetricKey?
    private var buf = [UInt8]()
    private var counter: UInt64 = 0
    private var failed: CryptoError?

    public init(ik: [UInt8], ref: BlobRef) throws {
        info = try Blobs.info(ref)
        try Blobs.checkIk(ik)
        self.ik = ik
    }

    private func poison(_ e: CryptoError) -> CryptoError {
        failed = e
        return e
    }

    public func update(_ data: [UInt8]) throws -> [UInt8] {
        if let e = failed { throw e }
        buf += data
        var out = [UInt8]()
        if key == nil {
            if buf.count >= 4 && Array(buf[0..<4]) != RVB1_MAGIC { throw poison(fail(.malformed, "not an RVB1 blob")) }
            if buf.count < RVB1_HEADER_LEN { return out }
            do { key = try Blobs.key(ik, buf[4..<RVB1_HEADER_LEN], info) } catch let e as CryptoError { throw poison(e) }
            buf.removeFirst(RVB1_HEADER_LEN)
        }
        // Only a segment followed by at least one more byte is known not to be the last.
        var offset = 0
        while buf.count - offset > SEGMENT {
            do {
                out += try Primitives.gcmDecrypt(key!, nonce: Blobs.nonce(counter, last: false),
                                                 ctAndTag: buf[offset..<offset + SEGMENT], aad: [])
            } catch let e as CryptoError { throw poison(e) }
            offset += SEGMENT
            counter += 1
        }
        if offset > 0 { buf.removeFirst(offset) }
        return out
    }

    /// Verifies and returns the final chunk; fails if the input ended without one. Once.
    public func finish() throws -> [UInt8] {
        if let e = failed { throw e }
        failed = fail(.invalidArgument, "the decryptor is finished")
        guard let k = key else { throw fail(.malformed, buf.count >= 4 ? "RVB1 blob too short" : "not an RVB1 blob") }
        if counter == 0 && buf.count < TAG_LEN { throw fail(.malformed, "RVB1 blob too short") }
        if buf.count < TAG_LEN { throw fail(.malformed, "final chunk shorter than a tag") }
        if counter > 0 && buf.count == TAG_LEN { throw fail(.malformed, "empty final chunk after a full one") }
        return try Primitives.gcmDecrypt(k, nonce: Blobs.nonce(counter, last: true), ctAndTag: buf[...], aad: [])
    }
}
