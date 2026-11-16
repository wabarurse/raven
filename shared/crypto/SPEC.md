# raven end-to-end encryption: format specification, version 1

Status: normative. This is phase E1 of `.claude/plans/2026-11-15-e2e-encryption.md`. The plan explains the
design and this file states the exact bytes. The TypeScript implementation is
`shared/notesEngine/src/crypto/`. The Rust (`shared/crypto/rust`) and Swift (`shared/crypto/swift`) ports
come in E2. All three MUST pass every file in `shared/crypto/vectors/` byte for byte, **including every
negative vector's error code**. If this file and a vector disagree, that is a bug: fix both in the same PR.

The keywords MUST, MUST NOT and SHOULD follow RFC 2119.

## 0. Primitives

Only these primitives are used, each taken from the platform's audited library: WebCrypto `crypto.subtle`
(TypeScript), CryptoKit + CommonCrypto `CCKeyDerivationPBKDF` + `SecRandomCopyBytes` (Swift), and **ring
0.17.14** (Rust, the version already locked in `tui/` and `desktop/src-tauri`; the plan's RustCrypto was
an alternative). Nothing is home-made.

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
- **Integers in JSON** are written as plain JSON integers: an optional `-` and digits, with no fraction and
  no exponent. Writers emit, for example, `650000`. Wherever this spec expects an integer (keyset `format`,
  `iterations`, `kid`, `activeKid`, `minClient`, `revision`; ledger `format`, `rekeyKid`, `retiredKids`), a
  number written **with a fraction or an exponent is refused even when its value is whole**: `650000.0`,
  `6.5e5`, `1.0` and `0e0` are errors (`bad_keyset` in a keyset, `malformed` in a ledger), and so is
  `650000.5`. The check is on how the number is **written**, so every port must see the literal, not just
  its value. TypeScript's strict parser returns such literals as boxed numbers that no integer check accepts.
  A number in a member the reader ignores (an unknown member, an extra file-meta member) may have any JSON form.
- **JSON parsers** (vectors, keysets, file meta, ledgers, anything decrypted): ports MUST use a JSON parser
  that preserves every code point in strings exactly. On Apple platforms that means `JSONDecoder` (or a parser
  written to this spec), **not** `JSONSerialization`: it silently drops a leading U+FEFF inside a JSON string.
  That breaks the U+FEFF password vector and would change decrypted file names, note titles and carried-over
  keyset fields. Swift clients (ravenh, the Capacitor plugin) MUST NOT run decrypted data through
  `JSONSerialization`.
- **Duplicate members are refused.** In any JSON object this spec reads (a keyset, decrypted file meta, a
  ledger, any nested object in them), a member name that appears twice is an error. Names are compared after
  unescaping, so `"state"` and `"\u0073tate"` are the same name. Parsers disagree on duplicates
  (`JSON.parse` and serde keep the last, Apple's JSONDecoder the first), so the same keyset could otherwise
  read differently on each port. The error is `bad_keyset` for a keyset and `malformed` for file meta and
  ledgers. The setup QR isn't JSON, but its query fields follow the same rule (§8). Readers MUST parse the
  JSON text themselves with a parser that detects duplicates, not a parsed object from a lenient parser.
  Trailing commas and trailing characters are errors too.
- **Lone surrogates are refused.** A JSON string whose `\u` escapes (or raw characters) leave a surrogate
  unpaired is an error (`bad_keyset` / `malformed`): a lone `\ud800`, a lone `\udc00`, or a reversed pair
  `\udc26\ud83d`. A high surrogate escape followed directly by a low surrogate escape (`\ud83d\udc26`) is one
  code point and is fine. This holds in every string, including members the reader otherwise ignores, because
  Rust and Swift strings can't hold a lone surrogate at all.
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

0. If the password contains a code point whose General_Category is `Cn` (unassigned, noncharacters
   included) or `Cs` (a lone surrogate, where the platform's strings can hold one), the error is `bad_password`.
1. Remove leading and trailing White_Space (§1).
2. Unicode NFKD.
3. UTF-8. If the result is empty, the error is `bad_password`.

**Unicode version.** Implementations MUST use Unicode 15.1 or later data for both step 0 and NFKD. Characters
assigned in Unicode never change their decomposition, so every such version prepares an assigned code point
the same way. Step 0 covers the rest: a code point that is unassigned in one platform's tables but assigned in
another's could normalise differently, so the library itself refuses it on every unlock and every write,
rather than relying on the UI. A platform with older data than another refuses a newly assigned character
with `bad_password`; it never derives a different key. (The password UI should also refuse such passwords
when they're chosen, so the owner never sets one that some device can't type.)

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
- **Below the top level**, format 1 has no extension points other than unlock methods and `wrapped` entries.
  Extensions MUST NOT add members inside `unlock.2skd`, its `kdf` object or a `vaultKeys` entry. Readers ignore
  any such members. A writer that **rebuilds** those objects (change secrets and re-key build a new
  `unlock.2skd.kdf` and new `vaultKeys` entries) drops them. A writer that **leaves an entry untouched**
  (rotate keeps the existing entries, drop-retired keeps the ones it doesn't remove) keeps it byte for byte.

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
  re-wrap every VK with fresh nonces. kids and `createdAt` stay as they are. An entry comes out with
  `retired: true` if the keyset flags it or the device's sticky set (§5.8) holds its kid. No item changes.
  The new `iterations` is `max(650000, current iterations)`. The same rule applies to the lost-device re-key (§5.7.2 step 2).
- **Routine rotation**: unlock, add VK `max(kid) + 1` wrapped under the same AUK, and set `activeKid` to it.
  Existing entries are kept, except that an entry whose kid is in the device's sticky retired set (§5.8) but
  isn't flagged gets `retired: true`. The returned vault treats the flags ∪ the sticky set as retired.
  **Writers never drop sticky retired kids** (vector *rotation keeps a sticky retired kid*).
  Items move to the new kid through the plan's re-encrypt path by **re-wrapping their existing item
  key**. Old VKs stay until no envelope uses them.
- **Routine rotation does NOT revoke anything.** A device that holds an old VK can still unwrap every
  item key, including the ones re-wrapped under the new kid (they are the same item keys). It can also
  still unwrap the new VK if it has the Secret Key and learns the password. To revoke a lost device, use §5.7.
- **Kids only grow.** A rotation or re-key takes `max(kid) + 1`. When kid 65535 is already used (retired
  or not), there is none, and both refuse with `kid_exhausted` before asking for the password. There is
  no wrap-around and no reuse of a dropped kid, because an old envelope under a reused kid would then
  open as current. At one rotation a day, the range lasts 179 years.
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

The lost device holds the Secret Key, the cached VKs, every item key it ever opened, the API token,
and (plan D3) a plaintext copy of the local database. Nothing can take back what is already on it. The
procedure makes sure that **no item key the lost device could know protects anything on the server
afterwards**, including trashed items and every blob. It also makes sure the device can't sync any more:
it can't pull, push, upload, or read the keyset.

**Design: one writer.** The procedure starts by rotating the API token, before anything is re-encrypted.
From then on only the device that runs the re-key (the **re-keying device**, exactly one per re-key) has
the new token. Every other device, the lost one included, gets 401 on every token-protected route. It can't
pull, push, upload or read the keyset until it is **re-enrolled** (§5.7.6) after the re-key has finished.
The owner's other devices therefore **don't sync at all for the whole re-key**, from step 1 until each is
re-enrolled. They keep working on their local copy, and their edits wait. So no device can upload under an old item key
while the re-key runs: concurrent old-key writes are impossible by construction, not handled case by case.
The rules in §5.7.1 stay as defence in depth, for a server that replays old data and for a device
enrolled by mistake.

#### 5.7.1 Item-key fingerprints and the never-again rule

```
fingerprint(IK) = hex( SHA-256( ASCII("raven ik fp v1|") ‖ IK ) )
```

An item key is **retired** when it was unwrapped from an envelope under a retired kid (§5.8: a kid the
keyset flags, or one this device has ever seen retired), or when a re-key replaced it. A retired item key
MUST NOT encrypt anything ever again, **fields or blobs**. `sealField`, `encryptBlob` and `rekeyBlob` take
the vault and refuse it with `retired_item_key`. The only way to write such an item is `rekeyItem`, which
draws a fresh key. Concretely:

- Opening an envelope under a retired kid returns `mustRekey: true`, and the vault records the key's
  fingerprint as retired (`openItemKey`, `openField`).
- `rekeyItem` records the item's old key as retired.
- The re-keying device persists every retired fingerprint in its ledger (§5.7.3), and `restoreLedger`
  reloads them into a new vault after a restart.
- Every device MUST drop any cached unwrapped item keys when it accepts a keyset whose set of retired kids
  changed. A key cached from before the re-key would not be recognised as retired. (The step-5 check
  also catches it, §5.7.4.)
- Before encrypting a blob, a device MUST re-read the item's current fields from the server and use the key
  they open to. It MUST NOT use a cached key. If they open with `mustRekey`, the upload is held exactly like a
  field save (next point).
- **Hold rule** (defence in depth; with one writer no other device can reach the server anyway): a device
  that wants to save a field **or upload a blob** of an item whose server fields open with `mustRekey`
  keeps the change locally (a dirty row, or a pending blob) and doesn't push it. During a re-key it waits
  for re-enrolment (§5.7.6). Outside a re-key (only possible if the server replays an old envelope,
  §5.7.5) it re-keys the item with `rekeyItem` first.

#### 5.7.2 Steps

1. **Rotate the API token first** (`RAVEN_API_TOKEN` on the server; the owner does this), and enter the new
   token on the re-keying device only. Nothing is re-encrypted before this. Every other device, the lost one
   included, now gets 401 ("api token rejected") on every token-protected route: sync pull/push, blob
   uploads, the keyset and hnote sync. It keeps working locally and keeps its unsynced edits. Two routes
   stay public by design (see the AGENTS.md auth invariant), because the public share pages embed them:
   `GET /api/files/{id}/content` and `GET /api/files/{id}/thumbnail`. Anyone who knows a file id can still
   download that file's **ciphertext** there. That includes the lost device, which already knows its ids.
   The bytes are `RVB1`. After step 4 they are under item keys the lost device never had, and until then
   they are only what it could already read. So this route leaks no plaintext, but it isn't a 401.
   **Review before re-keying:** everything the lost device pushed before step 1 is on the server as
   ordinary content, and step 4 re-keys it as genuine. The owner SHOULD check the changes made since the
   device was lost (notes, files and notebooks with an `updatedAt` after the loss), and undo unwanted ones,
   before step 4. Afterwards they are indistinguishable from the owner's own edits.
2. **Re-key the keyset** (`rekeyKeyset`). Generate a new Secret Key with the same account id. A new
   password is SHOULD, and required if the device might have seen it typed. Use a fresh kdf salt and derive
   the new AUK. Re-wrap every existing VK under it and mark each one `retired: true`. Add a new VK
   `max(kid) + 1` (§5.5, `kid_exhausted` if there is none), which becomes `activeKid`. Write with
   compare-and-swap on `revision`. The old Secret Key and old password no longer unlock anything.
3. **Snapshot.** Make a full pull, **trash included**. Deletes are soft: a trashed item is still on the
   server with its content and can be restored, so it is re-keyed like any other item.
   `beginRekey(keyset, snapshot, { localItemCount, declareEmpty })` creates the ledger with every item and the
   blobs the server lists for it. `localItemCount` is how many items the re-keying device's own local store
   holds, trash included. `declareEmpty` is true only when the owner explicitly confirms the vault is empty
   (§5.7.4). Before step 1, the re-keying device SHOULD finish a full sync, so that its local store holds
   everything. Persist the ledger.
4. **Re-key every item in the snapshot** (§5.7.3), whatever kid its fields carry and whether it is trashed or not.
5. **Verify on item keys and blobs** (§5.7.4) over a fresh full pull. Only a complete report produced by
   `verifyRekeyComplete` **on the re-keying device** lets `dropRetiredKeys` remove the retired VKs
   (otherwise `rekey_incomplete`). After that, old envelopes give `unknown_kid` everywhere.
6. **Re-enrol** the owner's other devices (§5.7.6).

The server (E3) SHOULD reject pushes of envelopes under a retired kid once step 2 has happened. Because of
§5.8, devices also refuse a server that serves the pre-re-key keyset again.

#### 5.7.3 Per item: an order that survives crashes and conflicts

The ledger is JSON that holds only ciphertext (envelopes) and fingerprints, never a raw key. The re-keying
device MUST persist it durably **after every state change and before the network step that follows**.
Its shape is **normative**, so any implementation can resume a ledger another one wrote:

```
{ "format": 1,
  "rekeyKid": <int>,                       activeKid created by step 2
  "retiredKids": [<int>, …],               the kids it retired
  "declaredEmpty": <bool>,                 §5.7.4; true only with "items": {}
  "items": { "<type>:<canonical id>": {    type note|file|hnote, id per §6.5
      "type": "<type>", "id": "<canonical id>",
      "state": "pending|sealed|pushed|done|gone",
      "keySources": [ { "<field>": "<rv1 envelope>", … }, … ],   oldest first
      "newEnvelopes": { "<field>": "<rv1 envelope>", … },        absent until sealed
      "oldIkFps": [ "<fingerprint hex>", … ],                     §5.7.1
      "newIkFp": "<fingerprint hex>",                             absent until sealed
      "blobs": [ { "ref": { "type", "itemId", "blobId", "kind" }, "state": "pending|uploaded|confirmed" }, … ]
  } } }
```

`format` other than 1 (an integer) → `unsupported_version` when restoring. A non-integer `format`, any other
shape error, an item key that isn't `"<type>:<id>"` of its item, an unknown state, a missing or non-boolean
`declaredEmpty`, `declaredEmpty: true` with any item, or a duplicate member (§1) → `malformed`. Member order is not significant. Writers emit the members above and nothing else, and readers
ignore unknown members. Vectors: `ledger.json`.
Each item moves `pending → sealed → pushed → done` (or `gone`), and each of its blobs moves
`pending → uploaded → confirmed`:

1. **Seal** (`prepareItem`). Open all the item's current server fields. They MUST all yield the same item
   key (`item_key_mismatch` otherwise). Draw a fresh item key and seal every field under `activeKid`. Record
   the server fields as a *key source* (the way back to the old key), the old key's fingerprint as retired,
   and the new fields, which are the durable copy of the new item key. Persist the ledger **and** write the
   new fields to the local database as a dirty row. Only then push.
2. **Push** the new fields with the plan's re-encrypt compare-and-swap. A trashed item stays trashed: the
   push changes the fields only. On success: `onFieldsPushed`, then persist.
3. **Conflict or resume** (`onFieldsConflict`). This applies when the server row isn't what was pushed: after
   a crash, or after a replay. If the server's fields already open to the job's new item key, the push had
   landed, so the item is `pushed`. Otherwise, take the server's plaintext and seal it with **the same new item
   key**, then persist and push again. The new key is never dropped, so a blob already uploaded under it stays readable.
4. **Blobs**, only once the item is `pushed`, which means its new key is durable on the server (`blobStep`).
   `blobStep` is given the blob as the server holds it. If the blob already opens under the new key (an upload
   from before a crash), there is nothing to upload. Otherwise it is decrypted under the newest key source that
   opens it, then re-encrypted under the new key with a fresh salt (§7.3). The upload MUST NOT overwrite the
   old ciphertext: the server keeps both (E3 provides a staged upload plus a commit).
5. **Confirm** (`confirmBlob`). Read the stored blob back from the server and check that it opens under the new key.
   Only then may the old ciphertext be deleted (`oldBlobDeletable`). When every blob is confirmed, the item is
   `done`. An item with no blobs is `done` once pushed (`finishItem`).

**`gone`** (`markGone`) means only that the row **no longer exists on the server at all** (purged). A trashed item
is never gone.

No order of crashes loses data. Before step 2 the server still has the old fields and old blobs. Between
steps 2 and 5 it has new fields and the old blob, and the ledger can recover the old key from a key
source. A reader in that window gets `decrypt_failed` on the blob, shows "attachment updating", keeps
its local cache and retries later. After step 5 everything is under the new key. A conflict never
swaps the new key for a third one.

#### 5.7.4 Step 5: complete means item keys and blobs, not kids

`verifyRekeyComplete(vault, ledger, fullPull)` runs over a full pull, trash included, with every blob the
server lists for each item. A blob is given as its first `blobKeyCheckLength(length)` bytes plus its length
(§7.4). It reports a problem for:

- any ledger item that isn't `done` or `gone`, or that is missing from the pull without being `gone`;
- any item whose fields don't all open to one item key, or that has a field under a retired kid;
- any ledger item whose fields open to a key **other than the new key the ledger recorded**. This catches a
  writer that sealed an item with a stale cached key after it was done;
- any item created after the snapshot whose key is one of the ledger's retired fingerprints;
- **any blob, including blobs the snapshot never listed, that doesn't open under its item's key** (§7.4: the
  header and first chunk are enough).

**An empty pull is not "done"** (fail closed). A server that withholds every item can hand the re-keying device
an empty snapshot at step 3 and an empty pull at step 5. Without more, that would "verify" a re-key that
re-encrypted nothing, and the retired keys would be dropped while every item is still under them. So
`verifyRekeyComplete` reports a problem when:

- the ledger has no items and isn't `declaredEmpty` ("empty snapshot: the vault was not declared empty"); or
- the ledger is `declaredEmpty` but the pull has items. The owner then starts the item phase again with a real
  snapshot.

A genuinely empty account finishes through the **declared-empty** path. `beginRekey` sets `declaredEmpty: true`
only when all three hold: the server's snapshot is empty, the device's **own local store** holds no items, and
the owner explicitly confirmed. Asking for it otherwise is `invalid_argument`. A withholding server can't
trigger it, for three reasons:
1. It controls only the pull. It can't change what the re-keying device already holds locally (D3: every
   device keeps a full local copy of what it has synced), so a device that holds items can't declare empty.
2. It can't answer for the owner.
3. The ledger never leaves the device, so the server can't edit `declaredEmpty` either.

A count reported by the server was rejected as the signal: it is exactly as unauthenticated as the pull it
would vouch for. The residual case is an account whose items this device never received at all, because the
server withheld them from the first sync. That falls under §13 (no completeness guarantee against a malicious
server). The owner's confirmation is what covers it.

`complete` is true only with no problems. `dropRetiredKeys(keyset, report, progress)` refuses
(`rekey_incomplete`) unless the report is complete and its `rekeyKid` is the keyset's `activeKid`. It
removes every entry whose kid is retired by flag or by the sticky set.

The report MUST come from `verifyRekeyComplete` on the re-keying device. Implementations MUST make that
structural: only the verifier can create a report, and `dropRetiredKeys` refuses anything else. A hand-built
`{complete: true, problems: []}` gets `rekey_incomplete`. Rust makes the type opaque (private fields, no
public constructor), Swift gives it an internal init, and TypeScript freezes each issued report and records it in a
module-private registry that `dropRetiredKeys` checks.

For a flagged item:

- If it was done, `reopenItem` sends it back to `pending`: its last new key joins the retired list and its
  last new fields become a key source. It is then re-keyed again from the server's current fields.
- An unknown or wrong-key blob is tracked with `trackBlob`, which sends a done item back to `pushed`. It then
  goes through `blobStep` and `confirmBlob`. Its old key is found among the item's key sources.

#### 5.7.5 A server replaying old envelopes

- **Before the drop**, an old envelope still opens (its kid is still in the vault). It returns `mustRekey: true`
  and its key is now retired, so `sealField` and `encryptBlob` refuse it. The item can only be written through
  `rekeyItem`, and the step-5 check flags it if it reappears on the server.
- **After the drop**, devices no longer hold the retired VKs (§5.8 makes them delete them), so an old envelope
  gives `unknown_kid` and shows "can't decrypt". A device that somehow still holds one treats every envelope
  under that kid as `mustRekey`, because retired kids are sticky (§5.8). That holds even when the
  (unauthenticated) keyset has dropped the flag or lists the kid again.
- Relabelling an old envelope with the new kid fails the item-key wrap (`decrypt_failed`), because the wrap's
  AAD binds the kid and the new VK is different.
- Replaying an item's older ciphertext under a current key (rollback of one item) stays out of scope (§13).

#### 5.7.6 Re-enrolling the owner's other devices

Only after the re-keying device has dropped the retired keys (step 5) does the owner enter the new token on
another device. That device then:

1. Enters the new Secret Key (Emergency Kit or setup QR, §8) and the password, fetches the keyset and unlocks
   (`unlockKeyset` with its persisted progress).
2. Accepts the keyset (`advanceProgress(progress, keyset, vault, keychainKids)`). Here `keychainKids` is
   every kid the device has stored in its Keychain. After a password unlock, the vault holds only the new
   keyset's kids, so without `keychainKids` an old Keychain key would be missed. Its sticky `retiredKids`
   now holds every kid the keyset flags, plus every kid it still had in the Keychain that the keyset no longer
   lists. It deletes those VKs from the Keychain (`kidsToForget(keyset, progress, vault, keychainKids)`) and
   drops every cached item key.
3. Pulls everything from the server, as usual.
4. **Re-seals its unsynced local edits** (dirty rows and pending blobs; D3 keeps them as plaintext locally).
   For an item that exists on the server, it uses the key the item's **current server fields** open to (the
   new key), never a cached one. For an item it created offline, it uses a fresh key. Then it pushes as usual,
   with normal conflict handling (plan §4.4). An edit to an item that is gone from the server is pushed as
   a new item with a fresh key.

The lost device is never re-enrolled. Even if it later got the new token, it would lack the new Secret Key
and password, so it couldn't unwrap the new VK.

Vectors:
- `keyset.json`: the `rekey_from` / `rekey` and `drop_retired_from` entries, `write_refusals`
  (`kid_exhausted`), and `progress_advance` (sticky retired kids, `forget_kids`).
- `envelope.json`: `rekey_vault`, `rekey`, `rekey_replay`, `sticky_retired`, `rekey_errors`, `rekey_conflict` and `seal_errors`.
- `blob.json`: `rekey`, `key_check` and `encrypt_errors`.

### 5.8 Rollback protection

The keyset is not authenticated as a whole, so a server could serve an older one: undo a rotation or a
re-key, clear a `retired` flag, or set `state` back so that clients accept plaintext again (§6.4). Each device
therefore persists three values: `highestActiveKid`, `sawEncrypted` and **`retiredKids`** (a set). It
refuses, with `keyset_rollback`, any keyset where:

- `activeKid < highestActiveKid`, or
- `sawEncrypted` is true and `state` ≠ `encrypted`, or
- `activeKid` is in `retiredKids`.

**Accepting a keyset** (`advanceProgress`) happens only for a keyset that passes those checks **and** that the
device has verified: its vault (from a password unlock that opened every wrap, or from VKs in the Keychain)
is for this account and holds the VK for this keyset's `activeKid`. Any other keyset leaves the values
unchanged and deletes nothing. A forged keyset with `activeKid: 65535` and a junk wrap therefore can't lock
the device out, and can't wipe its Keychain. On acceptance:

- `highestActiveKid = max(…, activeKid)`;
- `sawEncrypted ||= state == "encrypted"`;
- `retiredKids ∪= {kids the keyset flags retired} ∪ {held kids the keyset no longer lists}` (a drop).
  **Held** means the vault's kids ∪ every kid the device has stored in its Keychain (`keychainKids`), because a
  vault from a password unlock shows only the current keyset's kids. Only the vault verifies a keyset: a key
  that is merely in the Keychain doesn't count toward verification. **Retired kids are sticky**: once retired,
  always retired.

Then the device MUST delete from the Keychain every held VK whose kid is retired, whether flagged or sticky,
or no longer listed (`kidsToForget`, with the same `keychainKids`). Only the re-keying device keeps retired VKs, in memory, for the length
of the re-key. A vault is always built with retired = the keyset's flags ∪ the sticky set
(`effectiveRetiredKids`), so an envelope under a kid this device has seen retired opens with
`mustRekey: true`, whatever the keyset says.

The check runs on every keyset fetch, not only on password unlock (a device unlocked from the Keychain
still checks the keyset it syncs against). The only thing that clears `sawEncrypted` is the owner's
explicit "decrypt my notes" (plan §5.3), confirmed on each device. `state` itself isn't authenticated, so a server
can set `encrypted` early on a genuine keyset. That only turns strict mode on early (legacy plaintext shows as
"can't decrypt"); nothing is lost and the owner can clear it.

Vectors: in `keyset.json`, the `progress` entries (unlock checks, including a sticky retired kid and a retired
`activeKid`) and `progress_advance` (when to advance; `vault_held_kids` is the vault, `keychain_kids` the extra Keychain-only kids; `retired_kids`, `forget_kids`).

### 5.9 API rules every implementation follows

- **No test hooks in the public API.** The vectors need fixed nonces, salts, item keys, vault keys,
  `createdAt` values and a non-active `kid` (§6.1). Implementations expose those only to their tests, never
  through the public package API: a fixed nonce passed by an app reuses a GCM nonce. TypeScript uses `…With`
  functions that its package index (`crypto/index.ts`) doesn't export. Rust gates them behind a cargo
  feature. Swift makes them internal or `@_spi` and reaches them through `@testable`. The public writers take
  no nonce, salt, key or kid argument and always seal under `activeKid`.
- **The §5.8 state is a required argument.** `unlockKeyset`, `changeSecrets`, `rotateVaultKey`,
  `rekeyKeyset` and `dropRetiredKeys` take the device's progress, and `advanceProgress` and `kidsToForget`
  take `keychainKids`. There is no default, so a caller can't skip the rollback check or forget the Keychain by
  omission. A device that has never accepted a keyset passes the empty progress (`NO_PROGRESS`) and the
  empty list explicitly.
- **The step-5 report can't be forged** (§5.7.4).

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

Writers MUST seal under `activeKid`. Sealing under a kid the vault doesn't have gives `unknown_kid`, under a
retired kid gives `retired_kid`, and with a retired item key (§5.7.1) gives `retired_item_key`, checked in
that order after the arguments. Implementations expose an explicit `kid` option, which the vectors use (they seal
under kid 1 while kid 2 is active). It accepts any kid the vault holds that isn't retired. App code MUST NOT
pass it: apps always seal under `activeKid`.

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

Only `file` and `hnote` own blobs. `type = note`, or a kind that isn't one of the five above, gives
`invalid_argument`. The table shows how the apps use kinds. It is not a per-type restriction: any of the five
kinds is valid with either type (e.g. `file` + `drawing` derives a key and works). Writers SHOULD stick to the
table. Ids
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

The order above is normative for **whole-buffer** decoders, which know the length up front. A **streaming**
decoder can't apply the length-based checks of step 2 before it has read to the end. It MAY report
`decrypt_failed` for an earlier chunk before it reaches a structural error at the end: for example, input that
is tampered in chunk 0 *and* truncated to a final segment under 16 bytes. Either way, the blob is refused and
no unauthenticated plaintext is released. Every vector gives the same code in both modes.

### 7.3 Re-keying a blob (§5.7.3, steps 4–5)

Decrypt with the old IK (§7.2), then encrypt with the new IK and a fresh salt (§7.1). The blob's
`type`, `itemId`, `blobId` and `kind` don't change. The re-keyed blob gives `decrypt_failed` under the old IK.
This happens only after the item's re-keyed fields are on the server. The new ciphertext never overwrites
the old one, and the old one is deleted only after the stored new one has been read back and opened.

### 7.4 Checking a blob's key without reading all of it

`checkBlobKey(ik, ref, head, length)` takes the blob's first `min(length, 36 + 2^20 + 16)` bytes
(`blobKeyCheckLength`) and its total length:

- If `length ≤ 36 + 2^20 + 16` (a single chunk), the head is the whole blob, and it is decrypted per §7.2.
- Otherwise: the arguments are checked first (§7.2 step 0); no `RVB1` magic → `malformed`; the final-segment
  length worked out from `length` must pass the §7.2 step 2 rules → `malformed`; then chunk 0 is opened with
  `last = 0x00` → `decrypt_failed` if the key is wrong.

A head whose length isn't `blobKeyCheckLength(length)` gives `invalid_argument`. A passing check proves only
that the blob is under that key. It is what step 5 of §5.7 needs, not a full integrity check.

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
- Version: the prefix `raven-setup:v`, then one or more ASCII digits, then `?`, where the digits aren't exactly
  `1`, gives `unsupported_version`. That covers `v2`, `v10` and `v01` (leading zeros aren't `v1`). Anything else
  that doesn't start with exactly `raven-setup:v1?` is `malformed`, including `vx?` or a missing `?`.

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
| `retired_item_key` | an attempt to seal a field or encrypt a blob with an item key opened from a retired kid or replaced by a re-key (§5.7.1) |
| `item_key_mismatch` | an item's fields carry different item keys (§5.7.3) |
| `rekey_incomplete` | dropping retired keys without a complete item-key report for this re-key (§5.7.4) |
| `kid_exhausted` | kid 65535 is used, so no rotation or re-key is possible (§5.5) |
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
| `password.json` | §2.1: NFKD folding, the trim set, U+0085 trimmed, U+FEFF kept, U+00A8 (trim before NFKD), empty → `bad_password`; unassigned U+0378 / U+E0080 and noncharacters U+FFFF / U+10FFFF → `bad_password` |
| `secret-key.json` | §3 formatting and parsing; separators; bad checksum, length, alphabet, padding, version; dotless ı; U+FEFF |
| `keyset.json` | §4 intermediates; §5 setup, routine rotation, forward-compatible read, lost-device re-key, drop retired, progress, `progress_advance` (a forged activeKid 65535 changes nothing; sticky retired kids; `forget_kids`), a retired activeKid refused, `kid_exhausted`, rotation carrying a sticky retired kid into the keyset; `keyset_text` (keyset JSON text: duplicate members at the top level, inside kdf, inside a vaultKeys entry and via an escape, a trailing comma, trailing characters, integers written with a fraction or exponent, lone or reversed surrogate escapes → `bad_keyset`; a float in an unknown member and a surrogate pair are fine); wrong password, wrong Secret Key, other account, old secrets after re-key, tampered wrap, wrap under another kid, unknown format / kdf, every §5.3 range and type rule, rollback; writers refusing unknown methods |
| `envelope.json` | §6 seal/open for every type and field, kid 1 and 2, empty and non-ASCII text, an upper-case id; flipped tag / ciphertext / wrapped IK, wrong item id, wrong type, swapped fields, changed kid, unknown kid, kid 0, unknown version, `"rv1:"`, truncation, bad / padded / non-canonical base64url, invalid UTF-8, every `invalid_argument` rule; detection; strict mode; lost-device item re-key with item-key fingerprints; a replayed old envelope (`mustRekey`, `retired_item_key`, `unknown_kid` after the drop); a sticky retired kid the keyset no longer flags; fields with different item keys; conflict re-seal with the job's new key; sealing under a retired kid; `file_meta` (member order, extras, escapes and U+FEFF kept; duplicate members incl. via an escape, non-objects, a lone surrogate escape → `malformed`; a surrogate pair and an exponent number in an extra member are fine) |
| `blob.json` | §7 at 0 B, 1 B, short, an upper-case id, exactly 1 MiB, 1 MiB + 1 and 5 MiB; flipped tag / byte / salt, truncation inside and at a chunk boundary, last chunk cut to empty, short final chunk, header only, 3 bytes, reordered chunks, missing last flag, wrong kind, wrong blob id, legacy PNG, `type note`, unknown kind; lost-device blob re-key; `key_check` (header + first chunk) under the right and a wrong key; encrypting with a retired item key |
| `ledger.json` | §5.7.3 normative ledger: one ledger to read and restore; duplicate members (top level, inside an item, a duplicate item key), format 2, a string format, an item key that doesn't match, an unknown state, integers written `3.0` / `1e0` / `[1.0]`, a lone surrogate escape, `declaredEmpty` missing / non-boolean / true with items; `begin` (declare-empty allowed only with an empty snapshot and an empty local store); `completion` (declared empty + empty pull → complete; empty but not declared → incomplete; declared empty but the pull has an item → incomplete) |
| `setup-qr.json` | §8 format and parse; https only, loopback http; unknown fields, `+`, lower-case hex; duplicate (also of `sk` and of an unknown field), missing, bad or non-UTF-8 percent-encoding, user info, non-http(s), remote http, bad / empty Secret Key |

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
7. **Rollback protection** (§5.8) is new. Progress only advances from a keyset whose active VK the device holds.
8. **Setup QR**: https only. http is allowed for loopback hosts only (owner decision pending).
9. Added: kid 0 reserved, iteration bounds [650000, 10000000], id canonicalisation (§6.5), the exact
   White_Space set, ASCII-only case folding, and the error-code table (§9).
10. **Lost-device item keys** (§5.7.1–§5.7.5): retired item keys never seal again, the re-key runs from a
    persisted ledger in a crash- and conflict-safe order (fields before blobs, old blob deleted only after
    the new one is confirmed), and step 5 checks item keys, not kids.
11. **Kid exhaustion** is a defined error (`kid_exhausted`, §5.5), with no wrap-around.
12. **One writer during a lost-device re-key** (§5.7). The API token is rotated first, before anything is
    re-encrypted. Only the re-keying device has the new token, and every other device is re-enrolled
    (§5.7.6) after the drop. I chose this as the primary design rather than adding more per-case guards.
    Every gap found in review (field saves, blob uploads, pages added during the re-key) was a second device
    writing with an old item key while the re-key ran. Cutting every other device off from the server
    removes that whole class at once, and the token rotation was already step 1 of the plan's revocation.
    The cost is small: the owner's other devices stop syncing for the length of the re-key and keep their
    edits locally until re-enrolment. The per-case guards stay as defence in depth, because the server
    itself can still replay old data and a device could be enrolled too early:
    - `retired_item_key` for fields and blobs, and the hold rule;
    - sticky retired kids;
    - the step-5 check on item keys and every blob.
13. **Trash is re-keyed** (§5.7.2–§5.7.3). Deletes are soft, so a trashed item keeps its content on the server.
    `gone` is only for rows that no longer exist.
14. **Retired kids are sticky** (§5.8). Devices delete retired and dropped VKs from the Keychain, counting every
    kid they hold in the Keychain (`keychainKids`), not just the vault's kids.
15. **Clarifications from the E2 port** (PR #140). Each one states what the TypeScript already did, so no
    behaviour or vector changed:
    - JSON parsers keep every code point, so not `JSONSerialization` (§1);
    - Unicode 15.1+ NFKD data, and the UI rejects unassigned code points (§2.1);
    - unknown members below the top level (§5.1);
    - rewrap iterations `max(650000, current)` (§5.5);
    - a normative ledger JSON (§5.7.3);
    - the `kid` option is for vectors only (§6.1);
    - any blob kind with either type (§7.1);
    - streaming error order (§7.2);
    - `raven-setup:v01?` → `unsupported_version` (§8).
16. **From the E2 review** (PR #140):
    - duplicate JSON members are refused (§1);
    - unassigned and surrogate code points are refused by the library itself (§2.1 step 0), not only by the UI;
    - writers carry sticky retired kids (§5.5);
    - §0 names ring;
    - the API rules (§5.9) say that test hooks aren't public, the step-5 report can't be forged, and the
      §5.8 progress and `keychainKids` are required.
17. **JSON number and string forms** (§1, from the E2 port): an integer field written with a fraction or
    exponent (`650000.0`, `6.5e5`) is refused, and a lone-surrogate escape is refused, in all three languages
    (TypeScript used to accept both).
18. **Step 5 fails closed on an empty pull** (§5.7.4, from the E2 port). A genuinely empty account finishes
    through `declaredEmpty`, which needs an empty snapshot, an empty local store and the owner's confirmation.
    The ledger gains the required member `declaredEmpty`, and `beginRekey` takes `{ localItemCount, declareEmpty }`.

## 13. Not covered (stated plainly)

- A malicious server can withhold or delete items, and it can replay an individual item's older
  ciphertext. E2E protects confidentiality and per-item integrity, not freshness or completeness
  (plan §3.4). §5.8 only stops keyset rollback and the plaintext downgrade.
- A lost device keeps whatever it already had. Its local database is plaintext (D3), and its cached keys
  open the server's pre-re-key ciphertext if someone has a copy of that. §5.7 protects everything after
  the re-key.
- **Content the lost device pushed before the token was rotated** (§5.7.2 step 1) is on the server as
  ordinary content, and the re-key re-encrypts it as genuine. Nothing in the crypto can tell those edits
  from the owner's. The owner should review changes made since the loss before step 4.
- `GET /api/files/{id}/content|thumbnail` stay public by design (share pages embed them), so the lost
  device can still download ciphertext of files whose ids it knows, even after the token rotation. That
  ciphertext is either something it could already read (before step 4) or under item keys it never had (after).
- During a lost-device re-key, the owner's other devices don't sync at all until each is re-enrolled (§5.7.6).
- Sizes, timestamps, ids, flags, links and page layout stay visible (plan §3.4, D7).
- Nonce budget: each IK seals a few fields per save, and each VK seals one IK per field write. Both stay far
  below the 2^32 random-nonce limit per key. Blob keys are single-use (fresh salt).
