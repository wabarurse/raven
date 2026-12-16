---
id: feat-e2e-encryption-v2
date: 2026-12-16
status: plan, scope narrowed by the owner 2026-12-16 to "note title, note content (including attachments)" (his option B). Rewritten from the version reviewed by opus at 1054efa0; opus reviews again. This file only, no code. Nothing is deployed or migrated by an agent.
builds_on: [feat-e2e-encryption, feat-sync-auth-token, three-apps-only, raven-notes-swift, feat-raven-tui-bun-opentui]
supersedes_in_part: [feat-e2e-encryption]
---

# End-to-end encryption for raven, version 2 (notes and their attachments)

Owner, 2026-12-16, first: "can you update the prs to finialize e2e encrption for all data (notes and hnotes, everything) everything that travels over the network needs to be encrypted."

Then, shown three options (A text notes, B plus attachments, C everything), he chose B (verbatim, authoritative): "we need to encrpyt note title, note content (including attachments)".

Earlier direction (2026-11-15 23:29), still the model: "build e2e encrpytion and ensure communication between the client and server remains the same and all the note data that is encrypted and decrypted on the client side just like how 1password does it."

`.claude/plans/2026-11-15-e2e-encryption.md` (PR #138) stays as history. Where this file is silent, that plan's design still holds: the key design (§2), the wire rules (§3) and the consequences (§4). The normative bytes are in `SPEC.md` of #139. This file replaces the old inventory (§1), phases (§6) and migration (§5) for the repo as it is now.

## Summary (plain English)

After this, the server can't read your **notes**: not the title, not the text (tags, links and embeds are part of the text), not the **files attached to notes** (the bytes, the file name, the type, the thumbnail), and a note's **share page** opens only with a key that lives after the `#` in the link. Two secrets lock them together, like 1Password: a **password** you remember and a **Secret Key** printed on an Emergency Kit. Each device unlocks once and keeps the key in its Keychain. The apps talk to the server as they do now: same addresses, same JSON; fields carry scrambled text instead of words. Two apps are touched: **raven-tui** (TypeScript) and **raven native** (Swift). **ravenink does not change at all**, and neither does anything handwritten (§1.3). TLS stays.

What you give up: **if you lose the password or the Secret Key and no device is still unlocked, nobody can recover your notes** (no recovery, like 1Password); the server can't search, make thumbnails or draw the share graph any more.

What the server can still read, plainly (details in §1.3): ids, times, sizes, the deleted / public / pinned flags, the id pairs in `/api/links` (note to note, note to notebook), and **everything handwritten**: ravenink notebooks (titles, pages, strokes, pictures, PDFs, covers, bookmarks), the old ravenh notebooks, and the previews raven-tui shows of them.

## 0. Owner defaults in force (from 2026-11-15; the owner has not changed them)

| # | default | status in v2 |
|---|---|---|
| D1 | PBKDF2-HMAC-SHA256, 650 000 iterations | kept. Measured 26-79 ms on an M5 Pro (SPEC §11); the iPhone is not measured yet, E5a records it |
| D2 | AES-256-GCM | kept |
| **D3** | **on-device data readable**: local SQLite and blob caches stay plaintext, protected by iOS Data Protection / FileVault; encryption happens where sync meets the server | **kept, a default** |
| **D4** | **no auto-lock, manual lock**: a device remembers the vault key in the Keychain; "lock" forgets it until the password is typed; while locked, sync pauses and local editing continues | **kept, a default** |
| **D5** | **share links carry the key in the URL fragment** (`#k=…`, never sent to the server); one note plus its own attachments; `/share/graph` pages retired | **kept, a default**, built in E7 |
| D6 | no server thumbnails; each device draws them from the local file | kept; §2.2 |
| D7 | file name, MIME type and extension encrypted; ids, times, flags and sizes stay plaintext | kept, as the owner now says it ("ids, times, sizes, deleted/public/pinned flags") |
| **D8** | refine (raven-tui, OpenAI) kept with a one-time notice | **replaced** by the owner's 2026-12-16 rule "no external connections at all": now Q1, default **remove refine** |
| D9 | setup QR carries server URL + API token + Secret Key, never the password | kept (SPEC §8). Only raven native can scan; raven-tui shows the QR and types the Secret Key |
| **D10** | **no recovery** without password + Secret Key | **kept, a default** (the keyset format reserves a `recovery` method, SPEC §5.6) |
| D12 | plaintext leftovers on the server are deleted 30 days after cleanup is approved; the owner runs the steps | kept, Q3 |
| D13 | the device that runs the one-time migration | **raven-tui** (the desktop app is gone; owner-confirmed 2026-12-16) |
| D14 | raven-tui keeps keys in the macOS Keychain, else a 0600 file | kept as a goal; Bun has no Keychain API, so E4a starts with a one-day spike of `bun:ffi` → Security.framework; if it works inside `bun build --compile` use it, else `~/.raven/keys.toml` (0600, dir 0700), the protection `settings.toml` already gives the API token |
| D15 | spec, vectors, Rust and Swift live in `shared/crypto/` | **changed**: `shared/` and Rust are gone (§3) |
| D11 | raven native and ravenink share a Keychain group | **dropped**: ravenink has no vault |

## 1. Scope

### 1.1 In scope, out of scope

| | in scope (encrypted) | out of scope (stays exactly as today) |
|---|---|---|
| notes | `title` and `content` (body, tags/frontmatter, link text, embeds) | `isPinned`, `isPublic`, `isDeleted`, timestamps, ids |
| attachments | file bytes, thumbnail (none is stored, §2.2), `name`, `mimeType`, `ext` | `sizeBytes`, `isPinned`, `isDeleted`, timestamps, ids |
| share pages | a public note's text and attachments (key in the fragment) | the `isPublic` flag, which the server needs |
| apps | raven-tui, raven native | **ravenink** (notebooks, blobs, covers, bookmarks, the importer): no change, no new header, no vault |
| handwritten | — | `/api/inknotes/*`, `/api/hnotes/*`, ravenink's import of ravenh, raven-tui's handwritten list and cover previews |
| links | text of links inside a note is inside the encrypted content | `/api/links` rows (entity types and ids) |

I checked that ravenink never touches notes or files: its only server calls are `/api/inknotes/…` (`InkApi`) and the read-only `/api/hnotes…` of the importer (`HnoteSource`); no `/api/sync`, `/api/files`, `/api/notes`, no share link. It needs no change, **provided the server does not gate or refuse anything on `/api/inknotes` or `/api/hnotes`** (the one thing #141 does today, §4.3 and E3b).

### 1.2 Every call of the two apps in scope

Read from raven-tui `tui/src/net` and raven native `ApiClient`, `SyncEngine`, `Blobs`, `AppModel`; no other network caller exists in either (no other `URLSession` or `http.request`).

| # | call | what travels today | after | PR |
|---|---|---|---|---|
| N1 | `GET /api/sync/pull`, `POST /api/sync/push` (both apps) | note `title`, `content`; file `name`, `mimeType`, `ext` | `rv1:` envelopes in the same fields; file `mimeType` = `application/octet-stream`, `ext` = `rvb` | E4b, E5b |
| N2 | `PUT /api/sync/files/{id}/blob?ext&mime`, `GET /api/files/{id}/content` (both apps; raven native also downloads on demand in `AppModel`) | attachment bytes, up to 64 MiB | `RVB1` chunked blobs. The GET stays token-free (the share page fetches it) and returns only ciphertext; once the state is not `plaintext` it needs `X-Raven-Crypto` (426 otherwise), so an old app can't cache ciphertext as the attachment (E3b) | E3b, E4b, E5b |
| N3 | `GET /api/files/{id}/thumbnail`, `hasThumbnail` | server-rendered PDF thumbnail (`pdftoppm`) | none: `hasThumbnail=false`; each device draws page 1 from its cached file (tui `src/pages`, raven native PDFKit) | E4b, E5b |
| N4 | `/share/note/{id}` opened in the browser (both apps) | the server renders the note's Markdown | the link gets `#k=<key>`; the page decrypts and renders in the reader's browser (§2.3). **Links already handed out (no `#k=`) stop showing the note once it is migrated**; the owner re-shares the ones that matter | E7 |
| N5 | `/share/graph` and `/share/graph/{id}` links (raven-tui `core/shareLinks.ts`) | link shape of every note | retired; builders deleted | E7 |
| N6 | raven-tui's settings probe (`runtime/syncWorker.ts` = `/api/sync/pull?since=`, a whole pull) and `GET /health`; raven native has no separate probe | a whole pull (ciphertext after) | the probe sends `X-Raven-Crypto` like every call, else it reads 426 as "server broken" | E4b, E5b |
| N7 | raven-tui refine: `POST https://api.openai.com/v1/responses`, the key check | the selected note text, **to OpenAI**, plus the OpenAI key | conflicts with "no external connections at all". Default (Q1): removed in its own small PR outside this stack. If the owner keeps it: plaintext to OpenAI on an explicit command with a one-time notice | own PR |

Not in scope and unchanged: raven-tui's `/api/inknotes/sync/snapshot` and cover GETs and its `/api/hnotes…` fallback (`net/handwritten.ts`, `net/remote.ts`), `/api/links` (`net/remote.ts`), and all of ravenink.

Decisions for the server routes no client uses:

- **Connections.** Owner 2026-12-16: "there should be no external connections at all". Google went with #166 (migration 0021); Linear and `/api/connections` go on `remove-linear-connection` (migration 0022). Outside this stack, but #141 must merge it (§5.1).
- **REST `/api/notes…`, `POST /api/files`, `DELETE /api/files/{id}`.** No client uses them. #141 answers 409 `ENCRYPTED_VAULT` to every REST content write on notes and files once the state is not `plaintext`; its route-table test fails on any unclassified route.
- **Token-free `GET /api/files/{id}/content`.** Stays token-free (share page), returns ciphertext only; an **encrypted row** needs `X-Raven-Crypto` once the state is not `plaintext` (§4.3); `…/thumbnail` answers 404 for an encrypted row. The old exposure (anyone with a file UUID reads the plaintext) closes when the row is migrated.

### 1.3 What the server can still read (after E2E, state `encrypted`)

**Notes and files (shape, never content).** Pins stay plaintext: under option B only title, content and attachments are encrypted, and the owner listed pinned among the flags the server may see.


| plaintext | why it can't be hidden |
|---|---|
| ids of notes and files, the keyset's account id | table keys and object paths |
| `createdAt`, `updatedAt`, `sync_revision`, the pull cursor | the compare-and-swap and the delta pull run on them |
| `isDeleted`, tombstones | every list query filters `deleted_at IS NULL`; devices learn deletes from it |
| `isPublic` | the server serves the share page only while true |
| `isPinned` (notes and files) | not strictly needed by the server; the owner put "pinned flags" on the plaintext list, so it stays a column |
| `sizeBytes`, the length of every title, content and blob | the server stores bytes; ciphertext length = plaintext length + ≤ 52 bytes + 16 per MiB |
| file `mimeType = application/octet-stream`, `ext = rvb`, `hasThumbnail = false` | constants |
| keyset: account id, kdf name and iterations, salt, wrapped vault keys, `state`, `minClient`, `activeKid`, `revision`, `createdAt` | the device needs them to unlock; useless without both secrets |
| the request: IP, timing, request sizes, bearer token, `X-Raven-Crypto`, `X-Raven-Reencrypt`, which routes | TLS hides it from the network, not from the server |

From these the server can count notes and files, see when each was made or edited, which are pinned, trashed or public, and roughly how long each is.

**Left plaintext on purpose (owner's option B), all of it readable on the server:**

- **ravenink notebooks** (`/api/inknotes`): titles, bookmarks, cover tone, page count, the manifest, every page (**the strokes**), every picture and PDF, the cover PNG (**a preview of page 1**).
- **The old ravenh notebooks** (`/api/hnotes`): titles, PencilKit drawings, page previews, PDF backgrounds, inserted photos; and what ravenink's importer reads of them.
- **raven-tui's handwritten list and covers**: it reads the two items above.
- **`/api/links` rows**: entity types and ids of both ends, e.g. note to note or note to notebook. Never what they are, but which are linked.

Out of scope, stated plainly (old plan §3.4, SPEC §13): a **malicious server** can withhold or delete data, replay an older version of one item, and, for share pages, serve JavaScript that steals a fragment key. E2E here protects confidentiality and per-item integrity against a server or backup compromise, not freshness.

### 1.4 Not a network question, easy to confuse

- **Local data stays plaintext (D3):** `~/.raven/raven.db` and `blobs/`, raven native's `Documents/SQLite/twozero.db` and blob cache. A stolen unlocked device or an unencrypted backup of it reads them. The lost-device procedure (SPEC §5.7) re-keys the server copy only.
- **Exports** (HTML, PDF, the clipboard) are plaintext by nature.
- **The API token** stays a bearer token over TLS, separate from the vault; the setup QR carries it (D9).
- **The OpenAI key** sits in `settings.toml` (0600) as long as refine exists (Q1).

## 2. Design

The old design (2SKD, Secret Key, keyset, `rv1:` envelopes, `RVB1` blobs, setup QR, 426 gate, re-encrypt CAS) stays exactly as specified in #139's `SPEC.md` and #141's contract (`.claude/plans/2026-11-15-e2e-encryption.md` §9). The spec types `note` and `file` are all this plan uses; `hnote` stays in the spec and vectors (a tested format is not worth deleting), unused.

### 2.1 A vault can exist before it encrypts anything

#141's keyset `state` machine allows `plaintext` with a keyset present. **Devices are enrolled while the state is `plaintext`.** Clients are keyset-aware (they fetch `GET /api/keyset`; `null` = behave exactly as today) and encrypt only when `state` is `migrating` or `encrypted`. The owner installs both apps, creates the vault, enrols the phone and sees "vault ready, not encrypting yet", and only then flips the state. That removes the ordering risk (an unenrolled device locked out by 426) and makes every PR installable with no effect on production data.

### 2.2 Thumbnails

Nothing thumbnail-shaped is stored on the server any more (D6): `hasThumbnail=false`, #141 never sets a `thumbnail_key` for an encrypted row, and each device draws page 1 of a PDF from its cached, decrypted file. The existing plaintext `thumbnail.png` objects are swept at cleanup (§4.5). If the owner wants thumbnails to cross devices, an encrypted thumbnail blob is possible but needs a new server route; the default is not to: both apps download every attachment on sync anyway.

### 2.3 Share pages (D5, for the current code)

- "Open in browser" in raven-tui and raven native builds `…/share/note/{id}#k=<base64url note item key>`. Browsers don't send the fragment, so the server and its logs never see it.
- A public note carries one new field, `shareKeys` (an envelope, field `share` of type `note`, sealed under the note's item key): a map {file id → file item key} for **that note's own attachments**. It exists while `isPublic` is true; making the note private deletes it. New column `notes.share_keys` and an optional wire field on `/api/sync`; a SPEC addendum with vectors, all in E7.
- The page (`backend/internal/share`) embeds the note's ciphertext and a static script. The script decrypts with WebCrypto, renders Markdown with a JavaScript port of `internal/share/markdown.go` (the Go golden tests carry over: same input, same HTML), and fetches each attachment from `/api/files/{id}/content` (sending `X-Raven-Crypto`) and decrypts it in the browser (≤ 64 MiB, whole). `[[links]]` to other notes render as inert text; `![[note embeds]]` render nothing; the cross-note wiki-link index, aliases and headings are gone (the server can't read them).
- `/share/graph` and `/share/graph/{id}` and their builders are deleted. A plaintext public note keeps working until it is migrated; once migrated, #141 alone shows a placeholder page, so **E7 must be deployed before `vault encrypt` if any note is public** (§4.4).
- Trust limit: the server serves the decrypting script, so a compromised server could steal the key of a link a reader opens. That reaches one public note, not the vault.

### 2.4 Where keys live

| app | Secret Key + cached vault key | API token (unchanged) |
|---|---|---|
| raven-tui | Keychain via `bun:ffi` if the E4a spike works, else `~/.raven/keys.toml` (0600, dir 0700, refused if looser); the dev dir `~/.raven/dev/` has its own | `settings.toml` |
| raven native | iOS Keychain, `kSecAttrAccessibleWhenUnlockedThisDeviceOnly`, its own access group | Keychain (`ApiTokenStore`) |

The vault key is never synced to iCloud Keychain. Lock (`:lock` in the tui, the settings sheet in raven native) deletes the cached vault key and keeps the Secret Key.

## 3. Crypto implementations

Reuse #139's `SPEC.md` and vectors as they are. Nothing in the reviewed spec is wrong for this scope; what changes is where the files live and which languages implement it.

- **TypeScript** (raven-tui): WebCrypto (`crypto.subtle`: PBKDF2, HKDF, AES-GCM), which Bun ships. Moves from `shared/notesEngine/src/crypto/` to `tui/src/crypto/`. It must satisfy the terminal app's bar (`npm run check:tui`: no `any`/`as`/`!`, Zod for outside data, Result unions, no comments, eslint `--max-warnings 0`); porting E1 to that bar is the largest piece of work in updating #139, and the vector outcomes (every negative's error code included) must not change.
- **Swift** (raven native only): CryptoKit + CommonCrypto `CCKeyDerivationPBKDF` + `SecRandomCopyBytes`, no third-party dependency. Source: #140's `shared/crypto/swift/Sources/RavenCrypto` at 5afe6195 (reviewed; 42 tests, 448 vector cases), copied into its own local SwiftPM package `mobile/notes/NotesCrypto/` (referenced by `ravenNotes.xcodeproj`; tests run by `swift test` and by `test:ravennotes`). Its own module matters: raven native's app is one module, so copied into `ravenNotes/` the vector-only `internal` functions (fixed nonce and salt) would be callable from any app file; behind a module boundary only `@testable` tests reach them. The head carries the review fixes (07e47cad, the rebased fe89f89a, and c71f0463) and the copy must keep them: `RVB1Encryptor.update`/`finish` after `finish` throws `invalid_argument`; `StrictJSON` refuses duplicate members; sticky retired kids survive rotate, re-key and change-secrets; `RekeyCompletion` only from `verifyRekeyComplete`; the `…Fixed` functions stay `internal`. E5a records a 64 MiB encrypt against decrypt on a device and fails if encrypt is over 3× decrypt.
- **One Swift consumer, so no copy-or-package question**: the invariant "the apps share no code" is untouched.
- **Rust: dropped**, with the Rust-only parts of #140 (ring, ICU4X, the misuse crate tests, the three-language cross harness).

**Where the spec and vectors live.** `shared/` is deleted and the spec is not code, so: `crypto/SPEC.md`, `crypto/vectors/*.json`, `crypto/vectors/generate.mjs` (the independent node:crypto implementation that produced the vectors), `crypto/README.md`. Each implementation tests against its own byte-identical copy (`tui/test/fixtures/crypto/`, `mobile/notes/NotesCrypto/Tests/NotesCryptoTests/Fixtures/`); `scripts/crypto-vectors` (`regen`, `check`, `copy`) keeps them so, and `check` is part of `npm run test:crypto`. A cross test (`npm run test:crypto:cross`, macOS: a Swift binary and the TypeScript implementation seal and open each other's envelopes, keysets and blobs with random keys) catches drift the vectors miss.

## 4. Migration of the production data, with no data loss

Nothing here is run by an agent. Every ✋ is an owner action. Agents ship the tools and rehearse them on throwaway stacks (`docker-compose.dev.yml`, own `-p`, ephemeral ports) seeded with a synthetic copy shaped like production. Tests never contact production: raven-tui's loopback guard (`RAVEN_TUI_LOOPBACK_ONLY`), `RAVEN_TEST_API_URL` in raven native.

### 4.1 What is on production, and the route to ciphertext

| data | today | route |
|---|---|---|
| notes, files (rows and MinIO objects) | plaintext | client-side re-encrypt with compare-and-swap (#141's `X-Raven-Reencrypt: 1`), run by raven-tui |
| ink notebooks, hnotes, links | plaintext | **not touched**, by design |
| old plaintext copies of notes and files | everywhere | §4.5 |

### 4.2 The re-encrypt compare-and-swap (#141, unchanged)

A push with `X-Raven-Reencrypt: 1` replaces a row only when `updated_at` is equal (ms) and the stored value is plaintext or under an older kid; flags and timestamps stay; `sync_revision` bumps so other devices re-pull and decrypt to the same text. A device that was offline with unsynced edits still pushes against a matching base and makes no conflict copy; a genuine concurrent edit is kept by the client-side conflict copy (old plan §4.4). Files go to a **new** key (`files/{id}/original.rvb`); the plaintext object stays until cleanup.

### 4.3 The 426 gate

#141 gates `/api/sync/*` **and** `/api/hnotes*` once `state` ≠ `plaintext`. The `/api/hnotes*` half must go (E3b): ravenink's importer and raven-tui's hnote fallback send no `X-Raven-Crypto` and would read "update raven" from a server that has nothing to say to them. After E3b the gate covers `/api/sync/*` and the token-free `GET /api/files/{id}/content` **of an encrypted row** (its name is an envelope) only: an old raven native downloads attachments on demand and would otherwise cache ciphertext as the file, while a plaintext row is served as today, because the server-rendered page of a not-yet-migrated public note embeds it in an `<img>`, which can't send a header. After updating, raven-tui and raven native treat a cached attachment that starts with the `RVB1` magic as ciphertext (decrypt it or download again), in case one slipped in before the gate. An old client gets 426 `CLIENT_TOO_OLD` ("update raven"), keeps its local data and its dirty rows, and loses nothing. `GET/PUT /api/keyset` are never gated, so an old client can learn it is old. `/api/inknotes`, `/api/hnotes`, `/api/links` are never gated and never answer 409 in any state.

### 4.4 Order, with deploys

Nothing is deployed by an agent; each deploy is the owner's go-ahead, in this order.

1. ✋ **Backup** of Postgres (`pg_dump -Fc`) and the MinIO bucket (`mc mirror` to a second disk), restore-tested on a throwaway stack. The one-line commands ship in `scripts/backup.md` (E9). Note whether MinIO versioning is on (`mc version info`); it changes §4.5.
2. ✋ **Deploy the backend**: main with #166 (0021) and `remove-linear-connection` (0022; it also drops `ENCRYPTION_KEY`, which Dokploy may then forget), then E3 + E3b (migrations `0023`, `0024`) and E7 (its `share_keys` migration, `0025`). State is still plaintext, so every old client behaves as today. Check `GET /api/keyset` → `{"data":null}` and that `/api/inknotes/sync/snapshot` and `/api/hnotes` answer as before.
3. ✋ **Install the two apps** (raven-tui `make install-tui`, raven native). In the plaintext state they behave as today.
4. ✋ **Create the vault** in raven-tui (`raven-tui vault setup`): password, Secret Key, Emergency Kit (a printable file plus the Secret Key shown in the terminal; the QR for the phone is drawn in the terminal), and the check that the owner kept it (4 characters of the Secret Key back). `PUT /api/keyset` with `state=plaintext`. **Enrol raven native** (scan the QR or type the Secret Key, then the password). Each app shows "vault ready, not encrypting yet". No data has changed.
5. ✋ **Encrypt notes and files**: `raven-tui vault encrypt`. It makes its own backup of `~/.raven` (raven.db, blobs), sets `state=migrating` (the gate is on from now), pulls everything from cursor 0, and for every row encrypts and pushes with `X-Raven-Reencrypt: 1`. Files: download the plaintext, upload `RVB1` to the new key, then the row. It loops until the server reports zero plaintext rows, and resumes after a crash (progress comes from the server). It then verifies: server count of non-envelope rows = 0, a second pull decrypts everything, per-item SHA-256 of plaintext equals the pre-migration copy.
6. ✋ **Finish**: `raven-tui vault finish` → `PUT state=encrypted`. The server refuses (409 `PLAINTEXT_REMAINS`) while any note title or content or any file name is still plaintext; from then on strict mode rejects any note or file write that is not an envelope or an `RVB1` blob (422). Handwritten routes are untouched by strict mode.
7. ✋ **Cleanup** after at least 14 days of normal use and a fresh backup of the encrypted state: §4.5.

Rollback before step 6 (after it, first `PUT state=migrating` with `X-Raven-Rollback: 1`) is #141's design: `raven-tui vault decrypt` (state `migrating`, `X-Raven-Reencrypt: rollback`; a file goes back to `files/{id}/original.{ext}`; when that object is missing, e.g. a file first uploaded after step 5, the server answers 409 `ROLLBACK_BLOB_MISSING` and writes nothing, and raven-tui uploads the plaintext from its local copy first, then pushes again), then `PUT state=plaintext`, which #141 refuses while any envelope is left. After cleanup there is no plaintext rollback from the server; the devices' local databases (plaintext, D3) and the encrypted backup remain.

### 4.5 What happens to the server's plaintext copies

| copy | when it goes | by |
|---|---|---|
| plaintext `files/{id}/original.{ext}` and `thumbnail.png` | cleanup, step 7 | `api sweep -apply` (owner-run; #141's sweep removes only objects no file row references) |
| MinIO object versions, if bucket versioning is on | cleanup | owner-run `mc` command in `scripts/backup.md` |
| dead Postgres tuples and WAL holding old plaintext note and file rows | cleanup: `VACUUM FULL notes, files`; WAL ages out | owner-run |
| `keyset_history` | never holds note data (#141) | — |
| `pg_dump` and `mc mirror` backups made before the migration | **deleted 30 days after cleanup is approved (D12, Q3)**; until then they hold plaintext: the price of the rollback | owner |
| Dokploy / Traefik logs | check they don't log request bodies (default: they don't) | owner |

Postgres backups taken after step 5 hold ciphertext only for notes and files; only the pre-migration ones are the exposure. Handwritten data on the server is plaintext before, during and after, by design.

## 5. The PR stack

Rules: nobody merges but the owner; no force pushes; every PR is installable or testable on its own and changes nothing on production data (the owner creates the vault, §2.1); stacked PRs name their base; a PR that needs a second parent merges it in (a merge commit), not a rebase.

### 5.1 #139, #140, #141

Trial merges of `origin/main` (9146d883) into each head:

| PR | today | action |
|---|---|---|
| **#139** E1, `e2e-e1-spec-ts`, base main | one conflict (`shared/notesEngine/src/index.ts`, modified here, deleted on main) | **update in place**: merge `main` in (take the deletion), then `git mv` in a second commit: `shared/crypto/{SPEC.md,vectors}` → `crypto/`; `shared/notesEngine/src/crypto/*` → `tui/src/crypto/`; the test → `tui/test/crypto/` (bun test, vectors from `tui/test/fixtures/crypto/`). Remove the Rust and desktop mentions from SPEC (§0 names ring; the header; §12 items 15 and 16 refer to the Rust port). Conform the TS to `check:tui`. Add `scripts/crypto-vectors` and `test:crypto`. No change to the format or the vectors |
| **#140** E2, `e2e-e2-rust-swift`, base #139 | conflicts in `package.json` and the same `index.ts`; 11 k lines, mostly Rust | **close, do not merge.** Keep the branch (the source of the Swift port). Its Swift sources and tests are copied into E5a (§3). Reason: the Rust half is dead and the Swift half has one consumer, so "update in place" would rewrite the PR into something no reviewer has seen |
| **#141** E3, `e2e-e3-backend`, base #139 | content conflict in `backend/cmd/api/main.go` (main mounts `inknotes` inline; #141 moved the table into its new `routes.go` `mountAPI`) and the same `index.ts` ghost. **Merges cleanly but breaks:** `routes.go` calls `connections.NewService(…, cipher, cfg)`, which no longer exists after #166, and mounts no `inknotes` (resolving `main.go` the obvious way drops `/api/inknotes` or mounts it behind the gate); `routes_test.go` lists `POST /api/connections/linear`. **Migration numbers collide:** main has `0020_ink_notebooks` and `0021_remove_google_connections`, and `remove-linear-connection` adds `0022` | **update in place**, after `remove-linear-connection` (d41be70f, unmerged) is on main: merge `main` in; mount `inknotes` in `mountAPI` **ungated**; that branch deletes `internal/connections`, `shared/crypto.go` (`shared.Cipher`) and `cfg.EncryptionKey`, so drop the `cipher` parameter of `mountAPI` (and the `nil` in `routes_test.go`), the `NewCipher` start-up check in `main.go`, the `ENCRYPTION_KEY` lines #141's merge would bring back (`.env.example`, both compose files, `config.go`) and the `connections` test entries (#141 uses the cipher for nothing else); renumber `0020_keyset` → `0023_keyset` and `0021_blob_stages` → `0024_blob_stages` (if the Linear branch is not merged first: `0022`/`0023`, and that branch renumbers instead); in `migrations_keyset_test.go` `m.Migrate(20)`/`(21)` become `(23)`/`(24)`, plus the comments and down-migration notes. #141 was never deployed, so renaming its files is safe. The plan notes in the old plan §9 stay. No behaviour change in this commit. Acceptance: `go vet`, `go test ./...`, and `GET /api/inknotes/sync/snapshot` → 200 on a compose smoke |

### 5.2 The stack, in merge order

"Base" is the branch the PR targets. Installable = the owner can build or install it and nothing on production changes. All tests run on loopback fakes or throwaway docker stacks, never production.

| # | PR | base | what | acceptance |
|---|---|---|---|---|
| 1 | **#139 E1** crypto spec, vectors, TypeScript | main | §5.1 | `npm run check:tui` green incl. `tui/test/crypto` (every vector, positive and negative, same error code); `npm run test:crypto` (`generate.mjs --check` fresh; vector copies identical); no app uses it yet |
| 2 | **#141 E3** backend: keyset, 426 gate, re-encrypt CAS, no ciphertext conflict copy | #139 | §5.1 | `go vet`, `go test ./...` with `TEST_DATABASE_URL`; golden test that an old client sees identical responses with no keyset and with a `plaintext` one; compose smoke on a unique `-p`; `npm run test:tui:sync` still green |
| 3 | **E3b** backend: notes and files only | #141 | takes the handwritten routes **out**: the gate no longer covers `/api/hnotes*`; the hnote-specific encryption code of #141 (hnote title envelopes in strict mode, hnote re-encrypt, hnote staged blobs and the `hnote_page_images` key check in `blobstage.go`, the 409 on hnote writes and the bookmark-only PATCH rule in `keyset/gate.go`, the `hnotes` line of `envelopesLeft` in `keyset/store.go`) is removed, so `/api/hnotes` and `/api/inknotes` behave exactly as on main in every keyset state: `git diff main -- backend/internal/hnotes backend/internal/inknotes` is empty. Adds the gate (426) on the token-free `GET /api/files/{id}/content` of an encrypted row (§4.3). Both 64 MiB caps on encrypted uploads (`/api/sync/files/…/blob` and `/api/sync/staged-blobs/…`, `64<<20` today) leave room for the `RVB1` overhead of a 64 MiB file. The route-table test classifies `/api/inknotes`, `/api/hnotes` and `/api/links` as "not part of the vault" | Go tests for the gate matrix (`/api/sync` and the encrypted-row file GET gated; a plaintext-row file GET, hnotes, inknotes, links never), strict-mode 422s on notes and files, CAS cases (equal ts + plaintext → replace, envelope same kid → no-op, different ts → no-op), rollback incl. 409 `ROLLBACK_BLOB_MISSING`, a 64 MiB file's ciphertext accepted; **a golden test that every `/api/hnotes` and `/api/inknotes` response is byte-identical to main's with no keyset, with `plaintext`, `migrating` and `encrypted`**; `npm run test:ravenink:sync` (the existing 8 real-server tests) passes against the `encrypted` state; no client change |
| 4 | **E4a** raven-tui vault | E3b (its real-API test needs the keyset routes) | `src/vault/`: key storage (Keychain via the `bun:ffi` spike, else the 0600 file), `raven-tui vault setup\|unlock\|lock\|status\|qr`, `:lock`, the Emergency Kit file, the QR drawn in the terminal; `GET/PUT /api/keyset` client with the compare-and-swap; sync **unchanged** | unit and pty tests: wrong and right password, 0600 refusal, setup against a loopback fake and against the real API on a throwaway stack (state `plaintext`); the data path is byte-identical to today; an unlock figure added to `test:tui:perf` |
| 5 | **E5a** raven native vault | E3b | the Swift crypto copy (`mobile/notes/NotesCrypto/`, §3), Keychain `KeyStore`, enrol (QR scan with AVFoundation, or typed), unlock / lock, a "vault ready" row in the settings sheet; sync **unchanged** | `swift test` on `NotesCrypto`: every vector, positive and negative (448 cases as in #140), round trips with real randomness, the streaming-cost check; `npm run test:ravennotes` green; `npm run test:crypto:cross` green; the owner installs it on the iPhone: the app behaves as before and shows the vault row |
| 6 | **E4b** raven-tui sync | E4a | `net/sync.ts`, `wire.ts`: encrypt on push, decrypt before the local write, conflict compare on decrypted text, `X-Raven-Crypto` on every sync, file and probe call, file meta and `RVB1` streaming up and down, no thumbnails (drawn locally), "locked" and "update raven" states, a cached attachment starting with `RVB1` treated as ciphertext, "open in browser" on an encrypted note disabled with a message until E7. No keyset or state `plaintext`: as today. Handwritten and links code untouched | `check:tui`; canary test: a unique string in a note title, body, tag, file name and file bytes is grepped across **every request body** of a loopback fake; `test:tui:sync` extended: tui and the second client round-trip encrypted on the real API with a Postgres + MinIO canary grep; "can't decrypt" is never pushed back; conflict copy on decrypted compare; the handwritten list still works against an `encrypted` server; perf budgets hold (decrypt 5 000 notes) |
| 7 | **E5b** raven native sync | E5a | `Wire.swift` is the one place that seals and opens (as its header says), `BlobStore` streaming `RVB1` both ways (the sync and `AppModel`'s on-demand download), the header, locked / update states, a cached `RVB1` attachment treated as ciphertext, local PDF thumbnails | `ravenNotesTests` with the fake `ApiTransport`: the canary never leaves in plaintext, decrypts the fixture vault, plaintext rows still read before the vault; `npm run test:ravennotes:sync` against the real API (state `plaintext`, then `migrating` created by the test); the owner's iPhone test against a throwaway stack the worker documents |
| 8 | **E4c** raven-tui migrator | E4b | `raven-tui vault encrypt \| finish \| decrypt \| lost-device`; local backup before it starts; resume after a kill at every step; the verification report | rehearsal on a throwaway stack seeded like production (notes with frontmatter and links, files including a 60 MiB video and PDFs, plus ink notebooks and hnotes that must come out byte-identical): kill the migrator at every step and resume; hashes match; an offline device's dirty plaintext edits push afterwards with **zero conflict copies**; an old-client script gets 426 on sync and keeps its dirty rows; full rollback returns byte-identical plaintext incl. a file with a missing plaintext object; a canary scan of a `pg_dump` and of every `files/` object after `finish` finds nothing |
| 9 | **E7** share pages | E4b, merging E5b | SPEC addendum (`share` field, vectors, TS and Swift), `notes.share_keys` migration, the wire field, the JS decrypt-and-render page (port of `markdown.go`, golden parity), `shareKeys` written by raven-tui and raven native when a note is made public, `#k=` link builders, graph pages and their builders deleted | Go + bun golden HTML parity; the page script is plain ES on WebCrypto (Bun has it), so `bun test` runs the real page script against a small DOM stub and a local API: renders with the key, "missing key" without, attachments decrypt; the server access log of the test never contains `#k=`; one manual check by the owner in Safari |
| 10 | **E9** rollout and cleanup | E4c, E7 | `scripts/backup.md` (the owner's one-line commands), the rollout checklist of §4.4, `CLAUDE.md` / memory-bank updates (the invariant sentence about the token and the new `X-Raven-Crypto`), the cleanup sweep (§4.5), removal of the server thumbnail code (`pdftoppm` on sync blobs) once no plaintext remains | a restored backup of the encrypted state scanned for the canary: nothing; checklist signed in this plan's findings |

Outside the stack: `remove-linear-connection` (before #141's update, §5.1); a small raven-tui PR removing refine if Q1 stays "remove" (any time); ravenh's old server routes and tables, whose removal stays the separate later PR already described in `CLAUDE.md` and is **not** part of this plan. Parallelism: 4 and 5 are independent (both on E3b); 6 and 7 likewise. Recommended merge order: 1, 2, 3, then 4 and 5, then 6 and 7, then 8, 9, 10. **Turning encryption on needs 1-9 merged and deployed and both apps installed** (9 because a public note shows only a placeholder once migrated, §2.3); 10 after.

Owner iPhone test points: after 5 (the vault row), after 7 against a throwaway stack on the Mac, not production. ravenink needs no test for this work beyond the unchanged `test:ravenink:sync`.

### 5.3 Risks

1. **Updating #139 into the terminal app's lint bar** may change the TS crypto's public shape (Result unions instead of throws). The vectors fix behaviour; the risk is review churn. Mitigation: the first commit of the update changes nothing but paths.
2. **Swift copy drifts from TypeScript.** Mitigation: vectors, `crypto-vectors check`, the cross test.
3. **Narrowing #141 (E3b) deletes reviewed code.** Mitigation: it is deletion and a gate change, covered by the golden test that handwritten routes are byte-identical to main in every state.
4. **Merging main into #141 breaks the build without a conflict** (`routes.go` vs the connections removals, `inknotes` outside `mountAPI`). §5.1 names each break; the route-table test fails if `/api/inknotes` is missing.
5. **Keychain via `bun:ffi` in a compiled binary** may not work. Mitigation: the spike comes first; the fallback is the 0600 file the token already uses.
6. **iPhone PBKDF2 cost** is unmeasured. 650 000 iterations should be a fraction of a second; E5a records it, and the keyset records its `kdf`, so changing it later re-wraps the keyset and touches no data.
7. **Handwritten data stays readable on the server.** That is the owner's choice (option B); it is repeated in §1.3 and in the E9 rollout text so nobody believes "everything" is encrypted.
8. The old plan's §8 still applies where it fits: permanent loss, mixed clients (the 426 gate), plaintext residue (§4.5), key material in logs (redacted `Secret` types, never log envelopes), iOS memory with large blobs (chunked `RVB1`).

## 6. Questions for the owner (each has a default; the build proceeds on the default)

| # | question | default |
|---|---|---|
| Q1 | raven-tui's refine sends the selected text to OpenAI, a third-party connection. Remove it, or keep it as the one exception (with a notice)? | **remove** (your 2026-12-16 rule) |
| Q2 | Share pages: a public note shows its own text and attachments, but no links to other notes, no embeds, no graph; `/share/graph` goes; links you already handed out stop working and need sharing again. OK? | **yes** |
| Q3 | Delete the plaintext backups 30 days after cleanup? | **yes, 30 days** |

Decided, not asked: option B scope; raven-tui runs the vault setup and the migration; #140 is closed and #139 and #141 are updated by merging main; ravenink is unchanged; no thumbnail is stored on the server (both apps already download every attachment on sync, so each draws its own; an encrypted stored thumbnail would add a route for nothing).

The owner defaults of §0 (D3, D4, D5, D10 and the rest) stand unless he says otherwise; each one he flips changes the named PR, nothing else.
