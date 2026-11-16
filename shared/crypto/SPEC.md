# raven end-to-end encryption: format specification, version 1

Status: normative. This is phase E1 of `.claude/plans/2026-11-15-e2e-encryption.md`. The plan explains the
design and this file states the exact bytes. The TypeScript implementation is
`shared/notesEngine/src/crypto/`. The Rust (`shared/crypto/rust`) and Swift (`shared/crypto/swift`) ports
come in E2. All three MUST pass every file in `shared/crypto/vectors/` byte for byte, **including every
negative vector's error code**. If this file and a vector disagree, that is a bug: fix both in the same PR.

The keywords MUST, MUST NOT and SHOULD follow RFC 2119.

## 0. Primitives

Only these primitives are used, each taken from the platform's audited library (WebCrypto `crypto.subtle`,
CryptoKit + CommonCrypto, RustCrypto). Nothing is home-made.

| use | primitive |
|---|---|
| password stretching (plan D1) | PBKDF2-HMAC-SHA256 |
| key derivation, domain separation | HKDF-SHA256 (RFC 5869) |
| encryption (plan D2) | AES-256-GCM, 96-bit nonce, 128-bit tag |
| checksum | SHA-256 |
| randomness | the OS CSPRNG (`crypto.getRandomValues`, `SecRandomCopyBytes`, `getrandom`) |

## 1. Conventions

- **Strings to bytes**: UTF-8. Every AAD and HKDF `info` string below is ASCII, ids included (§6.5).
  Integers inside strings are decimal, with no sign and no leading zeros (`kid` 1 → `1`).
- **Integers in JSON**: plain JSON integers with no fraction or exponent. Writers emit, for example,
  `650000`. A reader MUST reject a value that is not an exact integer (`650000.5` → `bad_keyset`).
  Whether `650000.0` or `6.5e5` is accepted depends on the platform's JSON parser: JavaScript can't tell
  them apart from `650000`. Writers MUST NOT emit those forms, and no vector uses them.
- **Sealed box**: `nonce[12] ‖ ciphertext ‖ tag[16]`. The nonce is 12 fresh random bytes per encryption.
- **base64**: RFC 4648 §4 with `=` padding (keyset JSON). **base64url**: RFC 4648 §5 without padding
  (envelopes). Decoders MUST reject characters outside the alphabet, wrong lengths (`len % 4 == 1` for
  base64url, `len % 4 != 0` for base64) and non-canonical encodings (a final character whose dropped
  bits are not zero, or base64url with `=`). The error is `malformed` for an envelope and `bad_keyset`
  for a keyset.
- **Case folding** anywhere in this spec is ASCII-only: `a`–`z` ↔ `A`–`Z`. Locale rules never apply
  (`ı` U+0131 and `ſ` U+017F are not `I` and `S`).
- **White_Space** means exactly this set of code points (Unicode `White_Space`, UCD PropList.txt):
  U+0009–U+000D, U+0020, U+0085, U+00A0, U+1680, U+2000–U+200A, U+2028, U+2029, U+202F, U+205F,
  U+3000. It does **not** include U+FEFF. JavaScript's `trim()` and `\s` strip U+FEFF, Rust's `trim()`
  doesn't, so ports MUST use this list rather than the language's built-in.
- **hex** in vectors is lower case.

## 2. Secrets and keys

| name | size | made | where it lives |
|---|---|---|---|
| account password | any | the owner | memory only. Never stored or sent |
| Secret Key (§3) | 128 bits + 6-char account id | CSPRNG, first device | devices (Keychain), Emergency Kit, setup QR. **Never the server** |
| Account Unlock Key, AUK (§4) | 256 bits | derived | memory only, wiped after use |
| vault key, VK, with `kid` | 256 bits | CSPRNG | keyset (wrapped by the AUK). Devices cache it (plan D4) |
| item key, IK | 256 bits | CSPRNG, one per note, file and handwritten notebook | wrapped by a VK inside each of that item's envelopes |
| blob key | 256 bits | HKDF from the IK (§7) | memory only |

`kid` is an integer 1…65535. `kid` 0 is reserved for "plaintext" in the plan's rollback path (§5.3 there)
and never appears in a keyset or an envelope. A kid can be **retired** (§5.7). A retired kid still opens
old envelopes, but nothing new is ever sealed under it.

### 2.1 Password preparation

1. Remove leading and trailing White_Space (§1).
2. Unicode NFKD.
3. UTF-8. If the result is empty, the error is `bad_password`.

This is 1Password's order (trim, then NFKD). A compatibility character that decomposes to a space at
the edge stays: `U+00A8 ¨` becomes `U+0020 U+0308`, so `"¨pw"` prepares to `20 cc 88 70 77`. The
10-character minimum and the strength hint are UI rules (plan §2.7), not part of the crypto.

Vectors: `password.json`.

## 3. Secret Key

### 3.1 Alphabet

Crockford base32: `0123456789ABCDEFGHJKMNPQRSTVWXYZ` (no I, L, O, U). Bytes are encoded as one
big-endian bit stream, 5 bits per character, and the final character is zero-padded.

### 3.2 Layout

```
R1-AAAAAA-DDDDDD-DDDDD-DDDDD-DDDDD-DDDDD-CCCCC
```

- `R1`: format version.
- `AAAAAA`: the **account id**, 6 characters (30 random bits). It is public. It also sits in the keyset, and
  it salts the derivation so that one Secret Key can't be replayed against another account.
- `D…`: 26 characters, holding the 128 secret bits plus 2 zero padding bits.
- `CCCCC`: the checksum, which is the first 25 bits of `SHA-256(ASCII("R1" ‖ AAAAAA ‖ D×26))` written as 5 characters.
- The display groups after the account id are 6, 5, 5, 5, 5, 5 characters. The last group is always the checksum.

A new Secret Key for an existing account (§5.5, §5.7) keeps the account id.

### 3.3 Parsing (what a person types or a QR carries)

1. Remove every `-` and every White_Space code point (§1). Nothing else is a separator, so U+FEFF is an
   invalid character.
2. The first character, ASCII-folded, must be `R` and the second a digit `0`–`9`, else the error is
   `bad_secret_key`. A version other than `R1` gives `unsupported_version`.
3. Exactly 37 characters must follow (6 + 26 + 5). ASCII-fold each one, map `O`→`0` and `I`,`L`→`1`,
   and require every one to be in the alphabet. Anything else gives `bad_secret_key`.
4. The 2 padding bits of the last data character must be zero, else `bad_secret_key`.
5. The checksum must match, else `bad_secret_key`.

Vectors: `secret-key.json`.

## 4. Two-secret key derivation (2SKD)

```
acct  = ASCII(accountId)                                  6 bytes, upper case
pSalt = HKDF-SHA256(ikm = salt, salt = acct, info = "raven 2skd v1 salt", L = 32)
p     = PBKDF2-HMAC-SHA256(preparedPassword, pSalt, iterations, dkLen = 32)
s     = HKDF-SHA256(ikm = secretKeyBytes, salt = acct, info = "raven 2skd v1 secret key", L = 32)
AUK   = p XOR s
```

The 16-byte `salt` and the `iterations` count come from the keyset (§5). Writers use **650000**
iterations (plan D1). Neither secret alone gives the AUK. A server breach yields a wrap protected by
128 random bits plus the password. The PBKDF2 cost only matters if the Secret Key leaks too.

Vectors: in `keyset.json`, `derivation` pins `preparedPassword`, `pSalt`, `p`, `s` and `AUK`.

## 5. Keyset

The keyset is the only key material the server stores (`GET/PUT /api/keyset`, plan §3.2).

### 5.1 JSON (format 1)

```json
{
  "format": 1,
  "accountId": "B4VEN2",
  "unlock": {
    "2skd": { "kdf": { "alg": "pbkdf2-sha256", "iterations": 650000, "salt": "<base64, 16 bytes>" } }
  },
  "vaultKeys": [
    { "kid": 1, "createdAt": "2026-11-15T00:00:00.000Z", "retired": true, "wrapped": { "2skd": "<base64 sealed box, 60 bytes>" } },
    { "kid": 2, "createdAt": "2026-12-24T00:00:00.000Z", "wrapped": { "2skd": "<base64 sealed box, 60 bytes>" } }
  ],
  "activeKid": 2,
  "state": "encrypted",
  "minClient": 1,
  "revision": 0
}
```

- `format` is the keyset version. Only `1` is defined.
- `unlock` maps an **unlock method** to its parameters, and each vault key's `wrapped` maps the same
  method name to that method's wrap of the VK. Format 1 defines one method, `2skd` (password + Secret
  Key, §4), and it MUST be present.
- `retired` is optional and boolean (absent means `false`). §5.7 sets it. `activeKid` is never retired.
- `state`, `minClient` and `revision` are read by the server (plan §3.3, §4.4). Clients also use `state` for
  rollback protection (§5.8) and strict mode (§6.4). `revision` is the server's compare-and-swap
  counter. A new keyset carries `0`.
- **Readers** MUST ignore unknown top-level fields, unknown unlock methods and unknown `wrapped`
  entries. **Writers** (every operation that produces a new keyset from an old one: change secrets,
  rotate, re-key, drop retired) MUST refuse a keyset that has any unlock method or `wrapped` entry
  other than the ones they implement, with `unknown_unlock_method` (§5.5). Unknown top-level fields are
  carried over unchanged.

### 5.2 Wrapping a vault key

```
wrapped.2skd = base64( AES-256-GCM-seal(key = AUK, nonce = random 12, plaintext = VK,
                       aad = "raven keyset v1|2skd|" + accountId + "|" + kid) )
```

There's no separate verifier. A wrong password or a wrong Secret Key fails the tag with `unlock_failed`.
The two cases can't be told apart, so the message is "password or Secret Key is wrong".

### 5.3 Validation order (decides which error a broken keyset gives)

1. Not a JSON object, or `format` not an integer → `bad_keyset`. `format` ≠ 1 → `unsupported_version`.
2. `accountId` not exactly 6 alphabet characters (upper case) → `bad_keyset`.
3. `unlock.2skd.kdf` missing or not an object → `bad_keyset`. `alg` not a string → `bad_keyset`.
   `alg` ≠ `pbkdf2-sha256` → `unsupported_kdf`.
4. `iterations` not an integer in [650000, 10000000] → `bad_keyset`. A server can neither make a
   client derive more cheaply than D1 nor hang it.
5. `salt` not canonical base64 of exactly 16 bytes → `bad_keyset`.
6. `vaultKeys` empty or not an array → `bad_keyset`. Then for each entry, in order: a `kid` outside
   1…65535 or already seen; a `createdAt` that isn't a string; a `retired` that is present but not a
   boolean; or a `wrapped.2skd` that isn't canonical base64 of exactly 60 bytes. Each of these → `bad_keyset`.
7. `activeKid` not one of the kids, or retired → `bad_keyset`.
8. `state` not one of `plaintext|migrating|encrypted`, `minClient` < 1 or `revision` < 0 (or either not
   an integer) → `bad_keyset`.

### 5.4 Unlock

1. Validate (§5.3).
2. Check the device's progress (§5.8). A keyset older than what the device has seen gives `keyset_rollback`.
3. If the Secret Key's account id ≠ `accountId`, the error is `wrong_account`.
4. Derive the AUK (§4) and open **every** `wrapped.2skd`. Any tag failure → `unlock_failed`. A
   plaintext that isn't 32 bytes → `bad_keyset`.
5. The result is the VK for each kid, the set of retired kids and `activeKid`. Wipe the AUK.

### 5.5 Changing secrets and routine rotation

- **Password and/or Secret Key change**: unlock, pick a fresh 16-byte salt, derive the new AUK, and
  re-wrap every VK with fresh nonces. kids, `createdAt` and `retired` stay as they are. No item changes.
- **Routine rotation**: unlock, add VK `max(kid) + 1` wrapped under the same AUK, and set `activeKid` to it.
  Items move to the new kid through the plan's re-encrypt path by **re-wrapping their existing item
  key**. Old VKs stay until no envelope uses them.
- **Routine rotation does NOT revoke anything.** A device that holds an old VK can still unwrap every
  item key, including the ones re-wrapped under the new kid (they are the same item keys). It can also
  still unwrap the new VK if it has the Secret Key and learns the password. To revoke a lost device, use §5.7.
- Before writing, every operation above checks `unknown_unlock_method` (§5.1). That way an older client
  can never silently drop a method it doesn't understand, such as a future recovery wrap.

### 5.6 Reserved: a recovery code (owner decision D10, not built)

If the owner says yes to a recovery code, version 1 gains a second unlock method with **no format
change**. It adds `unlock.recovery = { kdf: … }` and a `wrapped.recovery` on every vault key, with the AAD
`"raven keyset v1|recovery|" + accountId + "|" + kid`. Clients that predate it can still read the keyset
(vector *unknown unlock method and fields are ignored on read*). They refuse to rewrite it
(`write_refusals` vectors), so the owner must update every device before rotating. A client that
implements the recovery method MUST add the recovery wrap for every new VK it creates.

### 5.7 Lost a device (revocation)

Owner default, pending a decision: re-key everything **only when a device is reported lost**. Routine
rotation (§5.5) stays a cheap re-wrap.

The lost device holds the Secret Key, the cached VKs, the API token and (plan D3) a plaintext copy
of the local database. Nothing can take back what is already on it. The procedure makes sure that
nothing written or re-written afterwards can be read with what it holds, and that it can't sync any
more. The steps are run from one trusted, unlocked device:

1. **Rotate the API token** (`RAVEN_API_TOKEN` on the server; the owner does this). The lost device
   gets 401 from then on, so it can't fetch the new keyset or any ciphertext, and can't push anything.
2. **Re-key the keyset** (`rekeyKeyset`). Generate a new Secret Key with the same account id. A new
   password is SHOULD, required if the device might have seen it typed. Pick a fresh kdf salt and derive
   the new AUK. Re-wrap every existing VK under it and mark each one `retired: true`. Add a new VK
   `max(kid) + 1`, which becomes `activeKid`. Write with compare-and-swap on `revision`. The old Secret Key
   and old password no longer unlock anything (vector *old secrets after a lost-device re-key*).
3. **Re-key every item** (`rekeyItem`). Open each of its fields (any kid, retired ones included), draw
   a **new random IK**, and seal every field again under `activeKid`. Retired kids MUST NOT be used to
   seal: the error is `retired_kid`.
4. **Re-encrypt every blob** (`rekeyBlob`, §7.3). Decrypt it under the old IK and encrypt it under the new
   IK with a fresh salt. Upload a re-keyed item's blobs **before** pushing its new fields. A reader that
   gets `decrypt_failed` on a blob refetches the item's fields once and retries.
5. When the server reports no envelope under a retired kid (an E3 count), **drop the retired keys**
   (`dropRetiredKeys`). Old envelopes then give `unknown_kid` everywhere.
6. Every other device enters the new Secret Key (Emergency Kit or setup QR, §8) plus the new token, then unlocks.

Afterwards, every server-side ciphertext is under a VK and IKs the lost device never had. The server
(E3) SHOULD reject pushes of envelopes under a retired kid once step 2 has happened. Because of §5.8,
devices also refuse a server that serves the pre-re-key keyset again.

Vectors: in `keyset.json`, the `rekey_from` / `rekey` and `drop_retired_from` entries. In
`envelope.json`, `rekey_vault`, `rekey` and `seal_errors`. In `blob.json`, `rekey`.

### 5.8 Rollback protection

The keyset is not authenticated as a whole, so a server could serve an older one: undo a rotation or a
re-key, or set `state` back so that clients accept plaintext again (§6.4). Each device therefore
persists two values, `highestActiveKid` and `sawEncrypted`. It updates them after every keyset it
accepts (`highestActiveKid = max(…, activeKid)` and `sawEncrypted ||= state == "encrypted"`). It
refuses, with `keyset_rollback`, any keyset where:

- `activeKid < highestActiveKid`, or
- `sawEncrypted` is true and `state` ≠ `encrypted`.

The check runs on every keyset fetch, not only on password unlock (a device unlocked from the Keychain
still checks the keyset it syncs against). The only thing that clears `sawEncrypted` is the owner's
explicit "decrypt my notes" (plan §5.3), confirmed on each device.

Vectors: the `progress` entries in `keyset.json`.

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

An envelope is at least 91 bytes. Each field carries its own `wrappedIK` (the same IK under a fresh
nonce), so any one field yields the item key. The AAD binds every ciphertext to its item **type**
(the kind), **id**, **field**, **kid** and the format version (`v1` in the strings, `0x01` in the header).
So the server can't move a title to another note, a title into a body, or a note's field onto a
notebook, and it can't relabel the key id. Timestamps are left out on purpose (plan §2.4: the server
re-serializes them, and binding them wouldn't stop a replay anyway).

Writers MUST seal under `activeKid`. Sealing under a retired kid gives `retired_kid`, and under a kid
the vault doesn't have gives `unknown_kid`.

### 6.2 Types and fields

| type | fields | wire field |
|---|---|---|
| `note` | `title`, `content` | `title`, `content` |
| `file` | `meta` | `name` (the wire `mimeType` becomes `application/octet-stream` and `ext` becomes `rvb`, plan D7) |
| `hnote` | `title` | notebook `title` (pages and images use the notebook's IK) |

Any other type, or a field the type doesn't have, gives `invalid_argument`.

### 6.3 File meta

The plaintext of a `file` `meta` field is a JSON object with string members `name`, `mime` and `ext`.
Writers SHOULD emit exactly `{"name":…,"mime":…,"ext":…}`, in that order, with JSON.stringify escaping
(non-ASCII left as UTF-8). Readers MUST accept any member order and ignore extra members.

### 6.4 Detection and strict mode

- A wire value **is an envelope if and only if it starts with `rv1:`**. Such a value is only ever opened
  as an envelope. If it doesn't open, it shows as "can't decrypt" and is **never** shown, edited or
  pushed back as text.
- A value that doesn't start with `rv1:` is legacy plaintext, **but only while the device is not in
  strict mode**. Strict mode is `sawEncrypted` from §5.8. In strict mode a non-envelope value in an
  encrypted field (note `title`/`content`, file `name`, hnote `title`) is refused with
  `plaintext_rejected`. The client shows "can't decrypt" and neither displays nor re-encrypts it. That
  stops a server from injecting text that a client would take as genuine.
- During migration (`state = migrating`), a legacy plaintext value that happens to start with `rv1:`
  can't be migrated. The migrator (E8) lists such items for the owner rather than guessing.

Vectors: `detect` and `classify` in `envelope.json`.

### 6.5 Ids

`id` is the item's id as it appears on the wire, ASCII-folded to lower case (Postgres returns lower case,
while Swift's `UUID().uuidString` is upper case). After folding it MUST match `^[a-z0-9_-]{1,128}$`, so
it can never contain the `|` separator. Otherwise the error is `invalid_argument`.

### 6.6 Opening, in order

0. Arguments: an unknown type, a field the type doesn't have, or a bad id (§6.5) → `invalid_argument`.
1. No `rv1:` prefix → `malformed`. Bad base64url (§1) → `malformed`. Nothing after the prefix (`"rv1:"`) → `malformed`.
2. Version byte ≠ 0x01 → `unsupported_version`.
3. Fewer than 91 bytes → `malformed`. kid 0 → `malformed`.
4. kid not in the unlocked vault → `unknown_kid`. A retired kid still opens.
5. Open `wrappedIK` with VK[kid] and its AAD. A tag failure → `decrypt_failed`.
6. Open the field with IK and its AAD. A tag failure → `decrypt_failed`. Invalid UTF-8 → `malformed`.

Vectors: `envelope.json` (`seal`, `open_errors`).

## 7. Blobs: `RVB1`

Files, PencilKit drawings, previews, page backgrounds and page photos use this format. It is a STREAM
construction (Hoang, Reyhanitabar, Rogaway, Vizár 2015, as used by age) built from AES-256-GCM.

### 7.1 Layout

```
blob     = "RVB1" ‖ salt[32] ‖ chunk_0 ‖ … ‖ chunk_{n-1}
blobKey  = HKDF-SHA256(ikm = IK, salt = salt, info = "raven blob v1|" + type + "|" + itemId + "|" + blobId + "|" + kind, L = 32)
chunk_i  = AES-256-GCM(blobKey, nonce = u88-be(i) ‖ last, plaintext[i·2^20 … min(len, (i+1)·2^20)), aad = empty)
last     = 0x01 for the final chunk, else 0x00
```

- Plaintext chunks are exactly 1 MiB (1048576 bytes), except the final one, which holds between 1 byte and 1 MiB.
  The final chunk is 0 bytes only when the whole blob is empty (then n = 1). A plaintext of exactly k MiB is k full
  chunks, with the k-th marked last. There is never an empty chunk after a full one, so each plaintext has exactly
  one encoding. The blob size is `36 + len + 16·max(1, ⌈len / 2^20⌉)`.
- A fresh random salt per upload gives a fresh blob key, so the counter nonces never repeat under one key.
- The 4-byte magic tells encrypted blobs apart from legacy ones (`\x89PNG`, PencilKit data, `%PDF`) during migration.

| blob | type | itemId | blobId | kind |
|---|---|---|---|---|
| file original | `file` | file id | file id | `original` |
| hnote page drawing / preview / background | `hnote` | notebook id | page id | `drawing` / `preview` / `background` |
| hnote page photo | `hnote` | notebook id | image id | `image` |

Only `file` and `hnote` own blobs. `type = note`, or any kind not in the table, gives `invalid_argument`. Ids
follow §6.5. Routine rotation (§5.5) doesn't touch blobs, because their key derives from the IK. Only
re-keying an item (§5.7) re-encrypts its blobs.

### 7.2 Decrypting, in order

Let `body = len − 36` and `S = 2^20 + 16`.

0. Arguments: a bad type, kind or id → `invalid_argument`.
1. Fewer than 4 bytes, or not starting with `RVB1` → `malformed`. `len < 52` → `malformed`.
2. Compute `n = ⌈body / S⌉`. The final segment is `body − (n−1)·S` bytes. A final segment under 16 bytes → `malformed`.
   `n > 1` with a final segment of exactly 16 bytes (an empty chunk after a full one) → `malformed`.
3. Derive the blob key and open each chunk with its counter, with `last = 0x01` only for chunk n−1. Any tag failure
   → `decrypt_failed`. This catches tampering, the wrong item, blob or kind, reordering, truncation at a
   chunk boundary (the new final chunk was sealed with `last = 0`) and a missing last flag.

Streaming implementations (Rust, Swift) MUST NOT release any plaintext of a chunk before its tag verifies,
and MUST report failure if the stream ends without a chunk marked last.

### 7.3 Re-keying a blob (§5.7, step 4)

Decrypt with the old IK (§7.2), then encrypt with the new IK and a fresh salt (§7.1). The blob's
`type`, `itemId`, `blobId` and `kind` don't change. The re-keyed blob gives `decrypt_failed` under the old IK.

Vectors: `blob.json`. Large plaintexts are given as `pattern_len` (byte j = j mod 251), and large ciphertexts
are pinned by length + SHA-256. A negative vector either carries the ciphertext or names a base vector plus
an optional mutation (`flip_byte`, `truncate`, `swap_chunks`) and an optional `ref` override.

## 8. Setup QR (plan D9)

```
raven-setup:v1?server=<pct>&token=<pct>&sk=<Secret Key as formatted in §3.2>
```

- **Encoding (`pct`)**: percent-encode every UTF-8 byte outside `A–Z a–z 0–9 - . _ ~`, with upper-case
  hex. Writers emit exactly the fields `server`, `token` and `sk`, in that order.
- **Decoding**: split on `&`. Every part must contain `=` (else `malformed`). The name is everything before
  the first `=`. A repeated name is `malformed`. Unknown names are ignored (forward compatible).
  Values are percent-decoded, with hex digits accepted in either case. `%` not followed by two hex digits is
  `malformed`. `+` is a literal plus, **not** a space. The decoded bytes must be valid UTF-8 (else `malformed`).
  `server`, `token` and `sk` must all be present (else `malformed`). `token` may be empty (a server
  without `RAVEN_API_TOKEN`). `sk` is parsed per §3.3.
- **Server URL** (owner default, pending a decision: https required, http only for loopback):
  - Printable ASCII only (U+0021–U+007E). No spaces.
  - It starts with exactly `https://` or `http://` (lower case). The authority is everything up to the first `/`, `?`, `#` or
    the end. It MUST NOT contain `@` (no user info). The host is either `[` IPv6 characters (hex digits, `:` and `.`) `]`
    or a non-empty run without `:`, `[` or `]`, optionally followed by `:` and 1–5 digits.
  - `http://` is accepted only when the host, ASCII-folded to lower case, is `localhost`, `[::1]` or
    `127.a.b.c` (each part 1–3 digits, ≤ 255). Any other http host gives `insecure_server`.
    Other syntax errors give `malformed` when parsing and `invalid_argument` when writing.
- The QR **never** carries the password or a vault key. Anyone who scans it still needs the password.
- Version: a prefix `raven-setup:v<n>?` with n ≠ 1 gives `unsupported_version`. Anything else that isn't
  `raven-setup:v1?` is `malformed`.

Vectors: `setup-qr.json` (`format`, `format_errors`, `parse`).

## 9. Error codes

This is a closed set. Ports map their errors onto these exact strings (the negative vectors' `"error"`).

| code | meaning |
|---|---|
| `bad_password` | empty after §2.1 |
| `bad_secret_key` | Secret Key syntax, alphabet, padding or checksum |
| `wrong_account` | the Secret Key's account id isn't the keyset's |
| `unlock_failed` | a keyset wrap failed its tag: wrong password or wrong Secret Key |
| `bad_keyset` | keyset structure or range (§5.3) |
| `unsupported_kdf` | the keyset's kdf `alg` is unknown |
| `unsupported_version` | unknown keyset `format`, envelope version byte, Secret Key version or setup QR version |
| `unknown_kid` | the envelope's kid isn't in the vault |
| `retired_kid` | an attempt to seal under a retired kid (§5.7) |
| `keyset_rollback` | the keyset is older than one this device accepted (§5.8) |
| `unknown_unlock_method` | a writer refusing a keyset with an unlock method it doesn't implement (§5.1, §5.5) |
| `plaintext_rejected` | a non-envelope value in an encrypted field while in strict mode (§6.4) |
| `insecure_server` | the setup QR server is `http://` on a non-loopback host (§8) |
| `malformed` | envelope, blob or QR syntax or structure |
| `decrypt_failed` | an AES-GCM tag failed (tampered, or the wrong item / type / field / kid / blob / order) |
| `invalid_argument` | a caller error: bad type/field pair, id, key length or kid |

## 10. Test vectors

The vectors are `shared/crypto/vectors/*.json`, all produced from fixed inputs by `generate.mjs`.

**Independence.** `generate.mjs` is a second implementation, written from this spec against node:crypto
(OpenSSL) and Buffer. It shares no code with the WebCrypto implementation: it has its own base64
strictness check (re-encode and compare), UTF-8 check, White_Space trimming, Secret Key codec, percent
codec, URL rule, keyset validation, and envelope and blob decoders. **Every negative vector's
`error` is computed by running the generator's own decoder.** The written label is only an
expectation, and generation fails if the two differ. The one shared dependency is Unicode NFKD
(`String.prototype.normalize`, ICU in both). The prepared bytes of every password vector were also
checked against Python's `unicodedata.normalize('NFKD', …)` with the §1 trim set (12/12 and 3/3
derivations agree). E2's Rust and Swift ports MUST run the negative vectors too, not just the positive ones.

| file | covers |
|---|---|
| `primitives.json` | RFC 5869 A.1 (HKDF) and RFC 7914 §11 (PBKDF2-SHA256), with the published values written as literals |
| `password.json` | §2.1: NFKD folding, the trim set, U+0085 trimmed, U+FEFF kept, U+00A8 (trim before NFKD), empty → `bad_password` |
| `secret-key.json` | §3 formatting and parsing; separators; bad checksum, length, alphabet, padding, version; dotless ı; U+FEFF |
| `keyset.json` | §4 intermediates; §5 setup, routine rotation, forward-compatible read, lost-device re-key, drop retired, progress; wrong password, wrong Secret Key, other account, old secrets after re-key, tampered wrap, wrap under another kid, unknown format / kdf, every §5.3 range and type rule, rollback; writers refusing unknown methods |
| `envelope.json` | §6 seal/open for every type and field, kid 1 and 2, empty and non-ASCII text, an upper-case id; flipped tag / ciphertext / wrapped IK, wrong item id, wrong type, swapped fields, changed kid, unknown kid, kid 0, unknown version, `"rv1:"`, truncation, bad / padded / non-canonical base64url, invalid UTF-8, every `invalid_argument` rule; detection; strict mode; lost-device item re-key; sealing under a retired kid |
| `blob.json` | §7 at 0 B, 1 B, short, an upper-case id, exactly 1 MiB, 1 MiB + 1 and 5 MiB; flipped tag / byte / salt, truncation inside and at a chunk boundary, last chunk cut to empty, short final chunk, header only, 3 bytes, reordered chunks, missing last flag, wrong kind, wrong blob id, legacy PNG, `type note`, unknown kind; lost-device blob re-key |
| `setup-qr.json` | §8 format and parse; https only, loopback http; unknown fields, `+`, lower-case hex; duplicate, missing, bad or non-UTF-8 percent-encoding, user info, non-http(s), remote http, bad / empty Secret Key |

The `seal` vectors and the keyset `create`, `rotate` and `rekey` entries list every random input, so
implementations can reproduce the exact output. Ports expose a test-only way to pass nonces and salts in.
Regenerate with `node shared/crypto/vectors/generate.mjs`, and check with `--check`. The TypeScript suite
(`shared/notesEngine/src/crypto/crypto.test.ts`) also asserts that the files equal a fresh generator run.

## 11. Measured cost of one unlock (PBKDF2-SHA256, 650000 iterations)

| where | time |
|---|---|
| node 24 WebCrypto (vitest), Apple M5 Pro | 44 ms |
| Playwright WebKit 26.6 (WKWebView's engine), same Mac | 68–75 ms |
| Playwright Chromium 153, same Mac | 38–40 ms |
| iPhone / iPad | not measured yet (E4b/E5 record it). Plan §4.5 expects ≤ 1 s |

This cost is paid once per unlock, not per launch, because the VK is remembered (D4). The vitest run prints
the figure (`[crypto] PBKDF2-SHA256 …`).

## 12. Changes from the plan (§2) made while writing this spec

1. **Keyset layout** (§5.1): the plan's flat `kdf` and `wrapped: "<b64>"` became `unlock.<method>.kdf`
   and `wrapped.<method>`. A recovery code (D10) then adds a method instead of changing the format. The
   wrap's AAD gains the method name: `raven keyset v1|2skd|<accountId>|<kid>`. Writers refuse unknown
   methods (§5.5).
2. **The item-key AAD binds the kid**: `raven ik v1|<type>|<id>|<kid>` (the plan has no `|<kid>`).
3. **Detection is the `rv1:` prefix** (§6.4), not the plan's `^rv1:[A-Za-z0-9_-]{120,}$` regex.
   Anything with the prefix fails closed. Strict mode refuses non-envelopes after `encrypted` is seen.
4. **Secret Key**: the plan shows 26 characters after the account id "+ checksum" without placing the
   checksum. Here it is a sixth 5-character group (a 25-bit SHA-256 checksum). The full key is
   `R1-AAAAAA-DDDDDD-DDDDD-DDDDD-DDDDD-DDDDD-CCCCC`.
5. **Password order**: trim, then NFKD. The plan listed NFKD first. This order matches 1Password, and
   the U+00A8 vector pins the difference.
6. **Revocation**: the plan's §2.7 says rotation plus a password and Secret Key change revokes a lost device.
   It doesn't, because the item keys stay the same (§5.5). Revocation is now its own procedure (§5.7):
   rotate the token, re-key the keyset with retired kids, give every item a new IK, re-encrypt every blob,
   then drop the retired kids.
7. **Rollback protection** (§5.8) is new.
8. **Setup QR**: https only. http is allowed for loopback hosts only (owner decision pending).
9. Added: kid 0 reserved, iteration bounds [650000, 10000000], id canonicalisation (§6.5), the exact
   White_Space set, ASCII-only case folding, and the error-code table (§9).

## 13. Not covered (stated plainly)

- A malicious server can withhold or delete items, and it can replay an individual item's older
  ciphertext. E2E protects confidentiality and per-item integrity, not freshness or completeness
  (plan §3.4). §5.8 only stops keyset rollback and the plaintext downgrade.
- A lost device keeps whatever it already had. Its local database is plaintext (D3), and its cached keys
  open the server's pre-re-key ciphertext if someone has a copy of that. §5.7 protects everything after
  the re-key.
- Sizes, timestamps, ids, flags, links and page layout stay visible (plan §3.4, D7).
- Nonce budget: each IK seals a few fields per save, and each VK seals one IK per field write. Both stay far
  below the 2^32 random-nonce limit per key. Blob keys are single-use (fresh salt).
