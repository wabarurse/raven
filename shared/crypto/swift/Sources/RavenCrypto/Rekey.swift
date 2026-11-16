// "Lost a device" item and blob steps as a resumable ledger (SPEC.md §5.7.3–§5.7.4); the port of
// shared/notesEngine/src/crypto/rekey.ts. The ledger holds only ciphertext and item-key
// fingerprints, never a raw key, and `RekeyLedger.json` writes the TypeScript ledger's shape, so
// any port can resume it. Persist the ledger after every call that changes it, before the network
// step that follows.
//   item: pending ──prepareItem──▶ sealed ──(push ok)──▶ pushed ──blobs confirmed──▶ done  (or gone)
//   blob: pending ──blobStep (upload)──▶ uploaded ──confirmBlob──▶ confirmed

public enum ItemState: String, Sendable {
    /// `gone`: the row no longer exists on the server at all. A trashed item is NOT gone.
    case pending, sealed, pushed, done, gone
}

public enum BlobState: String, Sendable {
    case pending, uploaded, confirmed
}

public struct BlobJob: Equatable, Sendable {
    public var ref: BlobRef
    public var state: BlobState
}

/// An item's fields as (field, envelope), in order.
public typealias FieldEnvelopes = [(Field, String)]

public struct ItemJob {
    public var type: ItemType
    /// Canonical (lower-case) id.
    public var id: String
    public var state: ItemState
    /// Every envelope set that ever carried a key this item's blobs may still be under.
    public var keySources: [FieldEnvelopes]
    /// The re-sealed fields under the new item key: the durable copy of that key.
    public var newEnvelopes: FieldEnvelopes?
    /// Every item key this item had before (fingerprints): never valid again.
    public var oldIkFps: [String]
    public var newIkFp: String?
    public var blobs: [BlobJob]
}

/// Built only by `Rekey.begin` or `RekeyLedger.parse`, and changed only by the step functions.
public struct RekeyLedger {
    public private(set) var rekeyKid: UInt16
    public private(set) var retiredKids: [UInt16]
    /// §5.7.4: declared empty at `begin` (empty snapshot, empty local store, the owner's
    /// confirmation). An item-less ledger is complete only with it.
    public private(set) var declaredEmpty: Bool
    /// By "<type>:<canonical id>".
    public internal(set) var items: [String: ItemJob]
}

/// One blob as the server lists it: its first `Blobs.keyCheckLength(length)` bytes and its length.
public struct ServerBlob {
    public let ref: BlobRef
    public let head: [UInt8]
    public let length: Int
    public init(ref: BlobRef, head: [UInt8], length: Int) {
        self.ref = ref
        self.head = head
        self.length = length
    }
}

/// One item of a full pull (trash included).
public struct ServerItem {
    public let type: ItemType
    public let id: String
    public let envelopes: FieldEnvelopes
    public let blobs: [ServerBlob]
    public init(type: ItemType, id: String, envelopes: FieldEnvelopes, blobs: [ServerBlob] = []) {
        self.type = type
        self.id = id
        self.envelopes = envelopes
        self.blobs = blobs
    }
}

public enum Rekey {
    static func key(_ t: ItemType, _ id: String) throws -> String { "\(t.rawValue):\(try Envelopes.canonicalId(id))" }

    static func jobKey(_ ledger: RekeyLedger, _ t: ItemType, _ id: String) throws -> String {
        let k = try key(t, id)
        guard ledger.items[k] != nil else { throw fail(.invalidArgument, "\(k) is not in the re-key ledger") }
        return k
    }

    /// Start the item phase right after `Keysets.rekey`. `snapshot` is every item on the server now
    /// (a full pull, trash included) with its blobs.
    ///
    /// `localItemCount` (items in this device's OWN local store, trash included) and
    /// `declareEmpty` (the owner's explicit "this vault is empty") are required (§5.9). Declaring
    /// empty with a non-empty snapshot or local store is `invalid_argument` (§5.7.4): a server that
    /// withholds items can empty the snapshot, not the local store or the owner's answer.
    public static func begin(_ keyset: Keyset, snapshot: [(ItemType, String, [BlobRef])], localItemCount: Int,
                             declareEmpty: Bool) throws -> RekeyLedger {
        try begin(rekeyKid: keyset.activeKid, retiredKids: keyset.retiredKids, snapshot: snapshot,
                  localItemCount: localItemCount, declareEmpty: declareEmpty)
    }

    /// `begin` from a bare kid and retired kids (test vectors only, internal).
    static func begin(rekeyKid: UInt16, retiredKids: [UInt16], snapshot: [(ItemType, String, [BlobRef])], localItemCount: Int,
                      declareEmpty: Bool) throws -> RekeyLedger {
        guard !retiredKids.isEmpty else { throw fail(.invalidArgument, "the keyset has no retired kids: run Keysets.rekey first") }
        guard localItemCount >= 0 else { throw fail(.invalidArgument, "localItemCount") }
        if declareEmpty && (!snapshot.isEmpty || localItemCount > 0) {
            throw fail(.invalidArgument, "only a vault with no items on the server and none on this device can be declared empty")
        }
        var items = [String: ItemJob]()
        for (t, id, blobs) in snapshot {
            items[try key(t, id)] = ItemJob(type: t, id: try Envelopes.canonicalId(id), state: .pending, keySources: [],
                                            newEnvelopes: nil, oldIkFps: [], newIkFp: nil,
                                            blobs: blobs.map { BlobJob(ref: $0, state: .pending) })
        }
        return RekeyLedger(rekeyKid: rekeyKid, retiredKids: retiredKids, declaredEmpty: declareEmpty, items: items)
    }

    /// After a restart: teach a fresh vault every old item key the ledger recorded.
    public static func restore(_ vault: Vault, _ ledger: RekeyLedger) {
        for j in ledger.items.values { for fp in j.oldIkFps { vault.markRetiredItemKey(fp) } }
    }

    static func fpOf(_ vault: Vault, _ t: ItemType, _ id: String, _ envelopes: FieldEnvelopes) throws -> (String, ItemKey, [UInt16]) {
        var first: ItemKey?
        var kids = [UInt16]()
        for (field, env) in envelopes {
            let r = try Envelopes.open(vault, t, id: id, field: field, envelope: env)
            if let f = first, f != r.ik { throw fail(.itemKeyMismatch, "\(t.rawValue):\(id): fields carry different item keys") }
            if first == nil { first = r.ik }
            kids.append(r.kid)
        }
        guard let f = first else { throw fail(.invalidArgument, "no fields") }
        return (Envelopes.fingerprint(f.bytes), f, kids)
    }

    static func firstIk(_ vault: Vault, _ t: ItemType, _ id: String, _ e: FieldEnvelopes) throws -> ItemKey {
        guard let (field, env) = e.first else { throw fail(.invalidArgument, "no fields") }
        return try Envelopes.open(vault, t, id: id, field: field, envelope: env).ik
    }

    static func newIk(_ vault: Vault, _ j: ItemJob) throws -> ItemKey {
        guard let e = j.newEnvelopes else { throw fail(.invalidArgument, "the item has no new fields yet") }
        return try firstIk(vault, j.type, j.id, e)
    }

    /// Step 3a: re-seal the item's current server fields under a fresh item key. Persist the
    /// ledger and write `newEnvelopes` to the local database BEFORE pushing them.
    @discardableResult
    public static func prepareItem(_ vault: Vault, _ ledger: inout RekeyLedger, _ t: ItemType, id: String, server: FieldEnvelopes) throws -> ItemJob {
        try prepareItemFixed(vault, &ledger, t, id: id, server: server, newIk: nil, nonces: [])
    }

    /// `prepareItem` with a fixed new key and nonces (test vectors only, internal).
    @discardableResult
    static func prepareItemFixed(_ vault: Vault, _ ledger: inout RekeyLedger, _ t: ItemType, id: String, server: FieldEnvelopes,
                                 newIk: [UInt8]?, nonces: [FieldNonces]) throws -> ItemJob {
        let k = try jobKey(ledger, t, id)
        var j = ledger.items[k]!
        guard j.state == .pending else { throw fail(.invalidArgument, "\(k) is already \(j.state.rawValue)") }
        let r = try Envelopes.rekeyItemFixed(vault, t, id: id, envelopes: server, newIk: newIk, nonces: nonces)
        let oldFp = Envelopes.fingerprint(r.oldIk.bytes)
        j.state = .sealed
        j.keySources.append(server)
        j.newEnvelopes = r.envelopes
        if !j.oldIkFps.contains(oldFp) { j.oldIkFps.append(oldFp) }
        j.newIkFp = Envelopes.fingerprint(r.newIk.bytes)
        for i in j.blobs.indices { j.blobs[i].state = .pending }
        ledger.items[k] = j
        return j
    }

    /// A finished item flagged by `verifyComplete`: back to `pending`; its last new key joins the
    /// retired list and its last new fields become a key source.
    @discardableResult
    public static func reopenItem(_ ledger: inout RekeyLedger, _ t: ItemType, id: String) throws -> ItemJob {
        let k = try jobKey(ledger, t, id)
        var j = ledger.items[k]!
        if let fp = j.newIkFp, !j.oldIkFps.contains(fp) { j.oldIkFps.append(fp) }
        if let e = j.newEnvelopes { j.keySources.append(e) }
        j.state = .pending
        ledger.items[k] = j
        return j
    }

    /// Step 3b: the server accepted `newEnvelopes`.
    @discardableResult
    public static func onFieldsPushed(_ ledger: inout RekeyLedger, _ t: ItemType, id: String) throws -> ItemJob {
        let k = try jobKey(ledger, t, id)
        guard ledger.items[k]!.state == .sealed else { throw fail(.invalidArgument, "\(k) is \(ledger.items[k]!.state.rawValue), not sealed") }
        ledger.items[k]!.state = .pushed
        return ledger.items[k]!
    }

    /// Step 3b, conflict or resume: if the server row already carries the job's new key the item is
    /// `pushed`; otherwise its text is sealed with the SAME new key. Persist, then push again.
    @discardableResult
    public static func onFieldsConflict(_ vault: Vault, _ ledger: inout RekeyLedger, _ t: ItemType, id: String,
                                        server: FieldEnvelopes) throws -> ItemJob {
        try onFieldsConflictFixed(vault, &ledger, t, id: id, server: server, nonces: [])
    }

    /// `onFieldsConflict` with fixed nonces (test vectors only, internal).
    @discardableResult
    static func onFieldsConflictFixed(_ vault: Vault, _ ledger: inout RekeyLedger, _ t: ItemType, id: String,
                                      server: FieldEnvelopes, nonces: [FieldNonces]) throws -> ItemJob {
        let k = try jobKey(ledger, t, id)
        var j = ledger.items[k]!
        guard j.state == .sealed || j.state == .pushed else { throw fail(.invalidArgument, "\(k) is \(j.state.rawValue)") }
        let (fp, _, _) = try fpOf(vault, t, id, server)
        if fp == j.newIkFp {
            j.state = .pushed
            j.newEnvelopes = server
            ledger.items[k] = j
            return j
        }
        let ik = try newIk(vault, j)
        var merged = j.newEnvelopes ?? []
        for (field, env) in server {
            let plaintext = try Envelopes.open(vault, t, id: id, field: field, envelope: env).plaintext
            let n = nonces.first { $0.field == field }
            let sealed = try Envelopes.sealFixed(vault, t, id: id, field: field, plaintext: plaintext, ik: ik.bytes, kid: nil, ikNonce: n?.ikNonce, nonce: n?.nonce)
            if let i = merged.firstIndex(where: { $0.0 == field }) { merged[i].1 = sealed } else { merged.append((field, sealed)) }
        }
        j.newEnvelopes = merged  // a field the server row didn't carry keeps its re-keyed value
        j.state = .sealed
        ledger.items[k] = j
        return j
    }

    static func blobIndex(_ j: ItemJob, _ ref: BlobRef) throws -> Int {
        let want = try Envelopes.canonicalId(ref.blobId)
        guard let i = j.blobs.firstIndex(where: { $0.ref.kind == ref.kind && (try? Envelopes.canonicalId($0.ref.blobId)) == want }) else {
            throw fail(.invalidArgument, "blob not in the ledger")
        }
        return i
    }

    /// Step 4, only once the item is `pushed`. Returns the bytes to upload, or nil when the server
    /// already has the blob under the new key. The upload MUST NOT overwrite the old ciphertext.
    public static func blobStep(_ vault: Vault, _ ledger: inout RekeyLedger, _ t: ItemType, id: String, ref: BlobRef,
                                serverBytes: [UInt8]) throws -> [UInt8]? {
        try blobStepFixed(vault, &ledger, t, id: id, ref: ref, serverBytes: serverBytes, salt: nil)
    }

    /// `blobStep` with a fixed salt (test vectors only, internal).
    static func blobStepFixed(_ vault: Vault, _ ledger: inout RekeyLedger, _ t: ItemType, id: String, ref: BlobRef,
                              serverBytes: [UInt8], salt: [UInt8]?) throws -> [UInt8]? {
        let k = try jobKey(ledger, t, id)
        let j = ledger.items[k]!
        guard j.state == .pushed else { throw fail(.invalidArgument, "\(k): push the re-keyed fields before its blobs (state \(j.state.rawValue))") }
        let bi = try blobIndex(j, ref)
        let ik = try newIk(vault, j)
        if (try? Blobs.decrypt(ik: ik.bytes, ref: ref, data: serverBytes)) != nil {
            ledger.items[k]!.blobs[bi].state = .uploaded
            return nil
        }
        for src in j.keySources.reversed() {
            let old = try firstIk(vault, t, id, src)
            guard let plain = try? Blobs.decrypt(ik: old.bytes, ref: ref, data: serverBytes) else { continue }
            let out = try Blobs.encryptFixed(vault, ik: ik.bytes, ref: ref, plaintext: plain, salt: salt)
            ledger.items[k]!.blobs[bi].state = .uploaded
            return out
        }
        throw fail(.decryptFailed, "\(k): the blob opens under none of the item's known keys")
    }

    /// Step 4, confirmation: `storedBytes` read back from the server open under the new key.
    @discardableResult
    public static func confirmBlob(_ vault: Vault, _ ledger: inout RekeyLedger, _ t: ItemType, id: String, ref: BlobRef,
                                   storedBytes: [UInt8]) throws -> ItemJob {
        let k = try jobKey(ledger, t, id)
        let bi = try blobIndex(ledger.items[k]!, ref)
        _ = try Blobs.decrypt(ik: try newIk(vault, ledger.items[k]!).bytes, ref: ref, data: storedBytes)
        ledger.items[k]!.blobs[bi].state = .confirmed
        if ledger.items[k]!.state == .pushed && ledger.items[k]!.blobs.allSatisfy({ $0.state == .confirmed }) { ledger.items[k]!.state = .done }
        return ledger.items[k]!
    }

    /// A blob the snapshot didn't list: track it, and send a finished item back to `pushed`.
    @discardableResult
    public static func trackBlob(_ ledger: inout RekeyLedger, _ t: ItemType, id: String, ref: BlobRef) throws -> ItemJob {
        let k = try jobKey(ledger, t, id)
        if let bi = try? blobIndex(ledger.items[k]!, ref) {
            ledger.items[k]!.blobs[bi].state = .pending
        } else {
            ledger.items[k]!.blobs.append(BlobJob(ref: ref, state: .pending))
        }
        if ledger.items[k]!.state == .done { ledger.items[k]!.state = .pushed }
        return ledger.items[k]!
    }

    public static func oldBlobDeletable(_ ledger: RekeyLedger, _ t: ItemType, id: String, ref: BlobRef) throws -> Bool {
        let j = ledger.items[try jobKey(ledger, t, id)]!
        return j.blobs[try blobIndex(j, ref)].state == .confirmed
    }

    /// An item with no blobs is done as soon as its fields are pushed.
    @discardableResult
    public static func finishItem(_ ledger: inout RekeyLedger, _ t: ItemType, id: String) throws -> ItemJob {
        let k = try jobKey(ledger, t, id)
        if ledger.items[k]!.state == .pushed && ledger.items[k]!.blobs.allSatisfy({ $0.state == .confirmed }) { ledger.items[k]!.state = .done }
        return ledger.items[k]!
    }

    /// The row no longer exists on the server at all. A trashed item must never be marked gone.
    @discardableResult
    public static func markGone(_ ledger: inout RekeyLedger, _ t: ItemType, id: String) throws -> ItemJob {
        let k = try jobKey(ledger, t, id)
        ledger.items[k]!.state = .gone
        return ledger.items[k]!
    }

    /// Step 5's check (§5.7.4) over a FULL fresh pull, trash included: about item keys, not kids.
    public static func verifyComplete(_ vault: Vault, _ ledger: RekeyLedger, serverItems: [ServerItem]) -> RekeyCompletion {
        var problems = [String]()
        // §5.7.4 fail closed: an empty snapshot proves nothing (a server can withhold everything)
        // unless the vault was declared empty at begin; a declared-empty vault must pull empty.
        if ledger.items.isEmpty && !ledger.declaredEmpty { problems.append("empty snapshot: the vault was not declared empty at begin") }
        if ledger.declaredEmpty && !serverItems.isEmpty {
            problems.append("declared empty, but the pull has \(serverItems.count) item(s): start the re-key again with a real snapshot")
        }
        let oldFps = Set(ledger.items.values.flatMap(\.oldIkFps))
        var seen = Set<String>()
        for it in serverItems {
            let k: String
            do { k = try key(it.type, it.id) } catch {
                problems.append("\(it.type.rawValue):\(it.id): \(error)")
                continue
            }
            seen.insert(k)
            let info: (String, ItemKey, [UInt16])
            do { info = try fpOf(vault, it.type, it.id, it.envelopes) } catch {
                problems.append("\(k): \(error)")
                continue
            }
            if info.2.contains(where: { ledger.retiredKids.contains($0) || vault.isRetired($0) }) { problems.append("\(k): still under a retired kid") }
            if let j = ledger.items[k] {
                if j.state != .done {
                    problems.append("\(k): \(j.state.rawValue)")
                } else if info.0 != j.newIkFp {
                    problems.append("\(k): item key is not the one the re-key wrote")
                }
            } else if oldFps.contains(info.0) {
                problems.append("\(k): uses an old item key")
            }
            for b in it.blobs {
                do { try Blobs.checkKey(ik: info.1.bytes, ref: b.ref, head: b.head, totalLength: b.length) } catch {
                    let bid = (try? Envelopes.canonicalId(b.ref.blobId)) ?? b.ref.blobId
                    problems.append("\(k): blob \(b.ref.kind.rawValue)/\(bid) does not open under the item's key (\(error))")
                }
            }
        }
        for (k, j) in ledger.items.sorted(by: { $0.key < $1.key }) where !seen.contains(k) && j.state != .gone {
            problems.append("\(k): missing from the pull")
        }
        return RekeyCompletion(rekeyKid: ledger.rekeyKid, complete: problems.isEmpty, problems: problems)
    }
}

// MARK: - JSON (the TypeScript ledger's shape)

extension RekeyLedger {
    static func envelopesJSON(_ e: FieldEnvelopes) -> JSONValue { .object(e.map { ($0.0.rawValue, .string($0.1)) }) }

    static func envelopes(_ v: JSONValue?) throws -> FieldEnvelopes {
        guard let o = v?.objectValue else { throw fail(.malformed, "ledger: envelopes") }
        return try o.map { (k, v) in
            guard let s = v.stringValue else { throw fail(.malformed, "ledger: envelope") }
            return (try Field.parse(k), s)
        }
    }

    /// {format: 1, rekeyKid, retiredKids, items: {"<type>:<id>": {type, id, state, keySources,
    /// newEnvelopes?, oldIkFps, newIkFp?, blobs: [{ref: {type, itemId, blobId, kind}, state}]}}}
    public var json: JSONValue {
        let items: [(String, JSONValue)] = self.items.sorted(by: { $0.key < $1.key }).map { (k, j) in
            var o: [(String, JSONValue)] = [
                ("type", .string(j.type.rawValue)), ("id", .string(j.id)), ("state", .string(j.state.rawValue)),
                ("keySources", .array(j.keySources.map(RekeyLedger.envelopesJSON))),
            ]
            if let e = j.newEnvelopes { o.append(("newEnvelopes", RekeyLedger.envelopesJSON(e))) }
            o.append(("oldIkFps", .array(j.oldIkFps.map { .string($0) })))
            if let fp = j.newIkFp { o.append(("newIkFp", .string(fp))) }
            o.append(("blobs", .array(j.blobs.map { b in
                .object([
                    ("ref", .object([("type", .string(b.ref.type.rawValue)), ("itemId", .string(b.ref.itemId)),
                                     ("blobId", .string(b.ref.blobId)), ("kind", .string(b.ref.kind.rawValue))])),
                    ("state", .string(b.state.rawValue)),
                ])
            })))
            return (k, .object(o))
        }
        return .object([("format", .int(1)), ("rekeyKid", .int(Int64(rekeyKid))),
                        ("retiredKids", .array(retiredKids.map { .int(Int64($0)) })), ("declaredEmpty", .bool(declaredEmpty)),
                        ("items", .object(items))])
    }

    /// Reads a persisted ledger from its JSON text (any port's), strictly (§1, §5.7.3): a duplicate
    /// member or a bad shape is `malformed`; an integer `format` other than 1 is `unsupported_version`.
    public static func parse(_ text: String) throws -> RekeyLedger {
        try RekeyLedger(json: try JSONValue.parse(text, code: .malformed))
    }

    /// `parse` for an already-parsed value. Internal: a `JSONValue` built in code can carry a
    /// duplicate member, so callers go through `parse`.
    init(json v: JSONValue) throws {
        do {
            try self.init(validated: v)
        } catch let e as CryptoError where e.code != .malformed && e.code != .unsupportedVersion {
            throw fail(.malformed, "ledger: \(e.message)")
        }
    }

    private init(validated v: JSONValue) throws {
        guard case .object = v else { throw fail(.malformed, "ledger: not an object") }
        switch v["format"] {
        case .int(1)?: break
        case .int?: throw fail(.unsupportedVersion, "ledger format")
        default: throw fail(.malformed, "ledger: format")
        }
        func kid(_ x: JSONValue?) throws -> UInt16 {
            guard let i = x?.intValue, i >= 1, i <= 65535 else { throw fail(.malformed, "ledger: kid") }
            return UInt16(i)
        }
        func str(_ x: JSONValue?, _ what: String) throws -> String {
            guard let s = x?.stringValue else { throw fail(.malformed, "ledger: \(what)") }
            return s
        }
        rekeyKid = try kid(v["rekeyKid"])
        guard let rk = v["retiredKids"]?.arrayValue else { throw fail(.malformed, "ledger: retiredKids") }
        retiredKids = try rk.map { try kid($0) }
        guard let declared = v["declaredEmpty"]?.boolValue else { throw fail(.malformed, "ledger: declaredEmpty") }
        declaredEmpty = declared
        guard let itemsV = v["items"]?.objectValue else { throw fail(.malformed, "ledger: items") }
        guard !(declared && !itemsV.isEmpty) else { throw fail(.malformed, "ledger: a declared-empty ledger has items") }
        var items = [String: ItemJob]()
        for (k, j) in itemsV {
            guard case .object = j, let ks = j["keySources"]?.arrayValue, let fps = j["oldIkFps"]?.arrayValue,
                  let bl = j["blobs"]?.arrayValue
            else { throw fail(.malformed, "ledger: item \(k)") }
            let type = try str(j["type"], "type"), id = try str(j["id"], "id")
            guard k == "\(type):\(id)" else { throw fail(.malformed, "ledger: item key \(k) is not type:id") }
            guard let state = ItemState(rawValue: try str(j["state"], "state")) else { throw fail(.malformed, "ledger: state") }
            var newIkFp: String?
            if let x = j["newIkFp"] { newIkFp = try str(x, "newIkFp") }
            items[k] = ItemJob(
                type: try ItemType.parse(type),
                id: try Envelopes.canonicalId(id),
                state: state,
                keySources: try ks.map { try RekeyLedger.envelopes($0) },
                newEnvelopes: try j["newEnvelopes"].map { try RekeyLedger.envelopes($0) },
                oldIkFps: try fps.map { try str($0, "oldIkFps") },
                newIkFp: newIkFp,
                blobs: try bl.map { b in
                    guard let r = b["ref"], case .object = r else { throw fail(.malformed, "ledger: blob ref") }
                    guard let st = BlobState(rawValue: try str(b["state"], "blob state")) else { throw fail(.malformed, "ledger: blob state") }
                    return BlobJob(ref: BlobRef(type: try ItemType.parse(try str(r["type"], "ref.type")), itemId: try str(r["itemId"], "ref.itemId"),
                                                blobId: try str(r["blobId"], "ref.blobId"), kind: try BlobKind.parse(try str(r["kind"], "ref.kind"))),
                                   state: st)
                })
        }
        self.items = items
    }
}
