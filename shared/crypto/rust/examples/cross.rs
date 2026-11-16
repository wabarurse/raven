//! Cross-language harness (shared/crypto/rust/cross): `{"op":"produce"}` on stdin prints a bundle
//! made with real randomness; `{"op":"consume","bundle":…}` checks a bundle another language made.
//! The bundle shape is documented in cross/cross.test.ts.
use std::io::Read;

use raven_crypto::bytes::{from_base64, to_base64, to_hex};
use raven_crypto::primitives::{random_bytes, sha256};
use raven_crypto::*;
use serde_json::{json, Value};

const PRODUCER: &str = "rust";

fn blob_json(r: &BlobRef, data: &[u8], plain: &[u8]) -> Value {
    json!({
        "ref": { "type": r.item_type.as_str(), "itemId": r.item_id, "blobId": r.blob_id, "kind": r.kind.as_str() },
        "b64": to_base64(data), "plain_sha256": to_hex(&sha256(plain)), "plain_len": plain.len(),
    })
}

fn uuid() -> String {
    let h = to_hex(&random_bytes(16));
    format!("{}-{}-{}-{}-{}", &h[0..8], &h[8..12], &h[12..16], &h[16..20], &h[20..32])
}

struct Item {
    t: ItemType,
    id: String,
    fields: Vec<(Field, String, String)>,    // field, plaintext, envelope
    blobs: Vec<(BlobRef, Vec<u8>, Vec<u8>)>, // ref, ciphertext, plaintext
}

fn item_json(it: &Item) -> Value {
    json!({
        "type": it.t.as_str(), "id": it.id,
        "fields": it.fields.iter().map(|(f, p, e)| json!({ "field": f.as_str(), "plaintext": p, "envelope": e })).collect::<Vec<_>>(),
        "blobs": it.blobs.iter().map(|(r, c, p)| blob_json(r, c, p)).collect::<Vec<_>>(),
    })
}

fn produce() -> Result<Value> {
    let pw = format!("{PRODUCER} pässwörd 🐦‍⬛");
    let sk = generate_secret_key(None)?;
    let setup =
        create_keyset(&pw, &sk, &WriteOptions { state: Some(KeysetState::Encrypted), ..Default::default() })?;
    let rot = rotate_vault_key(setup.keyset.json(), &pw, &sk, &WriteOptions::default())?;
    let so = SealOptions::default();
    // a note under kid 1 (before the rotation), a file and a notebook under kid 2
    let (n, f, h) = (uuid(), uuid().to_uppercase(), uuid());
    let (ikn, ikf, ikh) = (new_item_key(), new_item_key(), new_item_key());
    let title = format!("{PRODUCER}: Grüße 🐦‍⬛ \u{FEFF}");
    let content = format!("---\ntags: [{PRODUCER}]\n---\n# heading\n\nsee [[other]] \u{2028} e\u{301}\n");
    let meta = encode_file_meta(&FileMeta {
        name: format!("\u{FEFF}{PRODUCER} plan \"v2\".pdf"),
        mime: "application/pdf".into(),
        ext: "pdf".into(),
    });
    let fplain = random_bytes(CHUNK_SIZE + 3);
    let fref = BlobRef::new(ItemType::File, &f, &f, BlobKind::Original);
    let page = uuid();
    let (dref, pref) = (
        BlobRef::new(ItemType::Hnote, &h, &page, BlobKind::Drawing),
        BlobRef::new(ItemType::Hnote, &h, &page, BlobKind::Preview),
    );
    let dplain = random_bytes(5000);
    let mut items = vec![
        Item {
            t: ItemType::Note,
            id: n.clone(),
            fields: vec![
                (
                    Field::Title,
                    title.clone(),
                    seal_field(&setup.vault, ItemType::Note, &n, Field::Title, &title, &ikn[..], &so)?,
                ),
                (
                    Field::Content,
                    content.clone(),
                    seal_field(&setup.vault, ItemType::Note, &n, Field::Content, &content, &ikn[..], &so)?,
                ),
            ],
            blobs: vec![],
        },
        Item {
            t: ItemType::File,
            id: f.clone(),
            fields: vec![(
                Field::Meta,
                meta.clone(),
                seal_field(&rot.vault, ItemType::File, &f, Field::Meta, &meta, &ikf[..], &so)?,
            )],
            blobs: vec![(fref.clone(), encrypt_blob(&rot.vault, &ikf[..], &fref, &fplain, None)?, fplain)],
        },
        Item {
            t: ItemType::Hnote,
            id: h.clone(),
            fields: vec![(
                Field::Title,
                "sketches ✏️".into(),
                seal_field(&rot.vault, ItemType::Hnote, &h, Field::Title, "sketches ✏️", &ikh[..], &so)?,
            )],
            blobs: vec![
                (dref.clone(), encrypt_blob(&rot.vault, &ikh[..], &dref, &dplain, None)?, dplain),
                (pref.clone(), encrypt_blob(&rot.vault, &ikh[..], &pref, &[], None)?, vec![]),
            ],
        },
    ];
    let qr_server = "https://raven.example.com:8443/api";
    let qr_token = format!("tok {PRODUCER} !*'()+=/ö");
    let qr = format_setup_qr(&SetupPayload {
        server: qr_server.into(),
        token: qr_token.clone(),
        secret_key: sk.clone(),
    })?;

    // lost a device: re-key the keyset, then every item through the ledger
    let pw2 = format!("{PRODUCER} new password");
    let sk2 = generate_secret_key(Some(sk.account_id()))?;
    let re = rekey_keyset(rot.keyset.json(), &pw, &sk, &pw2, &sk2, &WriteOptions::default())?;
    let v = &re.vault;
    let snapshot: Vec<(ItemType, &str, Vec<BlobRef>)> = items
        .iter()
        .map(|it| (it.t, it.id.as_str(), it.blobs.iter().map(|b| b.0.clone()).collect()))
        .collect();
    let mut ledger = begin_rekey(&re.keyset, &snapshot)?;
    let mut new_items = vec![];
    for it in &mut items {
        let server: Vec<(Field, &str)> = it.fields.iter().map(|(f, _, e)| (*f, e.as_str())).collect();
        let j = prepare_item(v, &mut ledger, it.t, &it.id, &server, None, &[])?;
        on_fields_pushed(&mut ledger, it.t, &it.id)?;
        let ne = j.new_envelopes.unwrap();
        let mut blobs = vec![];
        for (r, c, p) in &it.blobs {
            let up = blob_step(v, &mut ledger, it.t, &it.id, r, c, None)?.expect("an upload");
            confirm_blob(v, &mut ledger, it.t, &it.id, r, &up)?;
            blobs.push((r.clone(), up, p.clone()));
        }
        finish_item(&mut ledger, it.t, &it.id)?;
        let fields = it
            .fields
            .iter()
            .map(|(f, p, _)| (*f, p.clone(), ne.iter().find(|x| x.0 == *f).unwrap().1.clone()))
            .collect();
        new_items.push(Item { t: it.t, id: it.id.clone(), fields, blobs });
    }
    Ok(json!({
        "producer": PRODUCER,
        "password": pw, "secret_key": format_secret_key(&sk), "keyset": rot.keyset.json(),
        "items": items.iter().map(item_json).collect::<Vec<_>>(),
        "setup_qr": { "qr": qr, "server": qr_server, "token": qr_token },
        "rekey": {
            "password": pw2, "secret_key": format_secret_key(&sk2), "keyset": re.keyset.json(),
            "items": new_items.iter().map(item_json).collect::<Vec<_>>(),
            "ledger": ledger.to_json(),
        },
    }))
}

/// (type, id, fields, blob refs) of one pulled item.
type PulledItem = (ItemType, String, Vec<(Field, String)>, Vec<BlobRef>);

struct Checks {
    n: usize,
    failures: Vec<String>,
}

impl Checks {
    fn ok(&mut self, label: impl Into<String>, ok: bool) {
        self.n += 1;
        if !ok {
            self.failures.push(label.into());
        }
    }
    fn res<T>(&mut self, label: &str, r: Result<T>) -> Option<T> {
        self.n += 1;
        match r {
            Ok(x) => Some(x),
            Err(e) => {
                self.failures.push(format!("{label}: {e}"));
                None
            }
        }
    }
}

fn s(v: &Value, k: &str) -> String {
    v[k].as_str().unwrap_or_default().to_owned()
}

fn blob_ref(v: &Value) -> Result<BlobRef> {
    Ok(BlobRef::new(
        ItemType::parse(&s(v, "type"))?,
        &s(v, "itemId"),
        &s(v, "blobId"),
        BlobKind::parse(&s(v, "kind"))?,
    ))
}

/// Opens every field and blob of `items` with `vault`; returns each item's key.
fn check_items(
    c: &mut Checks,
    vault: &Vault,
    items: &Value,
    label: &str,
    must_rekey: bool,
) -> Vec<Option<ItemKey>> {
    let mut keys = vec![];
    for it in items.as_array().into_iter().flatten() {
        let (id, t) = (s(it, "id"), ItemType::parse(&s(it, "type")).unwrap());
        let mut key = None;
        for fv in it["fields"].as_array().into_iter().flatten() {
            let f = Field::parse(&s(fv, "field")).unwrap();
            let l = format!("{label} {}:{id} {}", t.as_str(), f.as_str());
            if let Some(o) = c.res(&l, open_field(vault, t, &id, f, &s(fv, "envelope"))) {
                c.ok(format!("{l} plaintext"), o.plaintext.as_bytes() == s(fv, "plaintext").as_bytes());
                c.ok(format!("{l} mustRekey {must_rekey}"), o.must_rekey == must_rekey);
                if f == Field::Meta {
                    c.res(&format!("{l} meta"), decode_file_meta(&o.plaintext));
                }
                key = Some(o.ik);
            }
        }
        for bv in it["blobs"].as_array().into_iter().flatten() {
            let (Some(ik), Ok(r)) = (&key, blob_ref(&bv["ref"])) else { continue };
            let data = from_base64(&s(bv, "b64"), ErrorCode::Malformed).unwrap();
            let l = format!("{label} blob {}/{}", r.kind.as_str(), r.blob_id);
            if let Some(p) = c.res(&l, decrypt_blob(&ik[..], &r, &data)) {
                c.ok(
                    format!("{l} sha256"),
                    to_hex(&sha256(&p)) == s(bv, "plain_sha256")
                        && Some(p.len() as u64) == bv["plain_len"].as_u64(),
                );
            }
            let mut streamed = vec![];
            let ok = decrypt_stream(&ik[..], &r, &data[..], &mut streamed).is_ok();
            c.ok(format!("{l} stream"), ok && to_hex(&sha256(&streamed)) == s(bv, "plain_sha256"));
            let head = &data[..blob_key_check_length(data.len() as u64) as usize];
            c.res(&format!("{l} key check"), check_blob_key(&ik[..], &r, head, data.len() as u64));
        }
        keys.push(key);
    }
    keys
}

fn consume(b: &Value) -> Checks {
    let mut c = Checks { n: 0, failures: vec![] };
    let Some(sk) = c.res("secret key", parse_secret_key(&s(b, "secret_key"))) else { return c };
    let Some(vault) = c.res("unlock", unlock_keyset(&b["keyset"], &s(b, "password"), &sk, &NO_PROGRESS))
    else {
        return c;
    };
    check_items(&mut c, &vault, &b["items"], "items", false);
    let q = &b["setup_qr"];
    if let Some(p) = c.res("setup qr", parse_setup_qr(&s(q, "qr"))) {
        c.ok(
            "setup qr fields",
            p.server == s(q, "server")
                && p.token.as_bytes() == s(q, "token").as_bytes()
                && format_secret_key(&p.secret_key) == s(b, "secret_key"),
        );
        c.ok("setup qr re-format is byte-identical", format_setup_qr(&p).ok() == Some(s(q, "qr")));
    }

    let r = &b["rekey"];
    let Some(sk2) = c.res("rekey secret key", parse_secret_key(&s(r, "secret_key"))) else { return c };
    c.ok(
        "old secrets no longer unlock",
        unlock_keyset(&r["keyset"], &s(b, "password"), &sk, &NO_PROGRESS).is_err(),
    );
    let Some(v) = c.res("rekey unlock", unlock_keyset(&r["keyset"], &s(r, "password"), &sk2, &NO_PROGRESS))
    else {
        return c;
    };
    // the old envelopes still open under the retired kids, flagged mustRekey; their keys never seal again
    let old_keys = check_items(&mut c, &v, &b["items"], "old under rekey", true);
    for (it, k) in b["items"].as_array().into_iter().flatten().zip(old_keys) {
        let Some(k) = k else { continue };
        let t = ItemType::parse(&s(it, "type")).unwrap();
        let code = seal_field(&v, t, &s(it, "id"), t.fields()[0], "x", &k[..], &SealOptions::default())
            .map_err(|e| e.code());
        c.ok(format!("old key of {} refused", s(it, "id")), code == Err(ErrorCode::RetiredItemKey));
    }
    check_items(&mut c, &v, &r["items"], "rekeyed", false);
    // the ledger is portable: restore it, verify step 5 over the rekeyed items, drop the retired kids
    let Some(ledger) = c.res("ledger json", RekeyLedger::from_json(&r["ledger"])) else { return c };
    let fresh = unlock_keyset(&r["keyset"], &s(r, "password"), &sk2, &NO_PROGRESS).unwrap();
    restore_ledger(&fresh, &ledger);
    let bodies: Vec<Vec<Vec<u8>>> = r["items"]
        .as_array()
        .into_iter()
        .flatten()
        .map(|it| {
            it["blobs"]
                .as_array()
                .into_iter()
                .flatten()
                .map(|bv| from_base64(&s(bv, "b64"), ErrorCode::Malformed).unwrap())
                .collect()
        })
        .collect();
    let ids: Vec<PulledItem> = r["items"]
        .as_array()
        .into_iter()
        .flatten()
        .map(|it| {
            (
                ItemType::parse(&s(it, "type")).unwrap(),
                s(it, "id"),
                it["fields"]
                    .as_array()
                    .into_iter()
                    .flatten()
                    .map(|f| (Field::parse(&s(f, "field")).unwrap(), s(f, "envelope")))
                    .collect(),
                it["blobs"]
                    .as_array()
                    .into_iter()
                    .flatten()
                    .map(|bv| blob_ref(&bv["ref"]).unwrap())
                    .collect(),
            )
        })
        .collect();
    let pull: Vec<ServerItem> = ids
        .iter()
        .zip(&bodies)
        .map(|((t, id, fields, refs), datas)| ServerItem {
            item_type: *t,
            id,
            envelopes: fields.iter().map(|(f, e)| (*f, e.as_str())).collect(),
            blobs: refs
                .iter()
                .zip(datas)
                .map(|(r, d)| ServerBlob {
                    blob_ref: r.clone(),
                    head: &d[..blob_key_check_length(d.len() as u64) as usize],
                    length: d.len() as u64,
                })
                .collect(),
        })
        .collect();
    let report = verify_rekey_complete(&fresh, &ledger, &pull);
    c.ok(format!("step 5 complete: {:?}", report.problems), report.complete);
    if let Some(done) = c.res("drop retired", drop_retired_keys(&r["keyset"], &report)) {
        let rk = parse_keyset(&r["keyset"]).unwrap();
        let p = advance_progress(&NO_PROGRESS, &rk, &fresh, &[]).unwrap();
        if let Some(after) =
            c.res("unlock after drop", unlock_keyset(done.json(), &s(r, "password"), &sk2, &p))
        {
            let it = &b["items"][0];
            let f0 = &it["fields"][0];
            let code = open_field(
                &after,
                ItemType::parse(&s(it, "type")).unwrap(),
                &s(it, "id"),
                Field::parse(&s(f0, "field")).unwrap(),
                &s(f0, "envelope"),
            )
            .map(|_| ())
            .map_err(|e| e.code());
            c.ok("old envelope after the drop is unknown_kid", code == Err(ErrorCode::UnknownKid));
            c.ok(
                "pre-re-key keyset is a rollback",
                unlock_keyset(
                    &b["keyset"],
                    &s(b, "password"),
                    &sk,
                    &advance_progress(&p, &done, &after, &[]).unwrap(),
                )
                .map_err(|e| e.code())
                .err()
                    == Some(ErrorCode::KeysetRollback),
            );
        }
    }
    c
}

fn main() {
    let mut input = String::new();
    std::io::stdin().read_to_string(&mut input).expect("stdin");
    let req: Value = serde_json::from_str(&input).expect("request JSON");
    let out = match req["op"].as_str() {
        Some("produce") => produce().unwrap_or_else(|e| json!({ "error": e.to_string() })),
        Some("consume") => {
            let c = consume(&req["bundle"]);
            json!({ "consumer": PRODUCER, "ok": c.failures.is_empty(), "checks": c.n, "failures": c.failures })
        }
        _ => json!({ "error": "op must be produce or consume" }),
    };
    println!("{out}");
}
