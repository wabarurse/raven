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
- Modules mirror the TypeScript files: `secret_key`, `password`, `kdf`, `keyset` (incl. §5.8
  progress), `envelope`, `blob` (whole-buffer + streaming `BlobEncryptor` / `BlobDecryptor`,
  `encrypt_stream` / `decrypt_stream`, §7.4 `check_blob_key`), `setup_qr`, `rekey` (the §5.7
  ledger, same JSON as the TypeScript ledger), `error` (the §9 codes).

## Tests

```bash
cargo test                       # tests/vectors.rs: every file in ../vectors, positive and negative
                                 # tests/roundtrip.rs: real randomness, lost device end to end, streaming
cargo clippy --all-targets -- -D warnings
npm run test:crypto              # from the repo root: TS + Rust + Swift suites, then the cross-language test
```

`cross/` holds the cross-language test: `examples/cross.rs` and the Swift `ravencrypto-cross`
executable each produce a bundle (keyset, envelopes, blobs, setup QR, a full lost-device re-key with
its ledger) and consume the other languages' bundles; `cross/cross.test.ts` runs the 3 × 2 matrix
under vitest with the TypeScript implementation as the third party.
