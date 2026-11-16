# RavenCrypto (Swift)

The Swift port of raven's end-to-end encryption, format version 1. Normative spec:
[`../SPEC.md`](../SPEC.md). Reference implementation: `shared/notesEngine/src/crypto` (TypeScript).
Phase E2 of `.claude/plans/2026-11-15-e2e-encryption.md`. A Swift package (iOS 16+, macOS 13+) for
ravenh (E5) and the raven iOS native plugin (E4b); not added to either Xcode project yet.

- Primitives: **CryptoKit** (AES-256-GCM, HKDF-SHA256, SHA-256), **CommonCrypto**
  `CCKeyDerivationPBKDF` (PBKDF2-HMAC-SHA256), `SecRandomCopyBytes`, libc `timingsafe_bcmp`
  (constant-time compare), Foundation NFKD. No third-party dependencies, nothing home-made.
- JSON goes through `JSONDecoder`, never `JSONSerialization`: on Apple platforms JSONSerialization
  drops a leading U+FEFF inside string values, which breaks a password vector and would alter file
  names and carried-over keyset fields.
- Secret types redact `description`, `debugDescription` and mirrors. Key wiping is best effort
  (Swift arrays may be copied); CryptoKit's `SymmetricKey` zeroes its own storage.
- Namespaces mirror the TypeScript files: `SecretKeys`, `Password`, `KDF`, `Keysets` (incl. §5.8
  progress), `Envelopes`, `Blobs` + streaming `RVB1Encryptor` / `RVB1Decryptor` (+ §7.4
  `checkKey`), `SetupQR`, `Rekey` (the §5.7 ledger, same JSON as the TypeScript ledger),
  `ErrorCode` (the §9 codes).

## Tests

```bash
swift test      # VectorTests: every file in ../vectors, positive and negative; RoundTripTests
```

The cross-language test (`../rust/cross`) drives the `ravencrypto-cross` executable.
