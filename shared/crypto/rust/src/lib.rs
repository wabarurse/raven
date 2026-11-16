//! raven end-to-end encryption, format version 1. Normative spec: `shared/crypto/SPEC.md`;
//! vectors: `shared/crypto/vectors`. This is the Rust port of the TypeScript reference
//! (`shared/notesEngine/src/crypto`); both pass the same vectors byte for byte, negative
//! vectors' error codes included.
//!
//! Primitives come from ring (AES-256-GCM, HKDF-SHA256, PBKDF2-HMAC-SHA256, SHA-256, the OS
//! CSPRNG) and `subtle` (constant-time comparison). Secret-holding types redact `Debug` and
//! wipe their bytes on drop (`zeroize`). Nothing here is wired into an app yet.
#![deny(missing_debug_implementations)]

pub mod blob;
pub mod bytes;
pub mod envelope;
pub mod error;
pub mod kdf;
pub mod keyset;
pub mod password;
pub mod primitives;
pub mod rekey;
pub mod secret_key;
pub mod setup_qr;

pub use blob::{
    blob_key_check_length, check_blob_key, decrypt_blob, decrypt_stream, encrypt_blob, encrypt_stream,
    encrypted_len, is_rvb1, rekey_blob, BlobDecryptor, BlobEncryptor, BlobKind, BlobRef, StreamError,
    CHUNK_SIZE, RVB1_MAGIC,
};
pub use envelope::{
    classify_field, decode_file_meta, encode_file_meta, envelope_kid, is_envelope, item_key_fingerprint,
    new_item_key, open_field, open_item_key, read_field, rekey_item, seal_field, Field, FieldClass,
    FieldNonces, FileMeta, ItemKey, ItemType, OpenedField, OpenedItemKey, ReadField, RekeyedItem,
    SealOptions,
};
pub use error::{CryptoError, ErrorCode, Result};
pub use kdf::{derive_auk, derive_auk_parts, PBKDF2_ITERATIONS};
pub use keyset::{
    advance_progress, assert_writable, change_secrets, check_keyset_progress, create_keyset,
    drop_retired_keys, effective_retired_kids, kids_to_forget, parse_keyset, parse_keyset_str, rekey_keyset,
    rotate_vault_key, unlock_keyset, Keyset, KeysetProgress, KeysetState, KeysetWrite, RekeyCompletion,
    Vault, VaultKeyEntry, WriteOptions, NO_PROGRESS,
};
pub use password::prepare_password;
pub use rekey::{
    begin_rekey, begin_rekey_with, blob_step, confirm_blob, finish_item, mark_gone, old_blob_deletable,
    on_fields_conflict, on_fields_pushed, prepare_item, reopen_item, restore_ledger, track_blob,
    verify_rekey_complete, BlobJob, BlobState, Envelopes, ItemJob, ItemState, RekeyLedger, ServerBlob,
    ServerItem,
};
pub use secret_key::{
    format_secret_key, generate_account_id, generate_secret_key, is_account_id, parse_secret_key, SecretKey,
};
pub use setup_qr::{format_setup_qr, parse_setup_qr, SetupPayload};
