---
id: feat-e2e-encryption
date: 2026-11-15
status: plan (design check before build; build authorized by the owner 2026-11-15 23:29)
builds_on: [feat-sync-auth-token, feat-raven-tui-v2]
---

# End-to-end encryption for raven

Owner's direction (2026-11-15 23:29, verbatim, authoritative):

> build e2e encrpytion and ensure communication between the client and server remains the same and
> all the note data that is encrypted and decrypted on the client side just like how 1password does it.

This file is the plan and the inventory. It changes no code. Every phase below is its own PR.

## Summary (plain English)

Today the server can read every note, attachment and handwritten page. After this change it holds
only scrambled data. Your notes are locked by two secrets together, like 1Password: a **password** you
remember and a **Secret Key** that a device makes once and prints on an **Emergency Kit**. Either one
alone opens nothing. Each device unlocks once (password + Secret Key, or by scanning a QR code
from a device that's already unlocked), then keeps the key in the Keychain. Your apps talk to the
server as they do now: same addresses, same JSON. The fields just carry scrambled text instead of
your words. The server gains one small new address for the locked key bundle. Notes on your own
devices stay readable there, so search, backlinks, the graph, PDFs and the editor work as they do now.
What changes: public share pages unlock in the reader's browser with a key after `#` in the link (the
server never sees it), the server stops making PDF thumbnails, the anonymous whole-graph page goes
away, and **if you lose the password or the Secret Key, nobody can recover the notes, including
you and the server.** Existing notes get scrambled in place by one device, after a full backup, with a
way back until the final cleanup.

## 0. Defaults in force (each is an owner decision, §7; flip one by editing this table and its phase)

| # | default | phase |
|---|---|---|
| D1 | key derivation **PBKDF2-HMAC-SHA256, 650 000 iterations** (what 1Password uses; built into WebCrypto, CommonCrypto and RustCrypto, so no new crypto dependency) | E1 |
| D2 | cipher **AES-256-GCM** (WebCrypto, CryptoKit, RustCrypto `aes-gcm`) | E1 |
| D3 | each device's **local database and blob cache stay plaintext**, protected by the OS (FileVault, iOS Data Protection). Encryption happens where sync meets the server | E4–E6 |
| D4 | a device **remembers the vault key** in the Keychain. "lock" forgets it until the password is typed again. No idle lock in v1 | E4–E6 |
| D5 | share pages: **key in the URL fragment** (the part after `#`). One note plus its own attachments. `/share/graph` and `/share/graph/{id}` are retired | E7 |
| D6 | **server PDF thumbnails stop**. Clients draw them from the local blob | E3, E4 |
| D7 | timestamps, ids, flags, sizes and handwritten-page layout stay plaintext. **File name, MIME type and extension are encrypted** | E1 |
| D8 | refine keeps sending decrypted text **from the client** to OpenAI or Anthropic, with a one-line notice | E4, E6 |
| D9 | the setup QR carries server URL + API token + Secret Key, **never the password** | E4 |
| D10 | **no recovery** without password + Secret Key. No recovery code | E1 |
| D11 | raven (Capacitor) and ravenh **share one Keychain access group**, so the Secret Key is entered once per iPhone or iPad | E4b, E5 |
| D12 | after migration, plaintext leftovers (old MinIO objects, PDF thumbnails, Postgres dead rows, old `pg_dump`s) are **deleted 30 days after cleanup is approved**. The owner runs the steps | E9 |
| D13 | the **desktop app** runs the one-time migration | E8 |
| D14 | raven-tui keeps keys in the **macOS Keychain**. Elsewhere it uses `~/.raven/keys.toml` (0600, dir 0700) | E6 |
| D15 | the spec, vectors and Rust/Swift implementations live in **`shared/crypto/`** | E1, E2 |

## 1. Inventory: where note data crosses the wire or sits on the server

Read-only study of `main` at 78d42ed. "Leaks today" means the server can read it in plaintext.

### 1.1 Server (Go, `backend/`)

| # | what | where | leaks today | after E2E |
|---|---|---|---|---|
| S1 | notes table: `title`, `content` (tags = frontmatter in `content`, wiki links/embeds in `content`) | `shared/migrations/0001_init.up.sql`, `0013_note_titles.up.sql`, `0018_note_is_public.up.sql` | yes | ciphertext envelopes in the same columns |
| S2 | sync pull/push wire `SyncNote{title,content,…}`, `SyncFilePull/Push{name,mimeType,ext,…}` | `internal/sync/types.go`, `internal/sync/handler.go:26-30`, `internal/sync/service.go:49-234` | yes | same shapes, envelope strings |
| S3 | **server-made conflict copy**: `INSERT INTO notes (title, content) VALUES (oldTitle+" (conflict copy …)", oldContent)` and the `oldContent != n.Content` comparison | `internal/sync/service.go:160-172` | reads plaintext | breaks on ciphertext (suffix corrupts the envelope; the AAD binds the item id, so a copy under a new id cannot be decrypted; random nonces make every compare "different"). Replaced, §4.4 |
| S4 | title trigger `set_note_title` (default `new note (n)` + uniqueness scan on empty titles) | `0013_note_titles.up.sql` | reads titles | an envelope is never empty, so it never fires for new clients. Legacy plaintext titles from old clients are handled in §5 |
| S5 | `0015_note_titles_from_content` data migration (regex over `content`) | migrations | historical | already applied. No new content-reading migration may be written |
| S6 | REST notes CRUD `/api/notes` | `internal/notes/handler.go:21-26` | yes | no client calls it (grep: only `share` uses `notes.Service`). Stays, stores opaque strings |
| S7 | **share pages** `/share/note/{id}` (Markdown rendered on the server, wiki-link index, headings, aliases from frontmatter, embeds of other public notes) | `internal/share/{handler,service,index,markdown,page}.go` | yes, public notes | client-side render with fragment key, §4.1 |
| S8 | **share graph** `/share/graph` (every note's link shape, no names) and `/share/graph/{id}` (local graph with titles) | `internal/share/{graph,graph_page,subgraph}.go` | link structure of all notes, titles near a public note | cannot be computed from ciphertext. Retired (D5) |
| S9 | files table `name`, `mime_type`, `size_bytes`, `storage_key` (`files/{id}/original.{ext}`), `thumbnail_key` | `0001_init.up.sql`, `internal/files/repository.go:54` | name, type, size | name/mime/ext inside an envelope. Size stays |
| S10 | file bytes in MinIO via `PUT /api/sync/files/{id}/blob?ext&mime` (64 MiB cap) | `internal/sync/handler.go:71-100`, `internal/shared/storage.go` | yes | client-encrypted blob (`RVB1` stream format, §2.6) |
| S11 | **PDF thumbnails**: `pdftoppm` on upload → `files/{id}/thumbnail.png` | `internal/files/service.go:130-140,196-231`, `internal/sync/handler.go:92-99` | renders content | impossible on ciphertext. Dropped (D6) |
| S12 | `GET /api/files/{id}/content` (byte ranges) and `/thumbnail` are **public, no token** (share pages embed them) | `internal/shared/auth.go:23-33`, `internal/files/handler.go:101-121` | anyone with the UUID gets the plaintext | returns ciphertext. This exposure closes |
| S13 | REST files create (multipart) | `internal/files/handler.go:43` | yes | unused by current clients. Rejected once the vault is encrypted (§3.3) |
| S14 | hnotes table `title`, `layout`, `preview_key`; hnote_pages `position`, `template`, `drawing_key`, `preview_key`, `background_key`; hnote_page_images `x,y,width,height,rotation` | `0001`, `0003`, `0007`, `0008`, `0009`, `0019` migrations | title, layout | title becomes an envelope. Layout numbers stay plaintext (D7) |
| S15 | hnote sync `POST /api/hnotes/sync/push`, `GET …/snapshot`, `GET …/pull`, blob PUTs `…/blobs/{drawing|preview|background}` and `…/blobs/images/{imageId}` | `internal/hnotes/sync_handler.go:24-31`, `sync_service.go:20-311` (keys `hnotes/{id}/pages/{page}/drawing|preview.png|background.png|images/{img}.png`, `sync_service.go:108-119`) | PencilKit drawings, preview PNGs, PDF page backgrounds, inserted photos | `RVB1` blobs at the same keys |
| S16 | hnote REST `/api/hnotes…` list/get/patch/pages/blob GETs, `uploadPageDrawing`, `createPageImage` | `internal/hnotes/handler.go:23-41` | yes | desktop + tui read list/pages/previews (view-only), §1.2. Writes other than `is_pinned` rejected once the vault is encrypted |
| S17 | **server PDF import** `POST /api/hnotes/{id}/import-pdf` → `pdftoppm -r 150` | `internal/hnotes/service.go:397-470` | yes | clients already rasterize locally (`mobile/raven/src/screens/HnoteScreen.svelte:248`, `mobile/hnotes/ravenh/Store/HnoteRepo.swift:285`). Rejected once the vault is encrypted |
| S18 | hnote cover = page 0 preview key (key only, no bytes read) | `internal/hnotes/sync_service.go:121-135` | no | unchanged |
| S19 | links table (entity type/id pairs) `/api/links` | `0005_links.up.sql`, `internal/links/*` | which entity links to which (ids only) | stays plaintext (leak noted, §3.4) |
| S20 | **`ENCRYPTION_KEY`**: server-side AES-256-GCM for connection secrets (Linear/Google tokens), HMAC of OAuth state | `internal/shared/config.go:20,104-124`, `internal/shared/crypto.go`, `internal/connections/service.go:123,146,256`, `linear.go:254`, `cmd/api/main.go:33-35` | n/a, not note data | **unchanged and unrelated**. The server must decrypt these to call Linear, so they can't be end-to-end. E2E never uses this key |
| S21 | Linear issue lookup `GET /api/connections/linear/issues/{identifier}` | `shared/ui/src/lib/linearIssues.ts:9` | issue identifiers that appear in notes | unchanged (leak noted) |
| S22 | search, backlinks, title rules on the server | none. Spotlight, backlinks (`shared/notesEngine/src/knowledge.ts`), tui index are client-side | — | unchanged |
| S23 | `RAVEN_API_TOKEN` bearer auth | `internal/shared/auth.go` | — | stays as transport auth, separate from E2E |

### 1.2 Clients

| # | client | note data path | where |
|---|---|---|---|
| C1 | shared engine (desktop + mobile raven) | wire types. Pull writes plaintext rows into SQLite, push reads dirty rows, client conflict copy | `shared/notesEngine/src/sync/{wire,pull,push,scheduler,request}.ts`, `push.ts:118-140` (copy), `pull.ts:52-80` |
| C2 | shared engine local store | `notes(title,content,…)`, `files(name,ext,mime_type,…)`, `sync_state` (schema v1–v4) | `shared/notesEngine/src/local/{schema,repo,adapter}.ts` |
| C3 | file URLs + blob cache | `/api/files/{id}/content|thumbnail` | `shared/notesEngine/src/fileUrls.ts`, `local/repo.ts:66-67`, `sync/pull.ts:122`, `sync/push.ts:72` |
| C4 | Bridge blob ops (bytes move natively, never through JS) | `downloadFromUrl`, `uploadTo` | `shared/ui/src/lib/platform.ts:26-35`; desktop `desktop/src-tauri/src/blobs.rs:139-176`; Capacitor `mobile/raven/ios/App/App/Native/TwozeroNativePlugin.swift:154-190`; harnesses `desktop/e2e/harness.ts`, `mobile/raven/e2e/harness.ts` |
| C5 | desktop hnotes (view-only, online) | `GET /api/hnotes`, `/api/hnotes/{id}`, `/pages`; preview/background images fetched with the token into object URLs | `shared/ui/src/lib/data.svelte.ts:97-135`, `shared/ui/src/lib/apiImage.ts`, `shared/ui/src/features/hnotes/HnotePane.svelte:43` |
| C6 | mobile raven hnotes (writer) | snapshot hydrate, push manifest, native blob up/download, bookmark PATCH | `mobile/raven/src/hnotes/{sync,store,repo,files}.ts` (`sync.ts:103,207,216,243,262,265`), `ios/App/App/Hnote/HnotePageView.swift` |
| C7 | ravenh (writer) | snapshot hydrate, push, blob up/download, bookmarks; API token in Keychain | `mobile/hnotes/ravenh/Sync/{SyncClient,ApiClient,ApiToken}.swift` (`SyncClient.swift:137-231,243-336`), `Store/Blobs.swift:80,96`, `Store/HnoteRepo.swift` |
| C8 | raven-tui | port of C1/C2 in Rust (same SQL, test `the_statements_are_the_typescript_ones`), blob up/download, hnotes view-only, links | `tui/crates/raven-net/src/{sync,wire,api,remote,scheduler}.rs` (`sync.rs:208-268,376-500`), `raven-store/src/{schema,repo,blobs,settings,token}.rs` |
| C9 | share links | `/share/note/{id}`, graph paths | `shared/ui/src/lib/shareLinks.ts:20-26`, `tui/crates/raven-core/src/share_links.rs` |
| C10 | refine (decrypted text leaves the device) | desktop: Anthropic via Rust; tui: OpenAI | `desktop/src-tauri/src/refine.rs`, `shared/ui/src/lib/refine.svelte.ts`, `tui/crates/raven-net/src/refine/` |
| C11 | PDF export, image/PDF viewers, Quick Look | local blobs only | `desktop/src-tauri/src/pdf.rs`, `shared/ui/src/lib/attachments`, `tui/crates/raven-pages` |
| C12 | settings probe | `GET /api/sync/pull?since=` to test server + token | `shared/ui/src/features/settings/SettingsScreen.svelte:69`, `desktop/src/lib/selfTest.ts:63` |
| C13 | token storage today | desktop/mobile `localStorage` `twozero.apiToken`; ravenh Keychain (`kSecAttrAccessibleAfterFirstUnlock`); tui `settings.toml` | `shared/ui/src/lib/config.ts:53`, `ApiToken.swift:34`, `raven-store/src/settings.rs:24` |

The main design consequence of C4 and C11 is that **crypto sits at the sync boundary, in three
languages**. Notes and metadata get encrypted in TypeScript (shared engine) or Rust (tui) or Swift
(ravenh). Blob bytes get encrypted where they already move: Rust `blobs.rs` (desktop), Swift
`TwozeroNativePlugin` (raven iOS), Swift `Blobs.swift` (ravenh) and Rust `raven-net` (tui).
Viewers, export, search and the editor read the local plaintext cache and don't change.

## 2. Key design (1Password-style two-secret key derivation)

Normative details go in `shared/crypto/SPEC.md` in phase E1. This section is the design.

### 2.1 Secrets

- **Account password**: chosen by the owner. Prepared as Unicode NFKD, surrounding whitespace trimmed, then UTF-8.
- **Secret Key**: 128 random bits from the OS CSPRNG on the first device. Shown as
  `R1-AAAAAA-XXXXXX-XXXXX-XXXXX-XXXXX-XXXXX` (version `R1`, the 6-char public **account id**,
  26 Crockford base32 chars for 128 bits + checksum). It never goes to the server.
- **Vault key (VK)**: 256 random bits. It's the root for all data. Several can exist, each with an
  integer `kid` (key id), so the key can be rotated later.
- **Item key (IK)**: 256 random bits per note, file and handwritten notebook. It's wrapped by the
  VK and travels inside that item's envelopes. Per-item keys let a share link reveal exactly
  one item (§4.1). They also let a VK rotation re-wrap metadata without re-uploading blobs.

### 2.2 Account Unlock Key (AUK)

```
salt      = 16 random bytes (stored in the keyset)
p         = PBKDF2-HMAC-SHA256(password, HKDF-SHA256(ikm=salt, salt=accountId, info="raven 2skd v1 salt"), 650000, 32)   # D1
s         = HKDF-SHA256(ikm=secretKeyBytes, salt=accountId, info="raven 2skd v1 secret key", 32)
AUK       = p XOR s
```

This follows 1Password's published 2SKD: both secrets are needed. A server breach yields only a
blob protected by 128 random bits plus the password. The PBKDF2 cost matters only if the Secret Key
also leaks, for example a stolen device plus a server dump. Alternative D1: Argon2id m=64 MiB, t=3, p=1
(libsodium `crypto_pwhash` / RustCrypto `argon2`). The keyset records `kdf` and its parameters, so
switching later only re-wraps the keyset and touches no data.

### 2.3 Keyset (the only key material the server stores)

```json
{ "format": 1, "accountId": "AAAAAA", "kdf": {"alg": "pbkdf2-sha256", "iterations": 650000, "salt": "<b64>"},
  "vaultKeys": [{ "kid": 1, "wrapped": "<b64 nonce||ct||tag>", "createdAt": "…" }],
  "activeKid": 1, "state": "plaintext|migrating|encrypted", "minClient": 1, "revision": 7 }
```

`wrapped = AES-256-GCM(AUK, VK, aad="raven keyset v1|" + accountId + "|" + kid)`. A wrong password or
Secret Key shows up as a tag failure ("password or Secret Key is wrong"). There's no separate verifier.

### 2.4 Item envelope (fits in the existing string fields)

```
"rv1:" + base64url( 0x01 version || kid u16 || wrappedIK[60] || nonce[12] || ciphertext || tag[16] )
wrappedIK = AES-256-GCM(VK[kid], IK, aad="raven ik v1|" + type + "|" + itemId)            (nonce||ct||tag)
field ct  = AES-256-GCM(IK, plaintext, aad="raven field v1|" + type + "|" + itemId + "|" + field + "|" + kid)
```

- `type` is one of `note`, `file`, `hnote`. `field` is one of `title`, `content`, `meta`. The AAD binds every
  ciphertext to its item, field, key id and format version. So the server can't swap a title into another
  note, a title into a body, or a blob between pages.
- The AAD deliberately leaves out `updatedAt`. The server re-serializes timestamps (Postgres µs vs JS ms), so
  binding them would break decryption. They'd also give no rollback protection, because the server can replay
  an old (ciphertext, timestamp) pair as a whole. Rollback by a malicious server is out of scope (§3.4).
- Overhead is about 94 bytes before base64 (about 130 chars). A 20-char title becomes about 160 chars.
- Detection: a field is encrypted when it matches `^rv1:[A-Za-z0-9_-]{120,}$`. If a field matches but
  fails to decrypt, it shows as "can't decrypt". **It is never shown or pushed back as plaintext.**
- File `meta` plaintext = JSON `{"name","mime","ext"}` in the `name` field. The wire `mimeType` becomes
  `application/octet-stream` and `ext` becomes `rvb` (D7). A notebook's IK rides in its `title` envelope.
  Pages and images use the notebook's IK.

### 2.5 Nonces and limits

Every encryption uses a random 96-bit nonce. Each IK encrypts only a handful of fields per save. VK
wraps once per item. Both stay far below the 2^32 messages per key that random nonces allow.

### 2.6 Blob format `RVB1` (files, drawings, previews, backgrounds, page photos)

A STREAM construction in the style of age (Hoang et al.). It's a composition of audited primitives, not a new primitive:

```
"RVB1" || salt[32] || chunks…        chunk size 1 MiB plaintext (last may be shorter, never empty unless the blob is empty)
blobKey  = HKDF-SHA256(ikm=IK, salt=salt, info="raven blob v1|" + type + "|" + itemId + "|" + blobId + "|" + kind)
chunk i  = AES-256-GCM(blobKey, nonce = u88-be(i) || lastFlag(0x00|0x01), chunkPlain, aad="")
```

Chunk-wise encryption keeps memory flat on iOS (a 64 MiB video never sits in a WebView). Truncation
and reordering fail because of the counter and last flag. The 4-byte magic separates encrypted from legacy blobs
(PNG `\x89PNG`, PencilKit data, PDFs) during the mixed period. The plaintext size stays visible
within about 1 MiB / 16 B of overhead.

### 2.7 Devices, unlock, lock, storage

- **First device (setup)**: choose a password (zxcvbn-style strength hint, at least 10 chars), generate the
  Secret Key, VK and keyset, then `PUT /api/keyset`. The app shows the **Emergency Kit**: a one-page
  PDF with server URL, account id, Secret Key, a blank line for the password and a QR. It must be saved
  or printed, and the app checks this by asking for 4 characters of the Secret Key back before continuing.
- **New device, Emergency Kit route**: server URL + API token (as today), then Secret Key + password →
  `GET /api/keyset` → AUK → unwrap VK.
- **New device, QR route**: an unlocked device shows a QR (D9: `raven-setup:v1` + server URL + API token
  + Secret Key; never the password or VK). The new device scans it with the camera (iOS; desktop
  through Continuity Camera or typing). The owner still types the password. raven-tui can display
  the QR (half-blocks or graphics) for a phone to scan, but it can't scan one itself, so the tui
  types the Secret Key.
- **Unlock**: password (+ Secret Key from the Keychain) → VK. VK is held as a non-extractable
  WebCrypto `CryptoKey` in JS, a `SymmetricKey` in Swift, and a `Zeroizing<[u8;32]>` in Rust.
- **Remember (D4)**: the VK and Secret Key go into the Keychain as device-only items
  (`kSecAttrAccessibleWhenUnlockedThisDeviceOnly`; ravenh background sync, if added later, would
  need `AfterFirstUnlockThisDeviceOnly`). They're never synced to iCloud Keychain. After that the app opens
  without the password.
- **Lock**: Settings → "lock" (`:lock` in the tui) deletes the cached VK. The Secret Key stays. While
  locked, sync pauses ("locked: enter password") and **local notes stay readable and editable**
  (D3). Edits queue as dirty rows and push after unlock. With D3's alternative (encrypted local
  DB), lock would hide the notes too.
- **Where keys live**:

  | client | Secret Key + cached VK | API token (unchanged) |
  |---|---|---|
  | desktop (Tauri) | macOS Keychain via the Rust `security-framework` crate, new Bridge `keys` ops in `tauriBridge.ts` → `src-tauri/src/keys.rs` | localStorage (consider moving into Keychain, out of scope) |
  | raven iOS (Capacitor) | iOS Keychain via new `TwozeroNative` methods, access group shared with ravenh (D11) | localStorage |
  | ravenh | iOS Keychain (same group), alongside `ApiToken.swift` | Keychain |
  | raven-tui | macOS Keychain (`security-framework`), else `~/.raven/keys.toml` 0600 in a 0700 dir, refused if permissions are looser (D14). The dev dir `~/.raven/dev/` gets its own | `settings.toml` |

- **Password change**: unlock, then re-wrap the VK under the new AUK (`PUT /api/keyset`, compare-and-swap
  on `revision`). No data is touched. **New Secret Key**: same process plus a new Emergency Kit.
- **Rotation (key versioning)**: add VK `kid+1`, set `activeKid`, re-encrypt items through the
  re-encrypt path (§3.2) until none carry the old kid, then drop the old wrapped key. Blobs need only
  a new `wrappedIK` in their item's envelope. The blob is untouched because its key derives from IK. A
  compromised IK needs re-keying of that item (new IK, re-upload its blobs).
- **Revoking a lost device**: v1 has no per-device keys. Revocation = change password and Secret Key
  **and** rotate the VK (the lost device has the old VK cached). Document it as a single "lost a
  device" command in E8.
- **Lost password or Secret Key (D10)**: **there is no recovery without both the Secret Key and the
  password.** The server holds nothing that helps, and neither the owner nor any admin can decrypt.
  The one escape hatch is a device that's still unlocked: it can export notes and set a new password
  after re-entering the Secret Key. If every device is locked and either secret is gone, the encrypted
  data is lost permanently. The UI says exactly this during setup.

## 3. "Communication stays the same"

### 3.1 Unchanged

Every existing endpoint, method, status code and JSON shape stays as it is: `/api/sync/pull|push`,
`/api/sync/files/{id}/blob`, `/api/files/{id}/content|thumbnail`, all `/api/hnotes…`, `/api/links`,
`/share/note/{id}`. Encrypted fields carry the `rv1:` envelope string in the **same field**: `title`,
`content`, file `name`, hnote `title`. Blob routes carry `RVB1` bytes. The token header and the
401 behaviour stay too.

### 3.2 Additive surface (minimal, each justified)

| addition | why it can't be avoided |
|---|---|
| `GET /api/keyset`, `PUT /api/keyset` (body = §2.3 JSON, `If-Match: <revision>`, 409 on mismatch), table `keyset` (one row) in migration `0020_keyset` | A new device must fetch the wrapped VK. Storing it as a fake note would put it in every old client's list, where it could be edited, so it needs its own row. The server never interprets it beyond `state`, `minClient`, `activeKid` and `revision` |
| request header `X-Raven-Crypto: 1` from new clients on every sync/hnote request | The server needs it to tell old clients apart without changing JSON. When the keyset `state` ≠ `plaintext`, a request without it gets **426 `CLIENT_TOO_OLD`** ("update raven"). An old client then never downloads ciphertext as gibberish and never pushes plaintext or edited gibberish. Its dirty rows wait locally |
| push header `X-Raven-Reencrypt: 1` | Migration and rotation must replace a row **without changing `updated_at`**. Otherwise every offline device sees a stale base and makes conflict copies (§5.4). Rule: with the header, a row is replaced when `updated_at` is equal **and** the stored value is plaintext or carries an older `kid`. `sync_revision` is bumped so others pull. This is a compare-and-swap, safe against concurrent edits |
| `/share/note/{id}` HTML: when the note is an envelope, the server embeds the ciphertext in a `<script type="application/json">` plus the static decrypt/render script | No new route. The page decrypts with the fragment key (§4.1) |

### 3.3 Server behaviour switched by `keyset.state`

- `plaintext` (no keyset, or state plaintext): behaviour identical to today. This lets the backend deploy ahead of every client.
- `migrating` / `encrypted`: the 426 gate is on. Stale-base pushes of envelope rows are rejected rather than
  copied (§4.4). No `pdftoppm` on envelope or `RVB1` uploads. `import-pdf`, REST note/file create and
  hnote drawing/image REST writes return 409 `ENCRYPTED_VAULT`.
- `encrypted` only: pushes whose `title`/`content`/`name`/hnote `title` aren't syntactically valid
  envelopes with a known `kid` are rejected (422). Blob PUTs not starting with `RVB1` are rejected.
  This is defence in depth against a buggy client leaking plaintext.

### 3.4 What stays plaintext and what that leaks

| plaintext | leaks |
|---|---|
| ids, `createdAt`, `updatedAt`, `sync_revision` | how many items exist, when each was created and edited, editing rhythm |
| `isDeleted`, `isPinned` (bookmark), `isPublic` | trash, bookmarks, which notes are published |
| file `sizeBytes`, blob and ciphertext lengths | rough size of each note, attachment and drawing (a 3 MB photo looks like a photo) |
| hnote `layout`, page `position`/`template`, image `x,y,width,height,rotation`, `hasDrawing/hasPreview/hasBackground` | page counts, which pages have backgrounds (imported PDFs), where photos sit on a page |
| links table pairs (`/api/links`) | which items are explicitly linked to which (ids only) |
| Linear issue identifiers requested through the server, connection rows | that a note mentions a given issue |
| keyset (salt, kdf params, account id) | nothing usable without both secrets |
| request timing, IP, token use | when and from where devices sync |

Out of scope, stated plainly: a **malicious server** can withhold rows, replay old ciphertext
(rollback), delete data, or (for share pages) serve JS that steals a fragment key. E2E guarantees
confidentiality and integrity of each item against a server compromise. It does not guarantee
freshness or completeness.

## 4. Consequences (each with its recommended default)

### 4.1 Share pages (D5)
- "Make public" keeps setting `isPublic`. "Open in browser" builds `…/share/note/{id}#k=<base64url IK>`
  (`shared/ui/src/lib/shareLinks.ts`, `tui/crates/raven-core/src/share_links.rs`). Browsers never send
  the fragment, so it never reaches the server or its logs.
- The page decrypts in the browser (WebCrypto) and renders Markdown with a JS port of
  `internal/share/markdown.go` (golden tests carry over: same input, same HTML). Images and PDFs of
  **that note's own attachments** render because the public variant of the content envelope carries
  a `keys` map {fileId → fileIK}. That map only exists while `isPublic` is on, and it's encrypted under
  the note's IK, so only fragment holders see it. `[[links]]` to other notes render as inert text, the
  same as links to private notes today. `![[note embeds]]` render nothing.
- `/share/graph` and `/share/graph/{id}` show "not available for encrypted notes" and are removed in E9.
- "Make private" drops the `keys` map. A leaked link stops working because the server 404s while
  `isPublic` is false. "Re-key on unpublish" (new IK) is optional, default off.
- Alternative: published notes deliberately leave E2E and are stored in plaintext. Every current share
  feature would survive, but the "server never sees plaintext" promise would get an exception. Not recommended.

### 4.2 Refine (D8)
Refine runs on the client and sends the decrypted selection straight to OpenAI (tui) or Anthropic
(desktop). The raven server never sees it, but the provider does. Default: keep it, with a one-time
notice ("refine sends the selected text to OpenAI"). Alternative: disable refine while the vault is encrypted.

### 4.3 Server features that stop working
| feature | default |
|---|---|
| PDF thumbnails (S11) | clients render page 1 from the cached blob: pdf.js in `shared/ui`, PDFKit on iOS, `raven-pages` in the tui. `hasThumbnail=false` on the wire |
| server PDF import (S17) | already client-side. The endpoint returns 409 when encrypted |
| share graph pages (S8) | retired |
| share pages resolving links/embeds across notes (S7) | single note + own attachments |
| streaming a video by byte range from `/api/files/{id}/content` | clients download whole and play locally (they already cache). The share page decrypts whole files up to 64 MiB in the browser |
| any future server-side search, AI or indexing over notes | not possible. Everything stays on the client |

### 4.4 Conflicts
- **Notes**: in encrypted mode the server stops making copies (S3). A push whose `baseUpdatedAt` doesn't match
  the server row is **not applied**. The server returns the canonical row. The client decrypts it, compares
  plaintext with its own text, makes the "(conflict copy …)" note locally if they differ (the existing
  `push.ts:122-133` and its Rust twin), encrypts it as a new item and pushes it. Result: both texts survive.
  The server's version keeps the original id (today the newer edit kept it). Equal plaintext → no copy. That's
  why the compare must run on decrypted text: two encryptions of the same text never match.
- **Files and hnotes**: LWW as today. A blob is replaced as a whole (`RVB1` per upload).
- **Keyset**: compare-and-swap on `revision`. A losing device re-reads and retries.

### 4.5 Performance
- Unlock: one PBKDF2 at 650k iterations ≈ 0.3–1 s per device unlock (WebCrypto on an iPhone is the slowest
  case). It doesn't run per launch when the VK is remembered.
- Per item: one unwrap + one AES-GCM per field, microseconds. A full re-pull of 5 000 notes adds under 1 s.
  Unwrapped IKs are cached in memory by item id (cleared on lock).
- Blobs: about 1–2 GB/s AES-GCM natively. Chunked, so memory stays flat. The wire grows by about 16 B per MiB.
- Storage: titles grow by about 130 chars. Notes grow 33% from base64 plus about 130 B. No issue for Postgres.
- Budgets: `test:tui:perf` gains "unlock" and "decrypt 5 000 notes". The tui memory budget (53 MB live heap) must hold.

## 5. Migration of existing data

### 5.1 States
`S0 plaintext` (today) → `S1 migrating` (keyset exists, 426 gate on, mixed rows) → `S2 encrypted`
(no plaintext rows remain, strict validation) → `S3 cleaned` (plaintext leftovers purged).

### 5.2 Order (owner-run steps marked ✋; agents never touch production)
1. ✋ **Backup**: `pg_dump -Fc` of the `twozero` DB plus `mc mirror` of the `twozero2` bucket to a
   second disk, restore-tested on a throwaway stack (`docker-compose.local.yml` with its own `-p`).
   E8 ships the exact commands in `scripts/backup.md`.
2. Deploy backend E3. Still S0, so behaviour is identical. Old clients keep working.
3. Ship and install **all four clients** at E4–E6 versions. In S0 they behave as today, but they already
   read `rv1:`/`RVB1` and plaintext alike. ✋ Confirm every device (Mac, iPhone raven, iPad ravenh,
   tui) shows the new version in settings and has **no pending changes** (sync status idle).
   Pending changes are safe either way (§5.4), but idle devices make the rehearsal easier to check.
4. ✋ On the desktop: Settings → "encrypt my notes". The app makes its own local SQLite + blob copy
   (`raven-backup-<date>`), creates the keyset (`state=migrating`) and shows the Emergency Kit.
5. Migrator (desktop): pull everything (cursor 0 + hnote snapshot). For each row, encrypt and push with
   `X-Raven-Reencrypt: 1`, equal `updated_at` (compare-and-swap). Blobs: files go to a **new** key
   (`files/{id}/original.rvb`, the old object stays until S3). Hnote blobs are overwritten in place
   (every reader already understands both formats). Progress and resume come from the server: a crash
   restarts from step 5 and skips rows that are already envelopes.
6. Verify: server count of non-envelope rows = 0, non-`RVB1` blobs referenced = 0; a second
   device decrypts everything; per-item SHA-256 of plaintext matches the pre-migration copy. Then
   `PUT keyset state=encrypted`.
7. Other devices join (QR or Emergency Kit). Their local DBs stay as they are (D3). No local data
   migration is needed beyond the local schema bump: tui `settings.toml` gets an `[encryption]`
   section, and each SQLite gets one `sync_state` key `crypto_account`.
8. ✋ After ≥14 days of normal use and a fresh backup of the encrypted state: S3 cleanup (E9) deletes
   old `original.{ext}` objects and `thumbnail.png`s, purges MinIO object versions if versioning is on,
   runs `VACUUM FULL notes, files, hnotes` so dead plaintext tuples go, and (D12) deletes plaintext `pg_dump`s
   30 days later. Until then the backups **still contain plaintext**. That's the price of being able to roll back.

### 5.3 Rollback
- Before S3: on the desktop, "decrypt my notes" runs step 5 in reverse (re-encrypt path to `kid=0` =
  plaintext, CAS on `updated_at`), restores file storage keys and sets `state=plaintext`. Clients
  keep working because they read both formats. Deploying an older backend is also safe:
  ciphertext is opaque text to it, and only the 426 gate and conflict rule disappear.
- Disaster: restore the step-1 backup. Edits made since then are first exported from any device
  (its local DB is plaintext, D3) and re-imported.
- After S3 there's no plaintext rollback from the server. The local devices and the encrypted backup remain.

### 5.4 Mixed clients and long-offline devices
- **An old client in S1/S2** gets 426 on pull and push: "update raven to keep syncing". Its local data and
  dirty rows stay untouched, so nothing is lost and nothing is corrupted.
- **A new client in S0** behaves exactly as today.
- **A device offline for weeks**: its dirty rows carry `base_updated_at = T`. Migration kept `updated_at = T`,
  so its first push after unlock sees a matching base and applies normally, with no spurious conflict copy. If someone
  else really edited meanwhile, §4.4 keeps both texts. Its stale unencrypted pull cursor just re-pulls
  (re-encryption bumped `sync_revision`) and decrypts to the same text. If it comes back after S3, nothing
  changes for it: it never needed the deleted plaintext objects.
- **An old client that pushed plaintext just before the keyset was created** gets that row re-encrypted by the
  migrator (step 5 loops until zero), or the row is rejected by S1's gate once the keyset exists.
- **Hnote titles from the old server trigger** (`new hnote (n)`) or legacy plaintext titles get encrypted by step 5.

## 6. Phases (each its own PR, acceptance criteria and tests; audited libraries only)

Libraries: TypeScript **WebCrypto** (`crypto.subtle`: PBKDF2, HKDF, AES-GCM, `getRandomValues`), available
in WKWebView, Playwright WebKit and node ≥ 20, so no new npm package and no change to the alias list. Swift **CryptoKit** (AES.GCM,
HKDF) + **CommonCrypto** `CCKeyDerivationPBKDF` + `SecRandomCopyBytes`. Rust **RustCrypto** `aes-gcm`, `hkdf`,
`pbkdf2`, `sha2`, `zeroize`, plus `getrandom`. QR: `CoreImage` / AVFoundation on iOS, the `qrcode` crate in Rust.
If D1 flips to Argon2id: libsodium (`libsodium-wrappers-sumo` pinned in all three alias places, `swift-sodium`)
and RustCrypto `argon2`. No home-made primitives anywhere.

| phase | PR | contents | acceptance + tests |
|---|---|---|---|
| **E0** | plan: end-to-end encryption | this file | owner reviews §7 |
| **E1** | crypto: spec, vectors, TypeScript | `shared/crypto/SPEC.md`, `shared/crypto/vectors/*.json` (fixed seeds: 2SKD, keyset wrap, note/file/hnote envelopes, `RVB1` incl. 0 B, 1 B, exactly 1 MiB, 1 MiB+1, 5 MiB; negative vectors: flipped tag, wrong AAD item/field/kid/type, swapped fields, truncated chunk, reordered chunks, missing last flag, wrong password, wrong Secret Key, bad Secret Key checksum); `shared/notesEngine/src/crypto/` (framework-free, WebCrypto injected via `configureSync`-style adapter) | vitest runs every vector, positive and negative. Envelope regex/detection tests. No platform imports in `shared/` (invariant). typecheck 0/0 |
| **E2** | crypto: Rust and Swift | `shared/crypto/rust` crate `raven-crypto` (path dependency of `desktop/src-tauri` and the `tui` workspace); `shared/crypto/swift` SPM package `RavenCrypto` (added to ravenh and raven iOS Xcode projects) | `cargo test` and XCTest load the **same** vector files and pass all of them. A CI script `npm run test:crypto` runs all three and diffs the produced outputs byte for byte. clippy -D warnings. Secrets have redacted `Debug` |
| **E3** | backend: keyset, gate, encrypted mode | migration `0020_keyset` (+down); `internal/keyset` (GET/PUT, CAS); `X-Raven-Crypto` 426 gate; `X-Raven-Reencrypt` CAS rule in `sync/service.go` and `hnotes/sync_service.go`; stale-base reject for envelopes (replaces S3 copy in encrypted mode); envelope/`RVB1` syntax validation in S2; skip `pdftoppm`; 409 on import-pdf/REST writes; share page embeds ciphertext + static script; graph pages "not available" | `go test`: S0 behaviour byte-identical to today (golden responses); 426 matrix; CAS cases (equal ts + plaintext → replace, equal ts + envelope same kid → no-op, newer kid → replace, different ts → no-op); stale-base reject; strict mode rejections; keyset CAS 409. Container proven: `docker compose -p … up --wait`, `/health`. `go vet` clean |
| **E4a** | desktop + shared engine | encrypt/decrypt in `sync/push.ts`, `sync/pull.ts` (decrypt before the local write; conflict compare on plaintext); file meta envelope; Bridge `blob.downloadFromUrl/uploadTo` gain `{ key, aad }` → `blobs.rs` uses `raven-crypto` streaming; `keys` Bridge ops → `keys.rs` (Keychain); `apiImage.ts` decrypts hnote previews; setup/unlock/lock/Emergency Kit (PDF via existing `pdf.rs`)/QR display in `shared/ui/src/features/settings`; sync status "locked" and "update raven"; local PDF thumbnails; both harnesses implement the new Bridge ops | vitest: push/pull round trip encrypted against a fake API; conflict copy on decrypted compare; "can't decrypt" never pushes. Playwright: setup → Emergency Kit → lock → unlock; harness API store contains **no canary plaintext** (a unique string in the note, the file name and the file bytes is grepped across every request body). `cargo test` for blobs/keys. Full verification loop green |
| **E4b** | raven iOS (Capacitor) | `TwozeroNativePlugin` blob encrypt/decrypt streaming (RavenCrypto) + Keychain methods (access group, D11); `mobile/raven/src/hnotes/sync.ts` envelopes for hnote title, `RVB1` blobs; QR scan (AVFoundation) | mobile vitest (node:sqlite) hnotes encrypted round trip; e2e mobile canary test; `npm run test:ios` self-test gains "decrypt fixture vault"; gesture matrix untouched and green |
| **E5** | ravenh | `SyncClient.swift` hydrate/push/pull envelopes, `Blobs.swift` streaming `RVB1`; `KeyStore.swift` beside `ApiToken.swift`; setup/unlock/lock/QR scan in settings (raven look, lowercase) | `ravenhTests/SyncTests` with `TestStack` URLProtocol mock: canary never leaves in plaintext, decrypts the vectors' fixture vault, old-format blobs still readable; UI smoke: unlock flow; full `npm run test:ravenh` incl. gesture matrix green |
| **E6** | raven-tui | `raven-net` sync/remote encrypt/decrypt (keep `the_statements_are_the_typescript_ones` true), blob streaming, hnote preview decrypt; `raven-store` key storage (Keychain / 0600 file, permission check); `:unlock`, `:lock`, `:encryption` page; QR rendering for phone setup | `check:tui` green incl. new snapshots reviewed; pty test: unlock with wrong/right password; `test:tui:sync` extended: tui ↔ shared engine encrypted round trips on the real Go API with a Postgres + MinIO canary grep; perf budgets hold |
| **E7** | share pages client-side | JS renderer (port of `markdown.go` with its golden cases), fragment key, attachment `keys` map in public envelopes, share link builders | Go + vitest golden HTML parity; Playwright opens a share URL against a local API stack: renders with the key, shows "missing key" without it, the server access log never contains `#k=` |
| **E8** | migration + rollback tooling | desktop "encrypt my notes" / "decrypt my notes" / "lost a device" (rotate); `scripts/backup.md` (owner commands); migrator resume; verification report | Rehearsal on a throwaway stack seeded with a synthetic copy shaped like production (notes with frontmatter/links, files incl. a 60 MiB video and PDFs, multi-page hnotes with backgrounds): kill the migrator at every step and resume; verify hashes; offline-device scenario (dirty plaintext edits made before migration push afterwards with **zero conflict copies**); old-client 426 scenario keeps dirty rows; full rollback returns byte-identical plaintext |
| **E9** | rollout + cleanup | rollout checklist (§5.2), memory-bank + AGENTS.md updates; S3 cleanup command (owner-run), removal of graph share code and server thumbnail code once S2 is reached | checklist signed off by the owner in this plan's findings; post-cleanup canary scan of a restored backup shows no plaintext |

Order: E1 → E2 → E3 → (E4a, E5, E6 in parallel; E4b after E4a) → E7 → E8 → E9. Nothing turns encryption on
until E8's button is pressed, so E1–E7 can merge to `main` safely.

## 7. Decisions for the owner (default in **bold**)

1. **D1 key derivation**: **PBKDF2-SHA256 650k** (no new deps, 1Password's choice) / Argon2id 64 MiB, t=3 (stronger if a device is stolen, adds libsodium in two places).
2. **D2 cipher**: **AES-256-GCM** / XChaCha20-Poly1305 (libsodium everywhere).
3. **D3 data on your own devices**: **plaintext, protected by FileVault / iOS encryption** (everything keeps working, much smaller build) / encrypted local DBs too, which is fully 1Password-identical (SQLCipher in four stores, lock hides notes, roughly doubles the work; could be a later phase).
4. **D4 lock**: **remember on each device, manual lock** / also lock after idle and ask for the password every N days / Face ID / Touch ID gate (later phase).
5. **D5 share pages**: **key after `#`, one note + its attachments, graph share pages retired** / public notes stored unencrypted so every share feature survives.
6. **D6 PDF thumbnails**: **drawn on each device** / none.
7. **D7 visible metadata**: **hide file names, types and extensions. Sizes, dates, flags and page layout stay visible** / also pad sizes (more storage, more work).
8. **D8 refine**: **keep, with a notice that text goes to OpenAI/Anthropic** / turn it off when encrypted.
9. **D9 setup QR**: **server + API token + Secret Key, never the password** / Secret Key only.
10. **D10 recovery**: **none: lose the password or Secret Key and the notes are gone** / a printed recovery code that also unlocks (weaker, but survives a forgotten password).
11. **D11 iPhone/iPad**: **raven and ravenh share the key (enter once per device)** / separate.
12. **D12 plaintext backups**: **delete 30 days after cleanup** / keep longer (they hold plaintext until deleted).
13. **D13 migrating device**: **the Mac desktop app** / raven-tui.
14. **D14 raven-tui key storage**: **macOS Keychain, else a 0600 file** / always the file.
15. **D15 code location**: **`shared/crypto/{SPEC.md,vectors,rust,swift}`** + TS in `shared/notesEngine/src/crypto`.

## 8. Risks

1. **Permanent loss**: a forgotten password or a lost Emergency Kit means the notes are gone for good. Mitigation: the kit check at setup, plaintext on every device (D3), and an export from any unlocked device.
2. **Mixed clients corrupting data**: an old client editing ciphertext as text. Mitigation: the 426 gate from S1, and S2 strict validation.
3. **Server conflict-copy path** (S3) breaks envelopes if it ever runs on them. Mitigation: the E3 rule + a test, and the AAD makes a broken copy fail loudly instead of leaking.
4. **Plaintext residue**: Postgres dead tuples/WAL, MinIO versions, old dumps, `thumbnail.png`. Until S3 + D12 the server still holds history in plaintext.
5. **Four implementations drifting** (TS, Rust ×2 hosts, Swift ×2 hosts). Mitigation: one vector set, one byte-diff check, no per-client format decisions.
6. **Timestamp re-serialization** silently breaking decryption, if it were in the AAD. Avoided by design (§2.4), with a test that round-trips through the real Go API.
7. **Key material in logs and crash reports**. Mitigation: redacted `Secret` types (the existing tui pattern), never logging envelopes, a grep test.
8. **iOS memory** with large blobs. Mitigation: native chunked streaming, never base64 through the WebView.
9. **Share page trust**: the server serves the decrypting JS, so a compromised server could steal the key of a link someone opens. This is inherent to web E2E and limited to that one public note.
10. **Rollout ordering**: turning encryption on before every device runs the new version locks the stragglers out (426) until they update. No data is lost, but sync stops on those devices.

## 9. Phase notes

### E3 (backend), 2026-11-16

Built in `backend/internal/keyset` (envelope/RVB1 syntax, keyset store + routes, the gate) plus the
sync, hnote sync, files and share packages; migration `0020_keyset` (+down). The exact contracts, for
E4–E8 to code against:

- **`GET /api/keyset`** → `{"data": <keyset>}` with `ETag: "<revision>"`, or `{"data": null}` with
  `ETag: "0"` while there is no keyset. **`PUT /api/keyset`** needs `If-Match: <revision>` (`7`, `"7"`
  or `W/"7"`; `0` creates the first keyset): 428 `PRECONDITION_REQUIRED` without it, 409
  `KEYSET_CONFLICT` when it isn't the stored revision, 400 `VALIDATION` for a body the server can't
  read. The server owns the counter: it stores the body with `revision = If-Match + 1` (the first
  stored keyset is revision 1) and returns what it stored. It reads only `format` (= 1), `state`,
  `minClient` (≥ 1), `activeKid` (listed, not retired) and the `vaultKeys[].kid`/`retired` pairs (kids
  unique, 1…65535). Everything else, unknown fields included, is kept as sent. Both routes sit behind
  `RAVEN_API_TOKEN` and are never 426-gated (an old client must be able to learn it is old).
- **426 gate**: `/api/sync/*` and `/api/hnotes*` need `X-Raven-Crypto: <n>` with n ≥ max(1, `minClient`)
  once `state` ≠ `plaintext`; otherwise 426 `CLIENT_TOO_OLD`. No keyset or `state: plaintext` changes
  nothing (proved by `TestS0ResponsesIdenticalToPreE3`: the same old-client script against the pre-E3
  wiring, the E3 wiring with no keyset, and with a plaintext keyset gives identical responses). Not
  gated, as the plan lists only sync/hnote: `/api/notes`, `/api/files…`, `/api/links`, `/api/keyset`.
  CORS now allows `If-Match`, `X-Raven-Crypto`, `X-Raven-Reencrypt` and exposes `ETag`.
- **409 `ENCRYPTED_VAULT`** once `state` ≠ `plaintext`: **every** mutating request (POST, PUT, PATCH,
  DELETE) on `/api/notes*`, `/api/files*` and `/api/hnotes*` (review fix: `PATCH /api/notes/{id}` used to
  slip through and overwrite ciphertext with plaintext). The exceptions are the sync protocol, which has
  its own strict-mode and compare-and-swap checks (`/api/hnotes/sync/push`, the hnote sync blob PUTs;
  `/api/sync/*` is a different prefix), and a `PATCH /api/hnotes/{id}` whose body is only `is_pinned`.
  No current client uses any of the refused routes. `cmd/api/routes_test.go` walks the production route
  table in the encrypted state: every mutating route must be refused, on the sync allowlist, or on an
  explicit "stores no content" list (`/api/links`, `/api/connections…`), so a new route fails the test
  until it is classified.
- **One envelope classifier** (review fix): on the server a value is ciphertext only when it parses as an
  envelope (`keyset.IsEnvelope` = `EnvelopeKid` succeeds: prefix, canonical base64url, version 1,
  ≥ 91 bytes, kid ≠ 0). The conflict rule, rollback checks, the rollback rule, the envelope count and the
  share pages all use it. Text a person typed that merely starts with `rv1:` is plaintext everywhere:
  it rolls back, it doesn't block `migrating → plaintext`, it still gets today's server conflict copy
  with no keyset, and it still shares. Clients keep the prefix rule (SPEC §6.4), because they then try
  to open the value.
- **Server conflict copy (S3)**: a push whose `baseUpdatedAt` is set and ≠ the stored `updated_at` is
  **not applied** when any of stored title/content or pushed title/content is an envelope; the response
  carries the canonical server row and `applied.notes` doesn't count it (§4.4). This holds in every
  state, not only migrating/encrypted, so ciphertext is never copied even after a state rollback, while
  an account whose rows are all plaintext keeps today's server copy byte for byte. Trashed rows are
  included (a stale base against a trashed envelope row is refused too).
- **`X-Raven-Reencrypt: 1`** (notes, files, hnotes): replaces a row only when the pushed `updatedAt`
  equals the stored one **at millisecond precision** (JS clients drop Postgres' µs, §2.4) and the
  pushed row's kid > the stored row's kid. A row's kid is the lowest of its fields, with plaintext (and
  text that merely starts with `rv1:`) = 0. Pushed fields must be valid envelopes in every state (422),
  a note needs its title (400), rows the server lacks are skipped (never created). Only the encrypted
  fields change; flags, trash and `updated_at` stay; `sync_revision` bumps. A file re-encrypt also
  moves `storage_key` to `files/{id}/original.{ext}` (`.rvb`) and rewrites `mime_type`, `thumbnail_key`
  and `size_bytes` from the push. An hnote re-encrypt manifest may carry hnote rows only (400 with
  pages/images/deletes). Hnotes have no `sync_revision`, so other devices don't re-pull a re-encrypted
  title through the delta pull; harmless, since their local copy is plaintext (D3).
- **Strict mode** (`state: encrypted`): note title/content, file name and hnote title must be envelopes
  under a listed, **non-retired** kid (SPEC §5.7.2's SHOULD), and blob PUTs must start with `RVB1`;
  otherwise the whole batch gets 422 `ENCRYPTION_REQUIRED` before anything is written. A `null` title
  (keep the server's) passes.
- **Thumbnails of encrypted files** (review fix): a file row whose name is an envelope never gets a
  `thumbnail_key`, whatever `hasThumbnail` says. This covers normal pushes and re-encrypts, so
  `/api/files/{id}/thumbnail` (no token) 404s instead of serving the PNG rendered from the plaintext
  original. The object itself goes in the sweep.
- **Keyset hardening** (review fix): every PUT also checks the shape. It needs an `accountId` of 6
  Crockford characters and a `unlock.2skd.kdf.alg`; for `pbkdf2-sha256` it also needs iterations in
  [650000, 10000000] and a canonical 16-byte salt. Every vault key needs a canonical 60-byte
  `wrapped.2skd` and a `createdAt`. A future kdf name passes. Failures are 400.
  It also checks the succession against the stored keyset (409 `KEYSET_SUCCESSION`):
  - the account id never changes;
  - `activeKid` never goes down;
  - a non-retired kid never disappears (only drop-retired removes kids);
  - a retired kid never comes back un-retired.

  Every stored revision is appended to `keyset_history`, which is append-only by trigger, in the same
  transaction, so a bad write can be undone by hand. The `0020` down migration refuses while `keyset`
  or `keyset_history` has rows. The `0021` down migration refuses while a stage isn't finished or
  aborted. golang-migrate then needs `force` to clear the dirty flag.
- **Server rendering**: no `pdftoppm` on sync file blobs once `state` ≠ `plaintext` or when the bytes
  start with `RVB1` (`hasThumbnail: false`); REST file create skips it for `RVB1`; import-pdf refuses
  `RVB1` bytes in any state.
- **Share pages** (deviation, by the owner's E3 brief: share-page changes belong to E7): instead of the
  E3 row's "embed ciphertext + static script" and "graph pages not available", E3 only keeps envelope
  notes out of the share index (links, aliases, headings, embeds) and both graphs, and a public envelope
  note shows a plain "encrypted note, open it in raven" page. Plaintext notes render exactly as before.

- **Keyset state machine and rollback** (closes the gap the first E3 pass left for E8). `PUT /api/keyset`
  enforces these transitions (409 `KEYSET_TRANSITION` otherwise):

  | from \ to | plaintext | migrating | encrypted |
  |---|---|---|---|
  | no keyset | ✓ | ✓ | ✗ |
  | plaintext | ✓ | ✓ | ✗ |
  | migrating | ✓ only when no valid envelope is left (409 `ROLLBACK_INCOMPLETE`) | ✓ | ✓ |
  | encrypted | ✗ | ✓ only with `X-Raven-Rollback: 1` (409 `ROLLBACK_NOT_CONFIRMED`) | ✓ |

  "Valid envelope left" counts every note title/content, file name and hnote title, trash included, that
  passes the key-free envelope check (text that merely starts with `rv1:` doesn't count). No new state
  value was added: a fourth state would make every E1 client reject the keyset (`bad_keyset`, SPEC
  §5.3 step 8), so "rolling back" is `migrating` entered from `encrypted` with the confirmation header.
  The rollback itself is **`X-Raven-Reencrypt: rollback`** on `/api/sync/push` and `/api/hnotes/sync/push`.
  It is the same compare-and-swap as the forward re-encrypt with the direction reversed. A row is
  replaced when `updated_at` is equal (at ms precision) and the stored row still carries an envelope
  while every pushed field is plaintext. A file's `storage_key` moves back to `original.{ext}`, whose
  plaintext object is still there before S3 (§5.3). It is allowed **only while the state is `migrating`**:
  with no keyset, `plaintext` or `encrypted` it answers 409 `ROLLBACK_NOT_ALLOWED`, and a pushed envelope
  gets 422 `PLAINTEXT_REQUIRED`. Any other `X-Raven-Reencrypt` value is a 400, so a typo never falls back
  to an ordinary push. The forward mode (`1`) keeps requiring envelopes, and strict mode still refuses
  plaintext on every path. So **in the encrypted state no request can put plaintext on the server**.
  Leaving it takes the token, the current keyset revision (compare-and-swap) and the explicit header.
  The server can't authenticate the owner beyond the token. The real guard against a token holder
  downgrading is still each client's §5.8 rule: a device with `sawEncrypted` refuses a non-`encrypted`
  keyset until the owner confirms "decrypt my notes" on it. These server rules are defence in depth.
  Order for E8: `PUT keyset state=migrating` + `X-Raven-Rollback: 1` → rollback pushes (and plaintext blob
  PUTs, allowed outside strict mode) until zero envelopes remain → `PUT keyset state=plaintext`.
  **File rollback needs its plaintext blob on the server** (re-review fix). Before a file row's
  `storage_key` moves back to `files/{id}/original.{ext}`, the server HEADs that object. If it's missing
  (for example `api sweep -apply` already removed it), the push gets 409 `ROLLBACK_BLOB_MISSING` and
  nothing is written. `ext: rvb` gets 422. A thumbnail key whose object is gone is dropped rather than
  re-pointed. So E8's "decrypt my notes" does blobs first, as ordinary sync does: decrypt locally,
  `PUT /api/sync/files/{id}/blob?ext=<plaintext ext>&mime=…`, then the rollback push.
- **Staged blob upload + commit** (SPEC §5.7.3 steps 4–5, `internal/blobstage`, migration
  `0021_blob_stages` (+down)). All routes are under `/api/sync`, so they need the token and
  `X-Raven-Crypto`. They are allowed **only in state `encrypted`** (409 `STAGING_NOT_ALLOWED` otherwise):
  the re-key runs on an encrypted account, and migration (§5.2 step 5) writes files to a new key and
  overwrites hnote blobs in place, so it never stages.
  - `PUT /api/sync/staged-blobs/{stageId}?key=<live key>`, with RVB1 bytes (422 otherwise, 64 MB cap).
    `stageId` is a client-chosen UUID kept in the re-key ledger. `key` must be a live key the server
    writes (`files/{id}/original.{ext}`, `hnotes/{id}/pages/{page}/drawing|preview.png|background.png|
    images/{img}.png`) that a row references, trashed files included. The bytes go to `staging/{id}/new`.
    The live object is untouched. Repeating the PUT while the stage is `staged` replaces the staged
    bytes. Only one uncommitted stage per live object is allowed (409 `STAGE_IN_PROGRESS`).
  - `POST …/{stageId}/commit`: `staged → backed_up` copies the live object to `staging/{id}/old` (if
    it exists). `backed_up → committed` copies `staging/{id}/new` over the live key. S3 replaces an
    object whole, so readers see old or new, never a mix. Then the staged copy is deleted. Each state
    is committed to Postgres only after its storage step succeeded, and the live object changes only
    after the backup is recorded. A crash anywhere is resumed by calling commit again; it is a no-op once
    committed. The backup always holds the original bytes.
  - `GET …/{stageId}` returns `{id, key, state, hasOld, sizeBytes, sha256}` so the ledger can resume.
  - `DELETE …/{stageId}/old` (**finish**): only for a committed stage, after `confirmBlob` read the live
    blob back and it opened under the new key. Deletes the old ciphertext and marks the stage `finished`.
    Idempotent.
  - `DELETE …/{stageId}` (**abort**): only before commit. From `backed_up` it first restores the live
    object from the backup, because a crashed commit may already have swapped it. Idempotent.
  - **Live-object check** (review fix): staging records the live object's ETag (`liveEtag`; re-staging
    refreshes it). Commit's backup step and swap step compare the live ETag first. The swap step also
    accepts the staged bytes, meaning its own swap landed before a crash. Anything else is another
    device's upload: 409 `LIVE_CHANGED`, nothing is overwritten, and the client aborts and re-stages.
    Abort restores the live object only when it holds exactly the staged bytes.
    S3 can't make a server-side copy conditional on the destination, so a write landing between the HEAD
    and the copy isn't caught. The re-key's one-writer design (SPEC §5.7) rules that out.
  - **Leftovers sweep** (review fix), `api sweep [-older-than 720h] [-apply]` in the API image
    (`docker compose exec twozero-api /bin/app sweep …`; runs no migrations, serves nothing). It is a dry
    run by default, refuses thresholds under 1 h, and is safe to rerun. Only things untouched for longer
    than the threshold are swept:
    - stuck `staged`/`backed_up` stages are aborted, which frees the blob from `STAGE_IN_PROGRESS`;
    - `staging/` objects of gone, finished or aborted stages, and the redundant `new` copy of committed
      stages, are deleted. A committed stage's `old` copy is never deleted, because only the client's
      finish may drop it;
    - only in state `encrypted`, for each file whose name is an envelope, every object under
      `files/{id}/` except its current `storage_key` is deleted: the plaintext `original.{ext}` and the
      plaintext `thumbnail.png`.

    An object is deleted only if no file row references it as `storage_key` or `thumbnail_key`
    (re-review fix: an older row's thumbnail is kept). Plaintext rows and objects no row owns are never
    touched. Hnote blobs are re-encrypted in place, so
    they leave nothing behind. MinIO object versions and `VACUUM FULL` stay owner steps (§5.2 step 8).
  - Tests: crash between stage and commit (fresh service resumes). A crash before or after each storage
    write inside commit resumes to committed with the original bytes in the backup. Abort after a
    swapped-but-unrecorded commit restores the old object. State, validation and route (token + 426)
    checks. The compose smoke ran the routes against real MinIO.

#### E3 recovery SQL (owner-run, against a backup-verified database; the API image has no `migrate` tool)

- **Undo a bad keyset write**: every stored revision is in `keyset_history`. Take the body you want and
  write it back through the API: `GET /api/keyset` for the current revision N, then `PUT /api/keyset` with
  `If-Match: N` and that body. The server stores it as revision N+1. The succession rules still apply. If
  they refuse the old body (for example a kid was dropped since), restore by hand in one transaction:
  `BEGIN; UPDATE keyset SET body = (SELECT body FROM keyset_history WHERE revision = <good>), revision =
  (SELECT MAX(revision) + 1 FROM keyset_history); INSERT INTO keyset_history (revision, body) SELECT
  revision, body FROM keyset; COMMIT;` Note that the stored body's own `"revision"` field then still shows
  the old number until the next PUT. Clients read the ETag.
- **Delete the keyset by hand** (back to "no keyset"): `DELETE FROM keyset;` is enough. Keep
  `keyset_history`, which is append-only by trigger. The next first `PUT` (`If-Match: 0`) continues the
  counter after the newest history revision, so it never collides. To wipe the history too, use
  `TRUNCATE keyset_history;`. Row deletes are blocked by the trigger, and TRUNCATE doesn't fire it.
- **A refused down migration** (`0020` while a keyset exists, `0021` while a stage is open) leaves
  golang-migrate's single `schema_migrations` row dirty. migrate writes the down's *target* version
  before it runs the SQL, so the row reads `19, true` after a refused `0020` down and `20, true` after a
  refused `0021` down. **The API then refuses to start**, because it runs migrations up at boot and a
  dirty row stops it. The refused down changed nothing, so put the version back and clear the flag:
  `UPDATE schema_migrations SET version = 20, dirty = false;` (`21` for a refused `0021` down). Check
  with `SELECT version, dirty FROM schema_migrations;`. `TestKeysetMigration` runs exactly this.
  To really roll the schema back, first remove the data the down migration protects (back it up;
  `DELETE FROM keyset; TRUNCATE keyset_history;` for 0020, finish or abort every stage for 0021), repair
  the row as above, and run the down again.
