---
id: WAB-233
date: 2026-09-17
primitives: [client-model-vocabulary-rename, storage-name-kept, lucide-bookmark-icon]
builds_on: [WAB-236, WAB-234, WAB-216, WAB-122]
gotchas:
  - "The notes sidebar ALREADY had a Bookmarks tab filtering on `isPinned`, and its empty state read 'Pin a note to bookmark it.' — two words for one thing. That mixed vocabulary is what the ticket removes."
  - "`is_pinned` is three different names in three layers: the SQLite column, the server wire field (`isPinned`, Go `json:\"isPinned\"`), and the client model. Only the CLIENT model was renamed; the column and the wire keep the legacy name, so there is no database migration and sync against a deployed backend is untouched. The translation is one line each in `toNote`/`toFileAsset`."
  - "`shared/notesEngine/src/sync/wire.ts` is the wire contract and keeps `isPinned`; nothing in sync/push.ts or sync/pull.ts changed."
  - "Rebased onto WAB-234 (todos/habits/events deleted) and WAB-236 (the note row menu became `RowActions`): the 📌/🖈 emoji buttons this ticket first rewrote went away with their screens, and the bookmark action is now one entry in the `RowActions` array, not a hand-rolled `DropdownMenu`."
  - "electron-vite build does not regenerate `mobile/src/generated/notesHtml.ts`; the root `npm run test:e2e` does, and the regenerated bundle is committed."
  - "`L=\"docker compose …\"; $L up` fails under zsh (no word splitting). Run the compose loop under `bash -c`."
---

# WAB-233 — remove pin, use bookmark instead

Linear: https://linear.app/wabarurse/issue/WAB-233/remove-pin-use-bookmark-instead
Branch: `feature/WAB-233-a`

## Context
The ticket has no description. In the app, one flag drove two different words: the notes sidebar
called the section "Bookmarks" (with a lucide `Bookmark` tab icon) while the row menu offered
"Pin"/"Unpin" with a `Pin` icon, and the empty state said "Pin a note to bookmark it." Mobile
mirrored it in the notes action sheet and the note menu. (Todos, habits and events had 📌/🖈 emoji
buttons too; WAB-234 deleted those screens outright while this branch was in flight.)

## Approach
Bookmark is now the only word the product uses for the flag.

- **Desktop notes (`features/notes/NotesList.tsx`)**: the `Pin` icon import is gone. The `RowActions`
  entry is "Bookmark" / "Remove bookmark" with a `Bookmark` icon, the row's own marker is a filled
  `Bookmark`, and the empty state reads "Bookmark a note to see it here."
- **Client model (`shared/notesEngine`)**: `Note.isPinned` → `Note.isBookmarked`, same for
  `FileAsset`; the write shape is the new exported `NoteWrite` with `is_bookmarked`. `local/repo.ts`
  maps to and from the unchanged `is_pinned` column in `toNote`/`toFileAsset` and in the one
  `UPDATE`/`INSERT` that sets it. `hooks/useNotes.ts` mutation bodies follow.
- **Storage and wire untouched**: the SQLite column, `sync/wire.ts`, `sync/push.ts`, `sync/pull.ts`
  and the whole Go backend still say `is_pinned`/`isPinned`. No migration, no sync break, and an
  existing local database keeps its bookmarks.
- **Mobile**: the notes list action sheet and the note menu say "Bookmark" / "Remove bookmark" /
  "Bookmark note" and send `is_bookmarked`; the bookmarks filter and sort read `isBookmarked`.

## Tests
- `shared/notesEngine/src/local/bookmark.test.ts` (new, 3 tests): `is_bookmarked` round-trips as
  `isBookmarked`, the row's `is_pinned` column is what actually flips, a bookmarked note sorts first,
  and an unrelated content update leaves the flag alone.
- `desktop/e2e/note-bookmark.spec.ts` (new): drives the built app — the row menu shows "Bookmark" and
  no menu item matching /pin/i, clicking it writes `is_pinned = 1`, the menu then offers "Remove
  bookmark", the Bookmarks tab lists that note and not a plain sibling, and removing it restores the
  new empty-state copy. Inverting the first assertion to look for "Pin" fails the spec.
- Updated the two existing tests that constructed the old field name (`titles.test.ts`,
  `legacyWikiLinks.test.ts`).

## Verification
Re-run after the rebase onto main (WAB-234/235/236/237): typecheck 0 errors · vitest · Playwright ·
`go vet` + `go test` · `mobile npm run typecheck` · all three compose stacks
(`backend/docker-compose.local.yml`, `backend/docker-compose.yml`, `docker-compose.dev.yml`) build,
`up -d --wait` healthy, `/health` returns `{"data":{"status":"ok"}}`.
