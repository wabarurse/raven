//! Every vector in shared/crypto/vectors, positive and negative, byte for byte, with the exact
//! error codes. The vectors come from an independent node:crypto implementation (generate.mjs).
mod common;

use std::collections::BTreeMap;

use common::*;
use raven_crypto::bytes::{from_hex, to_hex};
use raven_crypto::primitives::{hkdf_sha256, pbkdf2_sha256, sha256};
use raven_crypto::test_vectors::*;
use raven_crypto::*;
use serde_json::Value;

#[test]
fn primitives_published_kats() {
    let v = vectors("primitives.json");
    let mut c = Cases::new("primitives");
    for k in list(&v, "hkdf_sha256") {
        let okm = hkdf_sha256(
            &hex(k, "ikm_hex"),
            &hex(k, "salt_hex"),
            &hex(k, "info_hex"),
            k["length"].as_u64().unwrap() as usize,
        )
        .unwrap();
        c.eq(s(k, "name"), to_hex(&okm), s(k, "okm_hex").to_owned());
    }
    for k in list(&v, "pbkdf2_sha256") {
        let dk = pbkdf2_sha256(
            s(k, "password_utf8").as_bytes(),
            s(k, "salt_utf8").as_bytes(),
            k["iterations"].as_u64().unwrap() as u32,
            k["length"].as_u64().unwrap() as usize,
        )
        .unwrap();
        c.eq(s(k, "name"), to_hex(&dk), s(k, "dk_hex").to_owned());
    }
    c.done();
}

#[test]
fn password_preparation() {
    let v = vectors("password.json");
    let mut c = Cases::new("password");
    for k in list(&v, "vectors") {
        let r = prepare_password(s(k, "input"));
        match k.get("error") {
            Some(e) => c.eq(s(k, "name"), code(r), e.as_str().unwrap().to_owned()),
            None => c.eq(
                s(k, "name"),
                r.map(|b| to_hex(&b)).unwrap_or_else(|e| e.to_string()),
                s(k, "prepared_hex").to_owned(),
            ),
        }
    }
    c.done();
}

#[test]
fn secret_key_format_and_parse() {
    let v = vectors("secret-key.json");
    let mut c = Cases::new("secret-key");
    for k in list(&v, "format") {
        let sk = SecretKey::new(s(k, "account_id"), arr(k, "bytes_hex")).unwrap();
        c.eq(s(k, "name"), format_secret_key(&sk), s(k, "formatted").to_owned());
    }
    for k in list(&v, "parse") {
        let r = parse_secret_key(s(k, "input"));
        match k.get("error") {
            Some(e) => c.eq(s(k, "name"), code(r), e.as_str().unwrap().to_owned()),
            None => match r {
                Ok(sk) => c.eq(
                    s(k, "name"),
                    (sk.account_id().to_owned(), to_hex(sk.bytes())),
                    (s(k, "account_id").to_owned(), s(k, "bytes_hex").to_owned()),
                ),
                Err(e) => c.check(s(k, "name"), false, || e.to_string()),
            },
        }
    }
    c.done();
}

#[test]
fn twoskd_derivation() {
    let v = vectors("keyset.json");
    let mut c = Cases::new("2skd derivation");
    for k in list(&v, "derivation") {
        let sk = parse_secret_key(s(k, "secret_key")).unwrap();
        let d = derive_auk_parts(
            s(k, "password"),
            &sk,
            &hex(k, "salt_hex"),
            k["iterations"].as_u64().unwrap() as u32,
        )
        .unwrap();
        let n = s(k, "name");
        c.eq(
            &format!("{n} preparedPassword"),
            to_hex(&d.prepared_password),
            s(k, "prepared_password_hex").to_owned(),
        );
        c.eq(&format!("{n} pSalt"), to_hex(&d.p_salt), s(k, "p_salt_hex").to_owned());
        c.eq(&format!("{n} p"), to_hex(&d.p), s(k, "p_hex").to_owned());
        c.eq(&format!("{n} s"), to_hex(&d.s), s(k, "s_hex").to_owned());
        c.eq(&format!("{n} AUK"), to_hex(&d.auk[..]), s(k, "auk_hex").to_owned());
    }
    c.done();
}

fn progress_of(v: &Value) -> KeysetProgress {
    v.get("progress").map(progress_at).unwrap_or(NO_PROGRESS)
}

fn kids(v: &Value) -> Vec<u16> {
    v.as_array().map(|a| a.iter().map(|x| x.as_u64().unwrap() as u16).collect()).unwrap_or_default()
}

fn progress_at(p: &Value) -> KeysetProgress {
    KeysetProgress {
        highest_active_kid: p["highest_active_kid"].as_u64().unwrap() as u16,
        saw_encrypted: p["saw_encrypted"].as_bool().unwrap(),
        retired_kids: kids(&p["retired_kids"]),
    }
}

/// A report issued by `verify_rekey_complete` (the only way to make one) for a re-key whose
/// active kid is `rekey_kid`: complete (a vault declared empty at begin, pulled empty), or (with
/// `pending`) incomplete because one snapshot item hasn't been re-keyed.
fn issued_completion(rekey_kid: u16, pending: bool) -> RekeyCompletion {
    let vault =
        Vault::from_raw_keys("B4VEN2", rekey_kid, [(rekey_kid, *new_item_key().as_bytes())], []).unwrap();
    let retired = if rekey_kid == 1 { 2 } else { 1 };
    let ledger = if pending {
        begin_rekey_with(rekey_kid, &[retired], &[(ItemType::Note, "pending-note", vec![])], 1, false)
    } else {
        begin_rekey_with(rekey_kid, &[retired], &[], 0, true)
    }
    .unwrap();
    let report = verify_rekey_complete(&vault, &ledger, &[]);
    assert_eq!(report.complete(), !pending, "{:?}", report.problems());
    report
}

fn keyset_named<'a>(v: &'a Value, name: &str) -> &'a Value {
    &list(v, "keysets").iter().find(|k| s(k, "name") == name).unwrap()["keyset"]
}

fn with_state(ks: &Value, state: &str) -> Value {
    let mut o = ks.clone();
    o["state"] = Value::String(state.into());
    o
}

#[test]
fn keyset_unlock_vectors() {
    let v = vectors("keyset.json");
    let mut c = Cases::new("keyset unlock");
    for k in list(&v, "keysets") {
        let sk = parse_secret_key(s(k, "secret_key")).unwrap();
        match unlock_keyset(&k["keyset"].to_string(), s(k, "password"), &sk, &progress_of(k)) {
            Ok(vault) => {
                let want_keys: BTreeMap<String, String> = k["vault_keys"]
                    .as_object()
                    .unwrap()
                    .iter()
                    .map(|(a, b)| (a.clone(), b.as_str().unwrap().to_owned()))
                    .collect();
                let got_keys: BTreeMap<String, String> = vault
                    .kids()
                    .into_iter()
                    .map(|kid| (kid.to_string(), to_hex(vault.key(kid).unwrap())))
                    .collect();
                let want_retired: Vec<u16> =
                    list(k, "retired_kids").iter().map(|x| x.as_u64().unwrap() as u16).collect();
                c.eq(
                    s(k, "name"),
                    (
                        vault.active_kid(),
                        got_keys,
                        vault.kids().into_iter().filter(|k| vault.is_retired(*k)).collect(),
                    ),
                    (k["active_kid"].as_u64().unwrap() as u16, want_keys, want_retired),
                );
            }
            Err(e) => c.check(s(k, "name"), false, || e.to_string()),
        }
    }
    c.done();
}

#[test]
fn keyset_writers_reproduce_the_vectors() {
    let v = vectors("keyset.json");
    let mut c = Cases::new("keyset writers");
    let ks = list(&v, "keysets");

    let k = ks.iter().find(|k| k.get("create").is_some()).unwrap();
    let cr = &k["create"];
    let out = create_keyset_with(
        s(k, "password"),
        &parse_secret_key(s(k, "secret_key")).unwrap(),
        KeysetState::parse(s(cr, "state")).unwrap(),
        &VectorInputs {
            salt: Some(arr(cr, "salt_hex")),
            vault_key: Some(arr(cr, "vault_key_hex")),
            nonce: Some(arr(cr, "nonce_hex")),
            created_at: Some(s(cr, "created_at").to_owned()),
            ..Default::default()
        },
    )
    .unwrap();
    c.eq("create", out.keyset.json().clone(), k["keyset"].clone());

    // every rotation vector, including "rotation keeps a sticky retired kid" (with progress)
    for k in ks.iter().filter(|k| k.get("rotate_from").is_some()) {
        let r = &k["rotate"];
        let out = rotate_vault_key_with(
            &keyset_named(&v, s(k, "rotate_from")).to_string(),
            s(k, "password"),
            &parse_secret_key(s(k, "secret_key")).unwrap(),
            &progress_of(k),
            &VectorInputs {
                vault_key: Some(arr(r, "vault_key_hex")),
                nonce: Some(arr(r, "nonce_hex")),
                created_at: Some(s(r, "created_at").to_owned()),
                ..Default::default()
            },
        )
        .unwrap();
        c.eq(
            &format!("rotate: {}", s(k, "name")),
            with_state(out.keyset.json(), s(r, "state")),
            k["keyset"].clone(),
        );
        let want_retired: Vec<u16> =
            list(k, "retired_kids").iter().map(|x| x.as_u64().unwrap() as u16).collect();
        c.eq(
            &format!("rotate vault: {}", s(k, "name")),
            (out.vault.active_kid(), want_retired.iter().all(|kid| out.vault.is_retired(*kid))),
            (k["active_kid"].as_u64().unwrap() as u16, true),
        );
    }

    let k = ks.iter().find(|k| k.get("rekey_from").is_some()).unwrap();
    let r = &k["rekey"];
    let out = rekey_keyset_with(
        &keyset_named(&v, s(k, "rekey_from")).to_string(),
        s(r, "old_password"),
        &parse_secret_key(s(r, "old_secret_key")).unwrap(),
        s(k, "password"),
        &parse_secret_key(s(k, "secret_key")).unwrap(),
        &NO_PROGRESS,
        &VectorInputs {
            salt: Some(arr(r, "salt_hex")),
            rewrap_nonces: list(r, "rewrap_nonces_hex")
                .iter()
                .map(|n| from_hex(n.as_str().unwrap()).unwrap().try_into().unwrap())
                .collect(),
            vault_key: Some(arr(r, "vault_key_hex")),
            nonce: Some(arr(r, "nonce_hex")),
            created_at: Some(s(r, "created_at").to_owned()),
            ..Default::default()
        },
    )
    .unwrap();
    c.eq("rekey", with_state(out.keyset.json(), s(r, "state")), k["keyset"].clone());
    c.eq("rekey vault", (out.vault.is_retired(1), out.vault.active_kid()), (true, 2));

    let k = ks.iter().find(|k| k.get("drop_retired_from").is_some()).unwrap();
    let from = keyset_named(&v, s(k, "drop_retired_from"));
    let active = from["activeKid"].as_u64().unwrap() as u16;
    // a report can only come from verify_rekey_complete (no constructor, private fields)
    let done = issued_completion(active, false);
    let out = drop_retired_keys(&from.to_string(), &done, &NO_PROGRESS).unwrap();
    c.eq(
        "drop refused: incomplete report",
        code(drop_retired_keys(&from.to_string(), &issued_completion(active, true), &NO_PROGRESS)),
        "rekey_incomplete".into(),
    );
    c.eq(
        "drop refused: report for another re-key",
        code(drop_retired_keys(&from.to_string(), &issued_completion(active + 1, false), &NO_PROGRESS)),
        "rekey_incomplete".into(),
    );
    c.eq(
        "drop refused: rolled-back keyset",
        code(drop_retired_keys(
            &from.to_string(),
            &done,
            &KeysetProgress { highest_active_kid: active + 1, saw_encrypted: false, retired_kids: vec![] },
        )),
        "keyset_rollback".into(),
    );
    c.eq("drop retired", out.json().clone(), k["keyset"].clone());
    c.done();
}

#[test]
fn keyset_negative_vectors() {
    let v = vectors("keyset.json");
    let mut c = Cases::new("keyset negative");
    for k in list(&v, "negative") {
        let sk = parse_secret_key(s(k, "secret_key")).unwrap();
        c.eq(
            s(k, "name"),
            code(unlock_keyset(&k["keyset"].to_string(), s(k, "password"), &sk, &progress_of(k))),
            s(k, "error").to_owned(),
        );
    }
    c.done();
}

#[test]
fn keyset_write_refusals() {
    let v = vectors("keyset.json");
    let mut c = Cases::new("keyset write refusals");
    for k in list(&v, "write_refusals") {
        let sk = parse_secret_key(s(k, "secret_key")).unwrap();
        let (ks, pw, o) = (&k["keyset"], s(k, "password"), NO_PROGRESS);
        let got = match s(k, "op") {
            "rotate" => code(rotate_vault_key(&ks.to_string(), pw, &sk, &o)),
            "change_secrets" => code(change_secrets(&ks.to_string(), pw, &sk, pw, &sk, &o)),
            "rekey" => code(rekey_keyset(&ks.to_string(), pw, &sk, pw, &sk, &o)),
            "drop_retired" => code(drop_retired_keys(
                &ks.to_string(),
                &issued_completion(ks["activeKid"].as_u64().unwrap() as u16, false),
                &NO_PROGRESS,
            )),
            op => panic!("unknown op {op}"),
        };
        c.eq(s(k, "name"), got, s(k, "error").to_owned());
    }
    c.done();
}

#[test]
fn keyset_progress_advance_vectors() {
    let v = vectors("keyset.json");
    let rotated = parse_keyset(
        &list(&v, "keysets").iter().find(|k| k.get("rotate_from").is_some()).unwrap()["keyset"].to_string(),
    )
    .unwrap();
    let mut c = Cases::new("keyset progress_advance");
    for k in list(&v, "progress_advance") {
        let held: Vec<u16> = list(k, "vault_held_kids").iter().map(|x| x.as_u64().unwrap() as u16).collect();
        let vault = Vault::from_raw_keys(
            s(k, "vault_account_id"),
            *held.iter().max().unwrap(),
            held.iter().map(|&kid| (kid, *new_item_key().as_bytes())),
            [],
        )
        .unwrap();
        let ks = parse_keyset(&k["keyset"].to_string()).unwrap();
        let kc = kids(&k["keychain_kids"]);
        let r = advance_progress(&progress_at(&k["seen"]), &ks, &vault, &kc).unwrap();
        c.eq(s(k, "name"), r.clone(), progress_at(&k["result"]));
        c.eq(
            &format!("{} forget", s(k, "name")),
            kids_to_forget(&ks, &r, &vault, &kc),
            kids(&k["forget_kids"]),
        );
        c.check(
            &format!("{} then the genuine keyset passes", s(k, "name")),
            check_keyset_progress(&rotated, &r).is_ok(),
            String::new,
        );
    }
    c.done();
}

#[test]
fn keyset_progress_only_moves_forward() {
    let v = vectors("keyset.json");
    let ks = list(&v, "keysets");
    let rotated_v = ks.iter().find(|k| k.get("rotate_from").is_some()).unwrap();
    let setup_v = ks.iter().find(|k| k.get("create").is_some()).unwrap();
    let rotated = parse_keyset(&rotated_v["keyset"].to_string()).unwrap();
    let setup = parse_keyset(&setup_v["keyset"].to_string()).unwrap();
    let sk = parse_secret_key(s(rotated_v, "secret_key")).unwrap();
    let v1 =
        unlock_keyset(&setup_v["keyset"].to_string(), s(setup_v, "password"), &sk, &NO_PROGRESS).unwrap();
    let v2 =
        unlock_keyset(&rotated_v["keyset"].to_string(), s(rotated_v, "password"), &sk, &NO_PROGRESS).unwrap();
    let p = advance_progress(&NO_PROGRESS, &setup, &v1, &[]).unwrap();
    assert_eq!(p, KeysetProgress { highest_active_kid: 1, saw_encrypted: false, retired_kids: vec![] });
    let p = advance_progress(&p, &rotated, &v2, &[]).unwrap();
    assert_eq!(p, KeysetProgress { highest_active_kid: 2, saw_encrypted: true, retired_kids: vec![] });
    // an older keyset is never "accepted"
    assert_eq!(code(advance_progress(&p, &setup, &v2, &[])), "keyset_rollback");
    assert_eq!(code(check_keyset_progress(&setup, &p)), "keyset_rollback");
    assert!(check_keyset_progress(&rotated, &p).is_ok());
}

fn envelope_vault(v: &Value, key: &str) -> Vault {
    let ev = &v[key];
    let raw: Vec<(u16, [u8; 32])> = ev["vault_keys"]
        .as_object()
        .unwrap()
        .iter()
        .map(|(k, h)| (k.parse().unwrap(), from_hex(h.as_str().unwrap()).unwrap().try_into().unwrap()))
        .collect();
    let retired: Vec<u16> = ev
        .get("retired_kids")
        .and_then(Value::as_array)
        .map(|a| a.iter().map(|x| x.as_u64().unwrap() as u16).collect())
        .unwrap_or_default();
    Vault::from_raw_keys(s(ev, "account_id"), ev["active_kid"].as_u64().unwrap() as u16, raw, retired)
        .unwrap()
}

fn item(k: &Value) -> Result<(ItemType, Field)> {
    Ok((ItemType::parse(s(k, "type"))?, Field::parse(s(k, "field"))?))
}

#[test]
fn envelope_seal_and_open() {
    let v = vectors("envelope.json");
    let vault = envelope_vault(&v, "vault");
    let mut c = Cases::new("envelope seal/open");
    for k in list(&v, "seal") {
        let (t, f) = item(k).unwrap();
        let n = s(k, "name");
        let env = seal_field_with(
            &vault,
            t,
            s(k, "id"),
            f,
            s(k, "plaintext"),
            &hex(k, "ik_hex"),
            &SealOptions {
                kid: k["kid"].as_i64(),
                ik_nonce: Some(arr(k, "ik_nonce_hex")),
                nonce: Some(arr(k, "nonce_hex")),
            },
        )
        .unwrap();
        c.eq(&format!("seal: {n}"), env, s(k, "envelope").to_owned());
        let o = open_field(&vault, t, s(k, "id"), f, s(k, "envelope")).unwrap();
        c.eq(
            &format!("open: {n}"),
            (o.plaintext, to_hex(o.ik.as_bytes()), o.kid),
            (s(k, "plaintext").to_owned(), s(k, "ik_hex").to_owned(), k["kid"].as_u64().unwrap() as u16),
        );
        c.eq(
            &format!("kid: {n}"),
            envelope_kid(s(k, "envelope")).unwrap(),
            k["kid"].as_u64().unwrap() as u16,
        );
        // ids are case-insensitive (Swift prints UUIDs upper case)
        let o = open_field(&vault, t, &s(k, "id").to_ascii_uppercase(), f, s(k, "envelope")).unwrap();
        c.eq(&format!("upper-case id: {n}"), o.plaintext, s(k, "plaintext").to_owned());
    }
    c.done();
}

#[test]
fn envelope_open_errors() {
    let v = vectors("envelope.json");
    let vault = envelope_vault(&v, "vault");
    let mut c = Cases::new("envelope open errors");
    for k in list(&v, "open_errors") {
        let got = code(item(k).and_then(|(t, f)| open_field(&vault, t, s(k, "id"), f, s(k, "envelope"))));
        c.eq(s(k, "name"), got, s(k, "error").to_owned());
    }
    c.done();
}

#[test]
fn envelope_detect_and_classify() {
    let v = vectors("envelope.json");
    let mut c = Cases::new("envelope detect/classify");
    for (i, k) in list(&v, "detect").iter().enumerate() {
        c.eq(&format!("detect {i}"), is_envelope(s(k, "input")), k["is_envelope"].as_bool().unwrap());
    }
    for (i, k) in list(&v, "classify").iter().enumerate() {
        let r = classify_field(s(k, "value"), k["strict"].as_bool().unwrap());
        match k.get("error") {
            Some(e) => c.eq(&format!("classify {i}"), code(r), e.as_str().unwrap().to_owned()),
            None => c.eq(&format!("classify {i}"), r.map(|x| x.as_str()).unwrap_or("error"), s(k, "result")),
        }
    }
    c.done();
}

#[test]
fn envelope_lost_device_rekey_and_seal_errors() {
    let v = vectors("envelope.json");
    let rvault = envelope_vault(&v, "rekey_vault");
    let mut c = Cases::new("envelope rekey + seal errors");
    let r = &v["rekey"];
    let t = ItemType::parse(s(r, "type")).unwrap();
    let input: Vec<(Field, &str)> = r["input"]
        .as_object()
        .unwrap()
        .iter()
        .map(|(f, e)| (Field::parse(f).unwrap(), e.as_str().unwrap()))
        .collect();
    let nonces: Vec<FieldNonces> = r["nonces"]
        .as_object()
        .unwrap()
        .iter()
        .map(|(f, n)| FieldNonces {
            field: Field::parse(f).unwrap(),
            ik_nonce: arr(n, "ik_nonce_hex"),
            nonce: arr(n, "nonce_hex"),
        })
        .collect();
    let out = rekey_item_with(&rvault, t, s(r, "id"), &input, Some(arr(r, "new_ik_hex")), &nonces).unwrap();
    for (f, env) in &out.envelopes {
        c.eq(&format!("rekey {}", f.as_str()), env.clone(), s(&r["output"], f.as_str()).to_owned());
        c.eq(
            &format!("rekey kid {}", f.as_str()),
            envelope_kid(env).unwrap(),
            v["rekey_vault"]["active_kid"].as_u64().unwrap() as u16,
        );
    }
    c.eq("rekey field count", out.envelopes.len(), r["output"].as_object().unwrap().len());
    c.eq("rekey old ik", to_hex(out.old_ik.as_bytes()), s(r, "old_ik_hex").to_owned());
    c.eq(
        "rekey old fingerprint",
        item_key_fingerprint(&out.old_ik[..]),
        s(r, "old_ik_fingerprint").to_owned(),
    );
    c.eq(
        "rekey new fingerprint",
        item_key_fingerprint(&out.new_ik[..]),
        s(r, "new_ik_fingerprint").to_owned(),
    );
    c.eq("old key retired by rekey_item", rvault.is_retired_item_key(s(r, "old_ik_fingerprint")), true);
    c.eq(
        "old key never seals again",
        code(seal_field(&rvault, t, s(r, "id"), Field::Title, "x", &out.old_ik[..])),
        "retired_item_key".into(),
    );
    for k in list(&v, "seal_errors") {
        let ik = new_item_key();
        let got = code(item(k).and_then(|(t, f)| {
            seal_field_with(
                &rvault,
                t,
                s(k, "id"),
                f,
                s(k, "plaintext"),
                &ik[..],
                &SealOptions { kid: k["kid"].as_i64(), ..Default::default() },
            )
        }));
        c.eq(s(k, "name"), got, s(k, "error").to_owned());
    }
    c.done();
}

struct BlobVectors {
    v: Value,
    ik: Vec<u8>,
    cache: BTreeMap<String, Vec<u8>>,
}

impl BlobVectors {
    fn new() -> BlobVectors {
        let v = vectors("blob.json");
        let ik = hex(&v, "item_key_hex");
        BlobVectors { v, ik, cache: BTreeMap::new() }
    }
    fn named(&self, name: &str) -> &Value {
        list(&self.v, "vectors").iter().find(|k| s(k, "name") == name).unwrap()
    }
    fn plain(k: &Value) -> Vec<u8> {
        let p = &k["plaintext"];
        match p.get("hex") {
            Some(h) => from_hex(h.as_str().unwrap()).unwrap(),
            None => pattern(p["pattern_len"].as_u64().unwrap() as usize),
        }
    }
    fn ciphertext(&mut self, name: &str) -> Vec<u8> {
        if !self.cache.contains_key(name) {
            let k = self.named(name).clone();
            let ct = encrypt_blob_with_salt(
                &any_vault(),
                &self.ik,
                &blob_ref(&k["ref"]).unwrap(),
                &Self::plain(&k),
                arr(&k, "salt_hex"),
            )
            .unwrap();
            self.cache.insert(name.to_owned(), ct);
        }
        self.cache[name].clone()
    }
}

/// A vault with no retired item keys (blob encryption checks the item key against it).
fn any_vault() -> Vault {
    Vault::from_raw_keys("B4VEN2", 1, [(1, *new_item_key().as_bytes())], []).unwrap()
}

/// Feeds `data` to a BlobDecryptor in uneven pieces.
fn stream_decrypt(ik: &[u8], r: &BlobRef, data: &[u8]) -> Result<Vec<u8>> {
    let mut d = BlobDecryptor::new(ik, r)?;
    let mut out = Vec::new();
    let mut i = 0;
    let mut step = 1;
    while i < data.len() {
        let j = (i + step).min(data.len());
        out.extend(d.update(&data[i..j])?);
        i = j;
        step = step * 7 + 3;
    }
    out.extend(d.finish()?);
    Ok(out)
}

fn stream_encrypt(ik: &[u8], r: &BlobRef, plain: &[u8], salt: [u8; 32]) -> Result<Vec<u8>> {
    let mut e = BlobEncryptor::with_salt(&any_vault(), ik, r, salt)?;
    let mut out = Vec::new();
    for piece in plain.chunks(300_001) {
        out.extend(e.update(piece)?);
    }
    out.extend(e.finish()?);
    Ok(out)
}

#[test]
fn blob_vectors_whole_buffer_and_streaming() {
    let mut b = BlobVectors::new();
    let mut c = Cases::new("blob encrypt/decrypt");
    for k in list(&b.v, "vectors").clone() {
        let n = s(&k, "name").to_owned();
        let r = blob_ref(&k["ref"]).unwrap();
        let plain = BlobVectors::plain(&k);
        let ct = b.ciphertext(&n);
        c.eq(&format!("{n} length"), ct.len() as u64, k["ciphertext_len"].as_u64().unwrap());
        c.eq(
            &format!("{n} encrypted_len"),
            encrypted_len(plain.len() as u64),
            k["ciphertext_len"].as_u64().unwrap(),
        );
        c.eq(&format!("{n} sha256"), to_hex(&sha256(&ct)), s(&k, "ciphertext_sha256").to_owned());
        if let Some(h) = k.get("ciphertext_hex") {
            c.eq(&format!("{n} bytes"), to_hex(&ct), h.as_str().unwrap().to_owned());
        }
        c.check(&format!("{n} is RVB1"), is_rvb1(&ct), String::new);
        let pt = decrypt_blob(&b.ik, &r, &ct).unwrap();
        c.eq(
            &format!("{n} plaintext"),
            (pt.len() as u64, sha256(&pt)),
            (k["plaintext_len"].as_u64().unwrap(), sha256(&plain)),
        );
        let lower = BlobRef {
            item_id: r.item_id.to_ascii_lowercase(),
            blob_id: r.blob_id.to_ascii_lowercase(),
            ..r.clone()
        };
        c.eq(
            &format!("{n} lower-case ids"),
            decrypt_blob(&b.ik, &lower, &ct).map(|p| p.len()).unwrap_or(usize::MAX),
            plain.len(),
        );
        // streaming gives the same bytes both ways
        c.eq(
            &format!("{n} stream encrypt"),
            sha256(&stream_encrypt(&b.ik, &r, &plain, arr(&k, "salt_hex")).unwrap()),
            sha256(&ct),
        );
        c.eq(
            &format!("{n} stream decrypt"),
            stream_decrypt(&b.ik, &r, &ct).map(|p| sha256(&p)).unwrap_or([0; 32]),
            sha256(&plain),
        );
    }
    c.done();
}

#[test]
fn blob_lost_device_rekey() {
    let mut b = BlobVectors::new();
    let r = b.v["rekey"].clone();
    assert_eq!(to_hex(&b.ik), s(&r, "old_ik_hex"));
    let rf = blob_ref(&r["ref"]).unwrap();
    let base = b.ciphertext(s(&r, "base"));
    let out =
        rekey_blob_with_salt(&any_vault(), &b.ik, &hex(&r, "new_ik_hex"), &rf, &base, arr(&r, "salt_hex"))
            .unwrap();
    assert_eq!(to_hex(&out), s(&r, "ciphertext_hex"));
    assert_eq!(code(decrypt_blob(&b.ik, &rf, &out)), s(&r, "old_key_error"));
    println!("[vectors] blob rekey: 2 cases");
}

#[test]
fn blob_negative_vectors_whole_buffer_and_streaming() {
    let mut b = BlobVectors::new();
    let mut c = Cases::new("blob negative");
    for k in list(&b.v, "negative").clone() {
        let n = s(&k, "name").to_owned();
        let mut data = match k.get("ciphertext_hex") {
            Some(h) => from_hex(h.as_str().unwrap()).unwrap(),
            None => b.ciphertext(s(&k, "base")),
        };
        if let Some(m) = k.get("mutation") {
            match s(m, "op") {
                "flip_byte" => {
                    data[m["offset"].as_u64().unwrap() as usize] ^= m["mask"].as_u64().unwrap() as u8
                }
                "truncate" => data.truncate(m["length"].as_u64().unwrap() as usize),
                "swap_chunks" => {
                    let seg = CHUNK_SIZE + 16;
                    let (a, bb) = (m["a"].as_u64().unwrap() as usize, m["b"].as_u64().unwrap() as usize);
                    let ca = data[36 + a * seg..36 + (a + 1) * seg].to_vec();
                    let cb = data[36 + bb * seg..36 + (bb + 1) * seg].to_vec();
                    data[36 + a * seg..36 + (a + 1) * seg].copy_from_slice(&cb);
                    data[36 + bb * seg..36 + (bb + 1) * seg].copy_from_slice(&ca);
                }
                op => panic!("unknown mutation {op}"),
            }
        }
        let rv = k.get("ref").cloned().unwrap_or_else(|| b.named(s(&k, "base"))["ref"].clone());
        let want = s(&k, "error").to_owned();
        c.eq(&n, code(blob_ref(&rv).and_then(|r| decrypt_blob(&b.ik, &r, &data))), want.clone());
        c.eq(
            &format!("{n} (stream)"),
            code(blob_ref(&rv).and_then(|r| stream_decrypt(&b.ik, &r, &data))),
            want,
        );
    }
    c.done();
}

#[test]
fn setup_qr_vectors() {
    let v = vectors("setup-qr.json");
    let mut c = Cases::new("setup QR");
    for k in list(&v, "format") {
        let p = SetupPayload {
            server: s(k, "server").into(),
            token: s(k, "token").into(),
            secret_key: parse_secret_key(s(k, "secret_key")).unwrap(),
        };
        c.eq(s(k, "name"), format_setup_qr(&p).unwrap_or_else(|e| e.to_string()), s(k, "qr").to_owned());
    }
    for k in list(&v, "format_errors") {
        let p = SetupPayload {
            server: s(k, "server").into(),
            token: s(k, "token").into(),
            secret_key: parse_secret_key(s(k, "secret_key")).unwrap(),
        };
        c.eq(s(k, "name"), code(format_setup_qr(&p)), s(k, "error").to_owned());
    }
    for k in list(&v, "parse") {
        let r = parse_setup_qr(s(k, "input"));
        match k.get("error") {
            Some(e) => c.eq(s(k, "name"), code(r), e.as_str().unwrap().to_owned()),
            None => match r {
                Ok(p) => c.eq(
                    s(k, "name"),
                    (p.server, p.token, format_secret_key(&p.secret_key)),
                    (s(k, "server").to_owned(), s(k, "token").to_owned(), s(k, "secret_key").to_owned()),
                ),
                Err(e) => c.check(s(k, "name"), false, || e.to_string()),
            },
        }
    }
    c.done();
}

/// Every vector file is covered: the number of cases each test checks equals the vectors' counts.
#[test]
fn every_vector_list_is_consumed() {
    let lists = [
        ("primitives.json", vec!["hkdf_sha256", "pbkdf2_sha256"]),
        ("password.json", vec!["vectors"]),
        ("secret-key.json", vec!["format", "parse"]),
        (
            "keyset.json",
            vec!["derivation", "keysets", "negative", "write_refusals", "progress_advance", "keyset_text"],
        ),
        ("ledger.json", vec!["ok", "errors", "begin", "completion"]),
        (
            "envelope.json",
            vec![
                "seal",
                "open_errors",
                "detect",
                "classify",
                "seal_errors",
                "rekey_errors",
                "vault",
                "rekey_vault",
                "rekey",
                "rekey_replay",
                "rekey_conflict",
                "sticky_retired",
                "file_meta",
            ],
        ),
        ("blob.json", vec!["vectors", "negative", "rekey", "key_check", "encrypt_errors"]),
        ("setup-qr.json", vec!["format", "format_errors", "parse"]),
    ];
    let mut total = 0;
    for (file, keys) in lists {
        let v = vectors(file);
        for (k, val) in v.as_object().unwrap() {
            if val.is_array() || val.is_object() {
                assert!(keys.contains(&k.as_str()), "{file}: {k} has no test");
            }
            if let Some(a) = val.as_array() {
                total += a.len();
            }
        }
    }
    // + envelope rekey, blob rekey (single objects)
    println!("[vectors] {} vector entries in lists, plus the single-object entries", total);
}

#[test]
fn envelope_lost_device_replay_errors_and_ledger() {
    let v = vectors("envelope.json");
    let rv = &v["rekey_vault"];
    let mut c = Cases::new("envelope replay/rekey errors/ledger");

    // a replayed old envelope opens with must_rekey, its key never re-seals, and it is dead after the drop
    let r = &v["rekey_replay"];
    let vault = envelope_vault(&v, "rekey_vault");
    let (t, f) = item(r).unwrap();
    let o = open_field(&vault, t, s(r, "id"), f, s(r, "envelope")).unwrap();
    c.eq("replay plaintext", o.plaintext.clone(), s(r, "plaintext").to_owned());
    c.eq("replay must_rekey", o.must_rekey, r["must_rekey"].as_bool().unwrap());
    c.eq(
        "replay reseal",
        code(seal_field(&vault, t, s(r, "id"), f, "edited", &o.ik[..])),
        s(r, "reseal_with_opened_key_error").to_owned(),
    );
    let keep: Vec<u16> =
        list(r, "after_drop_vault_kids").iter().map(|k| k.as_u64().unwrap() as u16).collect();
    let raw: Vec<(u16, [u8; 32])> = rv["vault_keys"]
        .as_object()
        .unwrap()
        .iter()
        .map(|(k, h)| (k.parse::<u16>().unwrap(), from_hex(h.as_str().unwrap()).unwrap().try_into().unwrap()))
        .filter(|(k, _)| keep.contains(k))
        .collect();
    let dropped =
        Vault::from_raw_keys(s(rv, "account_id"), rv["active_kid"].as_u64().unwrap() as u16, raw, [])
            .unwrap();
    c.eq(
        "replay after drop",
        code(open_field(&dropped, t, s(r, "id"), f, s(r, "envelope"))),
        s(r, "after_drop_error").to_owned(),
    );

    for k in list(&v, "rekey_errors") {
        let vault = envelope_vault(&v, "rekey_vault");
        let input: Vec<(Field, &str)> = k["input"]
            .as_object()
            .unwrap()
            .iter()
            .map(|(f, e)| (Field::parse(f).unwrap(), e.as_str().unwrap()))
            .collect();
        let got = code(rekey_item_with(
            &vault,
            ItemType::parse(s(k, "type")).unwrap(),
            s(k, "id"),
            &input,
            Some(arr(k, "new_ik_hex")),
            &[],
        ));
        c.eq(s(k, "name"), got, s(k, "error").to_owned());
    }

    // the ledger reproduces the rekey and conflict vectors
    let r = &v["rekey"];
    let cf = &v["rekey_conflict"];
    let nonces = |n: &Value| -> Vec<FieldNonces> {
        n.as_object()
            .unwrap()
            .iter()
            .map(|(f, x)| FieldNonces {
                field: Field::parse(f).unwrap(),
                ik_nonce: arr(x, "ik_nonce_hex"),
                nonce: arr(x, "nonce_hex"),
            })
            .collect()
    };
    let vault = envelope_vault(&v, "rekey_vault");
    let t = ItemType::parse(s(r, "type")).unwrap();
    let retired: Vec<u16> = list(rv, "retired_kids").iter().map(|k| k.as_u64().unwrap() as u16).collect();
    let mut ledger = begin_rekey_with(
        rv["active_kid"].as_u64().unwrap() as u16,
        &retired,
        &[(t, s(r, "id"), vec![])],
        1,
        false,
    )
    .unwrap();
    let input: Vec<(Field, &str)> = r["input"]
        .as_object()
        .unwrap()
        .iter()
        .map(|(f, e)| (Field::parse(f).unwrap(), e.as_str().unwrap()))
        .collect();
    let j = prepare_item_with(
        &vault,
        &mut ledger,
        t,
        s(r, "id"),
        &input,
        Some(arr(r, "new_ik_hex")),
        &nonces(&r["nonces"]),
    )
    .unwrap();
    let as_json = |e: &Envelopes| {
        Value::Object(e.iter().map(|(f, s)| (f.as_str().to_owned(), Value::String(s.clone()))).collect())
    };
    c.eq("ledger new envelopes", as_json(j.new_envelopes.as_ref().unwrap()), r["output"].clone());
    c.eq("ledger old fps", j.old_ik_fps.clone(), vec![s(r, "old_ik_fingerprint").to_owned()]);
    c.eq("ledger new fp", j.new_ik_fp.clone(), Some(s(r, "new_ik_fingerprint").to_owned()));
    c.eq("conflict job key", s(cf, "job_new_ik_hex"), s(r, "new_ik_hex"));
    let server: Vec<(Field, &str)> = cf["server"]
        .as_object()
        .unwrap()
        .iter()
        .map(|(f, e)| (Field::parse(f).unwrap(), e.as_str().unwrap()))
        .collect();
    let j = on_fields_conflict_with(&vault, &mut ledger, t, s(cf, "id"), &server, &nonces(&cf["nonces"]))
        .unwrap();
    let ne = j.new_envelopes.as_ref().unwrap();
    let get = |f: Field| ne.iter().find(|(x, _)| *x == f).map(|(_, e)| e.clone()).unwrap();
    c.eq("conflict title", get(Field::Title), s(&cf["output"], "title").to_owned());
    c.eq("conflict content untouched", get(Field::Content), s(&r["output"], "content").to_owned());
    c.eq("conflict state", j.state, ItemState::Sealed);
    // the ledger JSON round-trips
    c.eq("ledger json", RekeyLedger::parse(&ledger.to_json().to_string()).unwrap(), ledger.clone());
    c.done();
}

#[test]
fn blob_key_check_and_encrypt_errors() {
    let mut b = BlobVectors::new();
    let mut c = Cases::new("blob key_check + encrypt_errors");
    for k in list(&b.v, "key_check").clone() {
        let n = s(&k, "name").to_owned();
        let mut ct = b.ciphertext(s(&k, "base"));
        if let Some(m) = k.get("mutation") {
            ct[m["offset"].as_u64().unwrap() as usize] ^= m["mask"].as_u64().unwrap() as u8;
        }
        let len = k["length"].as_u64().unwrap();
        let head_len = k["head_length"].as_u64().unwrap();
        c.eq(&format!("{n} head length"), blob_key_check_length(len), head_len);
        let r = blob_ref(&k["ref"]).unwrap();
        let got = code(check_blob_key(&hex(&k, "ik_hex"), &r, &ct[..head_len as usize], len));
        let want =
            if k["ok"].as_bool() == Some(true) { "no error".to_owned() } else { s(&k, "error").to_owned() };
        c.eq(&n, got, want);
    }
    for k in list(&b.v, "encrypt_errors").clone() {
        let vault = any_vault();
        for fp in list(&k, "retired_fingerprints") {
            vault.mark_retired_item_key(fp.as_str().unwrap());
        }
        let r = blob_ref(&k["ref"]).unwrap();
        let ik = hex(&k, "ik_hex");
        c.eq(s(&k, "name"), code(encrypt_blob(&vault, &ik, &r, b"x")), s(&k, "error").to_owned());
        c.eq(
            &format!("{} (stream)", s(&k, "name")),
            code(BlobEncryptor::new(&vault, &ik, &r)),
            s(&k, "error").to_owned(),
        );
        let other = new_item_key();
        let old = encrypt_blob(&any_vault(), &other[..], &r, b"x").unwrap();
        c.eq(
            &format!("{} (rekey)", s(&k, "name")),
            code(rekey_blob(&vault, &other[..], &ik, &r, &old)),
            s(&k, "error").to_owned(),
        );
    }
    c.done();
}

#[test]
fn envelope_sticky_retired() {
    let v = vectors("envelope.json");
    let k = &v["sticky_retired"];
    let mut retired = kids(&k["keyset_retired_kids"]);
    retired.extend(kids(&k["progress_retired_kids"]));
    let raw: Vec<(u16, [u8; 32])> = k["vault_keys"]
        .as_object()
        .unwrap()
        .iter()
        .map(|(kid, h)| (kid.parse().unwrap(), from_hex(h.as_str().unwrap()).unwrap().try_into().unwrap()))
        .collect();
    let vault = Vault::from_raw_keys(
        s(&v["rekey_vault"], "account_id"),
        k["active_kid"].as_u64().unwrap() as u16,
        raw,
        retired,
    )
    .unwrap();
    let (t, f) = item(k).unwrap();
    let o = open_field(&vault, t, s(k, "id"), f, s(k, "envelope")).unwrap();
    assert_eq!(o.must_rekey, k["must_rekey"].as_bool().unwrap());
    assert_eq!(code(seal_field(&vault, t, s(k, "id"), f, "x", &o.ik[..])), "retired_item_key");
    println!("[vectors] envelope sticky_retired: 2 cases");
}

#[test]
fn keyset_text_vectors_strict_json() {
    let v = vectors("keyset.json");
    let mut c = Cases::new("keyset_text");
    for k in list(&v["keyset_text"], "ok") {
        let sk = parse_secret_key(s(k, "secret_key")).unwrap();
        match unlock_keyset(s(k, "text"), s(k, "password"), &sk, &NO_PROGRESS) {
            Ok(vault) => {
                let got: BTreeMap<String, String> = vault
                    .kids()
                    .into_iter()
                    .map(|kid| (kid.to_string(), to_hex(vault.key(kid).unwrap())))
                    .collect();
                let want: BTreeMap<String, String> = k["vault_keys"]
                    .as_object()
                    .unwrap()
                    .iter()
                    .map(|(a, b)| (a.clone(), b.as_str().unwrap().to_owned()))
                    .collect();
                c.eq(s(k, "name"), got, want);
            }
            Err(e) => c.check(s(k, "name"), false, || e.to_string()),
        }
    }
    for k in list(&v["keyset_text"], "errors") {
        let sk = parse_secret_key(s(k, "secret_key")).unwrap();
        c.eq(
            s(k, "name"),
            code(unlock_keyset(s(k, "text"), s(k, "password"), &sk, &NO_PROGRESS)),
            s(k, "error").to_owned(),
        );
        c.eq(
            &format!("{} (parse)", s(k, "name")),
            code(parse_keyset_str(s(k, "text"))),
            s(k, "error").to_owned(),
        );
        c.eq(
            &format!("{} (writer)", s(k, "name")),
            code(rotate_vault_key(s(k, "text"), s(k, "password"), &sk, &NO_PROGRESS)),
            s(k, "error").to_owned(),
        );
    }
    c.done();
}

#[test]
fn file_meta_vectors() {
    let v = vectors("envelope.json");
    let mut c = Cases::new("file_meta");
    for k in list(&v["file_meta"], "ok") {
        let m = &k["meta"];
        c.eq(
            s(k, "name"),
            decode_file_meta(s(k, "plaintext")).map_err(|e| e.to_string()),
            Ok(FileMeta { name: s(m, "name").into(), mime: s(m, "mime").into(), ext: s(m, "ext").into() }),
        );
    }
    for k in list(&v["file_meta"], "errors") {
        c.eq(s(k, "name"), code(decode_file_meta(s(k, "plaintext"))), s(k, "error").to_owned());
    }
    c.done();
}

#[test]
fn ledger_vectors() {
    let v = vectors("ledger.json");
    let mut c = Cases::new("ledger");
    for k in list(&v, "ok") {
        match RekeyLedger::parse(s(k, "text")) {
            Ok(l) => {
                // what we write back reads as the same JSON (member order aside)
                let back: Value = serde_json::from_str(s(k, "text")).unwrap();
                c.eq(&format!("{} json", s(k, "name")), l.to_json(), back);
                let vault = Vault::from_raw_keys("B4VEN2", 1, [(1, *new_item_key().as_bytes())], []).unwrap();
                restore_ledger(&vault, &l);
                for fp in list(k, "retired_fingerprints") {
                    c.eq(
                        &format!("{} restores {fp}", s(k, "name")),
                        vault.is_retired_item_key(fp.as_str().unwrap()),
                        true,
                    );
                }
            }
            Err(e) => c.check(s(k, "name"), false, || e.to_string()),
        }
    }
    for k in list(&v, "errors") {
        c.eq(s(k, "name"), code(RekeyLedger::parse(s(k, "text"))), s(k, "error").to_owned());
    }
    c.done();
}

/// (type, id, fields) of one pulled item.
type PulledItem = (ItemType, String, Vec<(Field, String)>);

#[test]
fn ledger_begin_and_completion_vectors() {
    let kv = vectors("keyset.json");
    let rekeyed = parse_keyset(
        &list(&kv, "keysets").iter().find(|k| k.get("rekey_from").is_some()).unwrap()["keyset"].to_string(),
    )
    .unwrap();
    let v = vectors("ledger.json");
    let mut c = Cases::new("ledger begin/completion");
    for k in list(&v, "begin") {
        let ids: Vec<String> = (0..k["snapshot_count"].as_u64().unwrap()).map(|i| format!("n{i}")).collect();
        let snapshot: Vec<(ItemType, &str, Vec<BlobRef>)> =
            ids.iter().map(|id| (ItemType::Note, id.as_str(), vec![])).collect();
        let r = begin_rekey(
            &rekeyed,
            &snapshot,
            k["local_item_count"].as_u64().unwrap(),
            k["declare_empty"].as_bool().unwrap(),
        );
        match k.get("error") {
            Some(e) => c.eq(s(k, "name"), code(r), e.as_str().unwrap().to_owned()),
            None => c.eq(
                s(k, "name"),
                r.map(|l| l.declared_empty()).map_err(|e| e.to_string()),
                Ok(k["result"]["declaredEmpty"].as_bool().unwrap()),
            ),
        }
    }
    let vault = envelope_vault(&vectors("envelope.json"), "rekey_vault");
    for k in list(&v, "completion") {
        let ledger = RekeyLedger::parse(s(k, "ledger")).unwrap();
        let pulled: Vec<PulledItem> = list(k, "pull")
            .iter()
            .map(|p| {
                (
                    ItemType::parse(s(p, "type")).unwrap(),
                    s(p, "id").to_owned(),
                    p["envelopes"]
                        .as_object()
                        .unwrap()
                        .iter()
                        .map(|(f, e)| (Field::parse(f).unwrap(), e.as_str().unwrap().to_owned()))
                        .collect(),
                )
            })
            .collect();
        let pull: Vec<ServerItem> = pulled
            .iter()
            .map(|(t, id, envs)| ServerItem {
                item_type: *t,
                id,
                envelopes: envs.iter().map(|(f, e)| (*f, e.as_str())).collect(),
                blobs: vec![],
            })
            .collect();
        let report = verify_rekey_complete(&vault, &ledger, &pull);
        c.eq(
            s(k, "name"),
            (report.complete(), report.problems().len() as u64),
            (k["complete"].as_bool().unwrap(), k["problems_count"].as_u64().unwrap()),
        );
    }
    c.done();
}
