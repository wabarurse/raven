//! Fixed inputs for the test vectors (SPEC.md §10): nonces, salts, keys, timestamps and an
//! explicit kid. Production code never sets them; the library always draws fresh randomness and
//! seals under the active kid. These types and the `*_with*` functions that take them are only
//! exported with the `test-vectors` cargo feature (off by default; this crate's own tests turn it
//! on), so an app can't fix a nonce or pick a non-active kid.
use crate::envelope::Field;
use crate::kdf::KDF_SALT_LEN;
use crate::primitives::{KEY_LEN, NONCE_LEN};

/// Fixed inputs for one sealed field.
#[derive(Clone, Copy, Debug, Default)]
pub struct SealOptions {
    /// Seal under this kid instead of the active one (SPEC.md §6.1: vectors only).
    pub kid: Option<i64>,
    pub ik_nonce: Option<[u8; NONCE_LEN]>,
    pub nonce: Option<[u8; NONCE_LEN]>,
}

/// Fixed nonces for one field of a re-key.
#[derive(Clone, Copy, Debug)]
pub struct FieldNonces {
    pub field: Field,
    pub ik_nonce: [u8; NONCE_LEN],
    pub nonce: [u8; NONCE_LEN],
}

/// Fixed inputs for the keyset writers.
#[derive(Clone, Debug, Default)]
pub struct VectorInputs {
    /// `createdAt` of a new vault key (default: now).
    pub created_at: Option<String>,
    /// `create_keyset` only (default 650000).
    pub iterations: Option<u32>,
    /// The new kdf salt.
    pub salt: Option<[u8; KDF_SALT_LEN]>,
    /// The new vault key.
    pub vault_key: Option<[u8; KEY_LEN]>,
    /// The nonce wrapping the new vault key.
    pub nonce: Option<[u8; NONCE_LEN]>,
    /// The nonces re-wrapping existing vault keys, in `vaultKeys` order.
    pub rewrap_nonces: Vec<[u8; NONCE_LEN]>,
}
