---
id: feat-e2e-encryption-v2
date: 2026-12-16
status: plan, reviewed 2026-12-16 (opus, against main 9146d883 and #139/#140/#141; owner update "no external connections at all" folded in). This file only, no code. Nothing is deployed or migrated by an agent.
builds_on: [feat-e2e-encryption, feat-sync-auth-token, three-apps-only, ink-engine, ravenink-replaces-ravenh, raven-notes-swift, feat-raven-tui-bun-opentui]
supersedes_in_part: [feat-e2e-encryption]
---

# End-to-end encryption for raven, version 2 (the plan for today's repo)

Owner, 2026-12-16 (verbatim, authoritative):

> can you update the prs to finialize e2e encrption for all data (notes and hnotes, everything) everything that travels over the network needs to be encrypted.

Earlier direction (2026-11-15 23:29), still the model: "build e2e encrpytion and ensure communication between the client and server remains the same and all the note data that is encrypted and decrypted on the client side just like how 1password does it."

`.claude/plans/2026-11-15-e2e-encryption.md` (PR #138) stays as history. It was written when raven had five clients (desktop, Capacitor raven, ravenh, the Rust terminal app, the shared TypeScript engine). This file replaces its inventory (§1), phases (§6) and migration (§5) for the repo as it is now. Where this file is silent, the old plan's design still holds: the key design (old §2), the wire rules (old §3) and the consequences (old §4). The normative bytes are in `SPEC.md` of #139, not in either plan.

## Summary (plain English)

After this, the server holds only scrambled data, for **everything the apps send it**: notes, tags and links inside notes, bookmarks, attachments, handwritten notebooks (pages, strokes, pictures, PDFs, covers), share pages, and the old ravenh notebooks (which are moved into encrypted ravenink notebooks and then deleted from the server). Your notes are locked by two secrets together, like 1Password: a **password** you remember and a **Secret Key** printed on an Emergency Kit. Each device unlocks once and keeps the key in its Keychain. Apps keep the same server addresses and the same JSON; fields carry scrambled text instead of words. What the server still sees is only what it needs to do its job: ids, times, the trash and "public" flags, sizes and counts (§1.3). It can't read a word, a stroke or a picture. TLS stays as well. Nothing talks to any third party (owner 2026-12-16, "there should be no external connections at all"); the one that exists today, raven-tui's OpenAI refine, is Q6.

What you give up, all unchanged from the old plan: **if you lose the password or the Secret Key and no device is still unlocked, nobody can recover your data** (no recovery, like 1Password); server-side search, thumbnails and the share graph pages can't exist.

What is different from the old plan: the desktop app, the Capacitor app, ravenh and the Rust terminal app are gone, so the work is **three apps and one server**: raven-tui (TypeScript), raven native (Swift) and ravenink (Swift + Metal). The Rust port is dropped. The three apps share no code, so the Swift crypto is copied into the two Swift apps and each proves itself against the same test vectors (§3).

## 0. Owner defaults in force (from 2026-11-15; the owner has not changed them)

These apply until the owner answers otherwise. The five "decided by silence" items are the ones he was asked about on 2026-11-15 and did not answer (open-questions/e2e-key-and-share-handling).

| # | default | status in v2 |
|---|---|---|
| D1 | PBKDF2-HMAC-SHA256, 650 000 iterations | kept. Measured 26-79 ms on an M5 Pro (SPEC §11); iPhone/iPad not measured yet, E5a/E6a measure it |
| D2 | AES-256-GCM | kept |
| **D3** | **on-device data readable**: local SQLite, blob caches, ravenink's library stay plaintext, protected by iOS Data Protection / FileVault. Encryption happens where sync meets the server | **kept, a default** |
| **D4** | **no auto-lock, manual lock**: a device remembers the vault key in the Keychain; "lock" forgets it until the password is typed. While locked, sync pauses and local editing continues | **kept, a default** |
| **D5** | **share links carry the key in the URL fragment** (`#k=…`, never sent to the server). One note plus its own attachments. `/share/graph` pages are retired | **kept, a default**, built in E7 |
| D6 | no server thumbnails; each device draws them from the local blob | kept. Nothing thumbnail-shaped travels at all (§1.1) |
| D7 | file name, MIME type and extension encrypted; ids, times, flags, sizes stay plaintext | **changed**: the bookmark flags and the notebook cover tone are encrypted too (§1.3); only the trash and public flags stay plaintext |
| **D8** | refine (raven-tui, OpenAI) kept, with a one-time notice | **replaced** by the owner's 2026-12-16 rule "no external connections at all": now Q6, default **remove refine** |
| D9 | setup QR carries server URL + API token + Secret Key, never the password | kept (SPEC §8). QR scanning needs the camera, so only the two iOS apps scan; raven-tui types the Secret Key and can show the QR |
| **D10** | **no recovery** without password + Secret Key. No recovery code | **kept, a default** (the keyset format reserves a `recovery` method, SPEC §5.6, so adding one later changes no data) |
| D11 | raven native and ravenink share one Keychain access group, so the Secret Key is entered once per iPhone/iPad | kept, now Q5 (it needs the same signing team) |
| D12 | plaintext leftovers on the server are deleted 30 days after cleanup is approved; the owner runs the steps | kept |
| D13 | the device that runs the one-time migration | **changed**: the desktop app is gone, so **raven-tui** (§4, Q2) |
| D14 | raven-tui keeps keys in the macOS Keychain, else a 0600 file | kept as a goal; Bun has no Keychain API, so E4a starts with a one-day spike of `bun:ffi` → Security.framework. If it works inside `bun build --compile`, use it; else `~/.raven/keys.toml` (0600, dir 0700), the same protection `settings.toml` already gives the API token and the OpenAI key |
| D15 | spec/vectors/Rust/Swift live in `shared/crypto/` | **changed**: `shared/` and Rust are gone (§3, §5) |

## 1. Scope: everything an app sends to or gets from the server

Read-only study of `main` at 9146d883 (after #166, the Google removal), plus the three PR heads (#139 c8d57351, #140 5afe6195, #141 3f051acf). Every HTTP call in raven-tui (`tui/src/net`), ravenink (`InkApi`, `HnoteSource`) and raven native (`ApiClient`, `SyncEngine`, `Blobs`) was read; the server routes were read from `backend/cmd/api/main.go` and each `RegisterRoutes`. There are no other network callers (checked: no other `URLSession`/`URLRequest`/web view in the Swift apps, no other `http.request` in `tui/src`): ravenink's Goodnotes import, scans, photos and PDFs are local files. The only third-party call left in any app is raven-tui's OpenAI refine (N12, Q6); the server's only one, the Linear connection, is being removed (N14).

### 1.1 Every client call, and what happens to it

| # | client | call | what travels today | after E2E | PR |
|---|---|---|---|---|---|
| N1 | raven-tui, raven native | `GET /api/sync/pull`, `POST /api/sync/push` | note `title`, `content` (body, tags/frontmatter, wiki links, embeds), file `name`, `mimeType`, `ext` | `rv1:` envelopes in the same fields. File `mimeType` = `application/octet-stream`, `ext` = `rvb` | E4b, E5b |
| N2 | raven-tui, raven native (sync and raven native's on-demand `AppModel` download) | `PUT /api/sync/files/{id}/blob?ext&mime`, `GET /api/files/{id}/content` | attachment bytes (images, PDFs, video, up to 64 MiB) | `RVB1` chunked blobs. The GET stays token-free (the share page fetches it) and returns only ciphertext; once the state is not `plaintext` it needs `X-Raven-Crypto` (426 otherwise) so an old app can't cache ciphertext as an attachment (E3b) | E3b, E4b, E5b |
| N3 | raven-tui, raven native | `GET /api/files/{id}/thumbnail`, `hasThumbnail` | server-rendered PDF thumbnail (`pdftoppm`) | **never again**: `hasThumbnail=false`, each device renders page 1 from the cached blob (tui `src/pages`, raven native PDFKit). No thumbnail travels | E4b, E5b |
| N4 | ravenink | `POST /api/inknotes/sync/push`, `GET …/pull`, `GET …/snapshot` | notebook `title`, `bookmarked`, `pageCount`, `coverTone`, `hasCover`, the SHA-256 of the manifest and every page, asset names, `editedAt`, `baseRevision`, `deleted` | `title` becomes an envelope; `bookmarked` and `coverTone` move into the encrypted `meta` field (§2.2) and the plaintext columns carry constants (`false`, `dark`). The rest is the list in §1.3 | E3b, E6b |
| N5 | ravenink | `PUT/GET /api/inknotes/{id}/blobs/manifest/{sha}`, `page/{uuid}/{sha}`, `asset/{sha}`, `cover` (served as `image/png` today) | the manifest (paper, ruling, page order, page sizes), one file per page (**the strokes**), image and PDF assets (**pictures, PDFs**), the cover PNG (**a preview of page 1**) | every blob is `RVB1`, type `ink` (SPEC addendum, E1b). A blob is still named by the SHA-256 of **the bytes the server stores** (now the ciphertext), so the server's "name matches bytes" check and the never-overwrite property stay (§2.3) | E3b, E6b |
| N6 | ravenink (importer) | `GET /api/hnotes`, `/{id}`, `/{id}/pages`, page `drawing`/`preview`/`background`/`image` blobs, all with the token | **old ravenh data, plaintext on the server today**: titles, PencilKit drawings, page previews, PDF page backgrounds, inserted photos | read once, then re-uploaded as encrypted ink notebooks (N4, N5); then the hnotes data is deleted from the server (§4.5) | E6c, E8 |
| N7 | raven-tui | `GET /api/inknotes/sync/snapshot`, `GET /api/inknotes/{id}/blobs/cover` (`net/handwritten.ts`) | the handwritten list: title, bookmark, cover PNG | decrypt the title envelope and the cover blob. View only, as today | E4b |
| N8 | raven-tui | `GET /api/hnotes…`, `PATCH /api/hnotes/{id}` (bookmark), preview/background URLs (`net/remote.ts`) | the same old hnotes, as the "not imported yet" fallback of the handwritten list | E4b sends `X-Raven-Crypto` on the reads; E3b refuses every hnotes write (the bookmark PATCH included) once the state is not `plaintext`; the fallback and `bookmarkHnote` are **removed** with the server routes in E8 | E3b, E4b, E8 |
| N9 | raven-tui | `GET/POST/DELETE /api/links` | pairs (entity type, entity id); the only writer is the tui's "link this handwritten note to a note" (`app/hnotes/linking.ts`, type `hnote`) | ids only; kept or dropped with hnotes (Q4) | E8 |
| N10 | raven-tui, raven native | opening `/share/note/{id}` in the browser; the server renders it | the note's Markdown, rendered on the server, for a public note | the link gets `#k=<key>`; the page decrypts and renders in the reader's browser (§2.5) | E7 |
| N11 | raven-tui | `/share/graph`, `/share/graph/{id}` links (`core/shareLinks.ts`) | the link shape of every note, titles near a public note | retired; the link builders are removed | E7 |
| N12 | raven-tui | `POST https://api.openai.com/v1/responses` (refine), the key check (`net/openai.ts`) | the selected note text, **to OpenAI, a third party**, plus the OpenAI key | conflicts with "no external connections at all". Default (Q6): **removed** (refine, `net/openai.ts`, `openai_api_key`) in its own small raven-tui PR outside this stack. If the owner keeps it: plaintext to OpenAI on an explicit command, with a one-time notice, in E4b | own PR (or E4b) |
| N13 | all three | `GET /health`, the settings probe (raven-tui `runtime/syncWorker.ts`: `/api/sync/pull?since=…`, which returns a whole pull; ravenink `/api/inknotes/sync/pull`) | the pull payload (ciphertext after E2E) | the probe sends `X-Raven-Crypto` like every other call, else it reads 426 as "server broken" | E4b, E5b, E6b |
| N14 | server, no client | `/api/connections…` (Linear), REST `/api/notes…`, `/api/files` (`POST`, `GET` list and item, `DELETE`), `/api/hnotes` REST and hnote sync writes | — | see below | E3, E3b |

Decisions for the calls that need one:

- **Connections (N14): removed, not encrypted.** Owner 2026-12-16: "remove linear as well, there should be no external connections at all". Google went with #166 (migration 0021); Linear, `/api/connections` and (if nothing else uses it) `ENCRYPTION_KEY` go on branch `remove-linear-connection` (migration 0022 deletes the `connections` rows; the table is dropped later). Not part of this stack, but #141 must merge it (§5.1). After it, the server makes no outbound call at all.
- **REST `/api/notes…`, `/api/files…`, `/api/hnotes` writes (N14).** No client uses the note and file REST routes (the old plan found the same). #141 answers 409 `ENCRYPTED_VAULT` to every REST content write once the state is not `plaintext`; E3b extends that to every hnotes write, the bookmark PATCH and the hnote sync push included (no writer is left, and it keeps the "zero hnotes rows" rule of §2.4 true after `finish`). The REST reads return what is stored, ciphertext after the migration. #141's route-table test makes any new route fail until it is classified.
- **Token-free `GET /api/files/{id}/content|thumbnail`.** The share page fetches `content`, so it stays without the token, returns ciphertext only, and needs `X-Raven-Crypto` once the state is not `plaintext` (the page script sends it). `thumbnail` answers 404 for an encrypted row (#141 never points one at a thumbnail). The old exposure (anyone with a file UUID reads the plaintext) closes when the row is migrated; the plaintext objects stay reachable by no route until cleanup.

### 1.2 What sits on the server and gets encrypted

| server data | where | encrypted by | note |
|---|---|---|---|
| `notes.title`, `notes.content` | Postgres | N1 envelopes | the server-made conflict copy and the title trigger can't run on ciphertext: #141 replaces the copy with "reject the stale base, the client makes the copy" |
| `files.name`, `mime_type`, `ext`, the object `files/{id}/original.{ext}` | Postgres, MinIO | N1, N2 | encrypted file lives at `files/{id}/original.rvb` (a new key; the plaintext object stays until cleanup, §4) |
| `files.thumbnail_key`, `files/{id}/thumbnail.png` | MinIO | dropped | #141 never sets a thumbnail key for an envelope row |
| `ink_notebooks.title`, `bookmarked`, `cover_tone`, blobs under `inknotes/{id}/…` | Postgres, MinIO | N4, N5 | new in this plan |
| `notes.is_pinned`, `files.is_pinned` | Postgres | the note `meta` field, the file meta (§2.2) | the column then holds `false` |
| `hnotes`, `hnote_pages`, `hnote_page_images`, `hnotes/{id}/…` | Postgres, MinIO | **not encrypted in place; deleted** | no client writes them any more (ravenh is deleted). §4.5 |
| `keyset` | Postgres | wrapped by the two secrets | #141 |
| `links` | Postgres | none | ids only, §1.3 |
| `connections` | Postgres | — | removed (`remove-linear-connection`, migration 0022), not part of E2E |

### 1.3 What stays plaintext, exactly, and why

The rule: **the server may see the shape of the data (how many items, how many blobs, how big, when, trashed or not) and never its content (text, titles, names, strokes, pictures, PDFs, previews).** Each line below is something the server needs to route, order, delete or serve the data, or is derivable from something it must see anyway. Bookmarks (`isPinned`, `bookmarked`) and the notebook `coverTone` are **not** on this list: the server needs neither, so they travel in the encrypted `meta` field (§2.2). That costs no new conflict rule, because each sync pushes the whole row and the server already decides per row.

| plaintext | for | why it can't be hidden |
|---|---|---|
| every id (note, file, notebook, page, link, keyset account id) | all | they are the keys of the tables and the object paths |
| `createdAt`, `updatedAt` (notes, files), `editedAt` (notebooks), `revision` / `baseRevision`, `sync_revision`, the pull cursors | notes, files, notebooks | the compare-and-swap, last-writer-wins and the delta cursors are done by the server on these |
| `isDeleted` / `deleted`, tombstones | all | every list query filters `deleted_at IS NULL`; devices learn about deletes from them |
| `isPublic` | notes | the server serves the share page only while true (the page itself is ciphertext, §2.5) |
| `sizeBytes`, the byte length of every field and blob | all | the server stores bytes. Ciphertext length is plaintext length plus ≤ 52 bytes + 16 per MiB |
| `pageCount`, `hasCover` / `coverHash`, the page list `[{id, hash}]`, the asset list, `manifestHash` | notebooks | the page and asset names are the object names; the server stores, checks and serves blobs by name. Page count, asset count and each blob's size are therefore visible whatever we do. The manifest's *contents* (paper, ruling, page sizes) are encrypted |
| blob names: SHA-256 of the **ciphertext**, page UUIDs | notebooks | see above. The hashes are of random-looking bytes and tell nothing about the plaintext (no "is this known file in your notebook?" test) |
| `mimeType = application/octet-stream`, `ext = rvb`, `hasThumbnail = false` | files | constants |
| keyset: account id, kdf name and iterations, salt, wrapped vault keys, `state`, `minClient`, `activeKid`, `revision`, `createdAt` | keyset | the device needs them to unlock; useless without both secrets (old plan §3.4) |
| `links` rows: entity type + ids of both ends | `/api/links` | only while they exist (Q4): ids of linked items, never what they are |
| the request itself: IP, timing, request sizes, the bearer token, `X-Raven-Crypto`, `X-Raven-Reencrypt`, which routes | transport | TLS hides it from the network, not from the server |

Out of scope, stated plainly (as in the old plan §3.4 and SPEC §13): a **malicious server** can withhold or delete data, replay an older version of one item, and, for share pages, serve JavaScript that steals a fragment key. E2E here guarantees confidentiality and per-item integrity against a server or backup compromise, not freshness.

### 1.4 What is not a network question but is easy to confuse

- **Local data stays plaintext (D3):** `~/.raven/raven.db` and `blobs/`, raven native's `Documents/SQLite/twozero.db` and blob cache, ravenink's `Documents/ink-library/`. A stolen unlocked device or an unencrypted backup of it reads them. A lost-device procedure (SPEC §5.7) re-keys the *server* copy only.
- **Exports** (HTML, PDF, the clipboard) are plaintext by nature.
- **The API token** stays a bearer token over TLS, separate from the vault. The setup QR carries it (D9).
- **The OpenAI key** sits in `settings.toml` (0600) as long as refine exists (Q6).

## 2. Design changes from the old plan

The old design (2SKD, Secret Key, keyset, `rv1:` envelopes, `RVB1` blobs, setup QR, 426 gate, re-encrypt CAS) stays exactly as specified in #139's `SPEC.md`. These are the additions the new scope needs.

### 2.1 A vault can exist before it encrypts anything

#141's keyset `state` machine allows `plaintext` with a keyset present. New rollout rule: **devices are enrolled while the state is `plaintext`.** Clients are keyset-aware (they fetch `GET /api/keyset`; `null` = behave exactly as today) and encrypt only when `state` is `migrating` or `encrypted`. So the owner can install all three apps, create the vault, enrol every device and see "vault ready, not encrypting yet" on each, and only then flip the state. This removes the old plan's ordering risk (an unenrolled device locked out by 426) and makes every PR in §5 installable and testable on its own with no effect on production data.

### 2.2 New item type `ink` (SPEC addendum, PR E1b)

SPEC v1 knows the types `note`, `file` and `hnote`. Ravenink notebooks need:

- type `ink`, field `title` (an envelope in `ink_notebooks.title`; the notebook's item key rides in it, as for `hnote`);
- the flags the server doesn't need, encrypted (§1.3): a file's `pinned` becomes an extra member of the existing file meta (SPEC §6.3 readers already ignore extra members, so no format change and no new column); type `note` gets a second field `meta` = `{"pinned":bool}` (new nullable column `notes.meta`, optional wire field `meta` on `/api/sync`); type `ink` gets `meta` = `{"bookmarked":bool,"coverTone":"dark"|"light"}` (column `ink_notebooks.meta`). Absent `meta` = use the plaintext column, so old clients and plaintext rows are unchanged. While a client encrypts it sends the constants `false` / `dark` in the plaintext columns; strict mode refuses anything else (422). It rides in the same row push, so the per-row conflict rule covers it;
- blob kinds `manifest`, `page`, `asset`, `cover` for `RVB1` (`itemId` = notebook id; `blobId` = page UUID for a page, the asset's content id for an asset, the notebook id for manifest and cover). The SPEC already says any kind works with either type, so the new kinds are an addition to the table, not a format change; §5.7 (lost-device re-key) covers type `ink` like any other;
- type `hnote` stays in the SPEC and vectors (no client writes it; deleting a tested format would change a reviewed document for nothing).

New vectors for `ink` are produced by `generate.mjs` (the independent node:crypto implementation) and pass in TypeScript and both Swift ports.

### 2.3 Content-named ink blobs under encryption

ravenink names every blob by the SHA-256 of its bytes and the server checks that on PUT; that is what makes a half-finished upload harmless (a new version never replaces the file the row lists). Encryption keeps this: **the name is the SHA-256 of the ciphertext**, and the server check is unchanged. Consequences, to be written into the E1b addendum and built in E6b:

- an unchanged page is not re-uploaded, because the device remembers, per local file, `plaintext digest → remote name` (it already remembers `uploaded[name] == hash`); a changed page gets a fresh salt, so a fresh name;
- the manifest carries (encrypted) the table from the plaintext asset ids that pages refer to, to the remote names the row lists;
- a device that **pulls** a notebook records the same table from what it downloads and decrypts, so a later push from it doesn't re-upload pages it never changed;
- the cover gets a content name too while encrypting (`blobs/cover/{sha}`, row field `coverHash`; `blobs/cover` without a name stays for plaintext rows). Then no notebook blob is ever overwritten, so a lost-device re-key or a re-encrypt of a notebook only uploads new names and needs none of #141's staged-blob machinery (that stays for files, whose key `original.rvb` is fixed). The cover is served as `application/octet-stream`, not `image/png`.

The alternative, a keyed hash of the plaintext as the name, would drop the server's check and let a buggy upload overwrite a good object. Rejected.

### 2.4 Hnotes are not encrypted in place

The old plan encrypted hnote titles and blobs where they lie. That needs a writer that understands PencilKit-era hnotes, and the only one (ravenh) is deleted. #141's hnote encryption code (envelope titles, `RVB1` hnote blobs, hnote re-encrypt, hnote staged blobs) is therefore **never used** and stays dead until E8 deletes `backend/internal/hnotes` with it. What replaces it is a server rule, added in E3b: **the keyset can't enter `encrypted` while any `hnotes` row exists** (409 `PLAINTEXT_REMAINS`; trashed rows count, since they are plaintext too). The way to satisfy it is §4.5.

This does not strand the owner if some hnotes can't be imported. `migrating` is a fully working state: every app syncs, everything written is encrypted, the gate keeps old apps out; the only thing missing is strict mode (the server refusing a plaintext write, which no current app makes). So he can stay there as long as he likes. And an hnote the converter fails on is not left behind: E6c imports it as picture pages made from the page previews the server keeps (`blobs/preview`, a PNG of the page at 2×; a page without one is listed by name), marked "imported as pictures" in the summary, so its content survives, encrypted, even if its strokes can't be edited. The pre-migration backup (§4.4 step 1) holds the raw hnotes until D12's 30 days.

### 2.5 Share pages (default D5, details for the current code)

- "Open in browser" in raven-tui and raven native builds `…/share/note/{id}#k=<base64url note item key>`. Browsers don't send the fragment, so the server and its logs never see it.
- The public note carries one new field, `shareKeys` (an envelope, field `share` of type `note`, sealed under the note's item key): a map {file id → file item key} for **that note's own attachments** only. It exists while `isPublic` is true; making the note private deletes it. New column `notes.share_keys` and a wire field on `/api/sync` (optional; an absent field is `null`), SPEC addendum in E1b, server in E7.
- The page (`backend/internal/share`) embeds the note's ciphertext and a static script. The script decrypts with WebCrypto, renders Markdown with a JavaScript port of `internal/share/markdown.go` (the Go golden tests carry over: same input, same HTML), and fetches each attachment from `/api/files/{id}/content` (sending `X-Raven-Crypto`, §1.1) and decrypts it in the browser (≤ 64 MiB, whole). `[[links]]` to other notes render as inert text; `![[note embeds]]` render nothing; the wiki-link index, aliases and headings across notes are gone (the server can't read them).
- `/share/graph` and `/share/graph/{id}` and their builders are deleted. A plaintext public note keeps working until it is migrated.
- Trust limit (old risk 9): the server serves the decrypting script, so a compromised server could steal the key of a link a reader opens. That reaches one public note, not the vault.

### 2.6 Where keys live per app

| app | Secret Key + cached vault key | API token (unchanged) |
|---|---|---|
| raven-tui | Keychain via `bun:ffi` if the E4a spike works, else `~/.raven/keys.toml` (0600, dir 0700, refused if looser). The dev dir `~/.raven/dev/` has its own | `settings.toml` |
| raven native | iOS Keychain, `kSecAttrAccessibleWhenUnlockedThisDeviceOnly`, shared access group with ravenink (D11, Q5) | Keychain (`ApiTokenStore`) |
| ravenink | the same Keychain group | Keychain (`TokenStore`) |

The vault key is never synced to iCloud Keychain. Lock (`:lock` in the tui, Settings in the apps) deletes the cached vault key and keeps the Secret Key.

## 3. Crypto implementations

Reuse #139's `SPEC.md` and vectors as they are, plus the E1b addendum of §2.2 / §2.3 / §2.5. Nothing in the reviewed spec is wrong for the new scope; what changes is where files live and which languages implement it.

- **TypeScript** (raven-tui): WebCrypto (`crypto.subtle`: PBKDF2, HKDF, AES-GCM), which Bun ships. Moves from `shared/notesEngine/src/crypto/` to `tui/src/crypto/` (§5). It must satisfy the terminal app's own bar (`npm run check:tui`: no `any`/`as`/`!`, Zod for outside data, Result unions, no comments, eslint `--max-warnings 0`); porting the E1 code to that bar is the largest piece of work in updating #139, and the vector outcomes (including every negative's error code) must not change.
- **Swift** (raven native and ravenink): CryptoKit + CommonCrypto `CCKeyDerivationPBKDF` + `SecRandomCopyBytes`, no third-party dependency (the apps have none). The source is #140's `shared/crypto/swift/Sources/RavenCrypto` at 5afe6195 (reviewed; 42 tests, 448 vector cases). That head already carries the review fixes of fe89f89a and c71f0463, and each copy must keep them: `RVB1Encryptor.update`/`finish` after `finish` throws `invalid_argument`; `StrictJSON` refuses duplicate members; sticky retired kids survive rotate, re-key and change-secrets; `RekeyCompletion` only from `verifyRekeyComplete`; the vector-only entry points (fixed salt / nonce, the `…Fixed` functions) stay `internal`. The streaming encryptor is linear (one `removeFirst` per `update`, the bug the reviewer measured was in the Rust port); E5a/E6a still record a 64 MiB encrypt against decrypt on the device and fail if encrypt is over 3× decrypt.
- **Rust: dropped.** `shared/crypto/rust` and the Rust-only parts of #140 (ring, ICU4X, the misuse crate tests, the cross-language Rust harness) are not carried over.

### 3.1 How the Swift crypto reaches two apps (decision, default; Q1)

**Default: copy it into each app, each copy in its own module, and let the shared vectors be the compatibility check.** ravenink gets a new SwiftPM target `InkCrypto` in `mobile/ink/Package.swift` (the package is already split into small targets, `swift test` runs it on the Mac). raven native gets a local package of its own, `mobile/notes/NotesCrypto/` (a SwiftPM package referenced by `ravenNotes.xcodeproj` only, tests run by `swift test` and by `test:ravennotes`). Its own module matters: raven native's app is one module, so copied into `ravenNotes/` the vector-only `internal` functions (fixed nonce and salt) would be callable from any app file; behind a module boundary they are reachable only from `@testable` tests, as in #140. Why copies:

1. The first invariant in `CLAUDE.md` is that the three product apps share no code, "what keeps them compatible is the server's API and the on-device formats each app owns". The apps already carry their own copies of other ported logic (raven native's `Wire`, `Titles` and `Schema` are statement-for-statement ports of the TypeScript engine, checked by frozen golden files). Crypto is the same case: a ported format with golden fixtures.
2. A shared Swift package would be the first cross-app code, would couple two Xcode projects with different build systems (raven native is an `.xcodeproj` with synchronized groups, ravenink is a SwiftPM package plus an Xcode host), and would make a change to ravenink's streaming needs a change to raven native's build.
3. The vectors make drift loud: both copies and the TypeScript implementation must pass every positive and every negative vector with the same error code, and `scripts/crypto-vectors check` fails if an app's fixture copy differs from the canonical `crypto/vectors/`.

Cost: a bug fix is made twice. Mitigation: one cross test (`npm run test:crypto:cross`, macOS: a Swift binary and the TypeScript implementation seal and open each other's envelopes, keysets and blobs with random keys, the same idea as #140's 8 cross tests but two languages, not three).

**Alternative for the owner (Q1):** a local Swift package `RavenCrypto` consumed by both apps, as an explicit, documented exception to the no-shared-code invariant. Cheaper to maintain, one copy of the most security-critical code. Default stays copy + vectors until he says otherwise, because the invariant is his.

### 3.2 Where the spec and vectors live

`shared/` is deleted, and the spec is not code, so it moves to a new top-level directory:

- `crypto/SPEC.md`, `crypto/vectors/*.json`, `crypto/vectors/generate.mjs` (the independent node:crypto implementation that produced the vectors) and `crypto/README.md`;
- each app tests against its own copy: `tui/test/fixtures/crypto/`, `mobile/notes/ravenNotesTests/Fixtures/crypto/`, `mobile/ink/Tests/InkCryptoTests/Fixtures/`; the copies are byte-identical, and `scripts/crypto-vectors` (`regen`, `check`, `copy`) keeps them so; `check` is part of `npm run test:crypto`.

## 4. Migration of the production data, with no data loss

Nothing here is run by an agent. Every ✋ is an owner action. Agents ship the tools and rehearse them on throwaway stacks (`docker-compose.dev.yml`, own `-p`, ephemeral ports) seeded with a synthetic copy shaped like production. Tests never contact production: raven-tui's loopback guard (`RAVEN_TUI_LOOPBACK_ONLY`), `RAVEN_TEST_API_URL` in the Swift apps.

### 4.1 What is on production, per kind

| data | today | route to ciphertext |
|---|---|---|
| notes, files (rows + MinIO objects) | plaintext | client-side re-encrypt with compare-and-swap (#141's `X-Raven-Reencrypt: 1`), run by raven-tui |
| ink notebooks (`/api/inknotes`) | plaintext **if** ravenink has already synced to production; the server resource was a PR-8 deliverable and may not be deployed at all yet (unknown to this plan: the owner knows) | if none: nothing to migrate, ravenink's first sync happens after the vault exists and is encrypted from the start. If some: client-side re-encrypt run by ravenink (E6c), same CAS idea on `revision` |
| hnotes (`/api/hnotes`) | plaintext (old ravenh data) | **not migrated in place**: imported into ravenink, then deleted (§4.5) |
| old plaintext copies | everywhere | §4.6 |

### 4.2 The re-encrypt compare-and-swap (reuse #141)

For notes and files #141's rule stands: a push with `X-Raven-Reencrypt: 1` replaces a row only when `updated_at` is equal (ms) and the stored value is plaintext or under an older kid; timestamps and `isPublic`/`isDeleted` stay (E3b: the pin moves into `meta` in the same write and the plaintext column becomes `false`; a rollback moves it back); `sync_revision` bumps so other devices re-pull and decrypt to the same text. A device that was offline with unsynced edits therefore still pushes against a matching base and makes no conflict copy; a genuine concurrent edit is kept by the client-side conflict copy (old plan §4.4). Files go to a **new** key (`files/{id}/original.rvb`), the plaintext object stays until cleanup.

E3b adds the same for notebooks: a push with the header replaces a notebook only when the stored `revision` equals `baseRevision`, `edited_at` is unchanged, the stored title is plaintext (or an older kid) and the pushed one is an envelope; `edited_at` is kept; `revision` bumps. Notebook blobs are content-named, so the ciphertext blobs are uploaded first under new names and the old plaintext blobs are simply no longer listed (they stay in MinIO until cleanup). A crash leaves either the old row (plaintext, still valid) or the new row (all its blobs already uploaded).

Unlike notes, a notebook's conflict base is `revision` (= `sync_revision`, bumped on every write), not a time, so without more a re-encrypt would turn every offline edit of that notebook into a conflict copy (ravenink's `SyncEngine` copies whenever both sides moved since the base). E3b therefore stores `content_revision`: the revision of the last write that changed content, which a re-encrypt (or rollback) leaves as it was, sent on the wire as `contentRevision`. The server's `Decide` treats `baseRevision == contentRevision` like `baseRevision == revision` (a plain write); ravenink, pulling a row whose `contentRevision` equals its own base while it has local edits, takes the new names and revision without a copy and pushes its edit on top. A no-keyset server sends `contentRevision == revision`, so nothing changes before the vault.

Notebooks already deleted (tombstones: `deleted_at` set) can't be re-encrypted by a device (the pull carries only their id), yet keep a plaintext title and blobs. E3b blanks the title and `meta` of a tombstone when it is written in a non-`plaintext` state, and the `migrating → encrypted` transition blanks the older ones in its own transaction (deleting plaintext needs no key); their blobs go in the cleanup sweep.

### 4.3 The 426 gate

Unchanged from #141: once `state` ≠ `plaintext`, `/api/sync/*` and `/api/hnotes*` need `X-Raven-Crypto`. E3b adds `/api/inknotes/*` and the token-free `GET /api/files/{id}/content` (an old raven native downloads attachments on demand and would otherwise cache ciphertext as the file). After updating, raven-tui and raven native treat a cached attachment that starts with the `RVB1` magic as ciphertext (decrypt it, or download again), in case one slipped in before the gate. An old client gets 426 `CLIENT_TOO_OLD` ("update raven"), keeps its local data and its dirty rows, and loses nothing. `GET/PUT /api/keyset` are never gated, so an old client can learn it is old.

### 4.4 Order, with deploys

Nothing is deployed by an agent; each deploy below is the owner's go-ahead, in this order.

1. ✋ **Backup** of Postgres (`pg_dump -Fc`) and the MinIO bucket (`mc mirror` to a second disk), restore-tested on a throwaway stack. The exact one-line commands ship in `scripts/backup.md` (E9). Also note whether MinIO bucket versioning is on (`mc version info`), because it changes §4.6.
2. ✋ **Deploy the backend**: main with #166 (migration 0021) and `remove-linear-connection` (0022) if not yet deployed, then E3 + E3b (their migrations follow, §5.1). State is still plaintext, so every old client behaves as today. Check `GET /api/keyset` → `{"data":null}` and `GET /api/inknotes/sync/snapshot` → 200 with the token.
3. ✋ **Install the three apps** (raven-tui `make install-tui`, raven native, ravenink; each from its merged PR). In the plaintext state they behave as today.
4. ✋ **Create the vault** in raven-tui (`raven-tui vault setup`): password, Secret Key, Emergency Kit (a printable file plus the Secret Key shown in the terminal; the QR for phones is drawn in the terminal), the check that the owner kept it (4 characters of the Secret Key back). `PUT /api/keyset` with `state=plaintext`. **Enrol raven native and ravenink** (scan the QR or type the Secret Key, then the password). Each shows "vault ready, not encrypting yet". The owner confirms all three. No data has changed.
5. ✋ **Encrypt notes and files**: `raven-tui vault encrypt`. It makes its own backup of `~/.raven` (raven.db, blobs), sets `state=migrating` (the gate is on from now), pulls everything from cursor 0, and for every row encrypts and pushes with `X-Raven-Reencrypt: 1`. Files: download the plaintext, upload `RVB1` to the new key, then the row. It loops until the server reports zero plaintext rows, and resumes after a crash (progress comes from the server). It then verifies: server count of non-envelope rows = 0, a second pull decrypts everything, and per-item SHA-256 of plaintext equals the pre-migration copy.
6. ✋ **Ravenink**: Settings → "Encrypt my notebooks" (E6c) if plaintext notebooks are on the server; then Settings → "Import from ravenh" (§4.5). Because the vault is already `migrating`, everything ravenink uploads from now on is encrypted.
7. ✋ **Remove hnotes** (§4.5) once the owner has opened a few imported notebooks.
8. ✋ **Finish**: `raven-tui vault finish` → `PUT state=encrypted`. The server refuses (409 `PLAINTEXT_REMAINS`) while any plaintext note, file or notebook title, any plaintext `meta`, a set bookmark or pin column, or any hnotes row is left, and from then on strict mode rejects any write that is not an envelope or an `RVB1` blob (422). From here **no request can put plaintext on the server** (#141).
9. ✋ **Cleanup** after at least 14 days of normal use and a fresh backup of the encrypted state: §4.6.

Rollback before step 8 (after it, first `PUT state=migrating` with `X-Raven-Rollback: 1`) is #141's design, extended to notebooks: (a) ravenink Settings → "Decrypt my notebooks" (E6c: plaintext blobs and title back with `X-Raven-Reencrypt: rollback`; the old plaintext blobs are mostly still there and are simply uploaded again, content-named); (b) `raven-tui vault decrypt` (notes and files; a file goes back to `original.{ext}`: when that object is missing, e.g. a file first uploaded after step 5, the server answers 409 `ROLLBACK_BLOB_MISSING` and raven-tui uploads the plaintext from its local copy first, then pushes again); (c) `PUT state=plaintext`, which #141 refuses while any envelope is left, E3b counting notebook titles and `meta` too. The order matters only in that (c) comes last. After cleanup there is no plaintext rollback from the server; the devices' local databases (plaintext, D3) and the encrypted backup remain.

### 4.5 hnotes: import into encrypted ink notebooks, then delete

The server's `/api/hnotes` data is plaintext and has no writer left. Policy:

1. Ravenink's importer (`HnoteSource` → `HnoteImporter`) already reads it with the token and builds local notebooks whose id is the hnote id. It runs **after** step 5 of §4.4, so its push to `/api/inknotes` is encrypted, and a rerun never duplicates (the ledger).
2. The owner opens a few imported notebooks on the iPad and confirms (the `CLAUDE.md` deploy-order step 6 still holds: only then delete ravenh from the iPad).
3. **E8** is the planned "later PR" that removes `backend/internal/hnotes`: a migration drops `hnotes`, `hnote_pages`, `hnote_page_images`; it deletes the `links` rows of type `hnote` whose id is not an ink notebook id (imported notebooks keep the id, so their links survive); the routes, the raven-tui hnote fallback and `bookmarkHnote` go, and so do #141's references to the hnote tables (`envelopesLeft` in `keyset/store.go`, the referenced-key check in `blobstage.go`, the gate's hnote rules, the route-table test), else the rollback transition and staged blobs break once the tables are gone. #141's `api sweep` only lists `files/{id}/` of existing file rows, so E8 gives it an `-hnotes` mode that deletes the whole `hnotes/` prefix (dry run first; no row can reference it after the drop). ✋ The owner runs it after the migration.
4. Hnotes the importer can't convert are imported as pictures (§2.4). Trashed hnotes are not on the server's read routes, so they are **lost at step 7 on purpose** unless the owner restores them in ravenh first (the existing deploy-order step 1); the step-1 backup keeps them 30 days (D12). Q3.

The server enforces the order: E3b's `encrypted` transition needs zero hnotes rows, so a forgotten delete can't leave plaintext behind a "fully encrypted" label.

### 4.6 What happens to the server's plaintext copies

| copy | when it goes | by |
|---|---|---|
| plaintext `files/{id}/original.{ext}` and `thumbnail.png` | cleanup, step 9 | `api sweep -apply` (owner-run; #141's sweep removes only objects no row references) |
| plaintext `inknotes/{id}/…` blobs of re-encrypted and deleted notebooks | cleanup, same sweep (E3b teaches it the notebook rows: an object no row's manifest, pages, assets or cover lists, older than `-older-than`) | owner-run |
| `hnotes/{id}/…` objects | right after E8's migration | owner-run `api sweep -hnotes` (E8) |
| MinIO object versions, if bucket versioning is on | cleanup: remove old versions | owner-run `mc` command in `scripts/backup.md` |
| dead Postgres tuples and WAL holding old plaintext rows | cleanup: `VACUUM FULL notes, files, ink_notebooks`; WAL ages out | owner-run |
| `keyset_history` | never holds note data (#141) | — |
| `pg_dump` and `mc mirror` backups made before the migration | **deleted 30 days after cleanup is approved (D12)**. Until then they still hold plaintext: that is the price of the rollback | owner |
| Dokploy / Traefik logs | check they don't log request bodies (default: they don't) | owner |

Postgres backups taken after step 5 contain ciphertext only (plus the plaintext rows not yet migrated); only the pre-migration ones are the exposure.

## 5. The PR stack

Rules: nobody merges but the owner; no force pushes; every PR is installable or testable on its own and changes nothing on production data (the vault is created by the owner, §2.1); stacked PRs name their base; a PR that needs a second parent merges it in (a merge commit), not a rebase.

### 5.1 What happens to #139, #140, #141

Trial merges of `origin/main` (9146d883, `git merge-tree`) into each head show what conflicts; what merges cleanly but breaks is listed too:

| PR | today | action |
|---|---|---|
| **#139** E1, `e2e-e1-spec-ts`, base main | one conflict (`shared/notesEngine/src/index.ts`, modified here, deleted on main) | **update in place**: merge `main` in (take the deletion), then `git mv` in a second commit: `shared/crypto/{SPEC.md,vectors}` → `crypto/`; `shared/notesEngine/src/crypto/*` → `tui/src/crypto/`; the test → `tui/test/crypto/` (bun test, vectors from `tui/test/fixtures/crypto/`). Remove the Rust and desktop mentions from SPEC (§0 names ring; the header; §12 item 15/16 refer to the Rust port). Conform the TS to `check:tui`. Add `scripts/crypto-vectors` and the root script `test:crypto`. No content change to the format or the vectors |
| **#140** E2, `e2e-e2-rust-swift`, base #139 | conflicts in `package.json` and `shared/notesEngine/src/index.ts`; 11 k lines of which most are Rust | **close, do not merge.** Keep the branch (it is the source of the Swift port; nothing is deleted). Its Swift sources and tests are copied into E5a and E6a (new PRs, §5.2). Closing comment lists the three new PRs. Reason: the Rust half is dead, the Swift half has to live in two different projects, so there is no single place for it to land and "update in place" would rewrite the PR into something no reviewer has seen |
| **#141** E3, `e2e-e3-backend`, base #139 | content conflict in `backend/cmd/api/main.go` (main mounts `inknotes` inline; #141 moved the table into its new `routes.go` `mountAPI`) and the same `index.ts` ghost. **Merges cleanly but breaks:** `routes.go` calls `connections.NewService(…, cipher, cfg)`, which no longer exists after #166, and mounts no `inknotes` (resolving `main.go` the obvious way silently drops `/api/inknotes` or mounts it outside the gate); `routes_test.go` lists `POST /api/connections/linear`. **Migration numbers collide:** main has `0020_ink_notebooks` and `0021_remove_google_connections`, and `remove-linear-connection` adds `0022` | **update in place**, after `remove-linear-connection` is on main: merge `main` in; move the `inknotes` line into `mountAPI` (behind `keyset.Gate`); drop the `connections` wiring and its test entries; renumber `0020_keyset` → `0023_keyset` and `0021_blob_stages` → `0024_blob_stages` (if the Linear branch is not merged first: `0022`/`0023`, and that branch renumbers instead); fix `migrations_keyset_test.go` and the down-migration notes. #141 was never deployed, so renaming its files is safe. Classify the `/api/inknotes` routes in the route-table test as "gated in E3b" (pending entries). The plan notes in `.claude/plans/2026-11-15-e2e-encryption.md` §9 stay. No behaviour change. Acceptance: `go vet`, `go test ./...` and `GET /api/inknotes/sync/snapshot` → 200 on a compose smoke |

### 5.2 The stack, in merge order

Letters continue the old E-numbers. "Base" is the branch the PR targets; installable = the owner can build or install it and nothing on production changes.

| # | PR | base | what | acceptance (all tests on loopback fakes or throwaway docker stacks, never production) |
|---|---|---|---|---|
| 1 | **#139 E1** crypto spec, vectors, TypeScript | main | §5.1 | `npm run check:tui` green incl. `tui/test/crypto` (every vector, positive and negative, same error code); `npm run test:crypto` (`generate.mjs --check` fresh; vector copies identical); no app code uses it yet |
| 2 | **E1b** spec addenda | #139 | `ink` type and blob kinds (§2.2), content-named ciphertext blobs (§2.3), the `share` field and `shareKeys` (§2.5); new vectors from the independent generator; the TS implementation of them | vectors for `ink` and `share` pass in TS; SPEC §12 lists the changes; negative vectors for a swapped kind, a page blob opened as a cover, a share map under the wrong note |
| 3 | **#141 E3** backend keyset, gate, re-encrypt CAS, no ciphertext conflict copy | #139 | §5.1 | `go vet`, `go test ./...` with `TEST_DATABASE_URL`; golden test that an old client sees identical responses with no keyset and with a `plaintext` one; compose smoke on a unique `-p`; `npm run test:tui:sync` (terminal sync against the real API) still green |
| 4 | **E3b** backend: inknotes under the vault, hnotes rule | #141 | one migration: `notes.meta`, `ink_notebooks.meta`, `ink_notebooks.content_revision`, `ink_notebooks.cover_hash`. 426 gate on `/api/inknotes/*` and on the token-free `GET /api/files/{id}/content` (§4.3); every hnotes write refused once not `plaintext` (§1.1); in `encrypted` state: title and `meta` must be envelopes, flag columns the constants, every blob kind `RVB1`, name = SHA-256 of the stored bytes still checked; the content-named cover (`blobs/cover/{sha}`, `application/octet-stream`, §2.3); `X-Raven-Reencrypt` forward and rollback for notebooks with `contentRevision` (§4.2) and for the pin moving into `meta`; tombstone titles blanked (§4.2); the sweep knows `inknotes/`; `migrating → encrypted` needs zero hnotes rows and zero plaintext note/file/notebook fields (409 `PLAINTEXT_REMAINS`); `migrating → plaintext` also counts notebook envelopes; both blob caps (`/api/sync/files/…/blob` and `/api/inknotes/…/blobs`, today exactly 64 MiB) leave room for the `RVB1` overhead of a 64 MiB file; the route-table test classifies every `/api/inknotes` route | Go tests for the gate matrix, CAS cases (equal revision + plaintext → replace, envelope same kid → no-op, different edited_at → no-op, base = `contentRevision` after a re-encrypt → plain write, no conflict), strict-mode 422s, the hnotes rule, a 64 MiB file's ciphertext accepted; a golden test that with no keyset and with a `plaintext` one every `/api/inknotes` response is byte-identical to main's (with `contentRevision` = `revision` the only new member); `npm run test:ravenink:sync` (the existing 8 real-server tests) still passes; no client change |
| 5 | **E4a** raven-tui vault | E1b | `src/vault/`: key storage (Keychain via the `bun:ffi` spike, else the 0600 file), `raven-tui vault setup\|unlock\|lock\|status\|qr`, `:lock`, the Emergency Kit file, the QR drawn in the terminal; `GET/PUT /api/keyset` client with the compare-and-swap; sync **unchanged** | unit + pty tests: wrong and right password, 0600 refusal, setup against a loopback fake and against the real API on a throwaway stack (state `plaintext`); the data path is byte-identical to today; perf: unlock figure added to `test:tui:perf` |
| 6 | **E5a** raven native vault | E1b | the Swift crypto copy (`ravenNotes/Crypto`, from #140's `RavenCrypto` minus Rust-isms), Keychain `KeyStore`, enrol (QR scan with AVFoundation, or typed), unlock / lock, "vault ready" row in the settings sheet; sync **unchanged** | `ravenNotesTests`: every vector, positive and negative (448 cases as in #140), round trips with real randomness; UI test: enrol with a fixture keyset; `npm run test:ravennotes` green; owner installs it on the iPhone: the app behaves as before and shows the vault row |
| 7 | **E6a** ravenink vault | E1b | `InkCrypto` target (same source copy), Keychain group shared with raven native, enrol / unlock / lock in Settings; sync **unchanged** | `swift test` on `InkCryptoTests` (every vector); `npm run test:ravenink` (gesture matrix) unchanged and green; owner installs on the iPad |
| 8 | **E4b** raven-tui sync | E4a (+ E3b merged in) | `net/sync.ts`, `wire.ts`: encrypt on push, decrypt before the local write, conflict compare on decrypted text, `X-Raven-Crypto` on every call, "locked" and "update raven" states, file meta and `RVB1` streaming (up and down), no thumbnails, handwritten list and cover decrypt (`handwritten.ts`), "open in browser" on an encrypted note is disabled with a message until E7, the note and file `meta` (pins), a cached attachment starting with `RVB1` treated as ciphertext, `X-Raven-Crypto` on the settings probe and the hnote reads. No keyset or state `plaintext`: as today | `check:tui`; canary test: a unique string in a note title, body, tag, file name and file bytes is grepped across **every request body** of a loopback fake; `test:tui:sync` extended: tui and the second client round-trip encrypted on the real API with a Postgres + MinIO canary grep; "can't decrypt" is never pushed back; tui↔tui conflict copy on decrypted compare; perf budgets hold (decrypt 5 000 notes) |
| 9 | **E5b** raven native sync | E5a (+ E3b merged in) | `Wire.swift` is the one place that seals and opens (as its header already says), `BlobStore` streaming `RVB1` both ways (the sync and `AppModel`'s on-demand download), the note and file `meta`, a cached attachment starting with `RVB1` treated as ciphertext, header, locked / update states, local PDF thumbnails | `ravenNotesTests` with the fake `ApiTransport`: the canary never leaves in plaintext, decrypts the fixture vault, plaintext rows still read before the vault; `npm run test:ravennotes:sync` against the real API (state `plaintext`, then `migrating` created by the test); owner iPhone test against a throwaway stack the worker documents |
| 10 | **E6b** ravenink sync | E6a (+ E3b merged in) | `InkApi` / `SyncEngine`: title and `meta` envelopes, `RVB1` for manifest, pages, assets and cover, ciphertext names (the cover too), the local `plaintext digest → remote name` table on push and on pull, the manifest's asset table, `contentRevision` (no copy for a re-encrypt), header, locked / update states | `InkLibraryTests` with the fake server: canary in a title, a stroke, a picture, a PDF and the cover never appears in plaintext in any request or in the fake's object store; an unchanged page is not re-uploaded; interrupted upload leaves the listed row intact; `npm run test:ravenink:sync` (real API): two devices round trip encrypted, hash check on the ciphertext holds; status "update raven" on 426 |
| 11 | **E4c** raven-tui migrator | E4b | `raven-tui vault encrypt \| finish \| decrypt \| lost-device`; local backup before it starts; resume after a kill at every step; the verification report | rehearsal on a throwaway stack seeded like production (notes with frontmatter and links, files including a 60 MiB video and PDFs): kill the migrator at every step and resume; hashes match; an offline device's dirty plaintext edits push afterwards with **zero conflict copies**; an old-client script gets 426 and keeps its dirty rows; full rollback returns byte-identical plaintext; the canary scan of a `pg_dump` and of every MinIO object after `finish` finds nothing |
| 12 | **E6c** ravenink migrate and import | E6b | "Encrypt my notebooks" and "Decrypt my notebooks" (§4.2, §4.4 rollback), and the importer's encrypted push (`HnoteImporter` unchanged except that its uploads go through the encrypting `InkApi`, `ServerHnoteSource` sends `X-Raven-Crypto`, which the gate requires on `/api/hnotes` GETs while the vault is `migrating`, and an hnote the converter fails on is imported as picture pages from its previews, §2.4) | `npm run test:ravenink:sync`: `RealImportTests` seeds hnotes the way ravenh wrote them, vault in `migrating`, import, second device pulls and decrypts, the hnotes snapshot is byte-identical before and after; re-encrypt of a plaintext notebook kept offline-edited on another device makes no conflict copy; a seeded unconvertible hnote arrives as pictures; decrypt returns byte-identical notebooks; kill and resume |
| 13 | **E7** share pages | E5b, E4b, E3b | `notes.share_keys` migration, wire field, JS decrypt-and-render page (port of `markdown.go`, golden parity), `shareKeys` written by raven-tui and raven native when making a note public, `#k=` link builders, graph pages and their builders deleted | Go + bun golden HTML parity; the page script is plain ES on WebCrypto (Bun has it), so `bun test` runs the real page script against a small DOM stub and a local API: renders with the key, "missing key" without, attachments decrypt; the server access log of the test never contains `#k=`; one manual check by the owner in Safari |
| 14 | **E8** remove hnotes | E6c | migration drops the hnotes tables, deletes `links` rows of dead hnote ids (or all of `links`, per Q4), deletes `backend/internal/hnotes` (with #141's dead hnote encryption code and its hnote-table queries, §4.5), the tui hnote fallback and `bookmarkHnote`; `api sweep -hnotes`. Ravenink's `ServerHnoteSource` and "Import from ravenh" have nothing left to read; removing them is a separate later ravenink PR, not in this stack | `go vet`, `go test ./...`; `test:tui:sync`; `test:ravenink:sync`'s import test is retired with the server routes; AGENTS/CLAUDE.md sections on ravenh updated. **Deployed only after the owner confirms the import on his iPad** |
| 15 | **E9** rollout and cleanup | E8 | `scripts/backup.md` (the owner's one-line commands), the rollout checklist of §4.4, `CLAUDE.md` / memory-bank updates (the invariant sentence about the token and the new `X-Raven-Crypto`), the sweep for cleanup (§4.6), removal of the server thumbnail code (`pdftoppm` on sync blobs) once no plaintext remains | a restored backup of the encrypted state scanned for the canary: nothing; checklist signed in this plan's findings |

Outside the stack: `remove-linear-connection` (before #141's update, §5.1) and, if Q6 stays "remove", a small raven-tui PR removing refine (any time). Parallelism: 5, 6, 7 are independent of each other (all three need only E1b) and can be built at once; 8, 9, 10 likewise after E3b. Recommended merge order for the owner: 1, 2, 3, 4, then 5-6-7, then 8-9-10, then 11-12, then 13, 14, 15. **Turning encryption on needs all of 1-12 merged and installed**; 13 is needed before anyone shares a note after that, 14 before `vault finish`, 15 after.

Owner iPad test points: after 6 (raven native shows the vault row), after 7 (ravenink likewise), after 9 and 10 against a throwaway stack on the Mac (not production), after 12 (import on a rehearsal stack). The real migration is §4.4 with all three apps installed.

### 5.3 Risks (new or changed since the old plan)

1. **Updating #139 into the terminal app's lint bar** may change the TS crypto's public shape (Result unions instead of throws). The vectors fix the behaviour; the risk is review churn. Mitigation: the first commit of the update changes nothing but the paths.
2. **Two Swift copies drift.** Mitigation: vectors + `crypto-vectors check` + the cross test (§3.1).
3. **Ravenink under encryption** has the new protocol details: ciphertext names and the cover's content name (§2.3), `contentRevision` (§4.2), `meta`. Mitigation: they are specified in E1b / E3b before E6b is written, and E6b's real-server test covers a half-finished upload and an offline edit across a re-encrypt.
4. **Keychain via `bun:ffi` in a compiled binary** may not work. Mitigation: the spike comes first; the fallback is the 0600 file, which is what the token and OpenAI key already use.
5. **A forgotten hnote** (a trashed one) is deleted for good at §4.4 step 7. Mitigation: the importer's summary, the picture fallback for unconvertible ones (§2.4), Q3, the 30-day backup, and the server refusing `encrypted` while hnotes exist (so the order can't be skipped). Staying in `migrating` is always safe.
9. **Merging main into #141 breaks the build without a conflict** (`routes.go` vs the connections removals, `inknotes` outside `mountAPI`). Mitigation: §5.1 names each break; the route-table test fails if `/api/inknotes` is missing or ungated.
6. **Ravenink may or may not already hold plaintext on production.** The plan handles both (§4.1); the owner knows which.
7. **iPhone/iPad PBKDF2 cost** is unmeasured (26-79 ms on the Mac). 650 000 iterations should be a fraction of a second on an iPhone; E5a/E6a record the figure, and the keyset records its `kdf`, so changing it later re-wraps the keyset and touches no data.
8. Everything in the old plan's §8 that still applies stays: permanent loss, mixed clients (the 426 gate), plaintext residue (§4.6), key material in logs (redacted `Secret` types, never log envelopes), iOS memory with large blobs (chunked `RVB1`).

## 6. Questions for the owner (each has a default; the build proceeds on the default)

| # | question | default |
|---|---|---|
| Q1 | The Swift crypto in raven native and ravenink: a copy per app (each in its own module), or one local Swift package shared by both as an exception to "the apps share no code"? | **copy per app, vectors as the check** (§3.1) |
| Q2 | Which device creates the vault and encrypts notes and files: raven-tui on the Mac (long job, rehearsable) or raven native on the phone? | **raven-tui** |
| Q3 | Old ravenh notebooks: import into ravenink, confirm on the iPad, then delete them from the server. Trashed ones can't be imported: restore any you want in ravenh first. OK? | **yes** |
| Q4 | The links between old handwritten notes and notes made in raven-tui (`/api/links`, ids only, no text): keep them, or drop them with hnotes in E8? | **keep** (no data loss; ids only) |
| Q5 | Are raven native and ravenink signed with the same Apple team, so they can share one Keychain group and you type the Secret Key once per device? | **yes** |
| Q6 | raven-tui's refine sends the selected text to OpenAI, a third-party connection. Remove it, or keep it as the one exception (with a notice)? | **remove** (your 2026-12-16 rule) |
| Q7 | Share pages: a public note shows its own text and attachments, but no links to other notes, no embeds, no graph; `/share/graph` goes. OK? | **yes** |
| Q8 | Close #140 (its Rust is dead; its Swift moves into the two app PRs), update #139 and #141 by merging main? | **yes** |
| Q9 | Delete the plaintext backups 30 days after cleanup? | **yes, 30 days** |

Dropped from the earlier list: Linear (removed, owner 2026-12-16), bookmarks (encrypted, per "everything"), raven-tui key storage and the setup QR's https rule (engineering defaults, not decisions).

The owner defaults of §0 (D3, D4, D5, D10 and the rest) stand unless he says otherwise; each one he flips changes the named PR, nothing else.
