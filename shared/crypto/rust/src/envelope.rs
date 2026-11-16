//! Field envelopes (SPEC.md §6): one string that replaces a plaintext field on the wire.
//!
//! ```text
//! "rv1:" + base64url( 0x01 ‖ kid u16be ‖ wrappedIK[60] ‖ nonce[12] ‖ ct ‖ tag[16] )
//! wrappedIK = AES-256-GCM(VK[kid], IK, aad = "raven ik v1|<type>|<id>|<kid>")
//! ct        = AES-256-GCM(IK, utf8(plaintext), aad = "raven field v1|<type>|<id>|<field>|<kid>")
//! ```
use serde_json::Value;
use zeroize::Zeroizing;

use crate::bytes::to_hex;
use crate::bytes::{from_base64url, from_utf8, json_quote, to_base64url};
use crate::error::{fail, ErrorCode, Result};
use crate::keyset::{Vault, MAX_KID};
use crate::primitives::{ct_eq, open, random_array, seal, sha256, KEY_LEN, NONCE_LEN, TAG_LEN};
use crate::vectors::{FieldNonces, SealOptions};

pub const ENVELOPE_PREFIX: &str = "rv1:";
pub const ENVELOPE_VERSION: u8 = 0x01;
const WRAPPED_IK_LEN: usize = NONCE_LEN + KEY_LEN + TAG_LEN; // 60
const HEADER_LEN: usize = 1 + 2 + WRAPPED_IK_LEN + NONCE_LEN; // 75
/// 91 bytes → 122 base64url characters.
pub const MIN_ENVELOPE_BYTES: usize = HEADER_LEN + TAG_LEN;

/// An item key (32 bytes). Wiped on drop; `Debug` never prints it; `==` is constant-time.
#[derive(Clone)]
pub struct ItemKey(Zeroizing<[u8; KEY_LEN]>);

impl PartialEq for ItemKey {
    fn eq(&self, other: &ItemKey) -> bool {
        ct_eq(&self.0[..], &other.0[..])
    }
}

impl Eq for ItemKey {}

impl ItemKey {
    pub fn from_bytes(b: [u8; KEY_LEN]) -> ItemKey {
        ItemKey(Zeroizing::new(b))
    }
    pub fn as_bytes(&self) -> &[u8; KEY_LEN] {
        &self.0
    }
}

impl std::ops::Deref for ItemKey {
    type Target = [u8; KEY_LEN];
    fn deref(&self) -> &[u8; KEY_LEN] {
        &self.0
    }
}

impl std::fmt::Debug for ItemKey {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str("ItemKey([redacted])")
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum ItemType {
    Note,
    File,
    Hnote,
}

impl ItemType {
    pub fn as_str(self) -> &'static str {
        match self {
            ItemType::Note => "note",
            ItemType::File => "file",
            ItemType::Hnote => "hnote",
        }
    }
    /// An unknown type is `invalid_argument` (§6.2).
    pub fn parse(s: &str) -> Result<ItemType> {
        match s {
            "note" => Ok(ItemType::Note),
            "file" => Ok(ItemType::File),
            "hnote" => Ok(ItemType::Hnote),
            _ => fail(ErrorCode::InvalidArgument, "item type"),
        }
    }
    /// The fields each type carries (SPEC.md §6.2).
    pub fn fields(self) -> &'static [Field] {
        match self {
            ItemType::Note => &[Field::Title, Field::Content],
            ItemType::File => &[Field::Meta],
            ItemType::Hnote => &[Field::Title],
        }
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash, PartialOrd, Ord)]
pub enum Field {
    Title,
    Content,
    Meta,
}

impl Field {
    pub fn as_str(self) -> &'static str {
        match self {
            Field::Title => "title",
            Field::Content => "content",
            Field::Meta => "meta",
        }
    }
    pub fn parse(s: &str) -> Result<Field> {
        match s {
            "title" => Ok(Field::Title),
            "content" => Ok(Field::Content),
            "meta" => Ok(Field::Meta),
            _ => fail(ErrorCode::InvalidArgument, "field"),
        }
    }
}

/// Ids are ASCII-lower-cased, then must match `^[a-z0-9_-]{1,128}$` (SPEC.md §6.5).
pub fn canonical_id(id: &str) -> Result<String> {
    let c = id.to_ascii_lowercase();
    let ok = (1..=128).contains(&c.len())
        && c.bytes().all(|b| b.is_ascii_lowercase() || b.is_ascii_digit() || b == b'_' || b == b'-');
    if !ok {
        return fail(ErrorCode::InvalidArgument, "item id must match [a-z0-9_-]{1,128}");
    }
    Ok(c)
}

fn check_item(t: ItemType, id: &str, field: Option<Field>) -> Result<String> {
    if let Some(f) = field {
        if !t.fields().contains(&f) {
            return fail(ErrorCode::InvalidArgument, format!("{} has no field {}", t.as_str(), f.as_str()));
        }
    }
    canonical_id(id)
}

fn ik_aad(t: ItemType, id: &str, kid: u16) -> Vec<u8> {
    format!("raven ik v1|{}|{id}|{kid}", t.as_str()).into_bytes()
}

fn field_aad(t: ItemType, id: &str, field: Field, kid: u16) -> Vec<u8> {
    format!("raven field v1|{}|{id}|{}|{kid}", t.as_str(), field.as_str()).into_bytes()
}

/// Detection (SPEC.md §6.4): a value IS an envelope iff it starts with `rv1:` (bytewise).
pub fn is_envelope(s: &str) -> bool {
    s.as_bytes().starts_with(ENVELOPE_PREFIX.as_bytes())
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum FieldClass {
    Envelope,
    Plaintext,
}

impl FieldClass {
    pub fn as_str(self) -> &'static str {
        match self {
            FieldClass::Envelope => "envelope",
            FieldClass::Plaintext => "plaintext",
        }
    }
}

/// How to treat a wire value of an encrypted field (§6.4). `strict` is the device's
/// persisted `sawEncrypted` (§5.8): once set, a non-envelope is `plaintext_rejected`.
pub fn classify_field(value: &str, strict: bool) -> Result<FieldClass> {
    if is_envelope(value) {
        return Ok(FieldClass::Envelope);
    }
    if strict {
        return fail(ErrorCode::PlaintextRejected, "a non-envelope value in an encrypted field");
    }
    Ok(FieldClass::Plaintext)
}

/// A new random item key (one per note, file and handwritten notebook).
pub fn new_item_key() -> ItemKey {
    ItemKey::from_bytes(random_array())
}

struct Parsed {
    kid: u16,
    raw: Vec<u8>,
}

impl Parsed {
    fn wrapped_ik(&self) -> &[u8] {
        &self.raw[3..3 + WRAPPED_IK_LEN]
    }
    /// nonce‖ct‖tag of the field.
    fn body(&self) -> &[u8] {
        &self.raw[3 + WRAPPED_IK_LEN..]
    }
}

/// §6.6 steps 1–3.
fn parse(envelope: &str) -> Result<Parsed> {
    if !is_envelope(envelope) {
        return fail(ErrorCode::Malformed, "not an rv1 envelope");
    }
    let raw = from_base64url(&envelope[ENVELOPE_PREFIX.len()..], ErrorCode::Malformed)?;
    if raw.is_empty() {
        return fail(ErrorCode::Malformed, "empty");
    }
    if raw[0] != ENVELOPE_VERSION {
        return fail(ErrorCode::UnsupportedVersion, format!("envelope version {}", raw[0]));
    }
    if raw.len() < MIN_ENVELOPE_BYTES {
        return fail(ErrorCode::Malformed, "envelope too short");
    }
    let kid = u16::from_be_bytes([raw[1], raw[2]]);
    if kid == 0 {
        return fail(ErrorCode::Malformed, "kid 0");
    }
    Ok(Parsed { kid, raw })
}

/// The kid an envelope was sealed under, without decrypting.
pub fn envelope_kid(envelope: &str) -> Result<u16> {
    Ok(parse(envelope)?.kid)
}

/// Encrypt one field of one item under its item key, always under the vault's active kid with
/// fresh nonces. Refusals, in order (§6.1): `unknown_kid`, `retired_kid`, and an item key opened
/// from a retired kid or replaced by a re-key (`retired_item_key`; such an item is only writable
/// through [`rekey_item`]).
pub fn seal_field(
    vault: &Vault,
    t: ItemType,
    id: &str,
    field: Field,
    plaintext: &str,
    ik: &[u8],
) -> Result<String> {
    seal_field_impl(vault, t, id, field, plaintext, ik, &SealOptions::default())
}

/// [`seal_field`] with fixed nonces and an explicit kid (test vectors only).
#[cfg(feature = "test-vectors")]
pub fn seal_field_with(
    vault: &Vault,
    t: ItemType,
    id: &str,
    field: Field,
    plaintext: &str,
    ik: &[u8],
    opts: &SealOptions,
) -> Result<String> {
    seal_field_impl(vault, t, id, field, plaintext, ik, opts)
}

pub(crate) fn seal_field_impl(
    vault: &Vault,
    t: ItemType,
    id: &str,
    field: Field,
    plaintext: &str,
    ik: &[u8],
    opts: &SealOptions,
) -> Result<String> {
    let id = check_item(t, id, Some(field))?;
    if ik.len() != KEY_LEN {
        return fail(ErrorCode::InvalidArgument, "item key must be 32 bytes");
    }
    let kid = opts.kid.unwrap_or(vault.active_kid() as i64);
    if !(1..=MAX_KID as i64).contains(&kid) {
        return fail(ErrorCode::InvalidArgument, "kid");
    }
    let kid = kid as u16;
    let vk = vault.key(kid)?;
    if vault.is_retired(kid) {
        return fail(ErrorCode::RetiredKid, format!("kid {kid} was retired by \"lost a device\""));
    }
    if vault.is_retired_item_key(&item_key_fingerprint(ik)) {
        return fail(
            ErrorCode::RetiredItemKey,
            "this item key predates a lost-device re-key; use rekey_item",
        );
    }
    let wrapped = seal(vk, &opts.ik_nonce.unwrap_or_else(random_array), ik, &ik_aad(t, &id, kid))?;
    let body = seal(
        ik,
        &opts.nonce.unwrap_or_else(random_array),
        plaintext.as_bytes(),
        &field_aad(t, &id, field, kid),
    )?;
    let mut raw = Vec::with_capacity(3 + wrapped.len() + body.len());
    raw.push(ENVELOPE_VERSION);
    raw.extend_from_slice(&kid.to_be_bytes());
    raw.extend_from_slice(&wrapped);
    raw.extend_from_slice(&body);
    Ok(format!("{ENVELOPE_PREFIX}{}", to_base64url(&raw)))
}

/// SPEC.md §5.7.1: hex SHA-256("raven ik fp v1|" ‖ IK). Names an item key in the re-key
/// ledger without storing it.
pub fn item_key_fingerprint(ik: &[u8]) -> String {
    let mut b = Zeroizing::new(Vec::with_capacity(15 + ik.len()));
    b.extend_from_slice(b"raven ik fp v1|");
    b.extend_from_slice(ik);
    to_hex(&sha256(&b))
}

/// Returns the item key and `must_rekey`; marks the key retired when the kid is.
fn unwrap_ik(vault: &Vault, t: ItemType, id: &str, p: &Parsed) -> Result<(ItemKey, bool)> {
    let vk = vault.key(p.kid)?;
    let ik = open(vk, p.wrapped_ik(), &ik_aad(t, id, p.kid))?;
    let arr: [u8; KEY_LEN] =
        ik.as_slice().try_into().or_else(|_| fail(ErrorCode::Malformed, "item key length"))?;
    let ik = ItemKey::from_bytes(arr);
    let fp = item_key_fingerprint(&ik[..]);
    if vault.is_retired(p.kid) {
        vault.mark_retired_item_key(&fp);
    }
    let must_rekey = vault.is_retired_item_key(&fp);
    Ok((ik, must_rekey))
}

/// An unwrapped item key.
pub struct OpenedItemKey {
    pub ik: ItemKey,
    pub kid: u16,
    /// The envelope is under a retired kid (or the key was replaced by a re-key): the vault now
    /// remembers the key as retired and `seal_field` refuses it (§5.7.1).
    pub must_rekey: bool,
}

impl std::fmt::Debug for OpenedItemKey {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("OpenedItemKey")
            .field("kid", &self.kid)
            .field("must_rekey", &self.must_rekey)
            .finish_non_exhaustive()
    }
}

/// Unwrap only the item key (blobs, share links).
pub fn open_item_key(vault: &Vault, t: ItemType, id: &str, envelope: &str) -> Result<OpenedItemKey> {
    let id = check_item(t, id, None)?;
    let p = parse(envelope)?;
    let (ik, must_rekey) = unwrap_ik(vault, t, &id, &p)?;
    Ok(OpenedItemKey { ik, kid: p.kid, must_rekey })
}

/// One opened field.
pub struct OpenedField {
    pub plaintext: String,
    pub ik: ItemKey,
    pub kid: u16,
    /// See [`OpenedItemKey::must_rekey`].
    pub must_rekey: bool,
}

impl std::fmt::Debug for OpenedField {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("OpenedField")
            .field("kid", &self.kid)
            .field("must_rekey", &self.must_rekey)
            .field("plaintext", &"[redacted]")
            .finish()
    }
}

/// Decrypt one field (SPEC.md §6.6). `decrypt_failed` if the envelope was altered or belongs
/// to another item, type, field or kid. Callers show "can't decrypt" and never treat the
/// string as plaintext.
pub fn open_field(vault: &Vault, t: ItemType, id: &str, field: Field, envelope: &str) -> Result<OpenedField> {
    let id = check_item(t, id, Some(field))?;
    let p = parse(envelope)?;
    let (ik, must_rekey) = unwrap_ik(vault, t, &id, &p)?;
    let pt = open(&ik[..], p.body(), &field_aad(t, &id, field, p.kid))?;
    Ok(OpenedField { plaintext: from_utf8(pt.to_vec())?, ik, kid: p.kid, must_rekey })
}

/// The result of [`read_field`]: `encrypted` tells the migrator whether the value still needs it.
#[derive(Clone, PartialEq, Eq)]
pub struct ReadField {
    pub plaintext: String,
    pub encrypted: bool,
}

impl std::fmt::Debug for ReadField {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("ReadField")
            .field("encrypted", &self.encrypted)
            .field("plaintext", &"[redacted]")
            .finish()
    }
}

/// Read an encrypted field from the wire (§6.4): opens envelopes, passes legacy plaintext
/// through only while not `strict`.
pub fn read_field(
    vault: &Vault,
    t: ItemType,
    id: &str,
    field: Field,
    value: &str,
    strict: bool,
) -> Result<ReadField> {
    match classify_field(value, strict)? {
        FieldClass::Plaintext => Ok(ReadField { plaintext: value.to_owned(), encrypted: false }),
        FieldClass::Envelope => {
            Ok(ReadField { plaintext: open_field(vault, t, id, field, value)?.plaintext, encrypted: true })
        }
    }
}

/// The result of [`rekey_item`].
pub struct RekeyedItem {
    pub old_ik: ItemKey,
    pub new_ik: ItemKey,
    /// The re-sealed fields, in input order.
    pub envelopes: Vec<(Field, String)>,
}

impl std::fmt::Debug for RekeyedItem {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("RekeyedItem")
            .field("envelopes", &self.envelopes)
            .field("keys", &"[redacted]")
            .finish()
    }
}

/// "Lost a device", item step (SPEC.md §5.7): open every field (any kid, retired included),
/// require that they all carry the SAME item key (`item_key_mismatch` otherwise), then seal them
/// all again under the active kid with a NEW item key. The old key is remembered as retired, so
/// nothing can seal with it afterwards. Blobs follow only once these fields are durable on the
/// server (rekey.rs). The new key is drawn from the CSPRNG.
pub fn rekey_item(vault: &Vault, t: ItemType, id: &str, envelopes: &[(Field, &str)]) -> Result<RekeyedItem> {
    rekey_item_impl(vault, t, id, envelopes, None, &[])
}

/// [`rekey_item`] with a fixed new item key and nonces (test vectors only).
#[cfg(feature = "test-vectors")]
pub fn rekey_item_with(
    vault: &Vault,
    t: ItemType,
    id: &str,
    envelopes: &[(Field, &str)],
    new_ik: Option<[u8; KEY_LEN]>,
    nonces: &[FieldNonces],
) -> Result<RekeyedItem> {
    rekey_item_impl(vault, t, id, envelopes, new_ik, nonces)
}

pub(crate) fn rekey_item_impl(
    vault: &Vault,
    t: ItemType,
    id: &str,
    envelopes: &[(Field, &str)],
    new_ik: Option<[u8; KEY_LEN]>,
    nonces: &[FieldNonces],
) -> Result<RekeyedItem> {
    if envelopes.is_empty() {
        return fail(ErrorCode::InvalidArgument, "no fields to re-key");
    }
    let mut old_ik: Option<ItemKey> = None;
    let mut opened = Vec::with_capacity(envelopes.len());
    for &(field, env) in envelopes {
        let r = open_field(vault, t, id, field, env)?;
        match &old_ik {
            Some(o) if !ct_eq(&o[..], &r.ik[..]) => {
                return fail(
                    ErrorCode::ItemKeyMismatch,
                    format!("{} {id}: fields carry different item keys", t.as_str()),
                )
            }
            Some(_) => {}
            None => old_ik = Some(r.ik.clone()),
        }
        opened.push((field, Zeroizing::new(r.plaintext)));
    }
    let old_ik = old_ik.expect("non-empty");
    let new_ik = ItemKey::from_bytes(new_ik.unwrap_or_else(random_array));
    if ct_eq(&new_ik[..], &old_ik[..]) {
        return fail(ErrorCode::InvalidArgument, "the new item key must differ from the old one");
    }
    vault.mark_retired_item_key(&item_key_fingerprint(&old_ik[..]));
    let mut out = Vec::with_capacity(opened.len());
    for (field, plaintext) in &opened {
        out.push((
            *field,
            seal_field_impl(vault, t, id, *field, plaintext, &new_ik[..], &nonce_opts(nonces, *field))?,
        ));
    }
    Ok(RekeyedItem { old_ik, new_ik, envelopes: out })
}

pub(crate) fn nonce_opts(nonces: &[FieldNonces], field: Field) -> SealOptions {
    let n = nonces.iter().find(|n| n.field == field);
    SealOptions { kid: None, ik_nonce: n.map(|n| n.ik_nonce), nonce: n.map(|n| n.nonce) }
}

/// The plaintext of a `file` `meta` field (SPEC.md §6.3).
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct FileMeta {
    pub name: String,
    pub mime: String,
    pub ext: String,
}

/// `{"name":…,"mime":…,"ext":…}` in that order, with `JSON.stringify` escaping.
pub fn encode_file_meta(m: &FileMeta) -> String {
    format!(
        "{{\"name\":{},\"mime\":{},\"ext\":{}}}",
        json_quote(&m.name),
        json_quote(&m.mime),
        json_quote(&m.ext)
    )
}

/// Any member order; extra members ignored; `malformed` unless name, mime and ext are strings.
pub fn decode_file_meta(s: &str) -> Result<FileMeta> {
    // §1: strict, so two "name" members are `malformed` rather than "the last one wins"
    let v: Value = crate::json::parse_strict_json(s, ErrorCode::Malformed)?;
    let get = |k: &str| v.get(k).and_then(Value::as_str).map(str::to_owned);
    match (get("name"), get("mime"), get("ext")) {
        (Some(name), Some(mime), Some(ext)) => Ok(FileMeta { name, mime, ext }),
        _ => fail(ErrorCode::Malformed, "file meta needs string name, mime, ext"),
    }
}
