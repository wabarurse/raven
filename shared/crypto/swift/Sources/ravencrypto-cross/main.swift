// Cross-language harness (shared/crypto/rust/cross): `{"op":"produce"}` on stdin prints a bundle
// made with real randomness; `{"op":"consume","bundle":…}` checks a bundle another language made.
// The bundle shape is documented in shared/crypto/rust/cross/cross.test.ts.
import Foundation
import RavenCrypto

let PRODUCER = "swift"

struct Item {
    let type: ItemType
    let id: String
    var fields: [(Field, String, String)]  // field, plaintext, envelope
    var blobs: [(BlobRef, [UInt8], [UInt8])]  // ref, ciphertext, plaintext
}

func str(_ s: String) -> JSONValue { .string(s) }

func refJSON(_ r: BlobRef) -> JSONValue {
    .object([("type", str(r.type.rawValue)), ("itemId", str(r.itemId)), ("blobId", str(r.blobId)), ("kind", str(r.kind.rawValue))])
}

func itemJSON(_ it: Item) -> JSONValue {
    .object([
        ("type", str(it.type.rawValue)), ("id", str(it.id)),
        ("fields", .array(it.fields.map { .object([("field", str($0.0.rawValue)), ("plaintext", str($0.1)), ("envelope", str($0.2))]) })),
        ("blobs", .array(it.blobs.map { b in
            .object([("ref", refJSON(b.0)), ("b64", str(Bytes.toBase64(b.1))),
                     ("plain_sha256", str(Bytes.toHex(Primitives.sha256(b.2)))), ("plain_len", .int(Int64(b.2.count)))])
        })),
    ])
}

func produce() throws -> JSONValue {
    let pw = "\(PRODUCER) pässwörd 🐦‍⬛"
    let sk = try SecretKeys.generate()
    let setup = try Keysets.create(password: pw, secretKey: sk, state: .encrypted)
    let rot = try Keysets.rotate(setup.keyset, password: pw, secretKey: sk, progress: .none)
    // a note under kid 1 (before the rotation), a file and a notebook under kid 2; Swift's UUIDs are upper case
    let n = UUID().uuidString, f = UUID().uuidString, h = UUID().uuidString, page = UUID().uuidString
    let ikn = Envelopes.newItemKey().bytes, ikf = Envelopes.newItemKey().bytes, ikh = Envelopes.newItemKey().bytes
    let title = "\(PRODUCER): Grüße 🐦‍⬛ \u{FEFF}"
    let content = "---\ntags: [\(PRODUCER)]\n---\n# heading\n\nsee [[other]] \u{2028} e\u{301}\n"
    let meta = Envelopes.encodeFileMeta(FileMeta(name: "\u{FEFF}\(PRODUCER) plan \"v2\".pdf", mime: "application/pdf", ext: "pdf"))
    let fplain = Primitives.randomBytes(CHUNK_SIZE + 3), dplain = Primitives.randomBytes(5000)
    let fref = BlobRef(type: .file, itemId: f, blobId: f, kind: .original)
    let dref = BlobRef(type: .hnote, itemId: h, blobId: page, kind: .drawing)
    let pref = BlobRef(type: .hnote, itemId: h, blobId: page, kind: .preview)
    var items = [
        Item(type: .note, id: n, fields: [
            (.title, title, try Envelopes.seal(setup.vault, .note, id: n, field: .title, plaintext: title, ik: ikn)),
            (.content, content, try Envelopes.seal(setup.vault, .note, id: n, field: .content, plaintext: content, ik: ikn)),
        ], blobs: []),
        Item(type: .file, id: f, fields: [(.meta, meta, try Envelopes.seal(rot.vault, .file, id: f, field: .meta, plaintext: meta, ik: ikf))],
             blobs: [(fref, try Blobs.encrypt(rot.vault, ik: ikf, ref: fref, plaintext: fplain), fplain)]),
        Item(type: .hnote, id: h, fields: [(.title, "sketches ✏️", try Envelopes.seal(rot.vault, .hnote, id: h, field: .title, plaintext: "sketches ✏️", ik: ikh))],
             blobs: [(dref, try Blobs.encrypt(rot.vault, ik: ikh, ref: dref, plaintext: dplain), dplain),
                     (pref, try Blobs.encrypt(rot.vault, ik: ikh, ref: pref, plaintext: []), [])]),
    ]
    let qrServer = "https://raven.example.com:8443/api", qrToken = "tok \(PRODUCER) !*'()+=/ö"
    let qr = try SetupQR.format(SetupPayload(server: qrServer, token: qrToken, secretKey: sk))

    // lost a device: re-key the keyset, then every item through the ledger
    let pw2 = "\(PRODUCER) new password"
    let sk2 = try SecretKeys.generate(accountId: sk.accountId)
    let re = try Keysets.rekey(rot.keyset, password: pw, secretKey: sk, newPassword: pw2, newSecretKey: sk2, progress: .none)
    let v = re.vault
    var ledger = try Rekey.begin(re.keyset, snapshot: items.map { it -> (ItemType, String, [BlobRef]) in (it.type, it.id, it.blobs.map { $0.0 }) },
                                 localItemCount: items.count, declareEmpty: false)
    var newItems = [Item]()
    for it in items {
        let j = try Rekey.prepareItem(v, &ledger, it.type, id: it.id, server: it.fields.map { ($0.0, $0.2) })
        try Rekey.onFieldsPushed(&ledger, it.type, id: it.id)
        var blobs = [(BlobRef, [UInt8], [UInt8])]()
        for (r, c, p) in it.blobs {
            let up = try Rekey.blobStep(v, &ledger, it.type, id: it.id, ref: r, serverBytes: c)!
            try Rekey.confirmBlob(v, &ledger, it.type, id: it.id, ref: r, storedBytes: up)
            blobs.append((r, up, p))
        }
        try Rekey.finishItem(&ledger, it.type, id: it.id)
        let ne = j.newEnvelopes!
        newItems.append(Item(type: it.type, id: it.id, fields: it.fields.map { f in (f.0, f.1, ne.first { $0.0 == f.0 }!.1) }, blobs: blobs))
    }
    return .object([
        ("producer", str(PRODUCER)), ("password", str(pw)), ("secret_key", str(SecretKeys.format(sk))), ("keyset", rot.keyset.json),
        ("items", .array(items.map(itemJSON))),
        ("setup_qr", .object([("qr", str(qr)), ("server", str(qrServer)), ("token", str(qrToken))])),
        ("rekey", .object([
            ("password", str(pw2)), ("secret_key", str(SecretKeys.format(sk2))), ("keyset", re.keyset.json),
            ("items", .array(newItems.map(itemJSON))), ("ledger", ledger.json),
        ])),
    ])
}

final class Checks {
    var n = 0
    var failures = [String]()
    func ok(_ label: String, _ ok: Bool) {
        n += 1
        if !ok { failures.append(label) }
    }
    func res<T>(_ label: String, _ body: () throws -> T) -> T? {
        n += 1
        do { return try body() } catch {
            failures.append("\(label): \(error)")
            return nil
        }
    }
}

func s(_ v: JSONValue?, _ k: String) -> String { v?[k]?.stringValue ?? "" }

func ref(_ v: JSONValue?) throws -> BlobRef {
    BlobRef(type: try ItemType.parse(s(v, "type")), itemId: s(v, "itemId"), blobId: s(v, "blobId"), kind: try BlobKind.parse(s(v, "kind")))
}

func bytes(_ v: JSONValue) -> [UInt8] { (try? Bytes.fromBase64(s(v, "b64"), code: .malformed)) ?? [] }

func streamDecrypt(_ ik: [UInt8], _ r: BlobRef, _ data: [UInt8]) throws -> [UInt8] {
    let d = try RVB1Decryptor(ik: ik, ref: r)
    var out = [UInt8]()
    var i = 0
    while i < data.count {
        let j = min(i + 65_536, data.count)
        out += try d.update(Array(data[i..<j]))
        i = j
    }
    return out + (try d.finish())
}

/// Opens every field and blob with `vault`; returns each item's key.
@discardableResult
func checkItems(_ c: Checks, _ vault: Vault, _ items: [JSONValue], _ label: String, mustRekey: Bool) -> [ItemKey?] {
    var keys = [ItemKey?]()
    for it in items {
        let id = s(it, "id"), t = try! ItemType.parse(s(it, "type"))
        var key: ItemKey?
        for fv in it["fields"]?.arrayValue ?? [] {
            let f = try! Field.parse(s(fv, "field"))
            let l = "\(label) \(t.rawValue):\(id) \(f.rawValue)"
            if let o = c.res(l, { try Envelopes.open(vault, t, id: id, field: f, envelope: s(fv, "envelope")) }) {
                c.ok("\(l) plaintext", Array(o.plaintext.utf8) == Array(s(fv, "plaintext").utf8))
                c.ok("\(l) mustRekey \(mustRekey)", o.mustRekey == mustRekey)
                if f == .meta { _ = c.res("\(l) meta") { try Envelopes.decodeFileMeta(o.plaintext) } }
                key = o.ik
            }
        }
        for bv in it["blobs"]?.arrayValue ?? [] {
            guard let ik = key, let r = try? ref(bv["ref"]) else { continue }
            let data = bytes(bv)
            let l = "\(label) blob \(r.kind.rawValue)/\(r.blobId)"
            if let p = c.res(l, { try Blobs.decrypt(ik: ik.bytes, ref: r, data: data) }) {
                c.ok("\(l) sha256", Bytes.toHex(Primitives.sha256(p)) == s(bv, "plain_sha256") && Int64(p.count) == bv["plain_len"]?.intValue)
            }
            let streamed = try? streamDecrypt(ik.bytes, r, data)
            c.ok("\(l) stream", streamed.map { Bytes.toHex(Primitives.sha256($0)) } == s(bv, "plain_sha256"))
            _ = c.res("\(l) key check") { try Blobs.checkKey(ik: ik.bytes, ref: r, head: Array(data[0..<Blobs.keyCheckLength(data.count)]), totalLength: data.count) }
        }
        keys.append(key)
    }
    return keys
}

func errorCode(_ body: () throws -> Any) -> ErrorCode? {
    do { _ = try body(); return nil } catch let e as CryptoError { return e.code } catch { return nil }
}

func consume(_ b: JSONValue) -> Checks {
    let c = Checks()
    guard let sk = c.res("secret key", { try SecretKeys.parse(s(b, "secret_key")) }),
          let vault = c.res("unlock", { try Keysets.unlock(b["keyset"]!.jsonString, password: s(b, "password"), secretKey: sk, progress: .none) })
    else { return c }
    let items = b["items"]?.arrayValue ?? []
    checkItems(c, vault, items, "items", mustRekey: false)
    let q = b["setup_qr"]
    if let p = c.res("setup qr", { try SetupQR.parse(s(q, "qr")) }) {
        c.ok("setup qr fields", Array(p.server.utf8) == Array(s(q, "server").utf8) && Array(p.token.utf8) == Array(s(q, "token").utf8)
             && SecretKeys.format(p.secretKey) == s(b, "secret_key"))
        c.ok("setup qr re-format is byte-identical", (try? SetupQR.format(p)) == s(q, "qr"))
    }

    let r = b["rekey"]!
    guard let sk2 = c.res("rekey secret key", { try SecretKeys.parse(s(r, "secret_key")) }) else { return c }
    c.ok("old secrets no longer unlock", errorCode { try Keysets.unlock(r["keyset"]!.jsonString, password: s(b, "password"), secretKey: sk, progress: .none) } != nil)
    guard let v = c.res("rekey unlock", { try Keysets.unlock(r["keyset"]!.jsonString, password: s(r, "password"), secretKey: sk2, progress: .none) }) else { return c }
    let oldKeys = checkItems(c, v, items, "old under rekey", mustRekey: true)
    for (it, k) in zip(items, oldKeys) {
        guard let k else { continue }
        let t = try! ItemType.parse(s(it, "type"))
        c.ok("old key of \(s(it, "id")) refused", errorCode { try Envelopes.seal(v, t, id: s(it, "id"), field: t.fields[0], plaintext: "x", ik: k.bytes) } == .retiredItemKey)
    }
    let newItems = r["items"]?.arrayValue ?? []
    checkItems(c, v, newItems, "rekeyed", mustRekey: false)
    guard let ledger = c.res("ledger json", { try RekeyLedger.parse(r["ledger"]!.jsonString) }),
          let fresh = c.res("fresh unlock", { try Keysets.unlock(r["keyset"]!.jsonString, password: s(r, "password"), secretKey: sk2, progress: .none) })
    else { return c }
    Rekey.restore(fresh, ledger)
    let pull = newItems.map { it in
        ServerItem(type: try! ItemType.parse(s(it, "type")), id: s(it, "id"),
                   envelopes: (it["fields"]?.arrayValue ?? []).map { (try! Field.parse(s($0, "field")), s($0, "envelope")) },
                   blobs: (it["blobs"]?.arrayValue ?? []).map { bv in
                       let d = bytes(bv)
                       return ServerBlob(ref: try! ref(bv["ref"]), head: Array(d[0..<Blobs.keyCheckLength(d.count)]), length: d.count)
                   })
    }
    let report = Rekey.verifyComplete(fresh, ledger, serverItems: pull)
    c.ok("step 5 complete: \(report.problems)", report.complete)
    if let done = c.res("drop retired", { try Keysets.dropRetiredKeys(r["keyset"]!.jsonString, completion: report, progress: .none) }),
       let rk = try? Keysets.parse(r["keyset"]!.jsonString), let p = try? Keysets.advanceProgress(.none, rk, fresh, keychainKids: []),
       let after = c.res("unlock after drop", { try Keysets.unlock(done, password: s(r, "password"), secretKey: sk2, progress: p) }) {
        let it = items[0], f0 = it["fields"]!.arrayValue![0]
        c.ok("old envelope after the drop is unknown_kid",
             errorCode { try Envelopes.open(after, try ItemType.parse(s(it, "type")), id: s(it, "id"), field: try Field.parse(s(f0, "field")), envelope: s(f0, "envelope")) } == .unknownKid)
        let p2 = (try? Keysets.advanceProgress(p, done, after, keychainKids: [])) ?? p
        c.ok("pre-re-key keyset is a rollback", errorCode { try Keysets.unlock(b["keyset"]!.jsonString, password: s(b, "password"), secretKey: sk, progress: p2) } == .keysetRollback)
    }
    return c
}

let input = FileHandle.standardInput.readDataToEndOfFile()
let out: JSONValue
do {
    let req = try JSONValue.parse(input, code: .malformed)
    switch req["op"]?.stringValue {
    case "produce": out = try produce()
    case "consume":
        let c = consume(req["bundle"]!)
        out = .object([("consumer", str(PRODUCER)), ("ok", .bool(c.failures.isEmpty)), ("checks", .int(Int64(c.n))),
                       ("failures", .array(c.failures.map { str($0) }))])
    default: out = .object([("error", str("op must be produce or consume"))])
    }
} catch {
    out = .object([("error", str("\(error)"))])
}
FileHandle.standardOutput.write(Data((out.jsonString + "\n").utf8))
