// The keyset (SPEC.md §5): the only key material the server stores. Format 1 keeps each unlock
// method's parameters under `unlock.<method>` and each vault key's wraps under
// `wrapped.<method>`. Readers ignore unknown methods and fields; writers refuse a keyset with an
// unlock method or wrap they don't implement (`unknown_unlock_method`) and carry unknown
// top-level fields over unchanged.
import Foundation

public let KEYSET_FORMAT: Int64 = 1
public let METHOD_2SKD = "2skd"
public let MAX_KID = 0xffff
public let WRAPPED_LEN = NONCE_LEN + KEY_LEN + TAG_LEN  // 60

public enum KeysetState: String, Sendable {
    case plaintext, migrating, encrypted
}

/// One validated `vaultKeys[]` entry.
public struct VaultKeyEntry: Equatable, Sendable {
    public let kid: UInt16
    public let createdAt: String
    public let retired: Bool
    /// base64-decoded `wrapped.2skd` (not secret).
    public let wrapped2skd: [UInt8]
}

/// A keyset that passed SPEC.md §5.3. `json` is the exact object it came from (or that a writer
/// produced), unknown fields included.
public struct Keyset: Equatable, Sendable {
    public let json: JSONValue
    public let accountId: String
    public let iterations: Int
    public let salt: [UInt8]
    public let vaultKeys: [VaultKeyEntry]
    public let activeKid: UInt16
    public let state: KeysetState
    public let minClient: Int64
    public let revision: Int64

    public var retiredKids: [UInt16] { vaultKeys.filter(\.retired).map(\.kid) }
    public var jsonString: String { json.jsonString }
}

/// Unlocked vault keys by kid. Never prints key bytes; keys are zeroed on deinit (best effort:
/// Swift may have copied them). Also remembers retired item keys by fingerprint (§5.7.1).
public final class Vault: CustomStringConvertible, CustomReflectable, @unchecked Sendable {
    public let accountId: String
    public let activeKid: UInt16
    private var keys: [UInt16: [UInt8]]
    private let retired: Set<UInt16>
    private var retiredItemKeys = Set<String>()
    private let lock = NSLock()

    /// Rebuild a vault from raw vault keys (e.g. read back from the Keychain, plan D4).
    public init(accountId: String, activeKid: UInt16, rawKeys: [UInt16: [UInt8]], retired: [UInt16] = []) throws {
        for (kid, k) in rawKeys {
            guard kid != 0, k.count == KEY_LEN else { throw fail(.invalidArgument, "kid or key length") }
        }
        guard rawKeys[activeKid] != nil else { throw fail(.invalidArgument, "active kid missing") }
        guard !retired.contains(activeKid) else { throw fail(.invalidArgument, "the active kid cannot be retired") }
        self.accountId = accountId
        self.activeKid = activeKid
        self.keys = rawKeys
        self.retired = Set(retired)
    }

    deinit {
        for kid in keys.keys { Primitives.wipe(&keys[kid]!) }
    }

    public var kids: [UInt16] { keys.keys.sorted() }
    public func isRetired(_ kid: UInt16) -> Bool { retired.contains(kid) }
    public var retiredKids: [UInt16] { retired.sorted() }
    public func holds(_ kid: UInt16) -> Bool { keys[kid] != nil }

    /// The raw key of `kid`, for the Keychain (D4). `unknown_kid` if absent.
    public func key(_ kid: UInt16) throws -> [UInt8] {
        guard let k = keys[kid] else { throw fail(.unknownKid, "kid \(kid)") }
        return k
    }

    /// §5.7.1: an item key (by fingerprint) that must never seal again.
    public func markRetiredItemKey(_ fingerprint: String) {
        lock.lock(); defer { lock.unlock() }
        retiredItemKeys.insert(fingerprint)
    }

    public func isRetiredItemKey(_ fingerprint: String) -> Bool {
        lock.lock(); defer { lock.unlock() }
        return retiredItemKeys.contains(fingerprint)
    }

    public var description: String { "Vault(accountId: \(accountId), activeKid: \(activeKid), kids: \(kids), keys: [redacted])" }
    public var customMirror: Mirror { Mirror(self, children: ["accountId": accountId, "activeKid": activeKid, "kids": kids]) }
}

/// What a device persists about the keysets it has accepted (SPEC.md §5.8). `retiredKids` is
/// sticky: a kid once seen retired (or dropped while this device held its key) stays retired
/// whatever a later, unauthenticated keyset says. Kept sorted and without duplicates.
public struct KeysetProgress: Equatable, Sendable {
    public var highestActiveKid: UInt16
    public var sawEncrypted: Bool
    public var retiredKids: [UInt16]
    public init(highestActiveKid: UInt16, sawEncrypted: Bool, retiredKids: [UInt16] = []) {
        self.highestActiveKid = highestActiveKid
        self.sawEncrypted = sawEncrypted
        self.retiredKids = Array(Set(retiredKids)).sorted()
    }
    public static let none = KeysetProgress(highestActiveKid: 0, sawEncrypted: false)
}

/// The outcome of `Rekey.verifyComplete` that `Keysets.dropRetiredKeys` requires.
public struct RekeyCompletion: Equatable, Sendable {
    public let rekeyKid: UInt16
    public let complete: Bool
    public let problems: [String]
    public init(rekeyKid: UInt16, complete: Bool, problems: [String]) {
        self.rekeyKid = rekeyKid
        self.complete = complete
        self.problems = problems
    }
}

/// Options for the keyset writers. Every optional defaults to fresh randomness / now; the fixed
/// values exist for the vectors only (SPEC.md §10).
public struct WriteOptions {
    public var progress: KeysetProgress = .none
    public var state: KeysetState? = nil
    public var createdAt: String? = nil
    public var iterations: Int? = nil
    public var salt: [UInt8]? = nil
    public var vaultKey: [UInt8]? = nil
    public var nonce: [UInt8]? = nil
    public var rewrapNonces: [[UInt8]] = []
    public init() {}
}

/// A writer's result: the new keyset plus the vault it unlocks.
public struct KeysetWrite {
    public let keyset: Keyset
    public let vault: Vault
}

public enum Keysets {
    static func bad(_ what: String) -> CryptoError { fail(.badKeyset, what) }

    static func kidOf(_ v: JSONValue?) -> UInt16? {
        guard let i = v?.intValue, i >= 1, i <= Int64(MAX_KID) else { return nil }
        return UInt16(i)
    }

    static func b64(_ v: JSONValue?, _ len: Int, _ what: String) throws -> [UInt8] {
        guard let s = v?.stringValue else { throw bad(what) }
        let b = try Bytes.fromBase64(s, code: .badKeyset)
        guard b.count == len else { throw bad(what) }
        return b
    }

    /// Validate keyset JSON. Checks run in the order SPEC.md §5.3 lists, which decides the error.
    public static func parse(_ json: JSONValue) throws -> Keyset {
        guard case .object = json else { throw bad("not an object") }
        // 1. format
        guard let format = json["format"]?.intValue else { throw bad("format") }
        guard format == KEYSET_FORMAT else { throw fail(.unsupportedVersion, "keyset format \(format)") }
        // 2. accountId
        guard let accountId = json["accountId"]?.stringValue, SecretKeys.isAccountId(accountId) else { throw bad("accountId") }
        // 3. unlock.2skd.kdf, alg
        guard case .object = json["unlock"], case .object = json["unlock"]?[METHOD_2SKD],
              let kdf = json["unlock"]?[METHOD_2SKD]?["kdf"], case .object = kdf
        else { throw bad("unlock.2skd.kdf") }
        guard let alg = kdf["alg"]?.stringValue else { throw bad("kdf.alg") }
        guard alg == KDF_ALG else { throw fail(.unsupportedKdf, alg) }
        // 4. iterations
        guard let it = kdf["iterations"]?.intValue, it >= PBKDF2_MIN_ITERATIONS, it <= PBKDF2_MAX_ITERATIONS else {
            throw bad("kdf.iterations out of range")
        }
        // 5. salt
        let salt = try b64(kdf["salt"], KDF_SALT_LEN, "kdf.salt")
        // 6. vaultKeys
        guard let entries = json["vaultKeys"]?.arrayValue, !entries.isEmpty else { throw bad("vaultKeys") }
        var seen = Set<UInt16>()
        var vaultKeys = [VaultKeyEntry]()
        for e in entries {
            guard case .object = e, let kid = kidOf(e["kid"]), !seen.contains(kid) else { throw bad("vaultKeys[].kid") }
            seen.insert(kid)
            guard let createdAt = e["createdAt"]?.stringValue else { throw bad("vaultKeys[].createdAt") }
            var retired = false
            if let r = e["retired"] {
                guard let b = r.boolValue else { throw bad("vaultKeys[].retired") }
                retired = b
            }
            guard let w = e["wrapped"], case .object = w else { throw bad("vaultKeys[].wrapped") }
            let wrapped = try b64(w[METHOD_2SKD], WRAPPED_LEN, "vaultKeys[].wrapped.2skd")
            vaultKeys.append(VaultKeyEntry(kid: kid, createdAt: createdAt, retired: retired, wrapped2skd: wrapped))
        }
        // 7. activeKid
        guard let active = kidOf(json["activeKid"]), vaultKeys.contains(where: { $0.kid == active && !$0.retired }) else {
            throw bad("activeKid")
        }
        // 8. state, minClient, revision
        guard let st = json["state"]?.stringValue, let state = KeysetState(rawValue: st) else { throw bad("state") }
        guard let minClient = json["minClient"]?.intValue, minClient >= 1 else { throw bad("minClient") }
        guard let revision = json["revision"]?.intValue, revision >= 0 else { throw bad("revision") }
        return Keyset(json: json, accountId: accountId, iterations: Int(it), salt: salt, vaultKeys: vaultKeys,
                      activeKid: active, state: state, minClient: minClient, revision: revision)
    }

    /// Parse keyset JSON text; a syntax error is `bad_keyset`.
    public static func parse(_ text: String) throws -> Keyset {
        try parse(JSONValue.parse(text, code: .badKeyset))
    }

    /// AAD of a vault-key wrap: `raven keyset v1|<method>|<accountId>|<kid>`.
    static func aad(_ method: String, _ accountId: String, _ kid: UInt16) -> [UInt8] {
        Array("raven keyset v1|\(method)|\(accountId)|\(kid)".utf8)
    }

    // --- §5.8 rollback protection

    /// Refuse a keyset older than one this device already accepted (`keyset_rollback`).
    public static func checkProgress(_ ks: Keyset, _ seen: KeysetProgress) throws {
        if ks.activeKid < seen.highestActiveKid {
            throw fail(.keysetRollback, "activeKid \(ks.activeKid) < \(seen.highestActiveKid)")
        }
        if seen.sawEncrypted && ks.state != .encrypted {
            throw fail(.keysetRollback, "state \(ks.state.rawValue) after encrypted")
        }
        if seen.retiredKids.contains(ks.activeKid) { throw fail(.keysetRollback, "activeKid \(ks.activeKid) was retired") }
    }

    static func verified(_ ks: Keyset, _ vault: Vault) -> Bool { vault.accountId == ks.accountId && vault.holds(ks.activeKid) }

    /// The kids a device treats as retired: the keyset's flags plus every kid it has ever seen retired.
    public static func effectiveRetiredKids(_ ks: Keyset, _ seen: KeysetProgress) -> [UInt16] {
        Array(Set(ks.retiredKids).union(seen.retiredKids)).sorted()
    }

    /// The progress to persist after accepting `ks` (§5.8). Only a keyset `vault` verifies (this
    /// account's vault holding the key for `ks.activeKid`) is accepted at all; a verified keyset
    /// must also pass `checkProgress` (`keyset_rollback`). Retired kids are sticky: the keyset's
    /// flags plus held kids (vault ∪ `keychainKids`) it no longer lists join `retiredKids`. A key
    /// only in the Keychain never verifies a keyset.
    public static func advanceProgress(_ seen: KeysetProgress, _ ks: Keyset, _ vault: Vault, keychainKids: [UInt16] = []) throws -> KeysetProgress {
        guard verified(ks, vault) else { return seen }
        try checkProgress(ks, seen)
        let listed = Set(ks.vaultKeys.map(\.kid))
        let dropped = Set(vault.kids).union(keychainKids).filter { !listed.contains($0) }
        return KeysetProgress(highestActiveKid: max(seen.highestActiveKid, ks.activeKid),
                              sawEncrypted: seen.sawEncrypted || ks.state == .encrypted,
                              retiredKids: Array(Set(seen.retiredKids).union(ks.retiredKids).union(dropped)))
    }

    /// §5.8: vault keys to delete from the Keychain after accepting `ks` (pass the progress AFTER
    /// `advanceProgress`): every held kid (vault ∪ `keychainKids`) that is retired (flag or sticky)
    /// or no longer listed. Nothing for a keyset `vault` can't verify.
    public static func kidsToForget(_ ks: Keyset, _ seen: KeysetProgress, _ vault: Vault, keychainKids: [UInt16] = []) -> [UInt16] {
        guard verified(ks, vault) else { return [] }
        let listed = Set(ks.vaultKeys.map(\.kid))
        let retired = Set(effectiveRetiredKids(ks, seen))
        return Set(vault.kids).union(keychainKids).filter { retired.contains($0) || !listed.contains($0) }.sorted()
    }

    // --- unlock

    static func unwrapAll(_ ks: Keyset, _ auk: [UInt8], retired: [UInt16]) throws -> Vault {
        var raw = [UInt16: [UInt8]]()
        for e in ks.vaultKeys {
            let vk: [UInt8]
            do {
                vk = try Primitives.open(auk, e.wrapped2skd[...], aad: aad(METHOD_2SKD, ks.accountId, e.kid))
            } catch let err as CryptoError where err.code == .decryptFailed {
                throw fail(.unlockFailed, "password or Secret Key is wrong")
            }
            guard vk.count == KEY_LEN else { throw bad("vault key length") }
            raw[e.kid] = vk
        }
        return try Vault(accountId: ks.accountId, activeKid: ks.activeKid, rawKeys: raw, retired: retired)
    }

    /// Password + Secret Key → vault (SPEC.md §5.4). Pass the device's persisted progress (§5.8).
    public static func unlock(_ json: JSONValue, password: String, secretKey: SecretKey, progress: KeysetProgress = .none) throws -> Vault {
        try unlockParsed(parse(json), password, secretKey, progress)
    }

    static func unlockParsed(_ ks: Keyset, _ password: String, _ sk: SecretKey, _ progress: KeysetProgress) throws -> Vault {
        try checkProgress(ks, progress)
        guard sk.accountId == ks.accountId else { throw fail(.wrongAccount, "this Secret Key belongs to another account") }
        var auk = try KDF.deriveAuk(password: password, secretKey: sk, salt: ks.salt, iterations: ks.iterations)
        defer { Primitives.wipe(&auk) }
        return try unwrapAll(ks, auk, retired: effectiveRetiredKids(ks, progress))
    }

    // --- writers

    /// §5.5: a writer refuses a keyset that carries an unlock method (or wrap) it doesn't implement.
    public static func assertWritable(_ ks: Keyset) throws {
        if let m = ks.json["unlock"]?.objectValue?.first(where: { $0.0 != METHOD_2SKD }) {
            throw fail(.unknownUnlockMethod, m.0)
        }
        for e in ks.json["vaultKeys"]?.arrayValue ?? [] {
            if let m = e["wrapped"]?.objectValue?.first(where: { $0.0 != METHOD_2SKD }) {
                throw fail(.unknownUnlockMethod, m.0)
            }
        }
    }

    /// §5.5: kids only grow. 65535 used (any key, retired or not) → `kid_exhausted`.
    static func nextKid(_ ks: Keyset) throws -> UInt16 {
        let kid = Int(ks.vaultKeys.map(\.kid).max() ?? 0) + 1
        guard kid <= MAX_KID else { throw fail(.kidExhausted, "kid 65535 is used: no rotation or re-key is possible on this keyset") }
        return UInt16(kid)
    }

    static func wrap(_ auk: [UInt8], _ accountId: String, _ kid: UInt16, _ vk: [UInt8], _ nonce: [UInt8]) throws -> String {
        Bytes.toBase64(try Primitives.seal(auk, nonce: nonce, plaintext: vk, aad: aad(METHOD_2SKD, accountId, kid)))
    }

    static func kdfParams(_ iterations: Int, _ salt: [UInt8]) -> JSONValue {
        .object([(METHOD_2SKD, .object([("kdf", .object([
            ("alg", .string(KDF_ALG)), ("iterations", .int(Int64(iterations))), ("salt", .string(Bytes.toBase64(salt))),
        ]))]))])
    }

    static func entryJSON(_ kid: UInt16, _ createdAt: String, _ retired: Bool, _ wrapped: String) -> JSONValue {
        var m: [(String, JSONValue)] = [("kid", .int(Int64(kid))), ("createdAt", .string(createdAt))]
        if retired { m.append(("retired", .bool(true))) }
        m.append(("wrapped", .object([(METHOD_2SKD, .string(wrapped))])))
        return .object(m)
    }

    /// Now as JavaScript's `toISOString` (`2026-11-15T00:00:00.000Z`).
    static func nowISO8601() -> String {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        f.timeZone = TimeZone(identifier: "UTC")
        return f.string(from: Date())
    }

    static func randomOr(_ fixed: [UInt8]?, _ n: Int) throws -> [UInt8] {
        if let f = fixed {
            guard f.count == n else { throw fail(.invalidArgument, "fixed input must be \(n) bytes") }
            return f
        }
        return Primitives.randomBytes(n)
    }

    /// First-device setup: a new kdf salt and vault key `kid 1`.
    public static func create(password: String, secretKey sk: SecretKey, options o: WriteOptions = WriteOptions()) throws -> KeysetWrite {
        let salt = try randomOr(o.salt, KDF_SALT_LEN)
        let iterations = o.iterations ?? PBKDF2_ITERATIONS
        let vk = try randomOr(o.vaultKey, KEY_LEN)
        var auk = try KDF.deriveAuk(password: password, secretKey: sk, salt: salt, iterations: iterations)
        defer { Primitives.wipe(&auk) }
        let wrapped = try wrap(auk, sk.accountId, 1, vk, randomOr(o.nonce, NONCE_LEN))
        let json: JSONValue = .object([
            ("format", .int(KEYSET_FORMAT)),
            ("accountId", .string(sk.accountId)),
            ("unlock", kdfParams(iterations, salt)),
            ("vaultKeys", .array([entryJSON(1, o.createdAt ?? nowISO8601(), false, wrapped)])),
            ("activeKid", .int(1)),
            ("state", .string((o.state ?? .migrating).rawValue)),
            ("minClient", .int(1)),
            ("revision", .int(0)),
        ])
        return KeysetWrite(keyset: try parse(json), vault: try Vault(accountId: sk.accountId, activeKid: 1, rawKeys: [1: vk]))
    }

    static func rewrapAll(_ ks: Keyset, _ vault: Vault, _ newPassword: String, _ newSk: SecretKey, _ o: WriteOptions, retire: Bool)
        throws -> (auk: [UInt8], entries: [JSONValue], unlock: JSONValue) {
        guard newSk.accountId == ks.accountId else { throw fail(.invalidArgument, "a new Secret Key keeps the account id") }
        let salt = try randomOr(o.salt, KDF_SALT_LEN)
        let iterations = max(PBKDF2_ITERATIONS, ks.iterations)
        let auk = try KDF.deriveAuk(password: newPassword, secretKey: newSk, salt: salt, iterations: iterations)
        var entries = [JSONValue]()
        for (i, e) in ks.vaultKeys.enumerated() {
            let nonce = try randomOr(i < o.rewrapNonces.count ? o.rewrapNonces[i] : nil, NONCE_LEN)
            entries.append(entryJSON(e.kid, e.createdAt, retire || e.retired, try wrap(auk, ks.accountId, e.kid, vault.key(e.kid), nonce)))
        }
        return (auk, entries, kdfParams(iterations, salt))
    }

    /// Re-wrap every vault key under a new password and/or Secret Key (same account id) with a
    /// fresh kdf salt (SPEC.md §5.5). No item changes.
    public static func changeSecrets(_ json: JSONValue, password: String, secretKey: SecretKey, newPassword: String,
                                     newSecretKey: SecretKey, options o: WriteOptions = WriteOptions()) throws -> KeysetWrite {
        let ks = try parse(json)
        try assertWritable(ks)
        let vault = try unlockParsed(ks, password, secretKey, o.progress)
        var r = try rewrapAll(ks, vault, newPassword, newSecretKey, o, retire: false)
        defer { Primitives.wipe(&r.auk) }
        let out = ks.json.setting("unlock", r.unlock).setting("vaultKeys", .array(r.entries))
        return KeysetWrite(keyset: try parse(out), vault: vault)
    }

    static func addVaultKey(_ ks: Keyset, _ entries: [JSONValue], _ unlock: JSONValue, _ vault: Vault, _ auk: [UInt8],
                            _ o: WriteOptions) throws -> KeysetWrite {
        let kid = try nextKid(ks)
        let vk = try randomOr(o.vaultKey, KEY_LEN)
        let wrapped = try wrap(auk, ks.accountId, kid, vk, randomOr(o.nonce, NONCE_LEN))
        let out = ks.json.setting("unlock", unlock)
            .setting("vaultKeys", .array(entries + [entryJSON(kid, o.createdAt ?? nowISO8601(), false, wrapped)]))
            .setting("activeKid", .int(Int64(kid)))
        let keyset = try parse(out)
        var raw = [UInt16: [UInt8]]()
        for k in vault.kids { raw[k] = try vault.key(k) }
        raw[kid] = vk
        return KeysetWrite(keyset: keyset, vault: try Vault(accountId: ks.accountId, activeKid: kid, rawKeys: raw, retired: keyset.retiredKids))
    }

    /// Routine rotation (SPEC.md §5.5): add vault key `max(kid)+1` under the same AUK and make it
    /// active. This does NOT revoke a device that holds an old vault key; that is §5.7.
    public static func rotate(_ json: JSONValue, password: String, secretKey sk: SecretKey, options o: WriteOptions = WriteOptions()) throws -> KeysetWrite {
        let ks = try parse(json)
        try assertWritable(ks)
        _ = try nextKid(ks)
        try checkProgress(ks, o.progress)
        guard sk.accountId == ks.accountId else { throw fail(.wrongAccount, "this Secret Key belongs to another account") }
        var auk = try KDF.deriveAuk(password: password, secretKey: sk, salt: ks.salt, iterations: ks.iterations)
        defer { Primitives.wipe(&auk) }
        let vault = try unwrapAll(ks, auk, retired: effectiveRetiredKids(ks, o.progress))
        return try addVaultKey(ks, ks.json["vaultKeys"]!.arrayValue!, ks.json["unlock"]!, vault, auk, o)
    }

    /// "Lost a device", keyset step (SPEC.md §5.7.2): a new Secret Key (same account id) and
    /// password, a fresh kdf salt, every existing vault key re-wrapped and `retired`, and a new
    /// active vault key.
    public static func rekey(_ json: JSONValue, password: String, secretKey: SecretKey, newPassword: String,
                             newSecretKey: SecretKey, options o: WriteOptions = WriteOptions()) throws -> KeysetWrite {
        let ks = try parse(json)
        try assertWritable(ks)
        _ = try nextKid(ks)
        let vault = try unlockParsed(ks, password, secretKey, o.progress)
        var r = try rewrapAll(ks, vault, newPassword, newSecretKey, o, retire: true)
        defer { Primitives.wipe(&r.auk) }
        return try addVaultKey(ks, r.entries, r.unlock, vault, r.auk, o)
    }

    /// "Lost a device", final step (§5.7.4): remove every retired vault key, only with a complete
    /// report for THIS re-key; otherwise `rekey_incomplete`.
    public static func dropRetiredKeys(_ json: JSONValue, completion c: RekeyCompletion) throws -> Keyset {
        let ks = try parse(json)
        try assertWritable(ks)
        guard c.complete, c.problems.isEmpty, c.rekeyKid == ks.activeKid else {
            throw fail(.rekeyIncomplete, c.problems.isEmpty ? "completion report is for another re-key" : c.problems.prefix(3).joined(separator: "; "))
        }
        let kept = (ks.json["vaultKeys"]?.arrayValue ?? []).filter { $0["retired"]?.boolValue != true }
        return try parse(ks.json.setting("vaultKeys", .array(kept)))
    }
}
