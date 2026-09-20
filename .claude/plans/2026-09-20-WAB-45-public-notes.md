---
id: WAB-45
date: 2026-09-20
primitives: [postgres-migration, local-first-sync, svelte-shared-ui]
builds_on: [WAB-45 (2026-09-19 share pages), WAB-233, WAB-243]
gotchas:
  - "A public page must not expose a private note through the AUTHOR's own markdown: `[[Private]]` has to stay inert text and `![[Private]]` must inline nothing. Done by building the page's note index from public notes only (`publicOnly`), not by filtering at render time."
  - "A private note and an unknown id must answer identically (404, same body), or a link becomes a probe for which uuids exist."
  - "The conflict copy that sync/push.ts creates must NOT inherit `is_public` — it is a new note and would otherwise silently get its own public page."
  - "Adding a column to the device mirror needs a `DELETE FROM sync_state WHERE key = 'revision_cursor'` in the same migration, or the flag never arrives on an already-synced device."
  - "The v1 `Note` type gained a required field, so every test fixture building a Note literal needs it (legacyWikiLinks.test.ts). The FileAsset mapping in local/repo.ts sits right beside the note one and must NOT get the field."
---

# WAB-45 — public toggle, and "Open in browser"

Linear: https://linear.app/wabarurse/issue/WAB-45/notes-and-hnotes-url
Branch: `feat/public-notes` → `Feat/url` (stacked on #52) → main

## Context
The share pages shipped first (#51, #52) with every note reachable by uuid. This adds the gate the
user asked for: **a note is private until published**, its URL is blocked while private, and the
app offers no link for it. The action also changed from "Copy link" to **Open in browser**, and
mobile got it too.

## Approach
- **Backend.** Migration `0018_note_is_public` adds `notes.is_public BOOLEAN NOT NULL DEFAULT FALSE`
  — private by default, so nothing becomes public by upgrading. It flows through the notes DTO and
  patch allow list, and through the sync wire in both directions (`SyncNote.IsPublic`).
  `share.NotePage` 404s a private note with the same page an unknown id gets, and builds its note
  index from `publicOnly(documents)` so one shared note can never expose another. The graph is
  unchanged: it carries no titles or ids, so it still shows the whole shape.
- **Device mirror.** Schema v4 adds `is_public` and drops the revision cursor so the flag re-pulls.
  `Note.isPublic`, `NoteWrite.is_public`, push/pull and the update hook carry it.
- **Open, not copy.** `lib/shareLinks.ts` (dependency-free, shared by every app) keeps the paths and
  now the two messages for opening; the per-app half became v1's `lib/openShareLink.ts`
  (`window.open` → main's window-open handler) and `shared/ui/src/lib/shareLinks.ts`
  (`platform().openExternal` — Tauri's opener on desktop, Capacitor's on the phone).
  `openNoteLink` refuses a private note and says so rather than opening a dead tab.
- **UI.** Note options (v1 `NoteScreen.tsx`, shared `NoteScreen.svelte`) gained **Make public /
  Make private** and **Open in browser** (disabled while private); the graph header's button is now
  **Open in browser**. Mobile's note actions sheet gained both rows.

## Outcome
Root: typecheck 0 · vitest 420 · Playwright 41/41 (`note-public-link.spec.ts` covers publish →
open → unpublish).
v2 + shared/ui: svelte-check 0/0 · vitest 29 · cargo 22 · Playwright 48/48.
Mobile: svelte-check 0/0 · vitest 8 · Playwright 13/13.
Backend: `go vet` clean, `go test ./...` green.

Proven live against `docker-compose.local.yml`: a new note 404s; `PATCH {"is_public":true}` makes
its page 200 while the other note stays 404; the published page renders a link to the private note
as inert text and inlines none of its body; `sync/pull` reports `isPublic` per note and a
`sync/push` carrying `isPublic: true` comes back echoed and serves its page immediately.

## Not done / deliberate
- The link TEXT the author typed (`[[Secret plan]]`) still shows on their own public page as inert
  text — rewriting an author's words would be worse. Only the target is blocked.
- The graph shows private notes, anonymously. Restricting it to public notes would empty it, since
  everything starts private, and the page reveals no names either way.
- Hnotes still have no share page at all.
