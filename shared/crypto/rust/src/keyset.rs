//! The keyset (SPEC.md §5): the only key material the server stores.
//!
//! Format 1 keeps each unlock method's parameters under `unlock.<method>` and
//! each vault key's wrapped copies under `wrapped.<method>`. Version 1 defines
//! one method, `2skd`. Readers ignore unknown methods and fields; writers refuse
//! a keyset carrying an unlock method or wrap they don't implement
//! (`unknown_unlock_method`) and carry unknown top-level fields over unchanged.
use std::borrow::Cow;
use std::collections::{BTreeMap, BTreeSet};
use std::fmt;
use std::sync::Mutex;

use serde_json::{json, Map, Value};
use zeroize::Zeroizing;

use crate::bytes::{from_base64, to_base64};
use crate::error::{fail, CryptoError, ErrorCode, Result};
use crate::json::parse_strict_json;
use crate::kdf::{
    derive_auk, KDF_ALG, KDF_SALT_LEN, PBKDF2_ITERATIONS, PBKDF2_MAX_ITERATIONS, PBKDF2_MIN_ITERATIONS,
};
use crate::primitives::{open, random_array, seal, KEY_LEN, NONCE_LEN, TAG_LEN};
use crate::secret_key::{is_account_id, SecretKey};
use crate::vectors::VectorInputs;

pub const KEYSET_FORMAT: u64 = 1;
pub const METHOD_2SKD: &str = "2skd";
pub const MAX_KID: u32 = 0xffff;
pub const WRAPPED_LEN: usize = NONCE_LEN + KEY_LEN + TAG_LEN; // 60

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum KeysetState {
    Plaintext,
    Migrating,
    Encrypted,
}

impl KeysetState {
    pub fn as_str(self) -> &'static str {
        match self {
            KeysetState::Plaintext => "plaintext",
            KeysetState::Migrating => "migrating",
            KeysetState::Encrypted => "encrypted",
        }
    }
    pub fn parse(s: &str) -> Option<KeysetState> {
        match s {
            "plaintext" => Some(KeysetState::Plaintext),
            "migrating" => Some(KeysetState::Migrating),
            "encrypted" => Some(KeysetState::Encrypted),
            _ => None,
        }
    }
}

/// One validated `vaultKeys[]` entry.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct VaultKeyEntry {
    pub kid: u16,
    pub created_at: String,
    pub retired: bool,
    /// base64-decoded `wrapped.2skd` (nonce‖ct‖tag of the 32-byte vault key). Not secret.
    pub wrapped_2skd: [u8; WRAPPED_LEN],
}

/// A keyset that passed SPEC.md §5.3. [`Keyset::json`] is the exact JSON object it came from
/// (or that a writer produced), unknown fields included.
#[derive(Clone, Debug, PartialEq)]
pub struct Keyset {
    json: Value,
    pub account_id: String,
    pub iterations: u32,
    pub salt: [u8; KDF_SALT_LEN],
    pub vault_keys: Vec<VaultKeyEntry>,
    pub active_kid: u16,
    pub state: KeysetState,
    pub min_client: u64,
    pub revision: u64,
}

impl Keyset {
    /// The keyset JSON (what goes to `PUT /api/keyset`).
    pub fn json(&self) -> &Value {
        &self.json
    }
    pub fn to_json_string(&self) -> String {
        self.json.to_string()
    }
    pub fn retired_kids(&self) -> Vec<u16> {
        self.vault_keys.iter().filter(|e| e.retired).map(|e| e.kid).collect()
    }
}

fn bad<T>(what: &'static str) -> Result<T> {
    fail(ErrorCode::BadKeyset, what)
}

/// A JSON integer (no fraction or exponent form that the parser stored as a float).
fn int_of(v: Option<&Value>) -> Option<i128> {
    let v = v?;
    v.as_i64().map(i128::from).or_else(|| v.as_u64().map(i128::from))
}

fn kid_of(v: Option<&Value>) -> Option<u16> {
    int_of(v).filter(|k| (1..=MAX_KID as i128).contains(k)).map(|k| k as u16)
}

fn b64_len<const N: usize>(v: Option<&Value>, what: &'static str) -> Result<[u8; N]> {
    let Some(Value::String(s)) = v else { return bad(what) };
    let b = from_base64(s, ErrorCode::BadKeyset)?;
    b.try_into().or_else(|_| bad(what))
}

/// Keyset JSON as the writers and `unlock_keyset` accept it: wire text (`str` / `String`) or bytes
/// (`[u8]` / `Vec<u8>`), always parsed strictly so a duplicate member is `bad_keyset` (§1), or a
/// `Keyset` (which only exists after that parse). A pre-parsed `serde_json::Value` is deliberately
/// not accepted: serde_json has already collapsed any duplicate member by then.
pub trait KeysetJson {
    fn keyset_value(&self) -> Result<Cow<'_, Value>>;
}

impl KeysetJson for [u8] {
    fn keyset_value(&self) -> Result<Cow<'_, Value>> {
        match std::str::from_utf8(self) {
            Ok(s) => s.keyset_value(),
            Err(_) => bad("keyset is not UTF-8"),
        }
    }
}

impl KeysetJson for Vec<u8> {
    fn keyset_value(&self) -> Result<Cow<'_, Value>> {
        self.as_slice().keyset_value()
    }
}

impl KeysetJson for str {
    fn keyset_value(&self) -> Result<Cow<'_, Value>> {
        Ok(Cow::Owned(parse_strict_json(self, ErrorCode::BadKeyset)?))
    }
}

impl KeysetJson for String {
    fn keyset_value(&self) -> Result<Cow<'_, Value>> {
        self.as_str().keyset_value()
    }
}

impl KeysetJson for Keyset {
    fn keyset_value(&self) -> Result<Cow<'_, Value>> {
        Ok(Cow::Borrowed(&self.json))
    }
}

/// Validate keyset JSON text or bytes (strictly parsed) or re-validate a `Keyset`. Checks run in the
/// order SPEC.md §5.3 lists, which decides the error.
pub fn parse_keyset(json: &(impl KeysetJson + ?Sized)) -> Result<Keyset> {
    let v = json.keyset_value()?;
    parse_keyset_value(&v)
}

fn parse_keyset_value(json: &Value) -> Result<Keyset> {
    let Value::Object(o) = json else { return bad("not an object") };
    // 1. format
    let Some(format) = int_of(o.get("format")) else { return bad("format") };
    if format != KEYSET_FORMAT as i128 {
        return fail(ErrorCode::UnsupportedVersion, format!("keyset format {format}"));
    }
    // 2. accountId
    let account_id = match o.get("accountId") {
        Some(Value::String(s)) if is_account_id(s) => s.clone(),
        _ => return bad("accountId"),
    };
    // 3. unlock.2skd.kdf, alg
    let kdf = match o.get("unlock") {
        Some(Value::Object(u)) => match u.get(METHOD_2SKD) {
            Some(Value::Object(m)) => match m.get("kdf") {
                Some(Value::Object(k)) => k,
                _ => return bad("unlock.2skd.kdf"),
            },
            _ => return bad("unlock.2skd.kdf"),
        },
        _ => return bad("unlock.2skd.kdf"),
    };
    let alg = match kdf.get("alg") {
        Some(Value::String(a)) => a,
        _ => return bad("kdf.alg"),
    };
    if alg != KDF_ALG {
        return fail(ErrorCode::UnsupportedKdf, alg.clone());
    }
    // 4. iterations
    let iterations = match int_of(kdf.get("iterations")) {
        Some(i) if (PBKDF2_MIN_ITERATIONS as i128..=PBKDF2_MAX_ITERATIONS as i128).contains(&i) => i as u32,
        _ => return bad("kdf.iterations out of range"),
    };
    // 5. salt
    let salt = b64_len::<KDF_SALT_LEN>(kdf.get("salt"), "kdf.salt")?;
    // 6. vaultKeys
    let entries = match o.get("vaultKeys") {
        Some(Value::Array(a)) if !a.is_empty() => a,
        _ => return bad("vaultKeys"),
    };
    let mut seen = BTreeSet::new();
    let mut vault_keys = Vec::with_capacity(entries.len());
    for e in entries {
        let Value::Object(e) = e else { return bad("vaultKeys[].kid") };
        let kid = match kid_of(e.get("kid")) {
            Some(k) if !seen.contains(&k) => k,
            _ => return bad("vaultKeys[].kid"),
        };
        seen.insert(kid);
        let created_at = match e.get("createdAt") {
            Some(Value::String(s)) => s.clone(),
            _ => return bad("vaultKeys[].createdAt"),
        };
        let retired = match e.get("retired") {
            None => false,
            Some(Value::Bool(b)) => *b,
            Some(_) => return bad("vaultKeys[].retired"),
        };
        let wrapped = match e.get("wrapped") {
            Some(Value::Object(w)) => w,
            _ => return bad("vaultKeys[].wrapped"),
        };
        let wrapped_2skd = b64_len::<WRAPPED_LEN>(wrapped.get(METHOD_2SKD), "vaultKeys[].wrapped.2skd")?;
        vault_keys.push(VaultKeyEntry { kid, created_at, retired, wrapped_2skd });
    }
    // 7. activeKid
    let active_kid = match kid_of(o.get("activeKid")) {
        Some(k) if vault_keys.iter().any(|e| e.kid == k && !e.retired) => k,
        _ => return bad("activeKid"),
    };
    // 8. state, minClient, revision
    let state = match o.get("state") {
        Some(Value::String(s)) => match KeysetState::parse(s) {
            Some(st) => st,
            None => return bad("state"),
        },
        _ => return bad("state"),
    };
    let min_client = match int_of(o.get("minClient")) {
        Some(m) if m >= 1 && m <= u64::MAX as i128 => m as u64,
        _ => return bad("minClient"),
    };
    let revision = match int_of(o.get("revision")) {
        Some(r) if r >= 0 && r <= u64::MAX as i128 => r as u64,
        _ => return bad("revision"),
    };
    Ok(Keyset {
        json: json.clone(),
        account_id,
        iterations,
        salt,
        vault_keys,
        active_kid,
        state,
        min_client,
        revision,
    })
}

/// Parse keyset JSON text; a syntax error is `bad_keyset`.
/// Parse keyset JSON text strictly (§1): a syntax error or a duplicate member is `bad_keyset`.
/// Use this for anything that came off the wire; a duplicate is invisible once text is a `Value`.
pub fn parse_keyset_str(text: &str) -> Result<Keyset> {
    parse_keyset(text)
}

/// AAD of a vault-key wrap: `raven keyset v1|<method>|<accountId>|<kid>`.
pub fn keyset_aad(method: &str, account_id: &str, kid: u16) -> Vec<u8> {
    format!("raven keyset v1|{method}|{account_id}|{kid}").into_bytes()
}

// --- Vault ----------------------------------------------------------------------

/// Unlocked vault keys by kid. `Debug` never prints key bytes; the keys are wiped on drop.
///
/// The vault also remembers retired item keys by fingerprint (SPEC.md §5.7.1): every item key
/// opened from an envelope under a retired kid, and every key `rekey_item` replaced. Sealing
/// with one gives `retired_item_key`.
pub struct Vault {
    account_id: String,
    active_kid: u16,
    keys: BTreeMap<u16, Zeroizing<[u8; KEY_LEN]>>,
    retired: BTreeSet<u16>,
    retired_item_keys: Mutex<BTreeSet<String>>,
}

impl Clone for Vault {
    fn clone(&self) -> Vault {
        Vault {
            account_id: self.account_id.clone(),
            active_kid: self.active_kid,
            keys: self.keys.clone(),
            retired: self.retired.clone(),
            retired_item_keys: Mutex::new(self.retired_item_keys()),
        }
    }
}

impl fmt::Debug for Vault {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        f.debug_struct("Vault")
            .field("account_id", &self.account_id)
            .field("active_kid", &self.active_kid)
            .field("kids", &self.kids())
            .field("retired", &self.retired)
            .field("keys", &"[redacted]")
            .finish()
    }
}

impl Vault {
    /// Rebuild a vault from raw vault keys (e.g. read back from the Keychain, plan D4).
    pub fn from_raw_keys(
        account_id: &str,
        active_kid: u16,
        raw: impl IntoIterator<Item = (u16, [u8; KEY_LEN])>,
        retired: impl IntoIterator<Item = u16>,
    ) -> Result<Vault> {
        let mut keys = BTreeMap::new();
        for (kid, k) in raw {
            if kid == 0 {
                return fail(ErrorCode::InvalidArgument, "kid");
            }
            keys.insert(kid, Zeroizing::new(k));
        }
        let retired: BTreeSet<u16> = retired.into_iter().collect();
        if !keys.contains_key(&active_kid) {
            return fail(ErrorCode::InvalidArgument, "active kid missing");
        }
        if retired.contains(&active_kid) {
            return fail(ErrorCode::InvalidArgument, "the active kid cannot be retired");
        }
        Ok(Vault {
            account_id: account_id.to_owned(),
            active_kid,
            keys,
            retired,
            retired_item_keys: Mutex::new(BTreeSet::new()),
        })
    }
    pub fn account_id(&self) -> &str {
        &self.account_id
    }
    pub fn active_kid(&self) -> u16 {
        self.active_kid
    }
    pub fn kids(&self) -> Vec<u16> {
        self.keys.keys().copied().collect()
    }
    pub fn is_retired(&self, kid: u16) -> bool {
        self.retired.contains(&kid)
    }
    pub fn retired_kids(&self) -> Vec<u16> {
        self.retired.iter().copied().collect()
    }
    /// §5.7.1: an item key (by `item_key_fingerprint`) that must never seal again. The re-keying
    /// device persists these in its ledger and `restore_ledger` reloads them.
    pub fn mark_retired_item_key(&self, fingerprint: &str) {
        self.retired_item_keys.lock().unwrap_or_else(|e| e.into_inner()).insert(fingerprint.to_owned());
    }
    pub fn is_retired_item_key(&self, fingerprint: &str) -> bool {
        self.retired_item_keys.lock().unwrap_or_else(|e| e.into_inner()).contains(fingerprint)
    }
    /// Every retired item-key fingerprint this vault knows.
    pub fn retired_item_keys(&self) -> BTreeSet<String> {
        self.retired_item_keys.lock().unwrap_or_else(|e| e.into_inner()).clone()
    }
    /// The raw key of `kid`, for the Keychain (D4). `unknown_kid` if absent.
    pub fn key(&self, kid: u16) -> Result<&[u8; KEY_LEN]> {
        match self.keys.get(&kid) {
            Some(k) => Ok(k),
            None => fail(ErrorCode::UnknownKid, format!("kid {kid}")),
        }
    }
}

// --- §5.8 rollback protection ----------------------------------------------------

/// What a device persists about the keysets it has accepted (SPEC.md §5.8). `retired_kids` is
/// sticky: a kid once seen retired (or dropped while this device held its key) stays retired
/// whatever a later, unauthenticated keyset says. Kept sorted and without duplicates.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct KeysetProgress {
    pub highest_active_kid: u16,
    pub saw_encrypted: bool,
    pub retired_kids: Vec<u16>,
}

pub const NO_PROGRESS: KeysetProgress =
    KeysetProgress { highest_active_kid: 0, saw_encrypted: false, retired_kids: Vec::new() };

fn union(parts: &[&[u16]]) -> Vec<u16> {
    parts.iter().flat_map(|p| p.iter().copied()).collect::<BTreeSet<u16>>().into_iter().collect()
}

/// The kids a device treats as retired: the keyset's flags plus every kid it has ever seen retired.
pub fn effective_retired_kids(ks: &Keyset, seen: &KeysetProgress) -> Vec<u16> {
    union(&[&ks.retired_kids(), &seen.retired_kids])
}

fn verified_by(ks: &Keyset, vault: &Vault) -> bool {
    vault.account_id() == ks.account_id && vault.keys.contains_key(&ks.active_kid)
}

/// §5.8: vault keys a device must delete from the Keychain after accepting `ks` (pass the
/// progress AFTER [`advance_progress`]). "Held" = the vault's kids ∪ `keychain_kids` (every kid
/// the device has stored, which a password unlock's vault doesn't show): every held kid that is retired (by flag or sticky record)
/// or that the keyset no longer lists. Nothing for a keyset `vault` can't verify, so a forged
/// keyset can't wipe the Keychain.
pub fn kids_to_forget(ks: &Keyset, seen: &KeysetProgress, vault: &Vault, keychain_kids: &[u16]) -> Vec<u16> {
    if !verified_by(ks, vault) {
        return vec![];
    }
    let retired = effective_retired_kids(ks, seen);
    union(&[&vault.kids(), keychain_kids])
        .into_iter()
        .filter(|k| retired.contains(k) || !ks.vault_keys.iter().any(|e| e.kid == *k))
        .collect()
}

/// Refuse a keyset older than one this device already accepted (`keyset_rollback`).
pub fn check_keyset_progress(ks: &Keyset, seen: &KeysetProgress) -> Result<()> {
    if ks.active_kid < seen.highest_active_kid {
        return fail(
            ErrorCode::KeysetRollback,
            format!("activeKid {} < {}", ks.active_kid, seen.highest_active_kid),
        );
    }
    if seen.saw_encrypted && ks.state != KeysetState::Encrypted {
        return fail(ErrorCode::KeysetRollback, format!("state {} after encrypted", ks.state.as_str()));
    }
    if seen.retired_kids.contains(&ks.active_kid) {
        return fail(ErrorCode::KeysetRollback, format!("activeKid {} was retired", ks.active_kid));
    }
    Ok(())
}

/// The progress to persist after accepting `ks` (§5.8). Only a keyset `vault` verifies (this
/// account's vault holding the key for `ks.active_kid`) is accepted at all; any other keyset (a
/// forged `activeKid: 65535` with a junk wrap) changes nothing. A verified keyset must also pass
/// [`check_keyset_progress`] (`keyset_rollback` otherwise). Retired kids are sticky: the keyset's
/// flags plus held kids it no longer lists join `retired_kids`. Pass `keychain_kids` (every kid
/// the device has stored) so a key held only in the Keychain and dropped by `ks` still becomes a
/// sticky retired kid (re-enrolment by password, whose vault holds only the keyset's kids). A key
/// only in the Keychain never verifies a keyset: verification needs the vault.
pub fn advance_progress(
    seen: &KeysetProgress,
    ks: &Keyset,
    vault: &Vault,
    keychain_kids: &[u16],
) -> Result<KeysetProgress> {
    if !verified_by(ks, vault) {
        return Ok(seen.clone());
    }
    check_keyset_progress(ks, seen)?;
    let dropped: Vec<u16> = union(&[&vault.kids(), keychain_kids])
        .into_iter()
        .filter(|k| !ks.vault_keys.iter().any(|e| e.kid == *k))
        .collect();
    Ok(KeysetProgress {
        highest_active_kid: seen.highest_active_kid.max(ks.active_kid),
        saw_encrypted: seen.saw_encrypted || ks.state == KeysetState::Encrypted,
        retired_kids: union(&[&seen.retired_kids, &ks.retired_kids(), &dropped]),
    })
}

// --- unlock ------------------------------------------------------------------------

fn unwrap_all(ks: &Keyset, auk: &[u8; KEY_LEN], retired: Vec<u16>) -> Result<Vault> {
    let mut raw = Vec::with_capacity(ks.vault_keys.len());
    for e in &ks.vault_keys {
        let vk =
            open(auk, &e.wrapped_2skd, &keyset_aad(METHOD_2SKD, &ks.account_id, e.kid)).map_err(|err| {
                if err.code() == ErrorCode::DecryptFailed {
                    CryptoError::new(ErrorCode::UnlockFailed, "password or Secret Key is wrong")
                } else {
                    err
                }
            })?;
        let vk: [u8; KEY_LEN] = vk.as_slice().try_into().or_else(|_| bad("vault key length"))?;
        raw.push((e.kid, vk));
    }
    Vault::from_raw_keys(&ks.account_id, ks.active_kid, raw, retired)
}

/// Password + Secret Key → vault (SPEC.md §5.4). Pass the device's persisted progress (§5.8).
pub fn unlock_keyset(
    json: &(impl KeysetJson + ?Sized),
    password: &str,
    sk: &SecretKey,
    progress: &KeysetProgress,
) -> Result<Vault> {
    let ks = parse_keyset(json)?;
    unlock_parsed(&ks, password, sk, progress)
}

fn unlock_parsed(ks: &Keyset, password: &str, sk: &SecretKey, progress: &KeysetProgress) -> Result<Vault> {
    check_keyset_progress(ks, progress)?;
    if sk.account_id() != ks.account_id {
        return fail(ErrorCode::WrongAccount, "this Secret Key belongs to another account");
    }
    let auk = derive_auk(password, sk, &ks.salt, ks.iterations)?;
    unwrap_all(ks, &auk, effective_retired_kids(ks, progress))
}

// --- writers -------------------------------------------------------------------------

/// §5.5: a writer refuses a keyset that carries an unlock method (or wrap) it doesn't implement.
pub fn assert_writable(ks: &Keyset) -> Result<()> {
    let o = ks.json.as_object().expect("validated");
    if let Some(Value::Object(u)) = o.get("unlock") {
        if let Some(m) = u.keys().find(|m| *m != METHOD_2SKD) {
            return fail(ErrorCode::UnknownUnlockMethod, m.clone());
        }
    }
    for e in o["vaultKeys"].as_array().expect("validated") {
        if let Some(Value::Object(w)) = e.get("wrapped") {
            if let Some(m) = w.keys().find(|m| *m != METHOD_2SKD) {
                return fail(ErrorCode::UnknownUnlockMethod, m.clone());
            }
        }
    }
    Ok(())
}

/// A writer's result: the new keyset plus the vault it unlocks.
#[derive(Clone, Debug)]
pub struct KeysetWrite {
    pub keyset: Keyset,
    pub vault: Vault,
}

fn wrap(
    auk: &[u8; KEY_LEN],
    account_id: &str,
    kid: u16,
    vk: &[u8; KEY_LEN],
    nonce: &[u8; NONCE_LEN],
) -> Result<String> {
    Ok(to_base64(&seal(auk, nonce, vk, &keyset_aad(METHOD_2SKD, account_id, kid))?))
}

fn kdf_params(iterations: u32, salt: &[u8]) -> Value {
    json!({ METHOD_2SKD: { "kdf": { "alg": KDF_ALG, "iterations": iterations, "salt": to_base64(salt) } } })
}

fn entry_json(kid: u16, created_at: &str, retired: bool, wrapped: String) -> Value {
    let mut m = Map::new();
    m.insert("kid".into(), json!(kid));
    m.insert("createdAt".into(), json!(created_at));
    if retired {
        m.insert("retired".into(), json!(true));
    }
    m.insert("wrapped".into(), json!({ METHOD_2SKD: wrapped }));
    Value::Object(m)
}

/// The current time as `2026-11-15T00:00:00.000Z` (JavaScript's `toISOString`).
fn now_iso8601() -> String {
    let d = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).unwrap_or_default();
    let secs = d.as_secs() as i64;
    let (days, rem) = (secs.div_euclid(86_400), secs.rem_euclid(86_400));
    // civil-from-days (Howard Hinnant)
    let z = days + 719_468;
    let era = z.div_euclid(146_097);
    let doe = z - era * 146_097;
    let yoe = (doe - doe / 1460 + doe / 36_524 - doe / 146_096) / 365;
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    let mp = (5 * doy + 2) / 153;
    let day = doy - (153 * mp + 2) / 5 + 1;
    let month = if mp < 10 { mp + 3 } else { mp - 9 };
    let year = yoe + era * 400 + i64::from(month <= 2);
    format!(
        "{year:04}-{month:02}-{day:02}T{:02}:{:02}:{:02}.{:03}Z",
        rem / 3600,
        rem % 3600 / 60,
        rem % 60,
        d.subsec_millis()
    )
}

fn with_fields(ks: &Keyset, fields: &[(&str, Value)]) -> Value {
    let mut o = ks.json.as_object().expect("validated").clone();
    for (k, v) in fields {
        o.insert((*k).to_owned(), v.clone());
    }
    Value::Object(o)
}

/// First-device setup: a new kdf salt and vault key `kid 1`, 650000 iterations, the given
/// `state` (the plan's migrator uses `migrating`).
pub fn create_keyset(password: &str, sk: &SecretKey, state: KeysetState) -> Result<KeysetWrite> {
    create_keyset_impl(password, sk, state, &VectorInputs::default())
}

/// [`create_keyset`] with fixed randomness, timestamp and iterations (test vectors only).
#[cfg(feature = "test-vectors")]
pub fn create_keyset_with(
    password: &str,
    sk: &SecretKey,
    state: KeysetState,
    fixed: &VectorInputs,
) -> Result<KeysetWrite> {
    create_keyset_impl(password, sk, state, fixed)
}

fn create_keyset_impl(
    password: &str,
    sk: &SecretKey,
    state: KeysetState,
    opts: &VectorInputs,
) -> Result<KeysetWrite> {
    let salt = opts.salt.unwrap_or_else(random_array);
    let iterations = opts.iterations.unwrap_or(PBKDF2_ITERATIONS);
    let vk = Zeroizing::new(opts.vault_key.unwrap_or_else(random_array));
    let auk = derive_auk(password, sk, &salt, iterations)?;
    let created_at = opts.created_at.clone().unwrap_or_else(now_iso8601);
    let wrapped = wrap(&auk, sk.account_id(), 1, &vk, &opts.nonce.unwrap_or_else(random_array))?;
    let json = json!({
        "format": KEYSET_FORMAT,
        "accountId": sk.account_id(),
        "unlock": kdf_params(iterations, &salt),
        "vaultKeys": [entry_json(1, &created_at, false, wrapped)],
        "activeKid": 1,
        "state": state.as_str(),
        "minClient": 1,
        "revision": 0,
    });
    let keyset = parse_keyset_value(&json)?;
    let vault = Vault::from_raw_keys(sk.account_id(), 1, [(1, *vk)], [])?;
    Ok(KeysetWrite { keyset, vault })
}

/// Re-wrap every vault key of `ks` under a new AUK with a fresh salt. Returns the AUK, the
/// new `vaultKeys` entries and the new `unlock` object.
fn rewrap_all(
    ks: &Keyset,
    vault: &Vault,
    new_password: &str,
    new_sk: &SecretKey,
    opts: &VectorInputs,
    retire_all: bool,
    retired: &[u16],
) -> Result<(Zeroizing<[u8; KEY_LEN]>, Vec<Value>, Value)> {
    if new_sk.account_id() != ks.account_id {
        return fail(ErrorCode::InvalidArgument, "a new Secret Key keeps the account id");
    }
    let salt = opts.salt.unwrap_or_else(random_array);
    let iterations = PBKDF2_ITERATIONS.max(ks.iterations);
    let auk = derive_auk(new_password, new_sk, &salt, iterations)?;
    let mut entries = Vec::with_capacity(ks.vault_keys.len());
    for (i, e) in ks.vault_keys.iter().enumerate() {
        let nonce = opts.rewrap_nonces.get(i).copied().unwrap_or_else(random_array);
        let wrapped = wrap(&auk, &ks.account_id, e.kid, vault.key(e.kid)?, &nonce)?;
        // §5.5: a kid the keyset flags or the device's sticky set holds stays retired
        entries.push(entry_json(e.kid, &e.created_at, retire_all || retired.contains(&e.kid), wrapped));
    }
    Ok((auk, entries, kdf_params(iterations, &salt)))
}

/// Re-wrap every vault key under a new password and/or Secret Key (same account id) with a
/// fresh kdf salt (SPEC.md §5.5). No item changes. `progress` is the device's persisted §5.8
/// state; there is no default, so the rollback check can't be skipped by accident.
pub fn change_secrets(
    json: &(impl KeysetJson + ?Sized),
    password: &str,
    sk: &SecretKey,
    new_password: &str,
    new_sk: &SecretKey,
    progress: &KeysetProgress,
) -> Result<KeysetWrite> {
    change_secrets_impl(json, password, sk, new_password, new_sk, progress, &VectorInputs::default())
}

/// [`change_secrets`] with fixed randomness (test vectors only).
#[cfg(feature = "test-vectors")]
pub fn change_secrets_with(
    json: &(impl KeysetJson + ?Sized),
    password: &str,
    sk: &SecretKey,
    new_password: &str,
    new_sk: &SecretKey,
    progress: &KeysetProgress,
    fixed: &VectorInputs,
) -> Result<KeysetWrite> {
    change_secrets_impl(json, password, sk, new_password, new_sk, progress, fixed)
}

fn change_secrets_impl(
    json: &(impl KeysetJson + ?Sized),
    password: &str,
    sk: &SecretKey,
    new_password: &str,
    new_sk: &SecretKey,
    progress: &KeysetProgress,
    opts: &VectorInputs,
) -> Result<KeysetWrite> {
    let ks = parse_keyset(json)?;
    assert_writable(&ks)?;
    let vault = unlock_parsed(&ks, password, sk, progress)?;
    let retired = effective_retired_kids(&ks, progress);
    let (_auk, entries, unlock) = rewrap_all(&ks, &vault, new_password, new_sk, opts, false, &retired)?;
    let keyset =
        parse_keyset_value(&with_fields(&ks, &[("unlock", unlock), ("vaultKeys", Value::Array(entries))]))?;
    Ok(KeysetWrite { keyset, vault })
}

/// §5.5: kids only grow. 65535 used (any key, retired or not) → `kid_exhausted`; no wrap-around.
fn next_kid(ks: &Keyset) -> Result<u16> {
    let kid = ks.vault_keys.iter().map(|e| e.kid as u32).max().unwrap_or(0) + 1;
    if kid > MAX_KID {
        return fail(
            ErrorCode::KidExhausted,
            "kid 65535 is used: no rotation or re-key is possible on this keyset",
        );
    }
    Ok(kid as u16)
}

fn add_vault_key(
    ks: &Keyset,
    mut entries: Vec<Value>,
    unlock: Value,
    vault: &Vault,
    auk: &[u8; KEY_LEN],
    progress: &KeysetProgress,
    opts: &VectorInputs,
) -> Result<KeysetWrite> {
    let kid = next_kid(ks)?;
    // §5.5: an existing entry whose kid is in the sticky set but isn't flagged gets `retired: true`
    let sticky = effective_retired_kids(ks, progress);
    for e in entries.iter_mut() {
        let kid_of_entry = e.get("kid").and_then(Value::as_u64).map(|k| k as u16);
        if let (Some(k), Value::Object(m)) = (kid_of_entry, e) {
            if sticky.contains(&k) && m.get("retired") != Some(&Value::Bool(true)) {
                m.insert("retired".into(), Value::Bool(true));
            }
        }
    }
    let vk = Zeroizing::new(opts.vault_key.unwrap_or_else(random_array));
    let created_at = opts.created_at.clone().unwrap_or_else(now_iso8601);
    let wrapped = wrap(auk, &ks.account_id, kid, &vk, &opts.nonce.unwrap_or_else(random_array))?;
    entries.push(entry_json(kid, &created_at, false, wrapped));
    let keyset = parse_keyset_value(&with_fields(
        ks,
        &[("unlock", unlock), ("vaultKeys", Value::Array(entries)), ("activeKid", json!(kid))],
    ))?;
    let mut raw: Vec<(u16, [u8; KEY_LEN])> =
        vault.kids().into_iter().map(|k| (k, *vault.key(k).expect("own kid"))).collect();
    raw.push((kid, *vk));
    // flags ∪ the device's sticky retired kids (§5.8), like every other vault
    let retired = effective_retired_kids(&keyset, progress);
    let new_vault = Vault::from_raw_keys(&ks.account_id, kid, raw.iter().copied(), retired);
    for (_, k) in raw.iter_mut() {
        zeroize::Zeroize::zeroize(k);
    }
    Ok(KeysetWrite { keyset, vault: new_vault? })
}

/// Routine rotation (SPEC.md §5.5): add vault key `max(kid)+1` under the same AUK and make it
/// active. This does NOT revoke a device that holds an old vault key; that is §5.7.
pub fn rotate_vault_key(
    json: &(impl KeysetJson + ?Sized),
    password: &str,
    sk: &SecretKey,
    progress: &KeysetProgress,
) -> Result<KeysetWrite> {
    rotate_vault_key_impl(json, password, sk, progress, &VectorInputs::default())
}

/// [`rotate_vault_key`] with fixed randomness (test vectors only).
#[cfg(feature = "test-vectors")]
pub fn rotate_vault_key_with(
    json: &(impl KeysetJson + ?Sized),
    password: &str,
    sk: &SecretKey,
    progress: &KeysetProgress,
    fixed: &VectorInputs,
) -> Result<KeysetWrite> {
    rotate_vault_key_impl(json, password, sk, progress, fixed)
}

fn rotate_vault_key_impl(
    json: &(impl KeysetJson + ?Sized),
    password: &str,
    sk: &SecretKey,
    progress: &KeysetProgress,
    opts: &VectorInputs,
) -> Result<KeysetWrite> {
    let ks = parse_keyset(json)?;
    assert_writable(&ks)?;
    next_kid(&ks)?;
    check_keyset_progress(&ks, progress)?;
    if sk.account_id() != ks.account_id {
        return fail(ErrorCode::WrongAccount, "this Secret Key belongs to another account");
    }
    let auk = derive_auk(password, sk, &ks.salt, ks.iterations)?;
    let vault = unwrap_all(&ks, &auk, effective_retired_kids(&ks, progress))?;
    let entries = ks.json["vaultKeys"].as_array().expect("validated").clone();
    let unlock = ks.json["unlock"].clone();
    add_vault_key(&ks, entries, unlock, &vault, &auk, progress, opts)
}

/// "Lost a device", keyset step (SPEC.md §5.7): a new Secret Key (same account id) and
/// password, a fresh kdf salt, every existing vault key re-wrapped and marked `retired`, and a
/// new active vault key.
pub fn rekey_keyset(
    json: &(impl KeysetJson + ?Sized),
    password: &str,
    sk: &SecretKey,
    new_password: &str,
    new_sk: &SecretKey,
    progress: &KeysetProgress,
) -> Result<KeysetWrite> {
    rekey_keyset_impl(json, password, sk, new_password, new_sk, progress, &VectorInputs::default())
}

/// [`rekey_keyset`] with fixed randomness (test vectors only).
#[cfg(feature = "test-vectors")]
pub fn rekey_keyset_with(
    json: &(impl KeysetJson + ?Sized),
    password: &str,
    sk: &SecretKey,
    new_password: &str,
    new_sk: &SecretKey,
    progress: &KeysetProgress,
    fixed: &VectorInputs,
) -> Result<KeysetWrite> {
    rekey_keyset_impl(json, password, sk, new_password, new_sk, progress, fixed)
}

fn rekey_keyset_impl(
    json: &(impl KeysetJson + ?Sized),
    password: &str,
    sk: &SecretKey,
    new_password: &str,
    new_sk: &SecretKey,
    progress: &KeysetProgress,
    opts: &VectorInputs,
) -> Result<KeysetWrite> {
    let ks = parse_keyset(json)?;
    assert_writable(&ks)?;
    next_kid(&ks)?;
    let vault = unlock_parsed(&ks, password, sk, progress)?;
    let retired = effective_retired_kids(&ks, progress);
    let (auk, entries, unlock) = rewrap_all(&ks, &vault, new_password, new_sk, opts, true, &retired)?;
    add_vault_key(&ks, entries, unlock, &vault, &auk, progress, opts)
}

/// The report of `verify_rekey_complete` (step 5, §5.7.4) that [`drop_retired_keys`] requires.
/// Its fields are private and the only constructor is that verification, so a caller can't hand
/// `drop_retired_keys` a report it made up.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct RekeyCompletion {
    rekey_kid: u16,
    complete: bool,
    problems: Vec<String>,
}

impl RekeyCompletion {
    pub(crate) fn from_verification(rekey_kid: u16, problems: Vec<String>) -> RekeyCompletion {
        RekeyCompletion { rekey_kid, complete: problems.is_empty(), problems }
    }
    /// The `activeKid` of the re-key the report verified.
    pub fn rekey_kid(&self) -> u16 {
        self.rekey_kid
    }
    pub fn complete(&self) -> bool {
        self.complete
    }
    pub fn problems(&self) -> &[String] {
        &self.problems
    }
}

/// "Lost a device", final step (§5.7.4): remove every retired vault key (flagged or in the device's
/// sticky set). Only with a completion report for THIS re-key that found every item re-keyed to a
/// fresh item key (`rekey_incomplete` otherwise), and only for a keyset that passes §5.8.
pub fn drop_retired_keys(
    json: &(impl KeysetJson + ?Sized),
    completion: &RekeyCompletion,
    progress: &KeysetProgress,
) -> Result<Keyset> {
    let ks = parse_keyset(json)?;
    assert_writable(&ks)?;
    if !completion.complete || !completion.problems.is_empty() || completion.rekey_kid != ks.active_kid {
        let msg = if completion.problems.is_empty() {
            "completion report is for another re-key".to_owned()
        } else {
            completion.problems.iter().take(3).cloned().collect::<Vec<_>>().join("; ")
        };
        return fail(ErrorCode::RekeyIncomplete, msg);
    }
    check_keyset_progress(&ks, progress)?;
    let retired = effective_retired_kids(&ks, progress);
    let kept: Vec<Value> = ks.json["vaultKeys"]
        .as_array()
        .expect("validated")
        .iter()
        .filter(|e| !e.get("kid").and_then(Value::as_u64).is_some_and(|k| retired.contains(&(k as u16))))
        .cloned()
        .collect();
    parse_keyset_value(&with_fields(&ks, &[("vaultKeys", Value::Array(kept))]))
}
