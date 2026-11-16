// Every vector in shared/crypto/vectors, positive and negative, byte for byte, with the exact
// error codes. The vectors come from an independent node:crypto implementation (generate.mjs).
import XCTest
@testable import RavenCrypto

final class VectorTests: XCTestCase {
    func testPrimitivesPublishedKATs() throws {
        let v = vectors("primitives.json")
        let c = Cases("primitives")
        for k in v.list("hkdf_sha256") {
            c.eq(k.s("name"), Bytes.toHex(try Primitives.hkdfSHA256(ikm: k.hex("ikm_hex"), salt: k.hex("salt_hex"), info: k.hex("info_hex"), length: k.int("length"))), k.s("okm_hex"))
        }
        for k in v.list("pbkdf2_sha256") {
            c.eq(k.s("name"), Bytes.toHex(try Primitives.pbkdf2SHA256(password: Array(k.s("password_utf8").utf8), salt: Array(k.s("salt_utf8").utf8), iterations: k.int("iterations"), length: k.int("length"))), k.s("dk_hex"))
        }
        c.done()
    }

    func testPasswordPreparation() {
        let c = Cases("password")
        for k in vectors("password.json").list("vectors") {
            if let e = k["error"]?.stringValue {
                c.eq(k.s("name"), code { try Password.prepare(k.s("input")) }, e)
            } else {
                c.eq(k.s("name"), (try? Password.prepare(k.s("input"))).map(Bytes.toHex) ?? "error", k.s("prepared_hex"))
            }
        }
        c.done()
    }

    func testSecretKeyFormatAndParse() throws {
        let v = vectors("secret-key.json")
        let c = Cases("secret-key")
        for k in v.list("format") {
            c.eq(k.s("name"), SecretKeys.format(try SecretKey(accountId: k.s("account_id"), bytes: k.hex("bytes_hex"))), k.s("formatted"))
        }
        for k in v.list("parse") {
            if let e = k["error"]?.stringValue {
                c.eq(k.s("name"), code { try SecretKeys.parse(k.s("input")) }, e)
            } else {
                let sk = try? SecretKeys.parse(k.s("input"))
                c.eq(k.s("name"), "\(sk?.accountId ?? "-") \(sk.map { Bytes.toHex($0.bytes) } ?? "-")", "\(k.s("account_id")) \(k.s("bytes_hex"))")
            }
        }
        c.done()
    }

    func test2SKDDerivation() throws {
        let c = Cases("2skd derivation")
        for k in vectors("keyset.json").list("derivation") {
            let d = try KDF.deriveAukParts(password: k.s("password"), secretKey: try SecretKeys.parse(k.s("secret_key")), salt: k.hex("salt_hex"), iterations: k.int("iterations"))
            let n = k.s("name")
            c.eq("\(n) preparedPassword", Bytes.toHex(d.preparedPassword), k.s("prepared_password_hex"))
            c.eq("\(n) pSalt", Bytes.toHex(d.pSalt), k.s("p_salt_hex"))
            c.eq("\(n) p", Bytes.toHex(d.p), k.s("p_hex"))
            c.eq("\(n) s", Bytes.toHex(d.s), k.s("s_hex"))
            c.eq("\(n) AUK", Bytes.toHex(d.auk), k.s("auk_hex"))
        }
        c.done()
    }

    static func progress(_ p: JSONValue?) -> KeysetProgress {
        guard let p else { return .none }
        return KeysetProgress(highestActiveKid: UInt16(p.int("highest_active_kid")), sawEncrypted: p["saw_encrypted"]!.boolValue!, retiredKids: p.kids("retired_kids"))
    }

    static func keysetNamed(_ v: JSONValue, _ name: String) -> JSONValue {
        v.list("keysets").first { $0.s("name") == name }!["keyset"]!
    }

    func testKeysetUnlockVectors() throws {
        let c = Cases("keyset unlock")
        for k in vectors("keyset.json").list("keysets") {
            do {
                let vault = try Keysets.unlock(k["keyset"]!.jsonString, password: k.s("password"), secretKey: try SecretKeys.parse(k.s("secret_key")), progress: Self.progress(k["progress"]))
                let want = k["vault_keys"]!.objectValue!.map { "\($0.0)=\($0.1.stringValue!)" }.sorted()
                let got = try vault.kids.map { "\($0)=\(Bytes.toHex(try vault.key($0)))" }.sorted()
                c.eq(k.s("name"), "\(vault.activeKid) \(got) \(vault.kids.filter(vault.isRetired))", "\(k.int("active_kid")) \(want) \(k.kids("retired_kids"))")
            } catch {
                c.check(k.s("name"), false, "\(error)")
            }
        }
        c.done()
    }

    func testKeysetWritersReproduceTheVectors() throws {
        let v = vectors("keyset.json")
        let c = Cases("keyset writers")
        let ks = v.list("keysets")

        let k = ks.first { $0["create"] != nil }!
        let cr = k["create"]!
        var o = VectorInputs()
        o.salt = cr.hex("salt_hex"); o.vaultKey = cr.hex("vault_key_hex"); o.nonce = cr.hex("nonce_hex")
        o.createdAt = cr.s("created_at")
        let created = try Keysets.createFixed(password: k.s("password"), secretKey: try SecretKeys.parse(k.s("secret_key")),
                                              state: KeysetState(rawValue: cr.s("state"))!, fixed: o)
        c.eq("create", created.keyset.json, k["keyset"]!)
        c.eq("create json text", try JSONValue.parse(created.keyset.jsonString, code: .badKeyset), k["keyset"]!)

        // every rotation vector, including "rotation keeps a sticky retired kid" (with progress)
        for rk in ks where rk["rotate_from"] != nil {
            let r = rk["rotate"]!
            o = VectorInputs()
            o.vaultKey = r.hex("vault_key_hex"); o.nonce = r.hex("nonce_hex"); o.createdAt = r.s("created_at")
            let rotated = try Keysets.rotateFixed(Self.keysetNamed(v, rk.s("rotate_from")).jsonString, password: rk.s("password"),
                                                  secretKey: try SecretKeys.parse(rk.s("secret_key")), progress: Self.progress(rk["progress"]), fixed: o)
            c.eq("rotate: \(rk.s("name"))", rotated.keyset.json.setting("state", .string(r.s("state"))), rk["keyset"]!)
            c.eq("rotate vault: \(rk.s("name"))", "\(rotated.vault.activeKid) \(rk.kids("retired_kids").allSatisfy(rotated.vault.isRetired))",
                 "\(rk.int("active_kid")) true")
        }

        let kk = ks.first { $0["rekey_from"] != nil }!
        let re = kk["rekey"]!
        o = VectorInputs()
        o.salt = re.hex("salt_hex"); o.rewrapNonces = re.list("rewrap_nonces_hex").map { try! Bytes.fromHex($0.stringValue!) }
        o.vaultKey = re.hex("vault_key_hex"); o.nonce = re.hex("nonce_hex"); o.createdAt = re.s("created_at")
        let rekeyed = try Keysets.rekeyFixed(Self.keysetNamed(v, kk.s("rekey_from")).jsonString, password: re.s("old_password"), secretKey: try SecretKeys.parse(re.s("old_secret_key")),
                                             newPassword: kk.s("password"), newSecretKey: try SecretKeys.parse(kk.s("secret_key")), progress: .none, fixed: o)
        c.eq("rekey", rekeyed.keyset.json.setting("state", .string(re.s("state"))), kk["keyset"]!)
        c.eq("rekey vault", "\(rekeyed.vault.isRetired(1)) \(rekeyed.vault.activeKid)", "true 2")

        let dk = ks.first { $0["drop_retired_from"] != nil }!
        let from = Self.keysetNamed(v, dk.s("drop_retired_from"))
        let active = UInt16(from["activeKid"]!.intValue!)
        c.eq("drop retired", try Keysets.dropRetiredKeys(from.jsonString, completion: try Self.issuedCompletion(active), progress: .none).json, dk["keyset"]!)
        c.eq("drop refused: incomplete", code { try Keysets.dropRetiredKeys(from.jsonString, completion: try Self.issuedCompletion(active, pending: true), progress: .none) }, "rekey_incomplete")
        c.eq("drop refused: other re-key", code { try Keysets.dropRetiredKeys(from.jsonString, completion: try Self.issuedCompletion(active + 1), progress: .none) }, "rekey_incomplete")
        c.eq("drop refused: rolled-back keyset", code { try Keysets.dropRetiredKeys(from.jsonString, completion: try Self.issuedCompletion(active), progress: KeysetProgress(highestActiveKid: active + 1, sawEncrypted: false)) }, "keyset_rollback")
        c.done()
    }

    /// A report issued by `Rekey.verifyComplete` (the only way to make one) for a re-key whose
    /// active kid is `rekeyKid`: complete, or incomplete with one pending item.
    static func issuedCompletion(_ rekeyKid: UInt16, pending: Bool = false) throws -> RekeyCompletion {
        let vault = try Vault(accountId: "B4VEN2", activeKid: rekeyKid, rawKeys: [rekeyKid: Envelopes.newItemKey().bytes], retired: [])
        // complete: a vault declared empty at begin, pulled empty; pending: one snapshot item not re-keyed
        let ledger = try Rekey.begin(rekeyKid: rekeyKid, retiredKids: [rekeyKid == 1 ? 2 : 1], snapshot: pending ? [(.note, "pending-note", [])] : [],
                                     localItemCount: pending ? 1 : 0, declareEmpty: !pending)
        let report = Rekey.verifyComplete(vault, ledger, serverItems: [])
        XCTAssertEqual(report.complete, !pending, "\(report.problems)")
        return report
    }

    func testKeysetNegativeVectors() throws {
        let c = Cases("keyset negative")
        for k in vectors("keyset.json").list("negative") {
            let sk = try SecretKeys.parse(k.s("secret_key"))
            c.eq(k.s("name"), code { try Keysets.unlock(k["keyset"]!.jsonString, password: k.s("password"), secretKey: sk, progress: Self.progress(k["progress"])) }, k.s("error"))
        }
        c.done()
    }

    func testKeysetWriteRefusals() throws {
        let c = Cases("keyset write refusals")
        for k in vectors("keyset.json").list("write_refusals") {
            let sk = try SecretKeys.parse(k.s("secret_key"))
            let ks = k["keyset"]!, pw = k.s("password")
            let got: String
            switch k.s("op") {
            case "rotate": got = code { try Keysets.rotate(ks.jsonString, password: pw, secretKey: sk, progress: .none) }
            case "change_secrets": got = code { try Keysets.changeSecrets(ks.jsonString, password: pw, secretKey: sk, newPassword: pw, newSecretKey: sk, progress: .none) }
            case "rekey": got = code { try Keysets.rekey(ks.jsonString, password: pw, secretKey: sk, newPassword: pw, newSecretKey: sk, progress: .none) }
            case "drop_retired": got = code { try Keysets.dropRetiredKeys(ks.jsonString, completion: try Self.issuedCompletion(UInt16(ks["activeKid"]!.intValue!)), progress: .none) }
            default: XCTFail("unknown op"); got = ""
            }
            c.eq(k.s("name"), got, k.s("error"))
        }
        c.done()
    }

    func testKeysetProgressAdvanceVectors() throws {
        let c = Cases("keyset progress_advance")
        for k in vectors("keyset.json").list("progress_advance") {
            let held = k.kids("vault_held_kids")
            var raw = [UInt16: [UInt8]]()
            for kid in held { raw[kid] = Envelopes.newItemKey().bytes }
            let vault = try Vault(accountId: k.s("vault_account_id"), activeKid: held.max()!, rawKeys: raw, retired: [])
            let ks = try Keysets.parse(k["keyset"]!.jsonString)
            let kc = k.kids("keychain_kids")
            let r = try Keysets.advanceProgress(Self.progress(k["seen"]), ks, vault, keychainKids: kc)
            c.eq(k.s("name"), r, Self.progress(k["result"]))
            c.eq("\(k.s("name")) forget", Keysets.kidsToForget(ks, r, vault, keychainKids: kc), k.kids("forget_kids"))
        }
        c.done()
    }

    func testKeysetProgressOnlyMovesForward() throws {
        let ks = vectors("keyset.json").list("keysets")
        let rotatedV = ks.first { $0["rotate_from"] != nil }!, setupV = ks.first { $0["create"] != nil }!
        let rotated = try Keysets.parse(rotatedV["keyset"]!.jsonString), setup = try Keysets.parse(setupV["keyset"]!.jsonString)
        let sk = try SecretKeys.parse(rotatedV.s("secret_key"))
        let v1 = try Keysets.unlock(setupV["keyset"]!.jsonString, password: setupV.s("password"), secretKey: sk, progress: .none)
        let v2 = try Keysets.unlock(rotatedV["keyset"]!.jsonString, password: rotatedV.s("password"), secretKey: sk, progress: .none)
        var p = try Keysets.advanceProgress(.none, setup, v1, keychainKids: [])
        XCTAssertEqual(p, KeysetProgress(highestActiveKid: 1, sawEncrypted: false))
        p = try Keysets.advanceProgress(p, rotated, v2, keychainKids: [])
        XCTAssertEqual(p, KeysetProgress(highestActiveKid: 2, sawEncrypted: true))
        XCTAssertEqual(code { try Keysets.advanceProgress(p, setup, v2, keychainKids: []) }, "keyset_rollback")
        XCTAssertEqual(code { try Keysets.checkProgress(setup, p) }, "keyset_rollback")
        XCTAssertNoThrow(try Keysets.checkProgress(rotated, p))
    }

    static func vault(_ v: JSONValue, retired: [UInt16]? = nil, keep: [UInt16]? = nil) throws -> Vault {
        var raw = [UInt16: [UInt8]]()
        for (k, h) in v["vault_keys"]!.objectValue! where keep == nil || keep!.contains(UInt16(k)!) {
            raw[UInt16(k)!] = try Bytes.fromHex(h.stringValue!)
        }
        let acct = v["account_id"]?.stringValue ?? "B4VEN2"
        return try Vault(accountId: acct, activeKid: UInt16(v.int("active_kid")), rawKeys: raw, retired: retired ?? v.kids("retired_kids"))
    }

    func testEnvelopeSealAndOpen() throws {
        let v = vectors("envelope.json")
        let vault = try Self.vault(v["vault"]!)
        let c = Cases("envelope seal/open")
        for k in v.list("seal") {
            let t = try ItemType.parse(k.s("type")), f = try Field.parse(k.s("field")), n = k.s("name")
            let env = try Envelopes.sealFixed(vault, t, id: k.s("id"), field: f, plaintext: k.s("plaintext"), ik: k.hex("ik_hex"), kid: k.int("kid"), ikNonce: k.hex("ik_nonce_hex"), nonce: k.hex("nonce_hex"))
            c.eq("seal: \(n)", env, k.s("envelope"))
            let o = try Envelopes.open(vault, t, id: k.s("id"), field: f, envelope: k.s("envelope"))
            c.eq("open: \(n)", "\(Array(o.plaintext.utf8)) \(Bytes.toHex(o.ik.bytes)) \(o.kid)", "\(Array(k.s("plaintext").utf8)) \(k.s("ik_hex")) \(k.int("kid"))")
            c.eq("kid: \(n)", Int(try Envelopes.kid(k.s("envelope"))), k.int("kid"))
            let up = try Envelopes.open(vault, t, id: k.s("id").uppercased(), field: f, envelope: k.s("envelope"))
            c.eq("upper-case id: \(n)", Array(up.plaintext.utf8), Array(k.s("plaintext").utf8))
        }
        c.done()
    }

    func testEnvelopeOpenErrors() throws {
        let v = vectors("envelope.json")
        let vault = try Self.vault(v["vault"]!)
        let c = Cases("envelope open errors")
        for k in v.list("open_errors") {
            c.eq(k.s("name"), code { try Envelopes.open(vault, try ItemType.parse(k.s("type")), id: k.s("id"), field: try Field.parse(k.s("field")), envelope: k.s("envelope")) }, k.s("error"))
        }
        c.done()
    }

    func testEnvelopeDetectAndClassify() {
        let v = vectors("envelope.json")
        let c = Cases("envelope detect/classify")
        for (i, k) in v.list("detect").enumerated() { c.eq("detect \(i)", Envelopes.isEnvelope(k.s("input")), k["is_envelope"]!.boolValue!) }
        for (i, k) in v.list("classify").enumerated() {
            let strict = k["strict"]!.boolValue!
            if let e = k["error"]?.stringValue {
                c.eq("classify \(i)", code { try Envelopes.classify(k.s("value"), strict: strict) }, e)
            } else {
                c.eq("classify \(i)", (try? Envelopes.classify(k.s("value"), strict: strict))?.rawValue ?? "error", k.s("result"))
            }
        }
        c.done()
    }

    static func fields(_ v: JSONValue?) -> [(Field, String)] {
        (v?.objectValue ?? []).map { (try! Field.parse($0.0), $0.1.stringValue!) }
    }

    static func nonces(_ v: JSONValue?) -> [FieldNonces] {
        (v?.objectValue ?? []).map { FieldNonces(field: try! Field.parse($0.0), ikNonce: $0.1.hex("ik_nonce_hex"), nonce: $0.1.hex("nonce_hex")) }
    }

    func testEnvelopeLostDeviceRekeyAndSealErrors() throws {
        let v = vectors("envelope.json")
        let rvault = try Self.vault(v["rekey_vault"]!)
        let c = Cases("envelope rekey + seal errors")
        let r = v["rekey"]!
        let t = try ItemType.parse(r.s("type"))
        let out = try Envelopes.rekeyItemFixed(rvault, t, id: r.s("id"), envelopes: Self.fields(r["input"]), newIk: r.hex("new_ik_hex"), nonces: Self.nonces(r["nonces"]))
        for (f, env) in out.envelopes {
            c.eq("rekey \(f.rawValue)", env, r["output"]![f.rawValue]!.stringValue!)
            c.eq("rekey kid \(f.rawValue)", Int(try Envelopes.kid(env)), v["rekey_vault"]!.int("active_kid"))
        }
        c.eq("rekey field count", out.envelopes.count, r["output"]!.objectValue!.count)
        c.eq("rekey old ik", Bytes.toHex(out.oldIk.bytes), r.s("old_ik_hex"))
        c.eq("rekey old fingerprint", Envelopes.fingerprint(out.oldIk.bytes), r.s("old_ik_fingerprint"))
        c.eq("rekey new fingerprint", Envelopes.fingerprint(out.newIk.bytes), r.s("new_ik_fingerprint"))
        c.eq("old key retired by rekeyItem", rvault.isRetiredItemKey(r.s("old_ik_fingerprint")), true)
        c.eq("old key never seals again", code { try Envelopes.seal(rvault, t, id: r.s("id"), field: .title, plaintext: "x", ik: out.oldIk.bytes) }, "retired_item_key")
        for k in v.list("seal_errors") {
            c.eq(k.s("name"), code { try Envelopes.sealFixed(rvault, try ItemType.parse(k.s("type")), id: k.s("id"), field: try Field.parse(k.s("field")), plaintext: k.s("plaintext"), ik: Envelopes.newItemKey().bytes, kid: k.int("kid"), ikNonce: nil, nonce: nil) }, k.s("error"))
        }
        c.done()
    }

    func testEnvelopeReplayStickyRekeyErrorsAndLedger() throws {
        let v = vectors("envelope.json")
        let rv = v["rekey_vault"]!
        let c = Cases("envelope replay/sticky/rekey errors/ledger")

        let r = v["rekey_replay"]!
        let vault = try Self.vault(rv)
        let t = try ItemType.parse(r.s("type")), f = try Field.parse(r.s("field"))
        let o = try Envelopes.open(vault, t, id: r.s("id"), field: f, envelope: r.s("envelope"))
        c.eq("replay plaintext", o.plaintext, r.s("plaintext"))
        c.eq("replay mustRekey", o.mustRekey, r["must_rekey"]!.boolValue!)
        c.eq("replay reseal", code { try Envelopes.seal(vault, t, id: r.s("id"), field: f, plaintext: "edited", ik: o.ik.bytes) }, r.s("reseal_with_opened_key_error"))
        let dropped = try Self.vault(rv, retired: [], keep: r.kids("after_drop_vault_kids"))
        c.eq("replay after drop", code { try Envelopes.open(dropped, t, id: r.s("id"), field: f, envelope: r.s("envelope")) }, r.s("after_drop_error"))

        let st = v["sticky_retired"]!
        var stv = st.setting("account_id", .string(rv.s("account_id")))
        stv = stv.setting("retired_kids", .array(Array(Set(st.kids("keyset_retired_kids") + st.kids("progress_retired_kids"))).sorted().map { .int(Int64($0)) }))
        let sv = try Self.vault(stv)
        let so = try Envelopes.open(sv, try ItemType.parse(st.s("type")), id: st.s("id"), field: try Field.parse(st.s("field")), envelope: st.s("envelope"))
        c.eq("sticky mustRekey", so.mustRekey, st["must_rekey"]!.boolValue!)
        c.eq("sticky reseal", code { try Envelopes.seal(sv, try ItemType.parse(st.s("type")), id: st.s("id"), field: try Field.parse(st.s("field")), plaintext: "x", ik: so.ik.bytes) }, "retired_item_key")

        for k in v.list("rekey_errors") {
            let vv = try Self.vault(rv)
            c.eq(k.s("name"), code { try Envelopes.rekeyItemFixed(vv, try ItemType.parse(k.s("type")), id: k.s("id"), envelopes: Self.fields(k["input"]), newIk: k.hex("new_ik_hex"), nonces: []) }, k.s("error"))
        }

        // the ledger reproduces the rekey and conflict vectors
        let rk = v["rekey"]!, cf = v["rekey_conflict"]!
        let lv = try Self.vault(rv)
        let lt = try ItemType.parse(rk.s("type"))
        var ledger = try Rekey.begin(rekeyKid: UInt16(rv.int("active_kid")), retiredKids: rv.kids("retired_kids"), snapshot: [(lt, rk.s("id"), [])], localItemCount: 1, declareEmpty: false)
        // keep the input order title, content (JSON objects come back sorted)
        let input = Self.fields(rk["input"]).sorted { $0.0 == .title && $1.0 != .title }
        let j = try Rekey.prepareItemFixed(lv, &ledger, lt, id: rk.s("id"), server: input, newIk: rk.hex("new_ik_hex"), nonces: Self.nonces(rk["nonces"]))
        c.eq("ledger new envelopes", RekeyLedger.envelopesJSON(j.newEnvelopes!), rk["output"]!)
        c.eq("ledger old fps", j.oldIkFps, [rk.s("old_ik_fingerprint")])
        c.eq("ledger new fp", j.newIkFp, rk.s("new_ik_fingerprint"))
        c.eq("conflict job key", cf.s("job_new_ik_hex"), rk.s("new_ik_hex"))
        let j2 = try Rekey.onFieldsConflictFixed(lv, &ledger, lt, id: cf.s("id"), server: Self.fields(cf["server"]), nonces: Self.nonces(cf["nonces"]))
        c.eq("conflict title", j2.newEnvelopes!.first { $0.0 == .title }!.1, cf["output"]!.s("title"))
        c.eq("conflict content untouched", j2.newEnvelopes!.first { $0.0 == .content }!.1, rk["output"]!.s("content"))
        c.eq("conflict state", j2.state, .sealed)
        let back = try RekeyLedger(json: try JSONValue.parse(ledger.json.jsonString, code: .malformed))
        c.eq("ledger json round trip", back.json, ledger.json)
        c.done()
    }

    final class BlobVectors {
        let v = vectors("blob.json")
        lazy var ik = v.hex("item_key_hex")
        var cache = [String: [UInt8]]()
        let vault = try! Vault(accountId: "B4VEN2", activeKid: 1, rawKeys: [1: [UInt8](repeating: 9, count: 32)], retired: [])
        func named(_ n: String) -> JSONValue { v.list("vectors").first { $0.s("name") == n }! }
        static func plain(_ k: JSONValue) -> [UInt8] {
            let p = k["plaintext"]!
            if let h = p["hex"]?.stringValue { return try! Bytes.fromHex(h) }
            return pattern(p.int("pattern_len"))
        }
        func ciphertext(_ n: String) throws -> [UInt8] {
            if let c = cache[n] { return c }
            let k = named(n)
            let ct = try Blobs.encryptFixed(vault, ik: ik, ref: try blobRef(k["ref"]!), plaintext: Self.plain(k), salt: k.hex("salt_hex"))
            cache[n] = ct
            return ct
        }
    }

    static func streamDecrypt(_ ik: [UInt8], _ ref: BlobRef, _ data: [UInt8]) throws -> [UInt8] {
        let d = try RVB1Decryptor(ik: ik, ref: ref)
        var out = [UInt8]()
        var i = 0, step = 1
        while i < data.count {
            let j = min(i + step, data.count)
            out += try d.update(Array(data[i..<j]))
            i = j
            step = step * 7 + 3
        }
        return out + (try d.finish())
    }

    static func streamEncrypt(_ vault: Vault, _ ik: [UInt8], _ ref: BlobRef, _ plain: [UInt8], _ salt: [UInt8]) throws -> [UInt8] {
        let e = try RVB1Encryptor(vault, ik: ik, ref: ref, fixedSalt: salt)
        var out = [UInt8]()
        var i = 0
        while i < plain.count {
            let j = min(i + 300_001, plain.count)
            out += try e.update(Array(plain[i..<j]))
            i = j
        }
        return out + (try e.finish())
    }

    func testBlobVectorsWholeBufferAndStreaming() throws {
        let b = BlobVectors()
        let c = Cases("blob encrypt/decrypt")
        for k in b.v.list("vectors") {
            let n = k.s("name"), r = try blobRef(k["ref"]!), plain = BlobVectors.plain(k), ct = try b.ciphertext(n)
            c.eq("\(n) length", ct.count, k.int("ciphertext_len"))
            c.eq("\(n) encryptedLength", Blobs.encryptedLength(plain.count), k.int("ciphertext_len"))
            c.eq("\(n) sha256", Bytes.toHex(Primitives.sha256(ct)), k.s("ciphertext_sha256"))
            if let h = k["ciphertext_hex"]?.stringValue { c.eq("\(n) bytes", Bytes.toHex(ct), h) }
            c.check("\(n) is RVB1", Blobs.isRVB1(ct))
            let pt = try Blobs.decrypt(ik: b.ik, ref: r, data: ct)
            c.eq("\(n) plaintext", "\(pt.count) \(Primitives.sha256(pt))", "\(k.int("plaintext_len")) \(Primitives.sha256(plain))")
            let lower = BlobRef(type: r.type, itemId: r.itemId.lowercased(), blobId: r.blobId.lowercased(), kind: r.kind)
            c.eq("\(n) lower-case ids", (try? Blobs.decrypt(ik: b.ik, ref: lower, data: ct))?.count ?? -1, plain.count)
            c.eq("\(n) stream encrypt", Primitives.sha256(try Self.streamEncrypt(b.vault, b.ik, r, plain, k.hex("salt_hex"))), Primitives.sha256(ct))
            c.eq("\(n) stream decrypt", (try? Self.streamDecrypt(b.ik, r, ct)).map(Primitives.sha256) ?? [], Primitives.sha256(plain))
        }
        c.done()
    }

    func testBlobLostDeviceRekey() throws {
        let b = BlobVectors()
        let r = b.v["rekey"]!
        XCTAssertEqual(Bytes.toHex(b.ik), r.s("old_ik_hex"))
        let ref = try blobRef(r["ref"]!)
        let out = try Blobs.rekeyFixed(b.vault, oldIk: b.ik, newIk: r.hex("new_ik_hex"), ref: ref, data: try b.ciphertext(r.s("base")), salt: r.hex("salt_hex"))
        XCTAssertEqual(Bytes.toHex(out), r.s("ciphertext_hex"))
        XCTAssertEqual(code { try Blobs.decrypt(ik: b.ik, ref: ref, data: out) }, r.s("old_key_error"))
        print("[vectors] blob rekey: 2 cases")
    }

    func testBlobNegativeVectorsWholeBufferAndStreaming() throws {
        let b = BlobVectors()
        let c = Cases("blob negative")
        for k in b.v.list("negative") {
            let n = k.s("name")
            var data = k["ciphertext_hex"] != nil ? k.hex("ciphertext_hex") : try b.ciphertext(k.s("base"))
            if let m = k["mutation"] {
                switch m.s("op") {
                case "flip_byte": data[m.int("offset")] ^= UInt8(m.int("mask"))
                case "truncate": data = Array(data[0..<m.int("length")])
                case "swap_chunks":
                    let seg = CHUNK_SIZE + 16, a = m.int("a"), bb = m.int("b")
                    let ca = Array(data[36 + a * seg..<36 + (a + 1) * seg]), cb = Array(data[36 + bb * seg..<36 + (bb + 1) * seg])
                    data.replaceSubrange(36 + a * seg..<36 + (a + 1) * seg, with: cb)
                    data.replaceSubrange(36 + bb * seg..<36 + (bb + 1) * seg, with: ca)
                default: XCTFail("unknown mutation")
                }
            }
            let rv = k["ref"] ?? b.named(k.s("base"))["ref"]!
            c.eq(n, code { try Blobs.decrypt(ik: b.ik, ref: try blobRef(rv), data: data) }, k.s("error"))
            c.eq("\(n) (stream)", code { try Self.streamDecrypt(b.ik, try blobRef(rv), data) }, k.s("error"))
        }
        c.done()
    }

    func testBlobKeyCheckAndEncryptErrors() throws {
        let b = BlobVectors()
        let c = Cases("blob key_check + encrypt_errors")
        for k in b.v.list("key_check") {
            var ct = try b.ciphertext(k.s("base"))
            if let m = k["mutation"] { ct[m.int("offset")] ^= UInt8(m.int("mask")) }
            let len = k.int("length"), headLen = k.int("head_length")
            c.eq("\(k.s("name")) head length", Blobs.keyCheckLength(len), headLen)
            let want = k["ok"]?.boolValue == true ? "no error" : k.s("error")
            c.eq(k.s("name"), code { try Blobs.checkKey(ik: k.hex("ik_hex"), ref: try blobRef(k["ref"]!), head: Array(ct[0..<headLen]), totalLength: len) }, want)
        }
        for k in b.v.list("encrypt_errors") {
            let vault = try Vault(accountId: "B4VEN2", activeKid: 1, rawKeys: [1: Envelopes.newItemKey().bytes], retired: [])
            for fp in k.list("retired_fingerprints") { vault.markRetiredItemKey(fp.stringValue!) }
            let r = try blobRef(k["ref"]!), ik = k.hex("ik_hex")
            c.eq(k.s("name"), code { try Blobs.encrypt(vault, ik: ik, ref: r, plaintext: Array("x".utf8)) }, k.s("error"))
            c.eq("\(k.s("name")) (stream)", code { try RVB1Encryptor(vault, ik: ik, ref: r) }, k.s("error"))
            let other = Envelopes.newItemKey().bytes
            let old = try Blobs.encrypt(b.vault, ik: other, ref: r, plaintext: Array("x".utf8))
            c.eq("\(k.s("name")) (rekey)", code { try Blobs.rekey(vault, oldIk: other, newIk: ik, ref: r, data: old) }, k.s("error"))
        }
        c.done()
    }

    func testSetupQRVectors() throws {
        let v = vectors("setup-qr.json")
        let c = Cases("setup QR")
        for k in v.list("format") {
            let p = SetupPayload(server: k.s("server"), token: k.s("token"), secretKey: try SecretKeys.parse(k.s("secret_key")))
            c.eq(k.s("name"), (try? SetupQR.format(p)) ?? "error", k.s("qr"))
        }
        for k in v.list("format_errors") {
            let p = SetupPayload(server: k.s("server"), token: k.s("token"), secretKey: try SecretKeys.parse(k.s("secret_key")))
            c.eq(k.s("name"), code { try SetupQR.format(p) }, k.s("error"))
        }
        for k in v.list("parse") {
            if let e = k["error"]?.stringValue {
                c.eq(k.s("name"), code { try SetupQR.parse(k.s("input")) }, e)
            } else {
                do {
                    let p = try SetupQR.parse(k.s("input"))
                    c.eq(k.s("name"), "\(Array(p.server.utf8)) \(Array(p.token.utf8)) \(SecretKeys.format(p.secretKey))", "\(Array(k.s("server").utf8)) \(Array(k.s("token").utf8)) \(k.s("secret_key"))")
                } catch { c.check(k.s("name"), false, "\(error)") }
            }
        }
        c.done()
    }

    /// Every list and object in every vector file has a test above.
    func testEveryVectorEntryIsConsumed() {
        let covered: [String: [String]] = [
            "primitives.json": ["hkdf_sha256", "pbkdf2_sha256"],
            "password.json": ["vectors"],
            "secret-key.json": ["format", "parse"],
            "keyset.json": ["derivation", "keysets", "negative", "write_refusals", "progress_advance", "keyset_text"],
            "ledger.json": ["ok", "errors", "begin", "completion"],
            "envelope.json": ["seal", "open_errors", "detect", "classify", "seal_errors", "rekey_errors", "vault", "rekey_vault", "rekey", "rekey_replay", "rekey_conflict", "sticky_retired", "file_meta"],
            "blob.json": ["vectors", "negative", "rekey", "key_check", "encrypt_errors"],
            "setup-qr.json": ["format", "format_errors", "parse"],
        ]
        for (file, keys) in covered {
            for (k, val) in vectors(file).objectValue! {
                switch val {
                case .array, .object: XCTAssert(keys.contains(k), "\(file): \(k) has no test")
                default: break
                }
            }
        }
    }

    func testKeysetTextVectorsStrictJSON() throws {
        let k0 = vectors("keyset.json")["keyset_text"]!
        let c = Cases("keyset_text")
        for k in k0.list("ok") {
            do {
                let vault = try Keysets.unlock(k.s("text"), password: k.s("password"), secretKey: try SecretKeys.parse(k.s("secret_key")), progress: .none)
                let want = k["vault_keys"]!.objectValue!.map { "\($0.0)=\($0.1.stringValue!)" }.sorted()
                c.eq(k.s("name"), try vault.kids.map { "\($0)=\(Bytes.toHex(try vault.key($0)))" }.sorted(), want)
            } catch { c.check(k.s("name"), false, "\(error)") }
        }
        for k in k0.list("errors") {
            let sk = try SecretKeys.parse(k.s("secret_key"))
            c.eq(k.s("name"), code { try Keysets.unlock(k.s("text"), password: k.s("password"), secretKey: sk, progress: .none) }, k.s("error"))
            c.eq("\(k.s("name")) (parse)", code { try Keysets.parse(k.s("text")) }, k.s("error"))
            c.eq("\(k.s("name")) (writer)", code { try Keysets.rotate(k.s("text"), password: k.s("password"), secretKey: sk, progress: .none) }, k.s("error"))
        }
        c.done()
    }

    func testFileMetaVectors() {
        let f = vectors("envelope.json")["file_meta"]!
        let c = Cases("file_meta")
        for k in f.list("ok") {
            let m = k["meta"]!
            let got = try? Envelopes.decodeFileMeta(k.s("plaintext"))
            c.eq(k.s("name"), got.map { [Array($0.name.unicodeScalars), Array($0.mime.unicodeScalars), Array($0.ext.unicodeScalars)] } ?? [],
                 [Array(m.s("name").unicodeScalars), Array(m.s("mime").unicodeScalars), Array(m.s("ext").unicodeScalars)])
        }
        for k in f.list("errors") { c.eq(k.s("name"), code { try Envelopes.decodeFileMeta(k.s("plaintext")) }, k.s("error")) }
        c.done()
    }

    func testLedgerVectors() throws {
        let v = vectors("ledger.json")
        let c = Cases("ledger")
        for k in v.list("ok") {
            do {
                let l = try RekeyLedger.parse(k.s("text"))
                c.eq("\(k.s("name")) json", l.json, try JSONValue.parse(k.s("text"), code: .malformed))
                let vault = try Vault(accountId: "B4VEN2", activeKid: 1, rawKeys: [1: Envelopes.newItemKey().bytes], retired: [])
                Rekey.restore(vault, l)
                for fp in k.list("retired_fingerprints") { c.eq("\(k.s("name")) restores \(fp)", vault.isRetiredItemKey(fp.stringValue!), true) }
            } catch { c.check(k.s("name"), false, "\(error)") }
        }
        for k in v.list("errors") { c.eq(k.s("name"), code { try RekeyLedger.parse(k.s("text")) }, k.s("error")) }
        c.done()
    }

    func testLedgerBeginAndCompletionVectors() throws {
        let kv = vectors("keyset.json")
        let rekeyed = try Keysets.parse(kv.list("keysets").first { $0["rekey_from"] != nil }!["keyset"]!.jsonString)
        let v = vectors("ledger.json")
        let c = Cases("ledger begin/completion")
        for k in v.list("begin") {
            let snapshot: [(ItemType, String, [BlobRef])] = (0..<k.int("snapshot_count")).map { (.note, "n\($0)", []) }
            let run = { try Rekey.begin(rekeyed, snapshot: snapshot, localItemCount: k.int("local_item_count"), declareEmpty: k["declare_empty"]!.boolValue!) }
            if let e = k["error"]?.stringValue {
                c.eq(k.s("name"), code(run), e)
            } else {
                c.eq(k.s("name"), (try? run())?.declaredEmpty, k["result"]!["declaredEmpty"]!.boolValue!)
            }
        }
        let vault = try Self.vault(vectors("envelope.json")["rekey_vault"]!)
        for k in v.list("completion") {
            let ledger = try RekeyLedger.parse(k.s("ledger"))
            let pull = k.list("pull").map { p in ServerItem(type: try! ItemType.parse(p.s("type")), id: p.s("id"), envelopes: Self.fields(p["envelopes"])) }
            let report = Rekey.verifyComplete(vault, ledger, serverItems: pull)
            c.eq(k.s("name"), "\(report.complete) \(report.problems.count)", "\(k["complete"]!.boolValue!) \(k.int("problems_count"))")
        }
        c.done()
    }
}
