// Round trips with real randomness, the lost-device procedure end to end (crash at every step, a
// conflicting replay, a stale writer, a stale blob), streaming and redacted descriptions.
import Foundation
import XCTest
@testable import RavenCrypto

final class RoundTripTests: XCTestCase {
    func uuid() -> String { UUID().uuidString }  // upper case on purpose: ids are case-insensitive

    func testPBKDF2At650000MeasuredTime() throws {
        var runs = [Double]()
        for _ in 0..<3 {
            let t = Date()
            _ = try Primitives.pbkdf2SHA256(password: Array("correct horse battery staple".utf8), salt: [UInt8](repeating: 0, count: 32), iterations: PBKDF2_ITERATIONS, length: 32)
            runs.append(Date().timeIntervalSince(t) * 1000)
        }
        print("[crypto] PBKDF2-SHA256 \(PBKDF2_ITERATIONS) iterations (CommonCrypto): \(runs.map { String(format: "%.0f", $0) }.joined(separator: " / ")) ms")
        XCTAssertLessThan(runs.min()!, 5000)
    }

    func testSecretKeysRoundTripAndKeepAGivenAccountId() throws {
        for i in 0..<50 {
            let sk = try SecretKeys.generate(accountId: i % 2 == 1 ? "B4VEN2" : nil)
            let s = SecretKeys.format(sk)
            XCTAssertEqual(s.split(separator: "-").map(\.count), [2, 6, 6, 5, 5, 5, 5, 5])
            let back = try SecretKeys.parse(s)
            XCTAssertEqual(back, sk)
        }
    }

    func testKeysetRoundTripSurvivesAServerRoundTrip() throws {
        let sk = try SecretKeys.generate()
        let w = try Keysets.create(password: "hunter2 hunter2", secretKey: sk, state: .migrating)
        let wire = try JSONValue.parse(w.keyset.jsonString, code: .badKeyset)
        XCTAssertEqual(try Keysets.parse(wire.jsonString), w.keyset)
        let back = try Keysets.unlock(wire.jsonString, password: "  hunter2 hunter2 ", secretKey: sk, progress: .none)  // trimmed
        XCTAssertEqual(try back.key(1), try w.vault.key(1))
        XCTAssertEqual(code { try Keysets.unlock(wire.jsonString, password: "hunter2 hunter3", secretKey: sk, progress: .none) }, "unlock_failed")
        let created = wire["vaultKeys"]!.arrayValue![0]["createdAt"]!.stringValue!
        XCTAssertEqual(created.count, 24, created)
        XCTAssertTrue(created.hasSuffix("Z") && created.contains("."), created)
    }

    func testChangeSecretsNewSecretsOpenTheSameVaultKey() throws {
        let sk = try SecretKeys.generate()
        let w = try Keysets.create(password: "old password", secretKey: sk, state: .migrating)
        let sk2 = try SecretKeys.generate(accountId: sk.accountId)
        let c = try Keysets.changeSecrets(w.keyset, password: "old password", secretKey: sk, newPassword: "new password", newSecretKey: sk2, progress: .none)
        XCTAssertNotEqual(c.keyset.salt, w.keyset.salt)
        XCTAssertEqual(try Keysets.unlock(c.keyset, password: "new password", secretKey: sk2, progress: .none).key(1), try w.vault.key(1))
        XCTAssertEqual(code { try Keysets.unlock(c.keyset, password: "old password", secretKey: sk, progress: .none) }, "unlock_failed")
        XCTAssertEqual(code { try Keysets.unlock(c.keyset, password: "new password", secretKey: sk, progress: .none) }, "unlock_failed")
        XCTAssertEqual(code { try Keysets.changeSecrets(w.keyset, password: "old password", secretKey: sk, newPassword: "x", newSecretKey: try SecretKeys.generate(), progress: .none) }, "invalid_argument")
    }

    func testRotationOldEnvelopesStillOpenNewOnesUseTheActiveKid() throws {
        let sk = try SecretKeys.generate()
        let one = try Keysets.create(password: "pw pw pw pw", secretKey: sk, state: .migrating)
        let ik = Envelopes.newItemKey().bytes, id = uuid()
        let old = try Envelopes.seal(one.vault, .note, id: id, field: .title, plaintext: "before", ik: ik)
        let two = try Keysets.rotate(one.keyset, password: "pw pw pw pw", secretKey: sk, progress: .none)
        XCTAssertEqual(two.vault.activeKid, 2)
        XCTAssertEqual(try Envelopes.open(two.vault, .note, id: id, field: .title, envelope: old).plaintext, "before")
        let fresh = try Envelopes.seal(two.vault, .note, id: id, field: .title, plaintext: "after", ik: ik)
        XCTAssertEqual([try Envelopes.kid(old), try Envelopes.kid(fresh)], [1, 2])
        XCTAssertEqual(code { try Envelopes.open(one.vault, .note, id: id, field: .title, envelope: fresh) }, "unknown_kid")
    }

    func testEnvelopesRoundTripAndDifferEachTime() throws {
        let vault = try Keysets.create(password: "pw pw pw pw", secretKey: try SecretKeys.generate(), state: .migrating).vault
        let ik = Envelopes.newItemKey().bytes, id = uuid()
        for text in ["", "x", "ünïcødé 🐦‍⬛", String(repeating: "a", count: 100_000), "\u{FEFF}bom", "e\u{301}"] {
            let a = try Envelopes.seal(vault, .note, id: id, field: .content, plaintext: text, ik: ik)
            let b = try Envelopes.seal(vault, .note, id: id, field: .content, plaintext: text, ik: ik)
            XCTAssertNotEqual(a, b)
            XCTAssertTrue(Envelopes.isEnvelope(a))
            XCTAssertEqual(Array(try Envelopes.open(vault, .note, id: id, field: .content, envelope: a).plaintext.utf8), Array(text.utf8))
            XCTAssertEqual(try Envelopes.readField(vault, .note, id: id, field: .content, value: a, strict: true).encrypted, true)
        }
        XCTAssertFalse(try Envelopes.readField(vault, .note, id: id, field: .title, value: "legacy", strict: false).encrypted)
        XCTAssertEqual(code { try Envelopes.readField(vault, .note, id: id, field: .title, value: "legacy", strict: true) }, "plaintext_rejected")
        XCTAssertEqual(code { try Envelopes.readField(vault, .note, id: id, field: .title, value: "rv1:hello", strict: false) }, "malformed")
        // "rv1:" then a combining mark is still an envelope: detection is bytewise, not by grapheme
        XCTAssertTrue(Envelopes.isEnvelope("rv1:\u{301}"))
        XCTAssertEqual(code { try Envelopes.seal(vault, .note, id: "x", field: .meta, plaintext: "", ik: ik) }, "invalid_argument")
        XCTAssertEqual(code { try Envelopes.seal(vault, .note, id: "a|b", field: .title, plaintext: "", ik: ik) }, "invalid_argument")
        XCTAssertEqual(code { try Envelopes.seal(vault, .note, id: "x", field: .title, plaintext: "", ik: [UInt8](repeating: 0, count: 16)) }, "invalid_argument")
        XCTAssertEqual(code { try Envelopes.sealFixed(vault, .note, id: "x", field: .title, plaintext: "", ik: ik, kid: 9, ikNonce: nil, nonce: nil) }, "unknown_kid")
        XCTAssertEqual(code { try Envelopes.sealFixed(vault, .note, id: "x", field: .title, plaintext: "", ik: ik, kid: 0, ikNonce: nil, nonce: nil) }, "invalid_argument")
    }

    func testFileMetaJSON() throws {
        let m = FileMeta(name: "Grüße – plan.pdf", mime: "application/pdf", ext: "pdf")
        XCTAssertEqual(Envelopes.encodeFileMeta(m), "{\"name\":\"Grüße – plan.pdf\",\"mime\":\"application/pdf\",\"ext\":\"pdf\"}")
        XCTAssertEqual(try Envelopes.decodeFileMeta(Envelopes.encodeFileMeta(m)), m)
        let odd = FileMeta(name: "\u{FEFF}a\"b\\c\n\u{1}\u{7f}\u{2028}", mime: "x", ext: "y")
        XCTAssertEqual(Envelopes.encodeFileMeta(odd), "{\"name\":\"\u{FEFF}a\\\"b\\\\c\\n\\u0001\u{7f}\u{2028}\",\"mime\":\"x\",\"ext\":\"y\"}")
        XCTAssertEqual(Array(try Envelopes.decodeFileMeta(Envelopes.encodeFileMeta(odd)).name.unicodeScalars), Array(odd.name.unicodeScalars))
        XCTAssertEqual(try Envelopes.decodeFileMeta("{\"ext\":\"x\",\"mime\":\"y\",\"name\":\"z\",\"extra\":1}"), FileMeta(name: "z", mime: "y", ext: "x"))
        XCTAssertEqual(code { try Envelopes.decodeFileMeta("{\"name\":1}") }, "malformed")
        XCTAssertEqual(code { try Envelopes.decodeFileMeta("nope") }, "malformed")
    }

    func testBlobsRoundTripAtChunkEdgesAndStream() throws {
        let ref = BlobRef(type: .hnote, itemId: uuid(), blobId: uuid(), kind: .background)
        let ik = Envelopes.newItemKey().bytes
        let vault = try Vault(accountId: "B4VEN2", activeKid: 1, rawKeys: [1: [UInt8](repeating: 9, count: 32)], retired: [])
        for n in [0, 1, CHUNK_SIZE - 1, CHUNK_SIZE, CHUNK_SIZE + 1, 2 * CHUNK_SIZE] {
            let plain = Primitives.randomBytes(n)
            let a = try Blobs.encrypt(vault, ik: ik, ref: ref, plaintext: plain)
            let b = try Blobs.encrypt(vault, ik: ik, ref: ref, plaintext: plain)
            XCTAssertNotEqual(Array(a.prefix(64)), Array(b.prefix(64)))
            XCTAssertEqual(a.count, Blobs.encryptedLength(n))
            XCTAssertEqual(try Blobs.decrypt(ik: ik, ref: ref, data: a), plain)
        }
        // a stream that ends without a chunk marked last fails; nothing of the unverified tail is released
        let ct = try Blobs.encrypt(vault, ik: ik, ref: ref, plaintext: [UInt8](repeating: 7, count: CHUNK_SIZE * 2 + 5))
        let d = try RVB1Decryptor(ik: ik, ref: ref)
        XCTAssertEqual(try d.update(Array(ct[0..<36 + 2 * (CHUNK_SIZE + 16)])).count, CHUNK_SIZE)
        XCTAssertEqual(code { try d.finish() }, "decrypt_failed")
        var padded = try Blobs.encrypt(vault, ik: ik, ref: ref, plaintext: [UInt8](repeating: 1, count: CHUNK_SIZE))
        padded += [UInt8](repeating: 0, count: 16)
        XCTAssertEqual(code { try Blobs.decrypt(ik: ik, ref: ref, data: padded) }, "malformed")
    }

    func testSecretsNeverAppearInDescriptions() throws {
        let sk = try SecretKeys.parse("R1-B4VEN2-2Q99CF-8B5JH-CK1P8-HXRG1-CPGNC-EJRC7")
        let vault = try Vault(accountId: "B4VEN2", activeKid: 1, rawKeys: [1: [UInt8](repeating: 0xab, count: 32)], retired: [])
        let ik = try ItemKey([UInt8](repeating: 0xcd, count: 32))
        let qr = try SetupQR.parse("raven-setup:v1?server=https%3A%2F%2Fr.example&token=supersecret&sk=R1-B4VEN2-2Q99CF-8B5JH-CK1P8-HXRG1-CPGNC-EJRC7")
        let auk = try KDF.deriveAukParts(password: "pw", secretKey: sk, salt: [UInt8](repeating: 0, count: 16), iterations: 1)
        var dumped = ""
        for x in [sk, vault, ik, qr, auk] as [Any] { dump(x, to: &dumped) }
        let all = "\(sk) \(vault) \(ik) \(qr) \(auk) \(String(reflecting: sk)) \(String(reflecting: ik)) \(dumped)"
        for leak in ["2Q99CF", "171", "205", "supersecret", "21, 210", "15d2963d"] { XCTAssertFalse(all.contains(leak), "\(leak) leaked in \(all)") }
        XCTAssertTrue(all.contains("redacted"))
    }

    func testKidExhaustedIsCheckedBeforeThePassword() throws {
        let sk = try SecretKeys.generate()
        let w = try Keysets.create(password: "pw pw pw pw", secretKey: sk, state: .migrating)
        var vk = w.keyset.json["vaultKeys"]!.arrayValue!
        vk[0] = vk[0].setting("kid", .int(65535))
        let j = w.keyset.json.setting("vaultKeys", .array(vk)).setting("activeKid", .int(65535))
        XCTAssertEqual(code { try Keysets.rotate(j.jsonString, password: "wrong", secretKey: sk, progress: .none) }, "kid_exhausted")
        XCTAssertEqual(code { try Keysets.rekey(j.jsonString, password: "wrong", secretKey: sk, newPassword: "x", newSecretKey: sk, progress: .none) }, "kid_exhausted")
    }

    // MARK: lost a device, end to end

    func testLostDeviceCrashAtEveryStepReplayStaleWriterAndStaleBlob() throws {
        let sk = try SecretKeys.generate()
        let setup = try Keysets.create(password: "old password", secretKey: sk, state: .encrypted)
        let ik = Envelopes.newItemKey(), fik = Envelopes.newItemKey()
        let n = uuid(), f = uuid()
        let fref = BlobRef(type: .file, itemId: f, blobId: f, kind: .original)
        var rowN: FieldEnvelopes = [(.title, try Envelopes.seal(setup.vault, .note, id: n, field: .title, plaintext: "secret plans", ik: ik.bytes)),
                                    (.content, try Envelopes.seal(setup.vault, .note, id: n, field: .content, plaintext: "more secrets", ik: ik.bytes))]
        var rowF: FieldEnvelopes = [(.meta, try Envelopes.seal(setup.vault, .file, id: f, field: .meta, plaintext: Envelopes.encodeFileMeta(FileMeta(name: "x.png", mime: "image/png", ext: "png")), ik: fik.bytes))]
        var blobs = [try Blobs.encrypt(setup.vault, ik: fik.bytes, ref: fref, plaintext: Array("png bytes".utf8))]
        let sk2 = try SecretKeys.generate(accountId: sk.accountId)
        let re = try Keysets.rekey(setup.keyset, password: "old password", secretKey: sk, newPassword: "new password", newSecretKey: sk2, progress: .none)
        let unlockNew = { try Keysets.unlock(re.keyset, password: "new password", secretKey: sk2, progress: .none) }
        func pull() -> [ServerItem] {
            let b = blobs.last!
            return [ServerItem(type: .note, id: n, envelopes: rowN),
                    ServerItem(type: .file, id: f, envelopes: rowF, blobs: [ServerBlob(ref: fref, head: Array(b[0..<Blobs.keyCheckLength(b.count)]), length: b.count)])]
        }
        let kn = "note:\(n.lowercased())", kf = "file:\(f.lowercased())"
        var ledger = try Rekey.begin(re.keyset, snapshot: [(.note, n, []), (.file, f, [fref])], localItemCount: 2, declareEmpty: false)
        var saved = ""
        func persist() { saved = ledger.json.jsonString }
        func restart() throws -> Vault {
            let v = try unlockNew()
            ledger = try RekeyLedger(json: try JSONValue.parse(saved, code: .malformed))
            Rekey.restore(v, ledger)
            return v
        }
        var v = try unlockNew()

        // another trusted device edits N before the re-key reaches it: its old item key is refused
        let other = try unlockNew()
        let openedOld = try Envelopes.open(other, .note, id: n, field: .title, envelope: rowN[0].1)
        XCTAssertTrue(openedOld.mustRekey)
        XCTAssertEqual(code { try Envelopes.seal(other, .note, id: n, field: .title, plaintext: "too early", ik: openedOld.ik.bytes) }, "retired_item_key")

        // N: prepare, persist, CRASH before push
        try Rekey.prepareItem(v, &ledger, .note, id: n, server: rowN)
        persist()
        v = try restart()
        XCTAssertEqual(ledger.items[kn]!.state, ItemState.sealed)
        XCTAssertEqual(code { try Envelopes.seal(v, .note, id: n, field: .title, plaintext: "x", ik: ik.bytes) }, "retired_item_key")
        // the push lands, CRASH before onFieldsPushed is persisted
        rowN = ledger.items[kn]!.newEnvelopes!
        v = try restart()
        try Rekey.onFieldsConflict(v, &ledger, .note, id: n, server: rowN)
        XCTAssertEqual(ledger.items[kn]!.state, ItemState.pushed)
        try Rekey.finishItem(&ledger, .note, id: n)

        // F: blobs never go before the fields are pushed
        try Rekey.prepareItem(v, &ledger, .file, id: f, server: rowF)
        XCTAssertEqual(code { try Rekey.blobStep(v, &ledger, .file, id: f, ref: fref, serverBytes: blobs.last!) }, "invalid_argument")
        let oldMeta = rowF[0].1
        rowF = ledger.items[kf]!.newEnvelopes!
        try Rekey.onFieldsPushed(&ledger, .file, id: f)
        let newFp = ledger.items[kf]!.newIkFp
        // the server replays the old meta: re-apply the SAME new key
        rowF = [(.meta, oldMeta)]
        try Rekey.onFieldsConflict(v, &ledger, .file, id: f, server: rowF)
        XCTAssertEqual(ledger.items[kf]!.state, ItemState.sealed)
        XCTAssertEqual(ledger.items[kf]!.newIkFp, newFp)
        rowF = ledger.items[kf]!.newEnvelopes!
        try Rekey.onFieldsPushed(&ledger, .file, id: f)

        // a reader between fields and blob: the new key doesn't open the old blob, which is intact
        let newFik = try Envelopes.open(v, .file, id: f, field: .meta, envelope: rowF[0].1).ik
        XCTAssertEqual(code { try Blobs.decrypt(ik: newFik.bytes, ref: fref, data: blobs.last!) }, "decrypt_failed")
        XCTAssertEqual(try Blobs.decrypt(ik: fik.bytes, ref: fref, data: blobs.last!), Array("png bytes".utf8))

        // blob: upload (old version kept), CRASH before confirm
        let upload = try Rekey.blobStep(v, &ledger, .file, id: f, ref: fref, serverBytes: blobs.last!)!
        blobs.append(upload)
        XCTAssertFalse(try Rekey.oldBlobDeletable(ledger, .file, id: f, ref: fref))
        persist()
        v = try restart()
        XCTAssertNil(try Rekey.blobStep(v, &ledger, .file, id: f, ref: fref, serverBytes: blobs.last!))
        var report = Rekey.verifyComplete(v, ledger, serverItems: pull())
        XCTAssertFalse(report.complete)
        XCTAssertEqual(code { try Keysets.dropRetiredKeys(re.keyset, completion: report, progress: .none) }, "rekey_incomplete")
        try Rekey.confirmBlob(v, &ledger, .file, id: f, ref: fref, storedBytes: blobs.last!)
        XCTAssertTrue(try Rekey.oldBlobDeletable(ledger, .file, id: f, ref: fref))
        blobs = [blobs.last!]
        XCTAssertEqual(ledger.items[kf]!.state, ItemState.done)

        // a stale writer with an item key cached from before the re-key
        let stale = try unlockNew()
        rowN = [(.title, try Envelopes.seal(stale, .note, id: n, field: .title, plaintext: "stale edit", ik: ik.bytes)),
                (.content, try Envelopes.seal(stale, .note, id: n, field: .content, plaintext: "more secrets", ik: ik.bytes))]
        report = Rekey.verifyComplete(v, ledger, serverItems: pull())
        XCTAssertEqual(report.problems, ["\(kn): item key is not the one the re-key wrote"])
        try Rekey.reopenItem(&ledger, .note, id: n)
        try Rekey.prepareItem(v, &ledger, .note, id: n, server: rowN)
        rowN = ledger.items[kn]!.newEnvelopes!
        try Rekey.onFieldsPushed(&ledger, .note, id: n)
        try Rekey.finishItem(&ledger, .note, id: n)

        // a stale writer replaces F's blob under the old file key: caught by the §7.4 check, re-keyed
        let staleBlob = try Blobs.encrypt(setup.vault, ik: fik.bytes, ref: fref, plaintext: Array("stale png".utf8))
        blobs = [staleBlob]
        report = Rekey.verifyComplete(v, ledger, serverItems: pull())
        XCTAssertEqual(report.problems.count, 1)
        XCTAssertTrue(report.problems.first?.hasPrefix("\(kf): blob original/") == true, "\(report.problems)")
        XCTAssertEqual(code { try Blobs.encrypt(v, ik: fik.bytes, ref: fref, plaintext: [1]) }, "retired_item_key")
        try Rekey.trackBlob(&ledger, .file, id: f, ref: fref)
        XCTAssertEqual(ledger.items[kf]!.state, ItemState.pushed)
        let up2 = try Rekey.blobStep(v, &ledger, .file, id: f, ref: fref, serverBytes: staleBlob)!
        try Rekey.confirmBlob(v, &ledger, .file, id: f, ref: fref, storedBytes: up2)
        blobs = [up2]

        report = Rekey.verifyComplete(v, ledger, serverItems: pull())
        XCTAssertEqual(report, RekeyCompletion(rekeyKid: 2, complete: true, problems: []))
        let done = try Keysets.dropRetiredKeys(re.keyset, completion: report, progress: .none)
        let progress = try Keysets.advanceProgress(.none, re.keyset, v, keychainKids: [])
        let after = try Keysets.unlock(done, password: "new password", secretKey: sk2, progress: progress)
        XCTAssertEqual(try Envelopes.open(after, .note, id: n, field: .title, envelope: rowN[0].1).plaintext, "stale edit")
        let fikAfter = try Envelopes.open(after, .file, id: f, field: .meta, envelope: rowF[0].1).ik
        XCTAssertEqual(try Blobs.decrypt(ik: fikAfter.bytes, ref: fref, data: blobs[0]), Array("stale png".utf8))
        // the lost device: its cached kid 1 and old item keys open nothing now
        XCTAssertEqual(code { try Envelopes.open(setup.vault, .note, id: n, field: .title, envelope: rowN[0].1) }, "unknown_kid")
        XCTAssertEqual(code { try Blobs.decrypt(ik: fik.bytes, ref: fref, data: blobs[0]) }, "decrypt_failed")
        XCTAssertEqual(code { try Envelopes.open(after, .file, id: f, field: .meta, envelope: oldMeta) }, "unknown_kid")
        // re-enrolment by password: the Keychain still has kid 1 → sticky retired and forgotten
        let enrolled = try Keysets.advanceProgress(KeysetProgress(highestActiveKid: 1, sawEncrypted: true), done, after, keychainKids: [1])
        XCTAssertEqual(enrolled.retiredKids, [1])
        XCTAssertEqual(Keysets.kidsToForget(done, enrolled, after, keychainKids: [1]), [1])
        XCTAssertEqual(code { try Keysets.unlock(setup.keyset, password: "old password", secretKey: sk, progress: enrolled) }, "keyset_rollback")
    }

    func testRekeyItemRefusesMixedItemKeysAndAnUnchangedKey() throws {
        let sk = try SecretKeys.generate()
        let setup = try Keysets.create(password: "old password", secretKey: sk, state: .migrating)
        let ik = Envelopes.newItemKey(), n = uuid()
        let title = try Envelopes.seal(setup.vault, .note, id: n, field: .title, plaintext: "a", ik: ik.bytes)
        let content = try Envelopes.seal(setup.vault, .note, id: n, field: .content, plaintext: "b", ik: ik.bytes)
        let other = try Envelopes.seal(setup.vault, .note, id: n, field: .content, plaintext: "x", ik: Envelopes.newItemKey().bytes)
        let re = try Keysets.rekey(setup.keyset, password: "old password", secretKey: sk, newPassword: "n", newSecretKey: try SecretKeys.generate(accountId: sk.accountId), progress: .none)
        XCTAssertEqual(code { try Envelopes.rekeyItem(re.vault, .note, id: n, envelopes: [(.title, title), (.content, other)]) }, "item_key_mismatch")
        XCTAssertEqual(code { try Envelopes.rekeyItemFixed(re.vault, .note, id: n, envelopes: [(.title, title), (.content, content)], newIk: ik.bytes, nonces: []) }, "invalid_argument")
        let r = try Envelopes.rekeyItem(re.vault, .note, id: n, envelopes: [(.title, title), (.content, content)])
        XCTAssertFalse(try Envelopes.open(re.vault, .note, id: n, field: .title, envelope: r.envelopes[0].1).mustRekey)
    }

    // MARK: API misuse (PR #140 review)

    /// A finished encryptor can't seal again: a second final chunk under the same key and nonce
    /// would leak the keystream and the GHASH key. Same for a finished decryptor.
    func testBlobEncryptorIsSpentAfterFinish() throws {
        let vault = try Vault(accountId: "B4VEN2", activeKid: 1, rawKeys: [1: [UInt8](repeating: 9, count: 32)], retired: [])
        let ik = Envelopes.newItemKey().bytes
        let ref = BlobRef(type: .file, itemId: "f", blobId: "f", kind: .original)
        let e = try RVB1Encryptor(vault, ik: ik, ref: ref)
        let ct = try e.update(Array("first".utf8)) + (try e.finish())
        XCTAssertEqual(code { try e.update(Array("second".utf8)) }, "invalid_argument")
        XCTAssertEqual(code { try e.finish() }, "invalid_argument")
        XCTAssertEqual(try Blobs.decrypt(ik: ik, ref: ref, data: ct), Array("first".utf8))
        let d = try RVB1Decryptor(ik: ik, ref: ref)
        _ = try d.update(ct)
        XCTAssertEqual(try d.finish(), Array("first".utf8))
        XCTAssertEqual(code { try d.finish() }, "invalid_argument")
        XCTAssertEqual(code { try d.update([1]) }, "invalid_argument")
    }

    /// Rotating, re-keying or changing secrets keeps the device's sticky retired kids (§5.5).
    func testRotateRekeyAndChangeSecretsKeepStickyRetiredKids() throws {
        let sk = try SecretKeys.generate()
        let one = try Keysets.create(password: "pw pw pw pw", secretKey: sk, state: .encrypted)
        let two = try Keysets.rotate(one.keyset, password: "pw pw pw pw", secretKey: sk, progress: .none)
        let seen = KeysetProgress(highestActiveKid: 2, sawEncrypted: true, retiredKids: [1])
        let three = try Keysets.rotate(two.keyset, password: "pw pw pw pw", secretKey: sk, progress: seen)
        XCTAssertTrue(three.vault.isRetired(1))
        XCTAssertEqual(three.keyset.vaultKeys.first { $0.kid == 1 }?.retired, true)
        let sk2 = try SecretKeys.generate(accountId: sk.accountId)
        let re = try Keysets.rekey(two.keyset, password: "pw pw pw pw", secretKey: sk, newPassword: "new", newSecretKey: sk2, progress: seen)
        XCTAssertTrue(re.vault.isRetired(1) && re.vault.isRetired(2) && !re.vault.isRetired(3))
        let ch = try Keysets.changeSecrets(two.keyset, password: "pw pw pw pw", secretKey: sk, newPassword: "new", newSecretKey: sk2, progress: seen)
        XCTAssertEqual(ch.keyset.vaultKeys.first { $0.kid == 1 }?.retired, true)
    }

    /// Duplicate JSON members are refused everywhere (§1), unlike JSONDecoder (first wins).
    func testDuplicateMembersAreRefused() {
        XCTAssertEqual(code { try JSONValue.parse("{\"a\":1,\"a\":2}", code: .malformed) }, "malformed")
        XCTAssertEqual(code { try JSONValue.parse("{\"a\":1,\"\\u0061\":2}", code: .malformed) }, "malformed")
        XCTAssertEqual(code { try JSONValue.parse("{\"x\":[{\"k\":1,\"k\":1}]}", code: .badKeyset) }, "bad_keyset")
        // canonically-equivalent but different code points are different names
        XCTAssertEqual(code { try JSONValue.parse("{\"\u{e9}\":1,\"e\u{301}\":2}", code: .malformed) }, "no error")
        XCTAssertEqual(code { try JSONValue.parse("[1,]", code: .malformed) }, "malformed")
        XCTAssertEqual(code { try JSONValue.parse("\"\\ud800\"", code: .malformed) }, "malformed")
        XCTAssertEqual(try JSONValue.parse("650000", code: .malformed), .int(650000))
        XCTAssertEqual(code { try JSONValue.parse("1 2", code: .malformed) }, "malformed")
    }

    /// Step 5 fails closed on an empty snapshot (§5.7.4): an item-less ledger is complete only if
    /// the vault was declared empty at begin, and a declared-empty vault must still pull empty.
    func testVerificationOverAnEmptySnapshotFailsClosedUnlessDeclaredEmpty() throws {
        let sk = try SecretKeys.generate()
        let one = try Keysets.create(password: "pw pw pw pw", secretKey: sk, state: .encrypted)
        let re = try Keysets.rekey(one.keyset, password: "pw pw pw pw", secretKey: sk, newPassword: "new",
                                   newSecretKey: try SecretKeys.generate(accountId: sk.accountId), progress: .none)
        let report = Rekey.verifyComplete(re.vault, try Rekey.begin(re.keyset, snapshot: [], localItemCount: 0, declareEmpty: false), serverItems: [])
        XCTAssertFalse(report.complete)
        XCTAssertEqual(report.problems, ["empty snapshot: the vault was not declared empty at begin"])
        XCTAssertEqual(code { try Keysets.dropRetiredKeys(re.keyset, completion: report, progress: .none) }, "rekey_incomplete")
        let laundered = try RekeyLedger.parse("{\"format\":1,\"rekeyKid\":2,\"retiredKids\":[1],\"declaredEmpty\":false,\"items\":{}}")
        XCTAssertFalse(Rekey.verifyComplete(re.vault, laundered, serverItems: []).complete)
        // a server withholding everything can't make this device declare empty
        XCTAssertEqual(code { try Rekey.begin(re.keyset, snapshot: [], localItemCount: 5, declareEmpty: true) }, "invalid_argument")
        XCTAssertEqual(code { try Rekey.begin(re.keyset, snapshot: [(.note, "n", [])], localItemCount: 0, declareEmpty: true) }, "invalid_argument")
        // the owner's declared-empty vault completes over an empty pull and drops the retired keys
        let declared = try Rekey.begin(re.keyset, snapshot: [], localItemCount: 0, declareEmpty: true)
        let ok = Rekey.verifyComplete(re.vault, declared, serverItems: [])
        XCTAssertTrue(ok.complete, "\(ok.problems)")
        XCTAssertEqual(try Keysets.dropRetiredKeys(re.keyset, completion: ok, progress: .none).retiredKids, [])
        XCTAssertTrue(try RekeyLedger.parse(declared.json.jsonString).declaredEmpty)
    }

    /// The production API refuses misuse at compile time. A scratch package builds RavenCrypto as a
    /// client sees it (no @testable); then the control file and every misuse file are type-checked
    /// the same way against that module. The control must pass; each misuse must fail with its
    /// specific diagnostic.
    func testProductionAPIRefusesMisuseAtCompileTime() throws {
        let pkg = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../..").standardized
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ravencrypto-misuse-\(UUID().uuidString)")
        let src = dir.appendingPathComponent("Sources/Misuse")
        try FileManager.default.createDirectory(at: src, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try """
        // swift-tools-version:5.9
        import PackageDescription
        let package = Package(name: "Misuse", platforms: [.macOS(.v13)],
            dependencies: [.package(path: "\(pkg.path)")],
            targets: [.target(name: "Misuse", dependencies: [.product(name: "RavenCrypto", package: "swift")])])
        """.write(to: dir.appendingPathComponent("Package.swift"), atomically: true, encoding: .utf8)
        try "import RavenCrypto\n".write(to: src.appendingPathComponent("Empty.swift"), atomically: true, encoding: .utf8)
        let (buildStatus, buildOut) = try run(["swift", "build", "--package-path", dir.path])
        XCTAssertEqual(buildStatus, 0, buildOut)
        let module = FileManager.default.enumerator(at: dir.appendingPathComponent(".build"), includingPropertiesForKeys: nil)?
            .compactMap { $0 as? URL }
            .first { $0.lastPathComponent == "RavenCrypto.swiftmodule" && $0.path.contains("/Products/") }
        let moduleDir = try XCTUnwrap(module, "RavenCrypto.swiftmodule not found").deletingLastPathComponent()
        func typecheck(_ name: String, _ body: String) throws -> (Int32, String) {
            let file = dir.appendingPathComponent("\(name).swift")
            try "import RavenCrypto\n\(body)\n".write(to: file, atomically: true, encoding: .utf8)
            return try run(["xcrun", "swiftc", "-typecheck", "-I", moduleDir.path, file.path])
        }
        let control = """
            func f(v: Vault, ik: [UInt8], j: String, sk: SecretKey, k: Keyset, t: String, c: RekeyCompletion) throws {
                _ = try Envelopes.seal(v, .note, id: "x", field: .title, plaintext: "t", ik: ik)
                _ = try Keysets.unlock(j, password: "p", secretKey: sk, progress: .none)
                _ = try Keysets.rotate(k, password: "p", secretKey: sk, progress: .none)
                _ = try Keysets.advanceProgress(.none, k, v, keychainKids: [])
                _ = try Keysets.dropRetiredKeys(j, completion: c, progress: .none)
                _ = try RekeyLedger.parse(t)
                _ = try Rekey.begin(k, snapshot: [], localItemCount: 0, declareEmpty: false)
                _ = try RVB1Encryptor(v, ik: ik, ref: BlobRef(type: .file, itemId: "f", blobId: "f", kind: .original))
            }
            """
        let (controlStatus, controlOut) = try typecheck("control", control)
        XCTAssertEqual(controlStatus, 0, "the control file must type-check against the public API:\n\(controlOut)")
        // name: (body, the diagnostic it must produce)
        let cases: [String: (String, String)] = [
            "sealKid": ("func f(v: Vault, ik: [UInt8]) throws { _ = try Envelopes.seal(v, .note, id: \"x\", field: .title, plaintext: \"t\", ik: ik, kid: 1) }",
                        "extra argument 'kid' in call"),
            "sealFixed": ("func f(v: Vault, ik: [UInt8]) throws { _ = try Envelopes.sealFixed(v, .note, id: \"x\", field: .title, plaintext: \"t\", ik: ik, kid: nil, ikNonce: nil, nonce: nil) }",
                          "'sealFixed' is inaccessible due to 'internal' protection level"),
            "blobSalt": ("func f(v: Vault, ik: [UInt8], r: BlobRef) throws { _ = try Blobs.encrypt(v, ik: ik, ref: r, plaintext: [], salt: []) }",
                         "extra argument 'salt' in call"),
            "encryptorSalt": ("func f(v: Vault, ik: [UInt8], r: BlobRef) throws { _ = try RVB1Encryptor(v, ik: ik, ref: r, fixedSalt: []) }",
                              "extra argument 'fixedSalt' in call"),
            "forgedReport": ("func f() -> RekeyCompletion { RekeyCompletion(rekeyKid: 2, complete: true, problems: []) }",
                             "'RekeyCompletion' initializer is inaccessible due to 'internal' protection level"),
            "forgedLedger": ("func f() -> RekeyLedger { RekeyLedger(rekeyKid: 2, retiredKids: [1], declaredEmpty: true, items: [:]) }",
                             "'RekeyLedger' initializer is inaccessible due to 'internal' protection level"),
            "ledgerFromValue": ("func f(v: JSONValue) throws -> RekeyLedger { try RekeyLedger(json: v) }",
                                "'RekeyLedger' initializer is inaccessible due to 'internal' protection level"),
            "keysetFromValue": ("func f(v: JSONValue, sk: SecretKey) throws { _ = try Keysets.unlock(v, password: \"p\", secretKey: sk, progress: .none) }",
                                "static method 'unlock(_:password:secretKey:progress:)' requires that 'JSONValue' conform to 'KeysetJSON'"),
            "unlockNoProgress": ("func f(j: String, sk: SecretKey) throws { _ = try Keysets.unlock(j, password: \"p\", secretKey: sk) }",
                                 "missing argument for parameter 'progress' in call"),
            "rotateNoProgress": ("func f(j: String, sk: SecretKey) throws { _ = try Keysets.rotate(j, password: \"p\", secretKey: sk) }",
                                 "missing argument for parameter 'progress' in call"),
            "advanceNoKeychain": ("func f(p: KeysetProgress, k: Keyset, v: Vault) throws { _ = try Keysets.advanceProgress(p, k, v) }",
                                  "missing argument for parameter 'keychainKids' in call"),
            "dropNoProgress": ("func f(j: String, c: RekeyCompletion) throws { _ = try Keysets.dropRetiredKeys(j, completion: c) }",
                               "missing argument for parameter 'progress' in call"),
            "vectorInputs": ("func f() { _ = VectorInputs() }", "cannot find 'VectorInputs' in scope"),
            "beginNoLocalState": ("func f(k: Keyset) throws { _ = try Rekey.begin(k, snapshot: []) }",
                                  "missing arguments for parameters 'localItemCount', 'declareEmpty' in call"),
            "prepareFixed": ("func f(v: Vault, l: inout RekeyLedger) throws { _ = try Rekey.prepareItemFixed(v, &l, .note, id: \"x\", server: [], newIk: nil, nonces: []) }",
                             "'prepareItemFixed' is inaccessible due to 'internal' protection level"),
        ]
        for (name, (body, diagnostic)) in cases.sorted(by: { $0.key < $1.key }) {
            let (status, out) = try typecheck(name, body)
            XCTAssertNotEqual(status, 0, "\(name) type-checked, but the production API must refuse it")
            XCTAssertTrue(out.contains("error: \(diagnostic)"), "\(name): expected \"error: \(diagnostic)\", got:\n\(out)")
        }
        print("[misuse] \(cases.count) refused with their specific diagnostics, 1 control type-checked")
    }

    func run(_ args: [String]) throws -> (Int32, String) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        p.arguments = args
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        try p.run()
        let out = String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        p.waitUntilExit()
        return (p.terminationStatus, out)
    }
}
