//! Round trips with real randomness, the lost-device procedure end to end (crash at every
//! step, a conflicting replay, a stale writer), streaming I/O and redacted `Debug`.
mod common;

use std::collections::BTreeMap;
use std::time::Instant;

use common::code;
use raven_crypto::primitives::{pbkdf2_sha256, random_array};
use raven_crypto::*;
use serde_json::Value;

fn uuid() -> String {
    let b: [u8; 16] = random_array();
    let h = raven_crypto::bytes::to_hex(&b);
    format!("{}-{}-{}-{}-{}", &h[0..8], &h[8..12], &h[12..16], &h[16..20], &h[20..32])
}

#[test]
fn pbkdf2_650000_measured_time() {
    let mut runs = vec![];
    for _ in 0..3 {
        let t = Instant::now();
        pbkdf2_sha256(b"correct horse battery staple", &[0u8; 32], PBKDF2_ITERATIONS, 32).unwrap();
        runs.push(t.elapsed().as_secs_f64() * 1000.0);
    }
    let profile = if cfg!(debug_assertions) { "debug" } else { "release" };
    println!(
        "[crypto] PBKDF2-SHA256 {} iterations (ring, {profile}): {} ms",
        PBKDF2_ITERATIONS,
        runs.iter().map(|r| format!("{r:.0}")).collect::<Vec<_>>().join(" / ")
    );
    assert!(runs.iter().cloned().fold(f64::MAX, f64::min) < 5000.0);
}

#[test]
fn secret_keys_round_trip_and_keep_a_given_account_id() {
    for i in 0..50 {
        let sk = generate_secret_key(if i % 2 == 1 { Some("B4VEN2") } else { None }).unwrap();
        let s = format_secret_key(&sk);
        let groups: Vec<&str> = s.split('-').collect();
        assert_eq!(groups.iter().map(|g| g.len()).collect::<Vec<_>>(), vec![2, 6, 6, 5, 5, 5, 5, 5]);
        let back = parse_secret_key(&s).unwrap();
        assert_eq!(back.account_id(), sk.account_id());
        assert_eq!(back.bytes(), sk.bytes());
    }
}

#[test]
fn keyset_round_trip_survives_a_server_round_trip() {
    let sk = generate_secret_key(None).unwrap();
    let w = create_keyset("hunter2 hunter2", &sk, &WriteOptions::default()).unwrap();
    let wire: Value = serde_json::from_str(&w.keyset.to_json_string()).unwrap();
    assert_eq!(parse_keyset(&wire).unwrap(), w.keyset);
    let back = unlock_keyset(&wire, "  hunter2 hunter2 ", &sk, &NO_PROGRESS).unwrap(); // trimmed
    assert_eq!(back.key(1).unwrap(), w.vault.key(1).unwrap());
    assert_eq!(code(unlock_keyset(&wire, "hunter2 hunter3", &sk, &NO_PROGRESS)), "unlock_failed");
    // createdAt looks like JavaScript's toISOString
    let created = wire["vaultKeys"][0]["createdAt"].as_str().unwrap();
    assert_eq!(created.len(), 24, "{created}");
    assert!(created.ends_with('Z') && &created[10..11] == "T" && &created[19..20] == ".", "{created}");
}

#[test]
fn change_secrets_new_secrets_open_the_same_vault_key() {
    let sk = generate_secret_key(None).unwrap();
    let w = create_keyset("old password", &sk, &WriteOptions::default()).unwrap();
    let sk2 = generate_secret_key(Some(sk.account_id())).unwrap();
    let c =
        change_secrets(w.keyset.json(), "old password", &sk, "new password", &sk2, &WriteOptions::default())
            .unwrap();
    assert_ne!(c.keyset.salt, w.keyset.salt);
    let back = unlock_keyset(c.keyset.json(), "new password", &sk2, &NO_PROGRESS).unwrap();
    assert_eq!(back.key(1).unwrap(), w.vault.key(1).unwrap());
    assert_eq!(code(unlock_keyset(c.keyset.json(), "old password", &sk, &NO_PROGRESS)), "unlock_failed");
    assert_eq!(code(unlock_keyset(c.keyset.json(), "new password", &sk, &NO_PROGRESS)), "unlock_failed");
    let other = generate_secret_key(None).unwrap();
    assert_eq!(
        code(change_secrets(w.keyset.json(), "old password", &sk, "x", &other, &WriteOptions::default())),
        "invalid_argument"
    );
}

#[test]
fn rotation_old_envelopes_still_open_new_ones_use_the_active_kid() {
    let sk = generate_secret_key(None).unwrap();
    let one = create_keyset("pw pw pw pw", &sk, &WriteOptions::default()).unwrap();
    let ik = new_item_key();
    let id = uuid();
    let old =
        seal_field(&one.vault, ItemType::Note, &id, Field::Title, "before", &ik[..], &SealOptions::default())
            .unwrap();
    let two = rotate_vault_key(one.keyset.json(), "pw pw pw pw", &sk, &WriteOptions::default()).unwrap();
    assert_eq!(two.vault.active_kid(), 2);
    assert_eq!(open_field(&two.vault, ItemType::Note, &id, Field::Title, &old).unwrap().plaintext, "before");
    let fresh =
        seal_field(&two.vault, ItemType::Note, &id, Field::Title, "after", &ik[..], &SealOptions::default())
            .unwrap();
    assert_eq!((envelope_kid(&old).unwrap(), envelope_kid(&fresh).unwrap()), (1, 2));
    assert_eq!(code(open_field(&one.vault, ItemType::Note, &id, Field::Title, &fresh)), "unknown_kid");
}

#[test]
fn envelopes_round_trip_and_differ_each_time() {
    let sk = generate_secret_key(None).unwrap();
    let vault = create_keyset("pw pw pw pw", &sk, &WriteOptions::default()).unwrap().vault;
    let ik = new_item_key();
    let id = uuid();
    for text in [String::new(), "x".into(), "ünïcødé 🐦‍⬛".into(), "a".repeat(100_000)] {
        let a =
            seal_field(&vault, ItemType::Note, &id, Field::Content, &text, &ik[..], &SealOptions::default())
                .unwrap();
        let b =
            seal_field(&vault, ItemType::Note, &id, Field::Content, &text, &ik[..], &SealOptions::default())
                .unwrap();
        assert_ne!(a, b);
        assert!(is_envelope(&a));
        assert_eq!(open_field(&vault, ItemType::Note, &id, Field::Content, &a).unwrap().plaintext, text);
        assert_eq!(
            read_field(&vault, ItemType::Note, &id, Field::Content, &a, true).unwrap(),
            ReadField { plaintext: text.clone(), encrypted: true }
        );
    }
    assert!(!read_field(&vault, ItemType::Note, &id, Field::Title, "legacy", false).unwrap().encrypted);
    assert_eq!(
        code(read_field(&vault, ItemType::Note, &id, Field::Title, "legacy", true)),
        "plaintext_rejected"
    );
    assert_eq!(code(read_field(&vault, ItemType::Note, &id, Field::Title, "rv1:hello", false)), "malformed");
    // bad arguments are refused before any crypto
    assert_eq!(
        code(seal_field(&vault, ItemType::Note, "x", Field::Meta, "", &ik[..], &SealOptions::default())),
        "invalid_argument"
    );
    assert_eq!(
        code(seal_field(&vault, ItemType::Note, "a|b", Field::Title, "", &ik[..], &SealOptions::default())),
        "invalid_argument"
    );
    assert_eq!(
        code(seal_field(&vault, ItemType::Note, "x", Field::Title, "", &[0; 16], &SealOptions::default())),
        "invalid_argument"
    );
    assert_eq!(
        code(seal_field(
            &vault,
            ItemType::Note,
            "x",
            Field::Title,
            "",
            &ik[..],
            &SealOptions { kid: Some(9), ..Default::default() }
        )),
        "unknown_kid"
    );
    assert_eq!(
        code(seal_field(
            &vault,
            ItemType::Note,
            "x",
            Field::Title,
            "",
            &ik[..],
            &SealOptions { kid: Some(0), ..Default::default() }
        )),
        "invalid_argument"
    );
}

#[test]
fn file_meta_json() {
    let m =
        FileMeta { name: "Grüße – plan.pdf".into(), mime: "application/pdf".into(), ext: "pdf".into() };
    assert_eq!(
        encode_file_meta(&m),
        "{\"name\":\"Grüße – plan.pdf\",\"mime\":\"application/pdf\",\"ext\":\"pdf\"}"
    );
    assert_eq!(decode_file_meta(&encode_file_meta(&m)).unwrap(), m);
    let odd = FileMeta { name: "a\"b\\c\n\u{1}\u{7f}\u{2028}".into(), mime: "x".into(), ext: "y".into() };
    assert_eq!(
        encode_file_meta(&odd),
        "{\"name\":\"a\\\"b\\\\c\\n\\u0001\u{7f}\u{2028}\",\"mime\":\"x\",\"ext\":\"y\"}"
    );
    assert_eq!(decode_file_meta(&encode_file_meta(&odd)).unwrap(), odd);
    assert_eq!(
        decode_file_meta("{\"ext\":\"x\",\"mime\":\"y\",\"name\":\"z\",\"extra\":1}").unwrap(),
        FileMeta { name: "z".into(), mime: "y".into(), ext: "x".into() }
    );
    assert_eq!(code(decode_file_meta("{\"name\":1}")), "malformed");
    assert_eq!(code(decode_file_meta("nope")), "malformed");
}

#[test]
fn blobs_round_trip_at_chunk_edges_and_stream_through_io() {
    let r = BlobRef::new(ItemType::Hnote, &uuid(), &uuid(), BlobKind::Background);
    let ik = new_item_key();
    let vault = Vault::from_raw_keys("B4VEN2", 1, [(1, [9u8; 32])], []).unwrap();
    for n in [0, 1, CHUNK_SIZE - 1, CHUNK_SIZE, CHUNK_SIZE + 1, 2 * CHUNK_SIZE] {
        let plain = raven_crypto::primitives::random_bytes(n);
        let a = encrypt_blob(&vault, &ik[..], &r, &plain, None).unwrap();
        let b = encrypt_blob(&vault, &ik[..], &r, &plain, None).unwrap();
        assert_ne!(a[..64.min(a.len())], b[..64.min(b.len())]);
        assert_eq!(a.len() as u64, encrypted_len(n as u64));
        assert_eq!(decrypt_blob(&ik[..], &r, &a).unwrap(), plain);
        // Read/Write streaming both ways
        let mut ct = vec![];
        encrypt_stream(&vault, &ik[..], &r, &plain[..], &mut ct).unwrap();
        assert_eq!(ct.len() as u64, encrypted_len(n as u64));
        let mut pt = vec![];
        assert_eq!(decrypt_stream(&ik[..], &r, &ct[..], &mut pt).unwrap(), n as u64);
        assert_eq!(pt, plain);
    }
    // a stream that ends without a chunk marked last fails, and nothing of the unverified tail is released
    let plain = vec![7u8; CHUNK_SIZE * 2 + 5];
    let ct = encrypt_blob(&vault, &ik[..], &r, &plain, None).unwrap();
    let cut = &ct[..36 + 2 * (CHUNK_SIZE + 16)]; // the last chunk dropped
    let mut d = BlobDecryptor::new(&ik[..], &r).unwrap();
    let released = d.update(cut).unwrap();
    assert_eq!(released.len(), CHUNK_SIZE); // only chunk 0 is known not to be last
    assert_eq!(code(d.finish()), "decrypt_failed");
    // an empty final chunk after a full one is refused (one encoding per plaintext)
    let full = encrypt_blob(&vault, &ik[..], &r, &vec![1u8; CHUNK_SIZE], None).unwrap();
    let mut padded = full.clone();
    padded.extend_from_slice(&[0u8; 16]);
    assert_eq!(code(decrypt_blob(&ik[..], &r, &padded)), "malformed");
}

#[test]
fn secrets_never_appear_in_debug_output() {
    let sk = parse_secret_key("R1-B4VEN2-2Q99CF-8B5JH-CK1P8-HXRG1-CPGNC-EJRC7").unwrap();
    let vault = Vault::from_raw_keys("B4VEN2", 1, [(1, [0xab; 32])], []).unwrap();
    let ik = ItemKey::from_bytes([0xcd; 32]);
    let qr = parse_setup_qr("raven-setup:v1?server=https%3A%2F%2Fr.example&token=supersecret&sk=R1-B4VEN2-2Q99CF-8B5JH-CK1P8-HXRG1-CPGNC-EJRC7").unwrap();
    let auk = derive_auk_parts("pw", &sk, &[0; 16], 1).unwrap();
    let all = format!("{sk:?} {vault:?} {ik:?} {qr:?} {auk:?}");
    for leak in ["15d2963d", "2Q99CF", "abab", "171, 171", "cdcd", "205, 205", "supersecret", "21, 210"] {
        assert!(!all.contains(leak), "{leak} leaked in {all}");
    }
    assert!(all.contains("redacted"));
}

#[test]
fn kid_exhausted_is_checked_before_the_password() {
    let sk = generate_secret_key(None).unwrap();
    let w = create_keyset("pw pw pw pw", &sk, &WriteOptions::default()).unwrap();
    let mut j = w.keyset.json().clone();
    j["vaultKeys"][0]["kid"] = 65535.into();
    j["activeKid"] = 65535.into();
    assert_eq!(code(rotate_vault_key(&j, "wrong", &sk, &WriteOptions::default())), "kid_exhausted");
    assert_eq!(code(rekey_keyset(&j, "wrong", &sk, "x", &sk, &WriteOptions::default())), "kid_exhausted");
}

// --- lost a device, end to end -------------------------------------------------------------

type Row = Vec<(Field, String)>;

struct World {
    sk2: SecretKey,
    setup: KeysetWrite,
    setup_sk: SecretKey,
    re: KeysetWrite,
    ik: ItemKey,
    fik: ItemKey,
    n: String,
    f: String,
    rows: BTreeMap<&'static str, Row>,
    blob_versions: Vec<Vec<u8>>,
}

impl World {
    fn new() -> World {
        let sk = generate_secret_key(None).unwrap();
        let setup = create_keyset(
            "old password",
            &sk,
            &WriteOptions { state: Some(KeysetState::Encrypted), ..Default::default() },
        )
        .unwrap();
        let (ik, fik, n, f) = (new_item_key(), new_item_key(), uuid(), uuid());
        let so = SealOptions::default();
        let mut rows = BTreeMap::new();
        rows.insert(
            "N",
            vec![
                (
                    Field::Title,
                    seal_field(&setup.vault, ItemType::Note, &n, Field::Title, "secret plans", &ik[..], &so)
                        .unwrap(),
                ),
                (
                    Field::Content,
                    seal_field(
                        &setup.vault,
                        ItemType::Note,
                        &n,
                        Field::Content,
                        "more secrets",
                        &ik[..],
                        &so,
                    )
                    .unwrap(),
                ),
            ],
        );
        let meta =
            encode_file_meta(&FileMeta { name: "x.png".into(), mime: "image/png".into(), ext: "png".into() });
        rows.insert(
            "F",
            vec![(
                Field::Meta,
                seal_field(&setup.vault, ItemType::File, &f, Field::Meta, &meta, &fik[..], &so).unwrap(),
            )],
        );
        let blob = encrypt_blob(
            &setup.vault,
            &fik[..],
            &BlobRef::new(ItemType::File, &f, &f, BlobKind::Original),
            b"png bytes",
            None,
        )
        .unwrap();
        let sk2 = generate_secret_key(Some(sk.account_id())).unwrap();
        let re = rekey_keyset(
            setup.keyset.json(),
            "old password",
            &sk,
            "new password",
            &sk2,
            &WriteOptions::default(),
        )
        .unwrap();
        World { sk2, setup, setup_sk: sk, re, ik, fik, n, f, rows, blob_versions: vec![blob] }
    }
    fn unlock_new(&self) -> Vault {
        unlock_keyset(self.re.keyset.json(), "new password", &self.sk2, &NO_PROGRESS).unwrap()
    }
    fn fref(&self) -> BlobRef {
        BlobRef::new(ItemType::File, &self.f, &self.f, BlobKind::Original)
    }
    fn row(&self, k: &str) -> Vec<(Field, &str)> {
        self.rows[k].iter().map(|(f, s)| (*f, s.as_str())).collect()
    }
    fn get(&self, k: &str, field: Field) -> String {
        self.rows[k].iter().find(|(f, _)| *f == field).unwrap().1.clone()
    }
    fn pull(&self) -> Vec<ServerItem<'_>> {
        let blob = self.blob_versions.last().unwrap();
        let head = &blob[..blob_key_check_length(blob.len() as u64) as usize];
        vec![
            ServerItem { item_type: ItemType::Note, id: &self.n, envelopes: self.row("N"), blobs: vec![] },
            ServerItem {
                item_type: ItemType::File,
                id: &self.f,
                envelopes: self.row("F"),
                blobs: vec![ServerBlob { blob_ref: self.fref(), head, length: blob.len() as u64 }],
            },
        ]
    }
}

fn new_fields(ledger: &RekeyLedger, k: &str) -> Row {
    ledger.items[k].new_envelopes.clone().unwrap()
}

#[test]
fn lost_device_crash_at_every_step_replay_and_stale_writer() {
    let mut w = World::new();
    let (n, f, fref) = (w.n.clone(), w.f.clone(), w.fref());
    let (kn, kf) = (format!("note:{n}"), format!("file:{f}"));
    let so = SealOptions::default();
    let mut ledger =
        begin_rekey(&w.re.keyset, &[(ItemType::Note, &n, vec![]), (ItemType::File, &f, vec![fref.clone()])])
            .unwrap();
    let mut saved: String;
    // a restart: a fresh vault, the ledger read back from storage, its retired keys restored
    let (re_json, sk2) = (w.re.keyset.json().clone(), w.sk2.clone());
    let restart = |saved: &str| -> (Vault, RekeyLedger) {
        let v = unlock_keyset(&re_json, "new password", &sk2, &NO_PROGRESS).unwrap();
        let l = RekeyLedger::from_json(&serde_json::from_str(saved).unwrap()).unwrap();
        restore_ledger(&v, &l);
        (v, l)
    };
    let mut v = w.unlock_new();

    // another trusted device edits N before the re-key reaches it: its old item key is refused
    let other = w.unlock_new();
    let opened_old = open_field(&other, ItemType::Note, &n, Field::Title, &w.get("N", Field::Title)).unwrap();
    assert!(opened_old.must_rekey);
    assert_eq!(
        code(seal_field(
            &other,
            ItemType::Note,
            &n,
            Field::Title,
            "edited too early",
            &opened_old.ik[..],
            &so
        )),
        "retired_item_key"
    );

    // N: prepare, persist, CRASH before push
    prepare_item(&v, &mut ledger, ItemType::Note, &n, &w.row("N"), None, &[]).unwrap();
    saved = ledger.to_json().to_string();
    (v, ledger) = restart(&saved);
    assert_eq!(ledger.items[&kn].state, ItemState::Sealed);
    assert_eq!(
        code(seal_field(&v, ItemType::Note, &n, Field::Title, "x", &w.ik[..], &so)),
        "retired_item_key"
    ); // survives the restart
       // the push lands, CRASH before on_fields_pushed is persisted
    w.rows.insert("N", new_fields(&ledger, &kn));
    (v, ledger) = restart(&saved);
    on_fields_conflict(&v, &mut ledger, ItemType::Note, &n, &w.row("N"), &[]).unwrap(); // resume: the server has our new key
    assert_eq!(ledger.items[&kn].state, ItemState::Pushed);
    finish_item(&mut ledger, ItemType::Note, &n).unwrap();

    // F: blobs never go before the fields are pushed
    prepare_item(&v, &mut ledger, ItemType::File, &f, &w.row("F"), None, &[]).unwrap();
    let last = w.blob_versions.last().unwrap().clone();
    assert_eq!(code(blob_step(&v, &mut ledger, ItemType::File, &f, &fref, &last, None)), "invalid_argument");
    let old_meta = w.get("F", Field::Meta);
    w.rows.insert("F", new_fields(&ledger, &kf));
    on_fields_pushed(&mut ledger, ItemType::File, &f).unwrap();
    let new_fp = ledger.items[&kf].new_ik_fp.clone();
    // the server replays the old meta: re-apply the SAME new key, never drop it
    w.rows.insert("F", vec![(Field::Meta, old_meta.clone())]);
    on_fields_conflict(&v, &mut ledger, ItemType::File, &f, &w.row("F"), &[]).unwrap();
    assert_eq!(ledger.items[&kf].state, ItemState::Sealed);
    assert_eq!(ledger.items[&kf].new_ik_fp, new_fp);
    w.rows.insert("F", new_fields(&ledger, &kf));
    on_fields_pushed(&mut ledger, ItemType::File, &f).unwrap();

    // a reader between fields and blob: the new key doesn't open the old blob yet, which is intact
    let new_fik = open_field(&v, ItemType::File, &f, Field::Meta, &w.get("F", Field::Meta)).unwrap().ik;
    assert_eq!(code(decrypt_blob(&new_fik[..], &fref, &last)), "decrypt_failed");
    assert_eq!(decrypt_blob(&w.fik[..], &fref, &last).unwrap(), b"png bytes");

    // blob: upload (old version kept), CRASH before confirm
    let upload =
        blob_step(&v, &mut ledger, ItemType::File, &f, &fref, &last, None).unwrap().expect("bytes to upload");
    w.blob_versions.push(upload);
    assert!(!old_blob_deletable(&mut ledger, ItemType::File, &f, &fref).unwrap());
    saved = ledger.to_json().to_string();
    (v, ledger) = restart(&saved);
    let newest = w.blob_versions.last().unwrap().clone();
    assert!(blob_step(&v, &mut ledger, ItemType::File, &f, &fref, &newest, None).unwrap().is_none()); // already under the new key
    let report = verify_rekey_complete(&v, &ledger, &w.pull());
    assert!(!report.complete);
    assert_eq!(code(drop_retired_keys(w.re.keyset.json(), &report)), "rekey_incomplete");
    confirm_blob(&v, &mut ledger, ItemType::File, &f, &fref, &newest).unwrap();
    assert!(old_blob_deletable(&mut ledger, ItemType::File, &f, &fref).unwrap());
    w.blob_versions = vec![newest]; // only now does the old ciphertext go
    assert_eq!(ledger.items[&kf].state, ItemState::Done);

    // a stale writer with an item key cached from before the re-key (a vault that never opened kid 1)
    let stale = w.unlock_new();
    w.rows.insert(
        "N",
        vec![
            (
                Field::Title,
                seal_field(&stale, ItemType::Note, &n, Field::Title, "stale edit", &w.ik[..], &so).unwrap(),
            ),
            (
                Field::Content,
                seal_field(&stale, ItemType::Note, &n, Field::Content, "more secrets", &w.ik[..], &so)
                    .unwrap(),
            ),
        ],
    );
    let report = verify_rekey_complete(&v, &ledger, &w.pull());
    assert_eq!(report.problems, vec![format!("{kn}: item key is not the one the re-key wrote")]);
    reopen_item(&mut ledger, ItemType::Note, &n).unwrap();
    prepare_item(&v, &mut ledger, ItemType::Note, &n, &w.row("N"), None, &[]).unwrap();
    w.rows.insert("N", new_fields(&ledger, &kn));
    on_fields_pushed(&mut ledger, ItemType::Note, &n).unwrap();
    finish_item(&mut ledger, ItemType::Note, &n).unwrap();

    // a stale writer replaces F's blob under the old file key (its vault never learnt it is
    // retired): step 5 checks every blob the server lists (§7.4), so it is caught and re-keyed
    let stale_blob = encrypt_blob(&w.setup.vault, &w.fik[..], &fref, b"stale png", None).unwrap();
    w.blob_versions = vec![stale_blob.clone()];
    let report = verify_rekey_complete(&v, &ledger, &w.pull());
    assert_eq!(report.problems.len(), 1, "{:?}", report.problems);
    assert!(report.problems[0].starts_with(&format!("{kf}: blob original/")), "{:?}", report.problems);
    assert_eq!(code(encrypt_blob(&v, &w.fik[..], &fref, b"x", None)), "retired_item_key");
    track_blob(&mut ledger, ItemType::File, &f, &fref).unwrap();
    assert_eq!(ledger.items[&kf].state, ItemState::Pushed);
    let upload = blob_step(&v, &mut ledger, ItemType::File, &f, &fref, &stale_blob, None).unwrap().unwrap();
    confirm_blob(&v, &mut ledger, ItemType::File, &f, &fref, &upload).unwrap();
    w.blob_versions = vec![upload];
    assert_eq!(ledger.items[&kf].state, ItemState::Done);

    let report = verify_rekey_complete(&v, &ledger, &w.pull());
    assert_eq!(report, RekeyCompletion { rekey_kid: 2, complete: true, problems: vec![] });
    let done = drop_retired_keys(w.re.keyset.json(), &report).unwrap();
    let progress = advance_progress(&NO_PROGRESS, &w.re.keyset, &v, &[]).unwrap();
    let after = unlock_keyset(done.json(), "new password", &w.sk2, &progress).unwrap();
    assert_eq!(
        open_field(&after, ItemType::Note, &n, Field::Title, &w.get("N", Field::Title)).unwrap().plaintext,
        "stale edit"
    );
    let fik_after = open_field(&after, ItemType::File, &f, Field::Meta, &w.get("F", Field::Meta)).unwrap().ik;
    assert_eq!(decrypt_blob(&fik_after[..], &fref, &w.blob_versions[0]).unwrap(), b"stale png");
    // the lost device: its cached kid 1 and old item keys open nothing on the server now
    assert_eq!(
        code(open_field(&w.setup.vault, ItemType::Note, &n, Field::Title, &w.get("N", Field::Title))),
        "unknown_kid"
    );
    assert_eq!(code(decrypt_blob(&w.fik[..], &fref, &w.blob_versions[0])), "decrypt_failed");
    // a replayed old envelope after the drop can't be opened; a replayed pre-re-key keyset is refused
    assert_eq!(code(open_field(&after, ItemType::File, &f, Field::Meta, &old_meta)), "unknown_kid");
    let p2 = advance_progress(&NO_PROGRESS, &done, &after, &[]).unwrap();
    assert_eq!(p2.retired_kids, Vec::<u16>::new()); // the vault after the drop holds only kid 2
                                                    // re-enrolment by password: the vault holds only kid 2, the Keychain still has kid 1
    let seen = KeysetProgress { highest_active_kid: 1, saw_encrypted: true, retired_kids: vec![] };
    let enrolled = advance_progress(&seen, &done, &after, &[1]).unwrap();
    assert_eq!(enrolled.retired_kids, vec![1]);
    assert_eq!(kids_to_forget(&done, &enrolled, &after, &[1]), vec![1]);
    assert_eq!(
        code(unlock_keyset(w.setup.keyset.json(), "old password", &w.setup_sk, &p2)),
        "keyset_rollback"
    );
}

#[test]
fn replayed_old_envelope_before_the_drop_must_be_rekeyed() {
    let w = World::new();
    let v = w.unlock_new();
    let r = open_field(&v, ItemType::Note, &w.n, Field::Title, &w.get("N", Field::Title)).unwrap();
    assert_eq!((r.plaintext.as_str(), r.kid, r.must_rekey), ("secret plans", 1, true));
    assert_eq!(
        code(seal_field(&v, ItemType::Note, &w.n, Field::Title, "edit", &r.ik[..], &SealOptions::default())),
        "retired_item_key"
    );
    let re = rekey_item(&v, ItemType::Note, &w.n, &w.row("N"), None, &[]).unwrap();
    assert!(!open_field(&v, ItemType::Note, &w.n, Field::Title, &re.envelopes[0].1).unwrap().must_rekey);
    assert_eq!(
        code(seal_field(
            &v,
            ItemType::Note,
            &w.n,
            Field::Content,
            "x",
            &re.old_ik[..],
            &SealOptions::default()
        )),
        "retired_item_key"
    );
}

#[test]
fn rekey_item_refuses_mixed_item_keys_and_an_unchanged_key() {
    let w = World::new();
    let v = w.unlock_new();
    let other = seal_field(
        &w.setup.vault,
        ItemType::Note,
        &w.n,
        Field::Content,
        "x",
        &new_item_key()[..],
        &SealOptions::default(),
    )
    .unwrap();
    let title = w.get("N", Field::Title);
    let mixed = [(Field::Title, title.as_str()), (Field::Content, other.as_str())];
    assert_eq!(code(rekey_item(&v, ItemType::Note, &w.n, &mixed, None, &[])), "item_key_mismatch");
    assert_eq!(
        code(rekey_item(&v, ItemType::Note, &w.n, &w.row("N"), Some(*w.ik.as_bytes()), &[])),
        "invalid_argument"
    );
}
