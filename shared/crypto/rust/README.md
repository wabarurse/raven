# raven-crypto (Rust)

The Rust port of raven's end-to-end encryption, format version 1. Normative spec:
[`../SPEC.md`](../SPEC.md). Reference implementation: `shared/notesEngine/src/crypto` (TypeScript).
Phase E2 of `.claude/plans/2026-11-15-e2e-encryption.md`. Not wired into any app yet; the TUI
workspace and `desktop/src-tauri` will depend on it by path (E4a, E6).

- Primitives: **ring 0.17.14** (AES-256-GCM, HKDF-SHA256, PBKDF2-HMAC-SHA256, SHA-256, the OS
  CSPRNG), the version already locked in `tui/` and `desktop/src-tauri`, plus `subtle`
  (constant-time compare) and `zeroize`. NFKD: `unicode-normalization`. Nothing home-made.
- Secret types (`SecretKey`, `Vault`, `ItemKey`, `AukParts`, `SetupPayload`, the streaming
  encryptor/decryptor) redact `Debug`; key bytes are wiped on drop.
- Misuse-resistant API (SPEC.md §5.9): the public functions always draw fresh randomness and seal
  under the active kid. Fixed nonces, salts, keys, timestamps and an explicit kid exist only behind
  the **`test-vectors`** cargo feature (off by default; `raven_crypto::test_vectors`), which this
  crate's own tests enable through a self dev-dependency. The §5.8 progress and `keychain_kids` are
  required arguments, a `RekeyCompletion` can only come from `verify_rekey_complete`, and
  `BlobEncryptor::finish` consumes the encryptor. `tests/api_misuse.rs` proves each of these fails
  to compile for a client without the feature.
- JSON from the wire goes through `json::parse_strict_json` (duplicate members refused); keyset
  functions accept text, bytes or a `Keyset` (`KeysetJson`), never a pre-parsed `serde_json::Value`,
  and a `RekeyLedger` comes only from `begin_rekey` or `RekeyLedger::parse` (private fields). Step-5
  verification fails closed: an item-less ledger is complete only if `begin_rekey` declared the
  vault empty (`local_item_count` and `declare_empty` are required, §5.7.4).
- Modules mirror the TypeScript files: `secret_key`, `password`, `kdf`, `keyset` (incl. §5.8
  progress), `envelope`, `blob` (whole-buffer + streaming `BlobEncryptor` / `BlobDecryptor`,
  `encrypt_stream` / `decrypt_stream`, §7.4 `check_blob_key`), `setup_qr`, `rekey` (the §5.7
  ledger, same JSON as the TypeScript ledger), `error` (the §9 codes).

## Tests

```bash
cargo test                       # tests/vectors.rs: every file in ../vectors, positive and negative
                                 # tests/roundtrip.rs: real randomness, lost device end to end, streaming
                                 # tests/api_misuse.rs: misuse doesn't compile without `test-vectors`
cargo clippy --all-targets -- -D warnings
npm run test:crypto              # from the repo root: TS + Rust + Swift suites, then the cross-language test
```

`cross/` holds the cross-language test: `examples/cross.rs` and the Swift `ravencrypto-cross`
executable each produce a bundle (keyset, envelopes, blobs, setup QR, a full lost-device re-key with
its ledger) and consume the other languages' bundles; `cross/cross.test.ts` runs the 3 × 2 matrix
under vitest with the TypeScript implementation as the third party.
