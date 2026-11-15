# raven end-to-end encryption: format specification, version 1

Status: normative. Phase E1 of `.claude/plans/2026-11-15-e2e-encryption.md`. The plan explains the
design. This file states the exact bytes. The TypeScript implementation is
`shared/notesEngine/src/crypto/`. The Rust (`shared/crypto/rust`) and Swift (`shared/crypto/swift`) ports
come in E2. All three MUST pass every file in `shared/crypto/vectors/` byte for byte. If this file and
a vector disagree, that's a bug: fix both in the same PR.

Keywords MUST, MUST NOT, SHOULD follow RFC 2119.

## 0. Primitives

Only these primitives, each from the platform's audited library (WebCrypto `crypto.subtle`, CryptoKit
+ CommonCrypto, RustCrypto). Nothing is home-made.

| use | primitive |
|---|---|
| password stretching (plan D1) | PBKDF2-HMAC-SHA256 |
| key derivation, domain separation | HKDF-SHA256 (RFC 5869) |
| encryption (plan D2) | AES-256-GCM, 96-bit nonce, 128-bit tag |
| checksum | SHA-256 |
| randomness | the OS CSPRNG (`crypto.getRandomValues`, `SecRandomCopyBytes`, `getrandom`) |

## 1. Conventions

- **Strings to bytes**: UTF-8. Every AAD and HKDF `info` string below is ASCII apart from ids (also
  ASCII, §6.5). Integers inside strings are decimal with no sign and no leading zeros (`kid` 1 → `1`).
- **Sealed box**: `nonce[12] ‖ ciphertext ‖ tag[16]`. The nonce is 12 fresh random bytes per encryption.
- **base64**: RFC 4648 §4 with `=` padding (keyset JSON). **base64url**: RFC 4648 §5 without padding
  (envelopes). Decoders MUST reject characters outside the alphabet, wrong lengths (`len % 4 == 1` for
  base64url, `len % 4 != 0` for base64) and non-canonical encodings, meaning a final character whose
  dropped bits are not zero. Errors: `malformed` (envelope) or `bad_keyset` (keyset).
- **hex** in vectors is lower case.

## 2. Secrets and keys

| name | size | made | where it lives |
|---|---|---|---|
| account password | any | the owner | memory only, never stored or sent |
| Secret Key (§3) | 128 bits + 6-char account id | CSPRNG, first device | devices (Keychain), Emergency Kit, setup QR. **Never the server** |
| Account Unlock Key, AUK (§4) | 256 bits | derived | memory only, wiped after use |
| vault key, VK, with `kid` | 256 bits | CSPRNG | keyset (wrapped by the AUK). Devices cache it (plan D4) |
| item key, IK | 256 bits | CSPRNG, one per note, file and handwritten notebook | wrapped by a VK inside each of that item's envelopes |
| blob key | 256 bits | HKDF from the IK (§7) | memory only |

`kid` is an integer 1…65535. `kid` 0 is reserved for "plaintext" in the plan's rollback path (§5.3 there)
and never appears in a keyset or an envelope.

### 2.1 Password preparation

1. Unicode NFKD.
2. Remove leading and trailing code points with the Unicode `White_Space` property, exactly this set:
   U+0009–U+000D, U+0020, U+0085, U+00A0, U+1680, U+2000–U+200A, U+2028, U+2029, U+202F, U+205F,
   U+3000. (JavaScript's `trim()` also strips U+FEFF and Rust's `trim()` doesn't, so ports MUST use
   this list, not the language's trim.)
3. UTF-8. If the result is empty: `bad_password`.

Vectors: `password.json`. The 10-character minimum and the strength hint are UI rules (plan §2.7), not
part of the crypto.

## 3. Secret Key

### 3.1 Alphabet

Crockford base32: `0123456789ABCDEFGHJKMNPQRSTVWXYZ` (no I, L, O, U). Bytes are encoded as one
big-endian bit stream, 5 bits per character, with the final character zero-padded.

### 3.2 Layout

```
R1-AAAAAA-DDDDDD-DDDDD-DDDDD-DDDDD-DDDDD-CCCCC
```

- `R1`: format version.
- `AAAAAA`: the **account id**, 6 characters (30 random bits). Public. It's also in the keyset, and it
  salts the derivation so one Secret Key can't be replayed against another account.
- `D…`: 26 characters = the 128 secret bits plus 2 zero padding bits.
- `CCCCC`: checksum = the first 25 bits of `SHA-256(ASCII("R1" ‖ AAAAAA ‖ D×26))`, as 5 characters.
- Display groups after the account id: 6, 5, 5, 5, 5, 5. The last group is always the checksum.

A new Secret Key for an existing account (plan §2.7) keeps the account id.

### 3.3 Parsing (what a person types or a QR carries)

1. Remove `-` and whitespace. Compare case-insensitively. Map `O`→`0` and `I`,`L`→`1`.
2. The first two characters must be `R` and a digit, else `bad_secret_key`. A version other than `R1`
   gives `unsupported_version`.
3. Exactly 37 characters must follow (6 + 26 + 5), all in the alphabet, else `bad_secret_key`.
4. The last data character's 2 padding bits must be zero, else `bad_secret_key`.
5. The checksum must match, else `bad_secret_key`.

Vectors: `secret-key.json`.

## 4. Two-secret key derivation (2SKD)

```
acct  = UTF-8(accountId)                                  6 bytes, upper case
pSalt = HKDF-SHA256(ikm = salt, salt = acct, info = "raven 2skd v1 salt", L = 32)
p     = PBKDF2-HMAC-SHA256(preparedPassword, pSalt, iterations, dkLen = 32)
s     = HKDF-SHA256(ikm = secretKeyBytes, salt = acct, info = "raven 2skd v1 secret key", L = 32)
AUK   = p XOR s
```

`salt` (16 bytes) and `iterations` come from the keyset (§5). Writers use **650 000** iterations (plan
D1). Neither secret alone gives the AUK. A server breach yields a wrap protected by 128 random bits and
the password. The PBKDF2 cost only matters if the Secret Key leaks too.

Vectors: `keyset.json` → `derivation` pins `preparedPassword`, `pSalt`, `p`, `s` and `AUK`.

## 5. Keyset

The only key material the server stores (`GET/PUT /api/keyset`, plan §3.2).

### 5.1 JSON (format 1)

```json
{
  "format": 1,
  "accountId": "B4VEN2",
  "unlock": {
    "2skd": { "kdf": { "alg": "pbkdf2-sha256", "iterations": 650000, "salt": "<base64, 16 bytes>" } }
  },
  "vaultKeys": [
    { "kid": 1, "createdAt": "2026-11-15T00:00:00.000Z", "wrapped": { "2skd": "<base64 sealed box, 60 bytes>" } }
  ],
  "activeKid": 1,
  "state": "migrating",
  "minClient": 1,
  "revision": 0
}
```

- `format` is the keyset version. Only `1` is defined.
- `unlock` maps an **unlock method** to its parameters, and each vault key's `wrapped` maps the same
  method name to that method's wrap of the VK. Format 1 defines one method, `2skd` (password + Secret
  Key, §4). It MUST be present.
- `state`, `minClient`, `revision` are read by the server (plan §3.3, §4.4). The crypto never depends on them.
  `revision` is the server's compare-and-swap counter, and a new keyset carries `0`.
- Readers MUST ignore unknown top-level fields, unknown unlock methods and unknown `wrapped` entries, and
  writers that modify a keyset MUST keep them.

### 5.2 Wrapping a vault key

```
wrapped.2skd = base64( AES-256-GCM-seal(key = AUK, nonce = random 12, plaintext = VK,
                       aad = "raven keyset v1|2skd|" + accountId + "|" + kid) )
```

There's no separate verifier. A wrong password or Secret Key fails the tag: `unlock_failed`. The two
cases can't be told apart, so the message is "password or Secret Key is wrong".

### 5.3 Validation order (decides which error a broken keyset gives)

1. not a JSON object, or `format` not an integer → `bad_keyset`. `format` ≠ 1 → `unsupported_version`
2. `accountId` not 6 alphabet characters → `bad_keyset`
3. `unlock.2skd.kdf` missing or not an object → `bad_keyset`. `alg` not a string → `bad_keyset`.
   `alg` ≠ `pbkdf2-sha256` → `unsupported_kdf`
4. `iterations` not an integer in [650 000, 10 000 000] → `bad_keyset` (a server can neither make a
   client derive more cheaply than D1 nor hang it)
5. `salt` not base64 of exactly 16 bytes → `bad_keyset`
6. `vaultKeys` empty or not an array. Any entry with a `kid` outside 1…65535 or repeated, a
   non-string `createdAt`, or `wrapped.2skd` not base64 of exactly 60 bytes → `bad_keyset`
7. `activeKid` not one of the kids → `bad_keyset`
8. `state` not `plaintext|migrating|encrypted`, `minClient` < 1 or `revision` < 0 (or not integers) → `bad_keyset`

### 5.4 Unlock

1. Validate (§5.3).
2. If the Secret Key's account id ≠ `accountId`: `wrong_account`.
3. Derive the AUK (§4). Open **every** `wrapped.2skd`. Any tag failure → `unlock_failed`. A
   plaintext that isn't 32 bytes → `bad_keyset`.
4. Result: VK by kid, plus `activeKid`. Wipe the AUK.

### 5.5 Changing secrets, rotation

- **Password and/or Secret Key change**: unlock, pick a fresh 16-byte salt, derive the new AUK, re-wrap
  every VK with fresh nonces. kids, `createdAt` and every other method's entries stay. No item changes.
- **Rotation**: unlock, add VK `max(kid) + 1` wrapped under the same AUK, set `activeKid` to it. Items
  move to the new kid through the plan's re-encrypt path. Old VKs stay until no envelope uses them.

### 5.6 Reserved: a recovery code (owner decision D10, not built)

If the owner says yes to a recovery code, version 1 gains a second unlock method with **no format
change**. It adds `unlock.recovery = { kdf: … }` and a `wrapped.recovery` on every vault key, using AAD
`"raven keyset v1|recovery|" + accountId + "|" + kid`. Clients that predate it ignore both (vector:
*unknown unlock method and fields are ignored*). Once a recovery method exists, rotation MUST add the
recovery wrap for the new VK too.

## 6. Field envelopes

### 6.1 Layout

```
envelope  = "rv1:" + base64url( version ‖ kid ‖ wrappedIK ‖ nonce ‖ ciphertext ‖ tag )
version   = 0x01                                                        1 byte
kid       = u16 big-endian, 1…65535                                     2 bytes
wrappedIK = AES-256-GCM-seal(VK[kid], IK, aad = "raven ik v1|" + type + "|" + id + "|" + kid)   60 bytes
nonce     = 12 random bytes                                             12 bytes
ciphertext‖tag = AES-256-GCM(IK, nonce, UTF-8(plaintext),
                 aad = "raven field v1|" + type + "|" + id + "|" + field + "|" + kid)        len + 16 bytes
```

At least 91 bytes, which is 122 base64url characters. Each field carries its own `wrappedIK` (same IK, fresh
nonce), so any one field yields the item key. The AAD binds every ciphertext to its item **type**
(kind), **id**, **field**, **kid** and the format version (`v1` in the strings, `0x01` in the header),
so the server can't move a title to another note, a title into a body, a note's field onto a
notebook, or relabel the key id. Timestamps are left out on purpose (plan §2.4: the server
re-serializes them and they can't stop a replay anyway).

### 6.2 Types and fields

| type | fields | wire field |
|---|---|---|
| `note` | `title`, `content` | `title`, `content` |
| `file` | `meta` | `name` (wire `mimeType` becomes `application/octet-stream`, `ext` becomes `rvb`, plan D7) |
| `hnote` | `title` | notebook `title` (pages and images use the notebook's IK) |

Any other pair → `invalid_argument`.

### 6.3 File meta

The plaintext of a `file` `meta` field is a JSON object with string members `name`, `mime`, `ext`.
Writers SHOULD emit exactly `{"name":…,"mime":…,"ext":…}` in that order with JSON.stringify escaping
(non-ASCII left as UTF-8). Readers MUST accept any member order and ignore extra members.

### 6.4 Detection

A wire string is an envelope **iff** it matches `^rv1:[A-Za-z0-9_-]{122,}$`. A string that matches but
fails to open shows as "can't decrypt". It is **never** shown or pushed back as plaintext. A string that
doesn't match is legacy plaintext (during migration).

### 6.5 Ids

`id` is the item's id as on the wire, with ASCII `A–Z` lower-cased (Postgres returns lower case, Swift's
`UUID().uuidString` is upper case). After that it MUST match `^[a-z0-9_-]{1,128}$` (so it can never
contain the `|` separator), else `invalid_argument`.

### 6.6 Opening, in order

1. No `rv1:` prefix → `malformed`. Bad base64url (§1) → `malformed`.
2. Version byte ≠ 0x01 → `unsupported_version`.
3. Fewer than 91 bytes → `malformed`. kid 0 → `malformed`.
4. kid not in the unlocked vault → `unknown_kid`.
5. Open `wrappedIK` with VK[kid] and its AAD → tag failure `decrypt_failed`.
6. Open the field with IK and its AAD → tag failure `decrypt_failed`. Invalid UTF-8 → `malformed`.

Vectors: `envelope.json` (`seal`, `open_errors`, `detect`).

## 7. Blobs: `RVB1`

Files, PencilKit drawings, previews, page backgrounds and page photos. This is a STREAM construction
(Hoang, Reyhanitabar, Rogaway, Vizár 2015, as used by age) built from AES-256-GCM.

### 7.1 Layout

```
blob     = "RVB1" ‖ salt[32] ‖ chunk_0 ‖ … ‖ chunk_{n-1}
blobKey  = HKDF-SHA256(ikm = IK, salt = salt, info = "raven blob v1|" + type + "|" + itemId + "|" + blobId + "|" + kind, L = 32)
chunk_i  = AES-256-GCM(blobKey, nonce = u88-be(i) ‖ last, plaintext[i·2^20 … min(len, (i+1)·2^20)), aad = empty)
last     = 0x01 for the final chunk, else 0x00
```

- Plaintext chunks are exactly 1 MiB (1 048 576 bytes) except the final one, which is 1…1 MiB bytes,
  or 0 bytes only when the whole blob is empty (then n = 1). A plaintext of exactly k MiB is k full
  chunks, the k-th marked last. There's never an empty chunk after a full one. So each plaintext has exactly one
  encoding, and the size is `36 + len + 16·max(1, ⌈len / 2^20⌉)`.
- A fresh random salt per upload gives a fresh blob key, so the counter nonces never repeat under one key.
- The 4-byte magic tells encrypted blobs from legacy ones (`\x89PNG`, PencilKit data, `%PDF`) during migration.

| blob | type | itemId | blobId | kind |
|---|---|---|---|---|
| file original | `file` | file id | file id | `original` |
| hnote page drawing / preview / background | `hnote` | notebook id | page id | `drawing` / `preview` / `background` |
| hnote page photo | `hnote` | notebook id | image id | `image` |

Ids follow §6.5. Rotating a VK doesn't touch blobs (their key derives from the IK). Only re-keying an
item (a new IK) re-uploads its blobs.

### 7.2 Decrypting, in order

Let `body = len − 36` and `S = 2^20 + 16`.

1. Fewer than 4 bytes or not starting `RVB1` → `malformed`. `len < 52` → `malformed`.
2. `n = ⌈body / S⌉` and the final segment is `body − (n−1)·S` bytes. Final segment < 16 bytes → `malformed`.
   `n > 1` with a final segment of exactly 16 bytes (an empty chunk after a full one) → `malformed`.
3. Derive blobKey. Open each chunk with its counter, `last = 0x01` only for chunk n−1. Any tag failure
   → `decrypt_failed`. This catches tampering, the wrong item/blob/kind, reordering, truncation at a
   chunk boundary (the new final chunk was sealed with `last = 0`) and a missing last flag.

Streaming implementations (Rust, Swift) MUST NOT release plaintext of a chunk before its tag verifies,
and MUST report failure if the stream ends without a chunk marked last.

Vectors: `blob.json`. Large plaintexts are `pattern_len` (byte j = j mod 251) and large ciphertexts are
pinned by length + SHA-256. Negative vectors either carry the ciphertext or name a base vector and a
mutation (`flip_byte`, `truncate`, `swap_chunks`).

## 8. Setup QR (plan D9)

```
raven-setup:v1?server=<pct>&token=<pct>&sk=<Secret Key as formatted in §3.2>
```

- `pct` percent-encodes every UTF-8 byte outside `A–Z a–z 0–9 - . _ ~`, with upper-case hex.
  Writers emit the fields in the order server, token, sk. Readers accept any order, reject
  duplicates or missing fields (`malformed`), percent-decode, and parse `sk` per §3.3.
- `server` MUST be an `http://` or `https://` URL. `token` may be empty (a server without `RAVEN_API_TOKEN`).
- It **never** carries the password or a vault key. A prefix `raven-setup:v<n>?` with n ≠ 1 →
  `unsupported_version`. Anything else → `malformed`.

Vectors: `setup-qr.json`.

## 9. Error codes

Closed set. Ports map their errors onto these exact strings (the negative vectors' `"error"`).

| code | meaning |
|---|---|
| `bad_password` | empty after §2.1 |
| `bad_secret_key` | Secret Key syntax, alphabet, padding or checksum |
| `wrong_account` | the Secret Key's account id isn't the keyset's |
| `unlock_failed` | a keyset wrap failed its tag: wrong password or wrong Secret Key |
| `bad_keyset` | keyset structure or range (§5.3) |
| `unsupported_kdf` | keyset kdf `alg` unknown |
| `unsupported_version` | keyset `format`, envelope version byte, Secret Key version or setup QR version unknown |
| `unknown_kid` | the envelope's kid isn't in the vault |
| `malformed` | envelope / blob / QR syntax or structure |
| `decrypt_failed` | an AES-GCM tag failed (tampered, or wrong item / type / field / kid / blob / order) |
| `invalid_argument` | caller error: bad type/field pair, id, key length, kid |

## 10. Test vectors

`shared/crypto/vectors/*.json`, all produced from fixed inputs by `generate.mjs`. That's a second,
independent implementation on node:crypto (OpenSSL), sharing no code with the WebCrypto one.

| file | covers |
|---|---|
| `primitives.json` | RFC 5869 A.1 (HKDF), RFC 7914 §11 (PBKDF2-SHA256): the platform library is wired right |
| `password.json` | §2.1 incl. NFKD folding, the trim set, empty → `bad_password` |
| `secret-key.json` | §3 formatting and parsing; bad checksum, length, alphabet, padding, version |
| `keyset.json` | §4 intermediates; §5 setup, rotation, forward-compatible keyset; wrong password, wrong Secret Key, other account, tampered wrap, wrap under another kid, unknown format / kdf, out-of-range fields |
| `envelope.json` | §6 seal/open for every type and field, kid 1 and 2, empty and non-ASCII text; flipped tag / ciphertext / wrapped IK, wrong item id, wrong type, swapped fields, changed kid, unknown kid, kid 0, unknown version, truncation, bad / non-canonical base64url, detection |
| `blob.json` | §7 at 0 B, 1 B, short, exactly 1 MiB, 1 MiB + 1, 5 MiB; flipped tag / byte / salt, truncation inside and at a chunk boundary, short final chunk, header only, reordered chunks, missing last flag, wrong kind, wrong blob id, legacy PNG |
| `setup-qr.json` | §8 format and parse |

`seal` vectors and the keyset `create`/`rotate` entries list every random input, so implementations
reproduce the exact output. Ports expose a test-only way to pass nonces and salts in. Regenerate with
`node shared/crypto/vectors/generate.mjs` and check with `--check`. The TypeScript suite
(`shared/notesEngine/src/crypto/crypto.test.ts`) also asserts the files equal a fresh generator run.

## 11. Measured cost of one unlock (PBKDF2-SHA256, 650 000 iterations)

| where | time |
|---|---|
| node 24 WebCrypto (vitest), Apple M5 Pro | 44 ms |
| Playwright WebKit 26.6 (WKWebView's engine), same Mac | 68–75 ms |
| Playwright Chromium 153, same Mac | 38–40 ms |
| iPhone / iPad | not measured yet (E4b/E5 record it). Plan §4.5 expects ≤ 1 s |

That's once per unlock, not per launch, because the VK is remembered (D4). The vitest run prints the figure
(`[crypto] PBKDF2-SHA256 …`).

## 12. Changes from the plan (§2) made while writing this spec

1. **Keyset layout** (§5.1): the plan's flat `kdf` and `wrapped: "<b64>"` became `unlock.<method>.kdf`
   and `wrapped.<method>`, so a recovery code (D10) adds a method instead of changing the format. The wrap
   AAD gains the method name: `raven keyset v1|2skd|<accountId>|<kid>`.
2. **Item-key AAD binds the kid**: `raven ik v1|<type>|<id>|<kid>` (plan: without `|<kid>`).
3. **Detection regex** `{122,}` instead of `{120,}`: 122 is the exact minimum length (91 bytes).
4. **Secret Key**: the plan shows 26 characters after the account id "+ checksum" without placing it.
   Here it's a sixth 5-character group (25-bit SHA-256 checksum). The full key is
   `R1-AAAAAA-DDDDDD-DDDDD-DDDDD-DDDDD-DDDDD-CCCCC`.
5. Added: kid 0 reserved, iteration bounds [650 000, 10 000 000], id canonicalisation (§6.5), the exact
   whitespace set for password trimming, and the error-code table (§9).

## 13. Not covered (stated plainly)

- A malicious server can withhold, replay (roll back) or delete items. E2E protects confidentiality and
  per-item integrity, not freshness (plan §3.4).
- Sizes, timestamps, ids, flags, links and page layout stay visible (plan §3.4, D7).
- Nonce budget: each IK seals a few fields per save and each VK seals one IK per field write. Both stay far
  below the 2^32 random-nonce limit per key. Blob keys are single-use (fresh salt).
