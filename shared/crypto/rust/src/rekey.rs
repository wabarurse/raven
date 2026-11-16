//! "Lost a device" item and blob steps as a resumable ledger (SPEC.md §5.7.3–§5.7.4); the port
//! of `shared/notesEngine/src/crypto/rekey.ts`.
//!
//! The library owns the state machine; the client owns storage and the network. The ledger is
//! JSON holding only ciphertext (envelopes) and item-key fingerprints, never a raw key, and
//! [`RekeyLedger::to_json`] writes the same shape as the TypeScript ledger, so a ledger can be
//! resumed by any port. The client MUST persist the ledger durably after every call that changes
//! it, before the network step that follows.
//!
//! ```text
//! item: pending ──prepare_item──▶ sealed ──(push ok)──▶ pushed ──blobs confirmed──▶ done
//!                                   ▲  └──(conflict)──▶ on_fields_conflict ┘
//! blob: pending ──blob_step (upload)──▶ uploaded ──confirm_blob──▶ confirmed
//! ```
use std::collections::{BTreeMap, BTreeSet};

use serde_json::{json, Map, Value};

use crate::blob::{check_blob_key, decrypt_blob, encrypt_blob_impl, BlobKind, BlobRef};
use crate::envelope::{
    canonical_id, item_key_fingerprint, nonce_opts, open_field, rekey_item_impl, seal_field_impl, Field,
    ItemKey, ItemType,
};
use crate::error::{fail, CryptoError, ErrorCode, Result};
use crate::keyset::{Keyset, RekeyCompletion, Vault};
use crate::primitives::{ct_eq, KEY_LEN};
use crate::vectors::FieldNonces;

/// An item's fields as (field, envelope), in order.
pub type Envelopes = Vec<(Field, String)>;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum ItemState {
    Pending,
    Sealed,
    Pushed,
    Done,
    /// The row no longer exists on the server at all. A trashed item is NOT gone.
    Gone,
}

impl ItemState {
    pub fn as_str(self) -> &'static str {
        match self {
            ItemState::Pending => "pending",
            ItemState::Sealed => "sealed",
            ItemState::Pushed => "pushed",
            ItemState::Done => "done",
            ItemState::Gone => "gone",
        }
    }
    fn parse(s: &str) -> Result<ItemState> {
        Ok(match s {
            "pending" => ItemState::Pending,
            "sealed" => ItemState::Sealed,
            "pushed" => ItemState::Pushed,
            "done" => ItemState::Done,
            "gone" => ItemState::Gone,
            _ => return fail(ErrorCode::Malformed, "ledger item state"),
        })
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum BlobState {
    Pending,
    Uploaded,
    Confirmed,
}

impl BlobState {
    pub fn as_str(self) -> &'static str {
        match self {
            BlobState::Pending => "pending",
            BlobState::Uploaded => "uploaded",
            BlobState::Confirmed => "confirmed",
        }
    }
    fn parse(s: &str) -> Result<BlobState> {
        Ok(match s {
            "pending" => BlobState::Pending,
            "uploaded" => BlobState::Uploaded,
            "confirmed" => BlobState::Confirmed,
            _ => return fail(ErrorCode::Malformed, "ledger blob state"),
        })
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct BlobJob {
    pub blob_ref: BlobRef,
    pub state: BlobState,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct ItemJob {
    pub item_type: ItemType,
    /// Canonical (lower-case) id.
    pub id: String,
    pub state: ItemState,
    /// Every envelope set that ever carried a key this item's blobs may still be under.
    pub key_sources: Vec<Envelopes>,
    /// The re-sealed fields under the new item key: the durable copy of that key.
    pub new_envelopes: Option<Envelopes>,
    /// Every item key this item had before (fingerprints): never valid again.
    pub old_ik_fps: Vec<String>,
    pub new_ik_fp: Option<String>,
    pub blobs: Vec<BlobJob>,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct RekeyLedger {
    rekey_kid: u16,
    retired_kids: Vec<u16>,
    /// §5.7.4: the vault was declared empty at begin (empty snapshot, empty local store, the
    /// owner's confirmation). An item-less ledger is complete only with it.
    declared_empty: bool,
    /// By `"<type>:<canonical id>"`.
    items: BTreeMap<String, ItemJob>,
}

impl RekeyLedger {
    /// The `activeKid` of the re-key this ledger belongs to.
    pub fn rekey_kid(&self) -> u16 {
        self.rekey_kid
    }
    /// Whether the vault was declared empty at [`begin_rekey`] (§5.7.4).
    pub fn declared_empty(&self) -> bool {
        self.declared_empty
    }
    /// The kids that re-key retired.
    pub fn retired_kids(&self) -> &[u16] {
        &self.retired_kids
    }
    /// Every job, by `"<type>:<canonical id>"`. Read-only: jobs only move through the step functions.
    pub fn items(&self) -> &BTreeMap<String, ItemJob> {
        &self.items
    }
}

fn key(t: ItemType, id: &str) -> Result<String> {
    Ok(format!("{}:{}", t.as_str(), canonical_id(id)?))
}

fn job<'a>(ledger: &'a mut RekeyLedger, t: ItemType, id: &str) -> Result<&'a mut ItemJob> {
    let k = key(t, id)?;
    match ledger.items.get_mut(&k) {
        Some(j) => Ok(j),
        None => fail(ErrorCode::InvalidArgument, format!("{k} is not in the re-key ledger")),
    }
}

fn owned(e: &[(Field, &str)]) -> Envelopes {
    e.iter().map(|(f, s)| (*f, (*s).to_owned())).collect()
}

/// Start the item phase right after `rekey_keyset`. `snapshot` is every item on the server at
/// this moment (a full pull, trash included) with its blobs. Items created later are born with
/// fresh keys.
///
/// Both of the last two arguments are required (§5.9). `local_item_count` is how many items
/// (notes, files, notebooks, trash included) the re-keying device's OWN local store holds;
/// `declare_empty` is the owner's explicit "this vault is empty". The ledger is declared empty
/// only when the snapshot is empty, the local store is empty and the owner confirmed; asking for
/// it otherwise is `invalid_argument` (§5.7.4). A server that withholds items can empty the
/// snapshot, but not the device's local store or the owner's answer.
pub fn begin_rekey(
    keyset: &Keyset,
    snapshot: &[(ItemType, &str, Vec<BlobRef>)],
    local_item_count: u64,
    declare_empty: bool,
) -> Result<RekeyLedger> {
    begin_rekey_impl(keyset.active_kid, &keyset.retired_kids(), snapshot, local_item_count, declare_empty)
}

/// [`begin_rekey`] from a bare active kid and retired kids (test vectors only).
#[cfg(feature = "test-vectors")]
pub fn begin_rekey_with(
    rekey_kid: u16,
    retired_kids: &[u16],
    snapshot: &[(ItemType, &str, Vec<BlobRef>)],
    local_item_count: u64,
    declare_empty: bool,
) -> Result<RekeyLedger> {
    begin_rekey_impl(rekey_kid, retired_kids, snapshot, local_item_count, declare_empty)
}

fn begin_rekey_impl(
    rekey_kid: u16,
    retired_kids: &[u16],
    snapshot: &[(ItemType, &str, Vec<BlobRef>)],
    local_item_count: u64,
    declare_empty: bool,
) -> Result<RekeyLedger> {
    if retired_kids.is_empty() {
        return fail(ErrorCode::InvalidArgument, "the keyset has no retired kids: run rekey_keyset first");
    }
    if declare_empty && (!snapshot.is_empty() || local_item_count > 0) {
        return fail(
            ErrorCode::InvalidArgument,
            "only a vault with no items on the server and none on this device can be declared empty",
        );
    }
    let mut items = BTreeMap::new();
    for (t, id, blobs) in snapshot {
        items.insert(
            key(*t, id)?,
            ItemJob {
                item_type: *t,
                id: canonical_id(id)?,
                state: ItemState::Pending,
                key_sources: vec![],
                new_envelopes: None,
                old_ik_fps: vec![],
                new_ik_fp: None,
                blobs: blobs
                    .iter()
                    .map(|r| BlobJob { blob_ref: r.clone(), state: BlobState::Pending })
                    .collect(),
            },
        );
    }
    Ok(RekeyLedger { rekey_kid, retired_kids: retired_kids.to_vec(), declared_empty: declare_empty, items })
}

/// After a restart: teach a fresh vault every old item key the ledger recorded.
pub fn restore_ledger(vault: &Vault, ledger: &RekeyLedger) {
    for j in ledger.items.values() {
        for fp in &j.old_ik_fps {
            vault.mark_retired_item_key(fp);
        }
    }
}

/// Opens every field; they must share one item key. Returns (fingerprint, kids).
fn fp_of(
    vault: &Vault,
    t: ItemType,
    id: &str,
    envelopes: &[(Field, &str)],
) -> Result<(String, ItemKey, Vec<u16>)> {
    let mut first: Option<ItemKey> = None;
    let mut kids = vec![];
    for &(field, env) in envelopes {
        let r = open_field(vault, t, id, field, env)?;
        match &first {
            Some(f) if !ct_eq(&f[..], &r.ik[..]) => {
                return fail(
                    ErrorCode::ItemKeyMismatch,
                    format!("{}:{id}: fields carry different item keys", t.as_str()),
                )
            }
            Some(_) => {}
            None => first = Some(r.ik.clone()),
        }
        kids.push(r.kid);
    }
    match first {
        Some(f) => Ok((item_key_fingerprint(&f[..]), f, kids)),
        None => fail(ErrorCode::InvalidArgument, "no fields"),
    }
}

fn first_ik(vault: &Vault, t: ItemType, id: &str, e: &[(Field, String)]) -> Result<ItemKey> {
    let Some((field, env)) = e.first() else { return fail(ErrorCode::InvalidArgument, "no fields") };
    Ok(open_field(vault, t, id, *field, env)?.ik)
}

fn job_new_ik(vault: &Vault, j: &ItemJob) -> Result<ItemKey> {
    match &j.new_envelopes {
        Some(e) => first_ik(vault, j.item_type, &j.id, e),
        None => fail(ErrorCode::InvalidArgument, "the item has no new fields yet"),
    }
}

/// Step 3a: re-seal the item's current server fields under a fresh item key. Persist the
/// ledger and write `new_envelopes` to the local database BEFORE pushing them.
pub fn prepare_item(
    vault: &Vault,
    ledger: &mut RekeyLedger,
    t: ItemType,
    id: &str,
    server: &[(Field, &str)],
) -> Result<ItemJob> {
    prepare_item_impl(vault, ledger, t, id, server, None, &[])
}

/// [`prepare_item`] with a fixed new item key and nonces (test vectors only).
#[cfg(feature = "test-vectors")]
pub fn prepare_item_with(
    vault: &Vault,
    ledger: &mut RekeyLedger,
    t: ItemType,
    id: &str,
    server: &[(Field, &str)],
    new_ik: Option<[u8; KEY_LEN]>,
    nonces: &[FieldNonces],
) -> Result<ItemJob> {
    prepare_item_impl(vault, ledger, t, id, server, new_ik, nonces)
}

fn prepare_item_impl(
    vault: &Vault,
    ledger: &mut RekeyLedger,
    t: ItemType,
    id: &str,
    server: &[(Field, &str)],
    new_ik: Option<[u8; KEY_LEN]>,
    nonces: &[FieldNonces],
) -> Result<ItemJob> {
    let j = job(ledger, t, id)?;
    if j.state != ItemState::Pending {
        return fail(
            ErrorCode::InvalidArgument,
            format!("{}:{} is already {}", t.as_str(), j.id, j.state.as_str()),
        );
    }
    let r = rekey_item_impl(vault, t, id, server, new_ik, nonces)?;
    let old_fp = item_key_fingerprint(&r.old_ik[..]);
    j.state = ItemState::Sealed;
    j.key_sources.push(owned(server));
    j.new_envelopes = Some(r.envelopes);
    if !j.old_ik_fps.contains(&old_fp) {
        j.old_ik_fps.push(old_fp);
    }
    j.new_ik_fp = Some(item_key_fingerprint(&r.new_ik[..]));
    for b in &mut j.blobs {
        b.state = BlobState::Pending;
    }
    Ok(j.clone())
}

/// `verify_rekey_complete` flagged a finished item: back to `pending`, its last new key joins
/// the retired list and its last new fields become a key source.
pub fn reopen_item(ledger: &mut RekeyLedger, t: ItemType, id: &str) -> Result<ItemJob> {
    let j = job(ledger, t, id)?;
    if let Some(fp) = j.new_ik_fp.clone() {
        if !j.old_ik_fps.contains(&fp) {
            j.old_ik_fps.push(fp);
        }
    }
    if let Some(e) = j.new_envelopes.clone() {
        j.key_sources.push(e);
    }
    j.state = ItemState::Pending;
    Ok(j.clone())
}

/// Step 3b: the server accepted `new_envelopes`.
pub fn on_fields_pushed(ledger: &mut RekeyLedger, t: ItemType, id: &str) -> Result<ItemJob> {
    let j = job(ledger, t, id)?;
    if j.state != ItemState::Sealed {
        return fail(
            ErrorCode::InvalidArgument,
            format!("{}:{} is {}, not sealed", t.as_str(), j.id, j.state.as_str()),
        );
    }
    j.state = ItemState::Pushed;
    Ok(j.clone())
}

/// Step 3b, conflict or resume: the server row isn't what was pushed. If it already carries the
/// job's new item key, the item is `pushed`. Otherwise its text is sealed with the SAME new key
/// (never a third one). Persist, then push `new_envelopes` again.
pub fn on_fields_conflict(
    vault: &Vault,
    ledger: &mut RekeyLedger,
    t: ItemType,
    id: &str,
    server: &[(Field, &str)],
) -> Result<ItemJob> {
    on_fields_conflict_impl(vault, ledger, t, id, server, &[])
}

/// [`on_fields_conflict`] with fixed nonces (test vectors only).
#[cfg(feature = "test-vectors")]
pub fn on_fields_conflict_with(
    vault: &Vault,
    ledger: &mut RekeyLedger,
    t: ItemType,
    id: &str,
    server: &[(Field, &str)],
    nonces: &[FieldNonces],
) -> Result<ItemJob> {
    on_fields_conflict_impl(vault, ledger, t, id, server, nonces)
}

fn on_fields_conflict_impl(
    vault: &Vault,
    ledger: &mut RekeyLedger,
    t: ItemType,
    id: &str,
    server: &[(Field, &str)],
    nonces: &[FieldNonces],
) -> Result<ItemJob> {
    let j = job(ledger, t, id)?;
    if j.state != ItemState::Sealed && j.state != ItemState::Pushed {
        return fail(ErrorCode::InvalidArgument, format!("{}:{} is {}", t.as_str(), j.id, j.state.as_str()));
    }
    let (fp, _, _) = fp_of(vault, t, id, server)?;
    if Some(&fp) == j.new_ik_fp.as_ref() {
        j.state = ItemState::Pushed;
        j.new_envelopes = Some(owned(server));
        return Ok(j.clone());
    }
    let new_ik = job_new_ik(vault, j)?;
    let mut merged = j.new_envelopes.clone().unwrap_or_default();
    for &(field, env) in server {
        let plaintext = zeroize::Zeroizing::new(open_field(vault, t, id, field, env)?.plaintext);
        let sealed =
            seal_field_impl(vault, t, id, field, &plaintext, &new_ik[..], &nonce_opts(nonces, field))?;
        match merged.iter_mut().find(|(f, _)| *f == field) {
            Some(slot) => slot.1 = sealed,
            None => merged.push((field, sealed)),
        }
    }
    // a field the server row didn't carry keeps its re-keyed value
    j.new_envelopes = Some(merged);
    j.state = ItemState::Sealed;
    Ok(j.clone())
}

fn blob_job<'a>(j: &'a mut ItemJob, r: &BlobRef) -> Result<&'a mut BlobJob> {
    let want = canonical_id(&r.blob_id)?;
    match j.blobs.iter_mut().find(|b| {
        b.blob_ref.kind == r.kind && canonical_id(&b.blob_ref.blob_id).ok().as_deref() == Some(&want)
    }) {
        Some(b) => Ok(b),
        None => fail(ErrorCode::InvalidArgument, "blob not in the ledger"),
    }
}

/// Step 4, only once the item is `pushed`. `server_bytes` is the blob as the server holds it.
/// Returns the bytes to upload, or `None` when the server already has it under the new key. The
/// upload MUST NOT overwrite the old ciphertext; that goes only after [`confirm_blob`].
pub fn blob_step(
    vault: &Vault,
    ledger: &mut RekeyLedger,
    t: ItemType,
    id: &str,
    r: &BlobRef,
    server_bytes: &[u8],
) -> Result<Option<Vec<u8>>> {
    blob_step_impl(vault, ledger, t, id, r, server_bytes, None)
}

/// [`blob_step`] with a fixed salt (test vectors only).
#[cfg(feature = "test-vectors")]
pub fn blob_step_with_salt(
    vault: &Vault,
    ledger: &mut RekeyLedger,
    t: ItemType,
    id: &str,
    r: &BlobRef,
    server_bytes: &[u8],
    salt: [u8; 32],
) -> Result<Option<Vec<u8>>> {
    blob_step_impl(vault, ledger, t, id, r, server_bytes, Some(salt))
}

fn blob_step_impl(
    vault: &Vault,
    ledger: &mut RekeyLedger,
    t: ItemType,
    id: &str,
    r: &BlobRef,
    server_bytes: &[u8],
    salt: Option<[u8; 32]>,
) -> Result<Option<Vec<u8>>> {
    let j = job(ledger, t, id)?;
    if j.state != ItemState::Pushed {
        return fail(
            ErrorCode::InvalidArgument,
            format!(
                "{}:{}: push the re-keyed fields before its blobs (state {})",
                t.as_str(),
                j.id,
                j.state.as_str()
            ),
        );
    }
    blob_job(j, r)?;
    let new_ik = job_new_ik(vault, j)?;
    if decrypt_blob(&new_ik[..], r, server_bytes).is_ok() {
        blob_job(j, r)?.state = BlobState::Uploaded;
        return Ok(None);
    }
    for src in j.key_sources.clone().iter().rev() {
        let old_ik = first_ik(vault, t, id, src)?;
        let Ok(plain) = decrypt_blob(&old_ik[..], r, server_bytes) else { continue };
        let plain = zeroize::Zeroizing::new(plain);
        let out = encrypt_blob_impl(vault, &new_ik[..], r, &plain, salt)?;
        blob_job(j, r)?.state = BlobState::Uploaded;
        return Ok(Some(out));
    }
    fail(
        ErrorCode::DecryptFailed,
        format!("{}:{}: the blob opens under none of the item's known keys", t.as_str(), j.id),
    )
}

/// Step 4, confirmation: `stored_bytes` read back from the server open under the new key.
pub fn confirm_blob(
    vault: &Vault,
    ledger: &mut RekeyLedger,
    t: ItemType,
    id: &str,
    r: &BlobRef,
    stored_bytes: &[u8],
) -> Result<ItemJob> {
    let j = job(ledger, t, id)?;
    blob_job(j, r)?;
    decrypt_blob(&job_new_ik(vault, j)?[..], r, stored_bytes)?;
    blob_job(j, r)?.state = BlobState::Confirmed;
    if j.state == ItemState::Pushed && j.blobs.iter().all(|b| b.state == BlobState::Confirmed) {
        j.state = ItemState::Done;
    }
    Ok(j.clone())
}

/// The old ciphertext of this blob may be deleted (its re-keyed copy is confirmed).
pub fn old_blob_deletable(ledger: &mut RekeyLedger, t: ItemType, id: &str, r: &BlobRef) -> Result<bool> {
    let j = job(ledger, t, id)?;
    Ok(blob_job(j, r)?.state == BlobState::Confirmed)
}

/// An item with no blobs is done as soon as its fields are pushed.
pub fn finish_item(ledger: &mut RekeyLedger, t: ItemType, id: &str) -> Result<ItemJob> {
    let j = job(ledger, t, id)?;
    if j.state == ItemState::Pushed && j.blobs.iter().all(|b| b.state == BlobState::Confirmed) {
        j.state = ItemState::Done;
    }
    Ok(j.clone())
}

/// A blob the snapshot didn't list (found by `verify_rekey_complete`, e.g. a page added
/// meanwhile): track it, and send a finished item back to `pushed` so the blob goes through
/// [`blob_step`] and [`confirm_blob`] like the others.
pub fn track_blob(ledger: &mut RekeyLedger, t: ItemType, id: &str, r: &BlobRef) -> Result<ItemJob> {
    let j = job(ledger, t, id)?;
    match blob_job(j, r) {
        Ok(b) => b.state = BlobState::Pending,
        Err(_) => j.blobs.push(BlobJob { blob_ref: r.clone(), state: BlobState::Pending }),
    }
    if j.state == ItemState::Done {
        j.state = ItemState::Pushed;
    }
    Ok(j.clone())
}

/// The row no longer exists on the server at all (hard-deleted / purged). A trashed item still
/// exists and is re-keyed like any other; it must never be marked gone.
pub fn mark_gone(ledger: &mut RekeyLedger, t: ItemType, id: &str) -> Result<ItemJob> {
    let j = job(ledger, t, id)?;
    j.state = ItemState::Gone;
    Ok(j.clone())
}

/// One blob as the server lists it: its first `blob_key_check_length(length)` bytes and its length.
#[derive(Clone, Debug)]
pub struct ServerBlob<'a> {
    pub blob_ref: BlobRef,
    pub head: &'a [u8],
    pub length: u64,
}

/// One item of a full pull (trash included), for [`verify_rekey_complete`].
#[derive(Clone, Debug)]
pub struct ServerItem<'a> {
    pub item_type: ItemType,
    pub id: &'a str,
    pub envelopes: Vec<(Field, &'a str)>,
    pub blobs: Vec<ServerBlob<'a>>,
}

/// Step 5's check (§5.7.4) over a FULL fresh pull, trash included: about item keys, not kids.
/// Every ledger item must be done (or gone) and open to exactly the new key the ledger recorded;
/// every blob the server lists must open under its item's key (§7.4); items the snapshot didn't
/// have must not use a retired kid or an old item key.
pub fn verify_rekey_complete(
    vault: &Vault,
    ledger: &RekeyLedger,
    server_items: &[ServerItem<'_>],
) -> RekeyCompletion {
    let mut problems = vec![];
    // §5.7.4 fail closed: an empty snapshot proves nothing (a server can withhold everything)
    // unless the device declared the vault empty at begin; a declared-empty vault must pull empty.
    if ledger.items.is_empty() && !ledger.declared_empty {
        problems.push("empty snapshot: the vault was not declared empty at begin_rekey".to_owned());
    }
    if ledger.declared_empty && !server_items.is_empty() {
        problems.push(format!(
            "declared empty, but the pull has {} item(s): start the re-key again with a real snapshot",
            server_items.len()
        ));
    }
    let old_fps: BTreeSet<&String> = ledger.items.values().flat_map(|j| j.old_ik_fps.iter()).collect();
    let mut seen = BTreeSet::new();
    for it in server_items {
        let k = match key(it.item_type, it.id) {
            Ok(k) => k,
            Err(e) => {
                problems.push(format!("{}:{}: {e}", it.item_type.as_str(), it.id));
                continue;
            }
        };
        seen.insert(k.clone());
        let (fp, ik, kids) = match fp_of(vault, it.item_type, it.id, &it.envelopes) {
            Ok(x) => x,
            Err(e) => {
                problems.push(format!("{k}: {e}"));
                continue;
            }
        };
        if kids.iter().any(|kid| ledger.retired_kids.contains(kid) || vault.is_retired(*kid)) {
            problems.push(format!("{k}: still under a retired kid"));
        }
        match ledger.items.get(&k) {
            Some(j) if j.state != ItemState::Done => problems.push(format!("{k}: {}", j.state.as_str())),
            Some(j) if Some(&fp) != j.new_ik_fp.as_ref() => {
                problems.push(format!("{k}: item key is not the one the re-key wrote"))
            }
            Some(_) => {}
            None if old_fps.contains(&fp) => problems.push(format!("{k}: uses an old item key")),
            None => {}
        }
        for b in &it.blobs {
            if let Err(e) = check_blob_key(&ik[..], &b.blob_ref, b.head, b.length) {
                let bid = canonical_id(&b.blob_ref.blob_id).unwrap_or_else(|_| b.blob_ref.blob_id.clone());
                problems.push(format!(
                    "{k}: blob {}/{bid} does not open under the item's key ({e})",
                    b.blob_ref.kind.as_str()
                ));
            }
        }
    }
    for (k, j) in &ledger.items {
        if !seen.contains(k) && j.state != ItemState::Gone {
            problems.push(format!("{k}: missing from the pull"));
        }
    }
    RekeyCompletion::from_verification(ledger.rekey_kid, problems)
}

// --- JSON (the TypeScript ledger's shape) ------------------------------------------------

fn envelopes_json(e: &[(Field, String)]) -> Value {
    Value::Object(e.iter().map(|(f, s)| (f.as_str().to_owned(), Value::String(s.clone()))).collect())
}

fn bad_ledger<T>(what: &str) -> Result<T> {
    Err(CryptoError::new(ErrorCode::Malformed, format!("ledger: {what}")))
}

fn envelopes_from(v: &Value) -> Result<Envelopes> {
    let Some(o) = v.as_object() else { return bad_ledger("envelopes") };
    o.iter()
        .map(|(f, s)| match s.as_str() {
            Some(s) => Ok((Field::parse(f)?, s.to_owned())),
            None => bad_ledger("envelope"),
        })
        .collect()
}

fn str_of<'a>(v: &'a Value, k: &str) -> Result<&'a str> {
    match v.get(k).and_then(Value::as_str) {
        Some(s) => Ok(s),
        None => bad_ledger(k),
    }
}

impl RekeyLedger {
    /// `{format: 1, rekeyKid, retiredKids, items: {"<type>:<id>": {type, id, state, keySources,
    /// newEnvelopes?, oldIkFps, newIkFp?, blobs: [{ref: {type, itemId, blobId, kind}, state}]}}}`.
    pub fn to_json(&self) -> Value {
        let mut items = Map::new();
        for (k, j) in &self.items {
            let mut o = Map::new();
            o.insert("type".into(), json!(j.item_type.as_str()));
            o.insert("id".into(), json!(j.id));
            o.insert("state".into(), json!(j.state.as_str()));
            o.insert(
                "keySources".into(),
                Value::Array(j.key_sources.iter().map(|e| envelopes_json(e)).collect()),
            );
            if let Some(e) = &j.new_envelopes {
                o.insert("newEnvelopes".into(), envelopes_json(e));
            }
            o.insert("oldIkFps".into(), json!(j.old_ik_fps));
            if let Some(fp) = &j.new_ik_fp {
                o.insert("newIkFp".into(), json!(fp));
            }
            let blobs: Vec<Value> = j
                .blobs
                .iter()
                .map(|b| {
                    json!({
                        "ref": {
                            "type": b.blob_ref.item_type.as_str(),
                            "itemId": b.blob_ref.item_id,
                            "blobId": b.blob_ref.blob_id,
                            "kind": b.blob_ref.kind.as_str(),
                        },
                        "state": b.state.as_str(),
                    })
                })
                .collect();
            o.insert("blobs".into(), Value::Array(blobs));
            items.insert(k.clone(), Value::Object(o));
        }
        json!({
            "format": 1,
            "rekeyKid": self.rekey_kid,
            "retiredKids": self.retired_kids,
            "declaredEmpty": self.declared_empty,
            "items": items,
        })
    }

    /// Reads a persisted ledger as JSON text (any port's), strictly (§1, §5.7.3): a duplicate
    /// member or a bad shape is `malformed`; an integer `format` other than 1 is
    /// `unsupported_version`.
    pub fn parse(text: &str) -> Result<RekeyLedger> {
        RekeyLedger::from_json(&crate::json::parse_strict_json(text, ErrorCode::Malformed)?)
    }

    /// [`RekeyLedger::parse`] for an already-parsed value. Crate-private: a duplicate member is no
    /// longer visible in a `Value`, so callers go through `parse`.
    pub(crate) fn from_json(v: &Value) -> Result<RekeyLedger> {
        // every inner failure (an unknown type, field or kind included) is `malformed` here
        RekeyLedger::from_json_inner(v).map_err(|e| match e.code() {
            ErrorCode::UnsupportedVersion | ErrorCode::Malformed => e,
            _ => CryptoError::new(ErrorCode::Malformed, format!("ledger: {}", e.message())),
        })
    }

    fn from_json_inner(v: &Value) -> Result<RekeyLedger> {
        let Some(o) = v.as_object() else { return bad_ledger("not an object") };
        match o.get("format") {
            Some(f) if f.as_u64() == Some(1) => {}
            Some(f) if f.is_i64() || f.is_u64() => {
                return fail(ErrorCode::UnsupportedVersion, "ledger format")
            }
            _ => return bad_ledger("format"),
        }
        let kid = |x: &Value| x.as_u64().filter(|k| (1..=65535).contains(k)).map(|k| k as u16);
        let Some(rekey_kid) = v.get("rekeyKid").and_then(kid) else { return bad_ledger("rekeyKid") };
        let Some(retired) = v.get("retiredKids").and_then(Value::as_array) else {
            return bad_ledger("retiredKids");
        };
        let retired_kids = retired
            .iter()
            .map(|k| kid(k).map_or_else(|| bad_ledger("retiredKids"), Ok))
            .collect::<Result<Vec<_>>>()?;
        let Some(declared_empty) = v.get("declaredEmpty").and_then(Value::as_bool) else {
            return bad_ledger("declaredEmpty");
        };
        let Some(items_v) = v.get("items").and_then(Value::as_object) else { return bad_ledger("items") };
        if declared_empty && !items_v.is_empty() {
            return bad_ledger("a declared-empty ledger has items");
        }
        let mut items = BTreeMap::new();
        for (k, j) in items_v {
            let item_type = ItemType::parse(str_of(j, "type")?)?;
            if *k != format!("{}:{}", str_of(j, "type")?, str_of(j, "id")?) {
                return bad_ledger("item key is not type:id");
            }
            let key_sources = match j.get("keySources").and_then(Value::as_array) {
                Some(a) => a.iter().map(envelopes_from).collect::<Result<Vec<_>>>()?,
                None => return bad_ledger("keySources"),
            };
            let new_envelopes = j.get("newEnvelopes").map(envelopes_from).transpose()?;
            let old_ik_fps = match j.get("oldIkFps").and_then(Value::as_array) {
                Some(a) => a
                    .iter()
                    .map(|s| s.as_str().map(str::to_owned).map_or_else(|| bad_ledger("oldIkFps"), Ok))
                    .collect::<Result<Vec<_>>>()?,
                None => return bad_ledger("oldIkFps"),
            };
            let new_ik_fp = match j.get("newIkFp") {
                None => None,
                Some(Value::String(s)) => Some(s.clone()),
                Some(_) => return bad_ledger("newIkFp"),
            };
            let blobs = match j.get("blobs").and_then(Value::as_array) {
                Some(a) => a
                    .iter()
                    .map(|b| {
                        let r = b
                            .get("ref")
                            .ok_or_else(|| CryptoError::new(ErrorCode::Malformed, "ledger: blob ref"))?;
                        Ok(BlobJob {
                            blob_ref: BlobRef::new(
                                ItemType::parse(str_of(r, "type")?)?,
                                str_of(r, "itemId")?,
                                str_of(r, "blobId")?,
                                BlobKind::parse(str_of(r, "kind")?)?,
                            ),
                            state: BlobState::parse(str_of(b, "state")?)?,
                        })
                    })
                    .collect::<Result<Vec<_>>>()?,
                None => return bad_ledger("blobs"),
            };
            items.insert(
                k.clone(),
                ItemJob {
                    item_type,
                    id: canonical_id(str_of(j, "id")?)?,
                    state: ItemState::parse(str_of(j, "state")?)?,
                    key_sources,
                    new_envelopes,
                    old_ik_fps,
                    new_ik_fp,
                    blobs,
                },
            );
        }
        Ok(RekeyLedger { rekey_kid, retired_kids, declared_empty, items })
    }
}
