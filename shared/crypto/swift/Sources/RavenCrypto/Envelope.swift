// Field envelopes (SPEC.md §6): one string that replaces a plaintext field on the wire.
//   "rv1:" + base64url( 0x01 ‖ kid u16be ‖ wrappedIK[60] ‖ nonce[12] ‖ ct ‖ tag[16] )
//   wrappedIK = AES-256-GCM(VK[kid], IK, aad = "raven ik v1|<type>|<id>|<kid>")
//   ct        = AES-256-GCM(IK, utf8(plaintext), aad = "raven field v1|<type>|<id>|<field>|<kid>")
import Foundation

public let ENVELOPE_PREFIX = "rv1:"
public let ENVELOPE_VERSION: UInt8 = 0x01
private let WRAPPED_IK_LEN = NONCE_LEN + KEY_LEN + TAG_LEN  // 60
private let HEADER_LEN = 1 + 2 + WRAPPED_IK_LEN + NONCE_LEN  // 75
/// 91 bytes → 122 base64url characters.
public let MIN_ENVELOPE_BYTES = HEADER_LEN + TAG_LEN

public enum ItemType: String, Sendable {
    case note, file, hnote

    /// An unknown type is `invalid_argument` (§6.2).
    public static func parse(_ s: String) throws -> ItemType {
        guard let t = ItemType(rawValue: s) else { throw fail(.invalidArgument, "item type") }
        return t
    }

    /// The fields each type carries (SPEC.md §6.2).
    public var fields: [Field] {
        switch self {
        case .note: return [.title, .content]
        case .file: return [.meta]
        case .hnote: return [.title]
        }
    }
}

public enum Field: String, Sendable, Comparable {
    case title, content, meta

    public static func parse(_ s: String) throws -> Field {
        guard let f = Field(rawValue: s) else { throw fail(.invalidArgument, "field") }
        return f
    }

    public static func < (a: Field, b: Field) -> Bool { a.rawValue < b.rawValue }
}

/// An item key (32 bytes). Never printed.
public struct ItemKey: Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public let bytes: [UInt8]
    public init(_ bytes: [UInt8]) throws {
        guard bytes.count == KEY_LEN else { throw fail(.invalidArgument, "item key must be 32 bytes") }
        self.bytes = bytes
    }
    public var description: String { "ItemKey([redacted])" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: [:]) }
    public static func == (a: ItemKey, b: ItemKey) -> Bool { Primitives.constantTimeEqual(a.bytes, b.bytes) }
}

public enum FieldClass: String, Sendable {
    case envelope, plaintext
}

/// An unwrapped item key.
public struct OpenedItemKey: CustomStringConvertible {
    public let ik: ItemKey
    public let kid: UInt16
    /// The envelope is under a retired kid (or the key was replaced by a re-key): the vault now
    /// remembers the key as retired and `sealField` refuses it (§5.7.1).
    public let mustRekey: Bool
    public var description: String { "OpenedItemKey(kid: \(kid), mustRekey: \(mustRekey))" }
}

/// One opened field.
public struct OpenedField: CustomStringConvertible, CustomReflectable {
    public let plaintext: String
    public let ik: ItemKey
    public let kid: UInt16
    public let mustRekey: Bool
    public var description: String { "OpenedField(kid: \(kid), mustRekey: \(mustRekey), plaintext: [redacted])" }
    public var customMirror: Mirror { Mirror(self, children: ["kid": kid, "mustRekey": mustRekey]) }
}

/// The result of `Envelopes.readField`.
public struct ReadField: Equatable {
    public let plaintext: String
    /// Whether the wire value was an envelope (false: legacy plaintext the migrator still has to encrypt).
    public let encrypted: Bool
}

/// Fixed nonces for one field (test vectors only; internal).
struct FieldNonces: Sendable {
    let field: Field
    let ikNonce: [UInt8]
    let nonce: [UInt8]
    init(field: Field, ikNonce: [UInt8], nonce: [UInt8]) {
        self.field = field
        self.ikNonce = ikNonce
        self.nonce = nonce
    }
}

/// The result of `Envelopes.rekeyItem`.
public struct RekeyedItem: CustomStringConvertible {
    public let oldIk: ItemKey
    public let newIk: ItemKey
    /// The re-sealed fields, in input order.
    public let envelopes: [(Field, String)]
    public var description: String { "RekeyedItem(fields: \(envelopes.map(\.0.rawValue)), keys: [redacted])" }
}

/// The plaintext of a `file` `meta` field (SPEC.md §6.3).
public struct FileMeta: Equatable, Sendable {
    public let name: String
    public let mime: String
    public let ext: String
    public init(name: String, mime: String, ext: String) {
        self.name = name
        self.mime = mime
        self.ext = ext
    }
}

public enum Envelopes {
    /// Ids are ASCII-lower-cased, then must match `^[a-z0-9_-]{1,128}$` (SPEC.md §6.5).
    public static func canonicalId(_ id: String) throws -> String {
        var out = [UInt8]()
        for b in id.utf8 {
            let c = (b >= 0x41 && b <= 0x5a) ? b + 32 : b
            guard (c >= 0x61 && c <= 0x7a) || (c >= 0x30 && c <= 0x39) || c == 0x5f || c == 0x2d else {
                throw fail(.invalidArgument, "item id must match [a-z0-9_-]{1,128}")
            }
            out.append(c)
        }
        guard (1...128).contains(out.count) else { throw fail(.invalidArgument, "item id must match [a-z0-9_-]{1,128}") }
        return String(decoding: out, as: UTF8.self)
    }

    static func checkItem(_ t: ItemType, _ id: String, _ field: Field?) throws -> String {
        if let f = field, !t.fields.contains(f) { throw fail(.invalidArgument, "\(t.rawValue) has no field \(f.rawValue)") }
        return try canonicalId(id)
    }

    static func ikAad(_ t: ItemType, _ id: String, _ kid: UInt16) -> [UInt8] {
        Array("raven ik v1|\(t.rawValue)|\(id)|\(kid)".utf8)
    }

    static func fieldAad(_ t: ItemType, _ id: String, _ f: Field, _ kid: UInt16) -> [UInt8] {
        Array("raven field v1|\(t.rawValue)|\(id)|\(f.rawValue)|\(kid)".utf8)
    }

    /// Detection (SPEC.md §6.4): a value IS an envelope iff its bytes start with `rv1:`.
    public static func isEnvelope(_ s: String) -> Bool { s.utf8.starts(with: ENVELOPE_PREFIX.utf8) }

    /// How to treat a wire value of an encrypted field (§6.4). `strict` is the device's persisted
    /// `sawEncrypted` (§5.8): once set, a non-envelope is `plaintext_rejected`.
    public static func classify(_ value: String, strict: Bool) throws -> FieldClass {
        if isEnvelope(value) { return .envelope }
        if strict { throw fail(.plaintextRejected, "a non-envelope value in an encrypted field") }
        return .plaintext
    }

    /// A new random item key.
    public static func newItemKey() -> ItemKey { try! ItemKey(Primitives.randomBytes(KEY_LEN)) }

    /// SPEC.md §5.7.1: hex SHA-256("raven ik fp v1|" ‖ IK).
    public static func fingerprint(_ ik: [UInt8]) -> String {
        Bytes.toHex(Primitives.sha256(Array("raven ik fp v1|".utf8) + ik))
    }

    struct Parsed {
        let kid: UInt16
        let raw: [UInt8]
        var wrappedIk: ArraySlice<UInt8> { raw[3..<3 + WRAPPED_IK_LEN] }
        var body: ArraySlice<UInt8> { raw[(3 + WRAPPED_IK_LEN)...] }
    }

    /// §6.6 steps 1–3.
    static func parse(_ envelope: String) throws -> Parsed {
        guard isEnvelope(envelope) else { throw fail(.malformed, "not an rv1 envelope") }
        let raw = try Bytes.fromBase64URL(String(decoding: Array(envelope.utf8.dropFirst(4)), as: UTF8.self), code: .malformed)
        guard !raw.isEmpty else { throw fail(.malformed, "empty") }
        guard raw[0] == ENVELOPE_VERSION else { throw fail(.unsupportedVersion, "envelope version \(raw[0])") }
        guard raw.count >= MIN_ENVELOPE_BYTES else { throw fail(.malformed, "envelope too short") }
        let kid = UInt16(raw[1]) << 8 | UInt16(raw[2])
        guard kid != 0 else { throw fail(.malformed, "kid 0") }
        return Parsed(kid: kid, raw: raw)
    }

    /// The kid an envelope was sealed under, without decrypting.
    public static func kid(_ envelope: String) throws -> UInt16 { try parse(envelope).kid }

    /// Encrypt one field of one item under its item key, always under the vault's active kid with
    /// fresh nonces. Refusals, in order (§6.1): `unknown_kid`, `retired_kid`, `retired_item_key`.
    public static func seal(_ vault: Vault, _ t: ItemType, id: String, field: Field, plaintext: String, ik: [UInt8]) throws -> String {
        try sealFixed(vault, t, id: id, field: field, plaintext: plaintext, ik: ik, kid: nil, ikNonce: nil, nonce: nil)
    }

    /// `seal` with an explicit kid and fixed nonces. Internal: the test vectors reach it through
    /// `@testable import`; apps can't fix a nonce or pick a non-active kid.
    static func sealFixed(_ vault: Vault, _ t: ItemType, id: String, field: Field, plaintext: String, ik: [UInt8],
                          kid kidOpt: Int?, ikNonce: [UInt8]?, nonce: [UInt8]?) throws -> String {
        let cid = try checkItem(t, id, field)
        guard ik.count == KEY_LEN else { throw fail(.invalidArgument, "item key must be 32 bytes") }
        let k = kidOpt ?? Int(vault.activeKid)
        guard k >= 1, k <= MAX_KID else { throw fail(.invalidArgument, "kid") }
        let kid = UInt16(k)
        let vk = try vault.key(kid)
        if vault.isRetired(kid) { throw fail(.retiredKid, "kid \(kid) was retired by \"lost a device\"") }
        if vault.isRetiredItemKey(fingerprint(ik)) {
            throw fail(.retiredItemKey, "this item key predates a lost-device re-key; use rekeyItem")
        }
        let wrapped = try Primitives.seal(vk, nonce: Keysets.randomOr(ikNonce, NONCE_LEN), plaintext: ik, aad: ikAad(t, cid, kid))
        let body = try Primitives.seal(ik, nonce: Keysets.randomOr(nonce, NONCE_LEN), plaintext: Array(plaintext.utf8),
                                       aad: fieldAad(t, cid, field, kid))
        return ENVELOPE_PREFIX + Bytes.toBase64URL([ENVELOPE_VERSION, UInt8(kid >> 8), UInt8(kid & 255)] + wrapped + body)
    }

    static func unwrapIk(_ vault: Vault, _ t: ItemType, _ id: String, _ p: Parsed) throws -> (ItemKey, Bool) {
        let ik = try Primitives.open(try vault.key(p.kid), p.wrappedIk, aad: ikAad(t, id, p.kid))
        guard ik.count == KEY_LEN else { throw fail(.malformed, "item key length") }
        let fp = fingerprint(ik)
        if vault.isRetired(p.kid) { vault.markRetiredItemKey(fp) }
        return (try ItemKey(ik), vault.isRetiredItemKey(fp))
    }

    /// Unwrap only the item key (blobs, share links).
    public static func openItemKey(_ vault: Vault, _ t: ItemType, id: String, envelope: String) throws -> OpenedItemKey {
        let cid = try checkItem(t, id, nil)
        let p = try parse(envelope)
        let (ik, must) = try unwrapIk(vault, t, cid, p)
        return OpenedItemKey(ik: ik, kid: p.kid, mustRekey: must)
    }

    /// Decrypt one field (SPEC.md §6.6). Callers show "can't decrypt" on failure and never treat
    /// the string as plaintext.
    public static func open(_ vault: Vault, _ t: ItemType, id: String, field: Field, envelope: String) throws -> OpenedField {
        let cid = try checkItem(t, id, field)
        let p = try parse(envelope)
        let (ik, must) = try unwrapIk(vault, t, cid, p)
        let pt = try Primitives.open(ik.bytes, p.body, aad: fieldAad(t, cid, field, p.kid))
        return OpenedField(plaintext: try Bytes.fromUTF8(pt), ik: ik, kid: p.kid, mustRekey: must)
    }

    /// Read an encrypted field from the wire (§6.4): opens envelopes, passes legacy plaintext
    /// through only while not `strict`.
    public static func readField(_ vault: Vault, _ t: ItemType, id: String, field: Field, value: String, strict: Bool) throws -> ReadField {
        switch try classify(value, strict: strict) {
        case .plaintext: return ReadField(plaintext: value, encrypted: false)
        case .envelope: return ReadField(plaintext: try open(vault, t, id: id, field: field, envelope: value).plaintext, encrypted: true)
        }
    }

    /// "Lost a device", item step (SPEC.md §5.7): open every field, require one item key
    /// (`item_key_mismatch`), seal them all under the active kid with a NEW item key, and
    /// remember the old key as retired.
    public static func rekeyItem(_ vault: Vault, _ t: ItemType, id: String, envelopes: [(Field, String)]) throws -> RekeyedItem {
        try rekeyItemFixed(vault, t, id: id, envelopes: envelopes, newIk: nil, nonces: [])
    }

    /// `rekeyItem` with a fixed new item key and nonces (test vectors only, internal).
    static func rekeyItemFixed(_ vault: Vault, _ t: ItemType, id: String, envelopes: [(Field, String)],
                               newIk: [UInt8]?, nonces: [FieldNonces]) throws -> RekeyedItem {
        guard !envelopes.isEmpty else { throw fail(.invalidArgument, "no fields to re-key") }
        var oldIk: ItemKey?
        var opened = [(Field, String)]()
        for (field, env) in envelopes {
            let r = try open(vault, t, id: id, field: field, envelope: env)
            if let o = oldIk, o != r.ik { throw fail(.itemKeyMismatch, "\(t.rawValue) \(id): fields carry different item keys") }
            if oldIk == nil { oldIk = r.ik }
            opened.append((field, r.plaintext))
        }
        let new = try ItemKey(Keysets.randomOr(newIk, KEY_LEN))
        guard new != oldIk! else { throw fail(.invalidArgument, "the new item key must differ from the old one") }
        vault.markRetiredItemKey(fingerprint(oldIk!.bytes))
        var out = [(Field, String)]()
        for (field, plaintext) in opened {
            let n = nonces.first { $0.field == field }
            out.append((field, try sealFixed(vault, t, id: id, field: field, plaintext: plaintext, ik: new.bytes, kid: nil, ikNonce: n?.ikNonce, nonce: n?.nonce)))
        }
        return RekeyedItem(oldIk: oldIk!, newIk: new, envelopes: out)
    }

    /// `{"name":…,"mime":…,"ext":…}` in that order, with `JSON.stringify` escaping.
    public static func encodeFileMeta(_ m: FileMeta) -> String {
        "{\"name\":\(Bytes.jsonQuote(m.name)),\"mime\":\(Bytes.jsonQuote(m.mime)),\"ext\":\(Bytes.jsonQuote(m.ext))}"
    }

    /// Any member order; extra members ignored; `malformed` unless name, mime and ext are strings.
    public static func decodeFileMeta(_ s: String) throws -> FileMeta {
        let v = try JSONValue.parse(s, code: .malformed)
        guard let name = v["name"]?.stringValue, let mime = v["mime"]?.stringValue, let ext = v["ext"]?.stringValue else {
            throw fail(.malformed, "file meta needs string name, mime, ext")
        }
        return FileMeta(name: name, mime: mime, ext: ext)
    }
}
