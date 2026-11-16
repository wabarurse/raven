// The Secret Key (SPEC.md §3): 128 random bits plus the 6-character public account id,
// shown as R1-AAAAAA-DDDDDD-DDDDD-DDDDD-DDDDD-DDDDD-CCCCC.

public let CROCKFORD: [UInt8] = Array("0123456789ABCDEFGHJKMNPQRSTVWXYZ".utf8)
public let SECRET_KEY_VERSION = "R1"
public let SECRET_KEY_BYTES = 16
public let ACCOUNT_ID_LEN = 6
private let DATA_LEN = 26
private let CHECK_LEN = 5

/// A parsed Secret Key. `description`, `debugDescription` and mirrors never show the secret bits.
public struct SecretKey: Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    /// Public; also stored in the keyset.
    public let accountId: String
    /// The 128 secret bits.
    public let bytes: [UInt8]

    /// `accountId` must be 6 upper-case Crockford characters and `bytes` 16 bytes.
    public init(accountId: String, bytes: [UInt8]) throws {
        guard SecretKeys.isAccountId(accountId) else { throw fail(.invalidArgument, "account id") }
        guard bytes.count == SECRET_KEY_BYTES else { throw fail(.invalidArgument, "secret key must be 16 bytes") }
        self.accountId = accountId
        self.bytes = bytes
    }

    public var description: String { "SecretKey(accountId: \(accountId), bytes: [redacted])" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: ["accountId": accountId, "bytes": "[redacted]"]) }
}

public enum SecretKeys {
    static func index(_ c: UInt8) -> Int? { CROCKFORD.firstIndex(of: c) }

    public static func isAccountId(_ s: String) -> Bool {
        let u = Array(s.utf8)
        return u.count == ACCOUNT_ID_LEN && u.allSatisfy { index($0) != nil }
    }

    public static func generateAccountId() -> String {
        // 256 is a multiple of 32, so `byte & 31` is uniform.
        String(decoding: Primitives.randomBytes(ACCOUNT_ID_LEN).map { CROCKFORD[Int($0 & 31)] }, as: UTF8.self)
    }

    /// A new Secret Key. Pass `accountId` to keep the account's id (§5.5, §5.7).
    public static func generate(accountId: String? = nil) throws -> SecretKey {
        try SecretKey(accountId: accountId ?? generateAccountId(), bytes: Primitives.randomBytes(SECRET_KEY_BYTES))
    }

    /// Bytes → Crockford base32, big-endian bit order, zero-padded to a 5-bit boundary.
    public static func crockfordEncode(_ bytes: [UInt8]) -> String {
        var out = [UInt8]()
        var acc: UInt32 = 0
        var bits: UInt32 = 0
        for b in bytes {
            acc = (acc << 8) | UInt32(b)
            bits += 8
            while bits >= 5 {
                out.append(CROCKFORD[Int((acc >> (bits - 5)) & 31)])
                bits -= 5
            }
            acc &= (1 << bits) - 1
        }
        if bits > 0 { out.append(CROCKFORD[Int((acc << (5 - bits)) & 31)]) }
        return String(decoding: out, as: UTF8.self)
    }

    /// The first 25 bits of SHA-256("R1" ‖ account ‖ data) as 5 characters.
    static func checksum(_ accountId: String, _ data: [UInt8]) -> [UInt8] {
        let h = Primitives.sha256(Array(SECRET_KEY_VERSION.utf8) + Array(accountId.utf8) + data)
        let n = UInt32(h[0]) << 17 | UInt32(h[1]) << 9 | UInt32(h[2]) << 1 | UInt32(h[3]) >> 7
        return (0..<CHECK_LEN).map { i in CROCKFORD[Int((n >> UInt32((CHECK_LEN - 1 - i) * 5)) & 31)] }
    }

    /// R1-AAAAAA-DDDDDD-DDDDD-DDDDD-DDDDD-DDDDD-CCCCC (SPEC.md §3.2).
    public static func format(_ sk: SecretKey) -> String {
        let data = Array(crockfordEncode(sk.bytes).utf8)
        let t = data + checksum(sk.accountId, data)
        let cuts = [(0, 6), (6, 11), (11, 16), (16, 21), (21, 26), (26, 31)]
        let groups = cuts.map { String(decoding: t[$0.0..<$0.1], as: UTF8.self) }
        return ([SECRET_KEY_VERSION, sk.accountId] + groups).joined(separator: "-")
    }

    /// Normalise one input character (ASCII-only folding; O→0, I/L→1), or nil.
    static func canon(_ c: Unicode.Scalar) -> UInt8? {
        guard c.isASCII else { return nil }
        var u = UInt8(c.value)
        if u >= 0x61 && u <= 0x7a { u -= 32 }
        switch u {
        case UInt8(ascii: "O"): u = UInt8(ascii: "0")
        case UInt8(ascii: "I"), UInt8(ascii: "L"): u = UInt8(ascii: "1")
        default: break
        }
        return index(u) != nil ? u : nil
    }

    /// Parse what a person typed or a QR carried (SPEC.md §3.3).
    public static func parse(_ input: String) throws -> SecretKey {
        // Separators: '-' and the §1 White_Space set, nothing else (U+FEFF is not one).
        let compact = Array(input.unicodeScalars).filter { $0 != "-" && !Password.isWhiteSpace($0) }
        guard compact.count >= 2 else { throw fail(.badSecretKey, "too short") }
        let v0 = canon(compact[0]).map { Unicode.Scalar($0) } ?? compact[0]
        let v1 = compact[1]
        guard v0 == "R", v1.isASCII, (0x30...0x39).contains(v1.value) else { throw fail(.badSecretKey, "missing version") }
        guard v1 == "1" else { throw fail(.unsupportedVersion, "secret key version") }
        let rest = compact.dropFirst(2)
        guard rest.count == ACCOUNT_ID_LEN + DATA_LEN + CHECK_LEN else { throw fail(.badSecretKey, "wrong length") }
        var canonical = [UInt8]()
        for c in rest {
            guard let k = canon(c) else { throw fail(.badSecretKey, "character outside the alphabet") }
            canonical.append(k)
        }
        let accountId = String(decoding: canonical[0..<ACCOUNT_ID_LEN], as: UTF8.self)
        let data = Array(canonical[ACCOUNT_ID_LEN..<ACCOUNT_ID_LEN + DATA_LEN])
        let check = Array(canonical[(ACCOUNT_ID_LEN + DATA_LEN)...])
        // 26 characters = 130 bits; the last 2 are padding and must be zero.
        guard index(data[DATA_LEN - 1])! & 3 == 0 else { throw fail(.badSecretKey, "non-zero padding bits") }
        guard Primitives.constantTimeEqual(checksum(accountId, data), check) else { throw fail(.badSecretKey, "checksum") }
        var bytes = [UInt8](repeating: 0, count: SECRET_KEY_BYTES)
        var acc: UInt32 = 0
        var bits: UInt32 = 0
        var o = 0
        for c in data {
            acc = (acc << 5) | UInt32(index(c)!)
            bits += 5
            if bits >= 8 {
                if o < SECRET_KEY_BYTES {
                    bytes[o] = UInt8((acc >> (bits - 8)) & 255)
                    o += 1
                }
                bits -= 8
            }
            acc &= (1 << bits) - 1
        }
        return try SecretKey(accountId: accountId, bytes: bytes)
    }
}
