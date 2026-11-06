---
id: feat/hnotes-core-polish-v2
date: 2026-11-06
primitives: [pencilkit-undo-manager, save-queue, revisioned-outbox, shared-library-rows, page-preview]
builds_on: [2026-10-25-v2-only-restructure, 2026-10-26-raven-lowercase-ui, 2026-11-06-hnote-page-types-infinite]
supersedes: PR #73 (branch feat/hnotes-core-polish, last commit cf18432)
gotchas:
  - "PR #73 was written against the pre-#76 tree (desktop/v2, mobile/v2, shared/hnoteEngine). It is ported here file by file onto main; the old branch is left open for the publisher to close, not rebased."
  - "shared/hnoteEngine no longer exists; the save queue lives at mobile/src/hnotes/saveQueue.ts because HnoteScreen is its only importer."
  - "Local hnotes.db schema version is MIGRATIONS.length in mobile/src/hnotes/store.ts. #80 (infinite notes) merged first and owns v4 (`hnotes.layout`); the hnote_bookmarks entry is v5 here, and selfTest.ts / store.test.ts expect user_version 5. A simulator that ran the pre-rebase branch has a v4 schema WITHOUT the layout column and must be reset before `npm run test:ios`."
  - "Rebased onto #80: #73 removed the \"⋯\" overflow menu, which was where #80 put an infinite note's \"canvas template\". It is now a \"template\" button beside the title (aria-label \"canvas template\"), shown only for infinite notes in place of + page / pages; + pdf is hidden for them. PagePreview takes a `label` so the desktop pane keeps #80's \"infinite canvas\" wording."
  - "#73 has no backend migration: the Go change is only that the hnote manifest upsert stops overwriting is_pinned. Deploy backend with the clients so a stale drawing manifest cannot revert a desktop bookmark."
  - "The native self-test launch argument is --raven-self-test after #77; #73's HnoteCanvasPlugin self-test gate still said --twozero-self-test and made npm run test:ios fail with 'Self-test only' until renamed."
  - "Visible chrome is lowercase after #77; #73's new strings (vault label, 'bookmark', 'retry page 1', 'preview could not load') were lowercased in the port, Swift UIAction titles stay as #73 wrote them (OS-style menus are out of the lowercase rule)."
---

# hnotes core polish — port of PR #73 onto main

## Why a new branch

PR #73 ("Polish hnotes tools, undo, shared library and desktop previews", 32 files, +1443 −449
against its merge-base `29f52bf`) predates the v2-only restructure (#76: `desktop/v2/` → `desktop/`,
`mobile/v2/` → `mobile/`, `shared/hnoteEngine` removed) and the raven/lowercase rename (#77).
Rebasing produced conflicts in most files, so the user asked for a fresh PR from main. This branch
is that PR: same behaviour, new paths, new casing. It supersedes #73.

## File mapping

| #73 (base 29f52bf)                                   | this branch (base 9d6c23a)                       |
| ---------------------------------------------------- | ------------------------------------------------ |
| `backend/internal/hnotes/sync_service.go`            | unchanged path                                   |
| `backend/internal/notes/titles_test.go`              | unchanged path                                   |
| `desktop/v2/e2e/hnotes.spec.ts`                      | `desktop/e2e/hnotes.spec.ts` (names lowercased)  |
| `desktop/v2/vitest.config.ts`                        | not needed — main already uses `viteConfig.server?.fs` |
| `mobile/v2/e2e/hnotes.spec.ts`                       | `mobile/e2e/hnotes.spec.ts`                      |
| `mobile/v2/ios/App/App/Hnote/*.swift` (3)            | `mobile/ios/App/App/Hnote/*.swift`               |
| `mobile/v2/ios/App/App/Native/*.swift` (2)           | `mobile/ios/App/App/Native/*.swift`              |
| `mobile/v2/src/components/PageManager.svelte`        | `mobile/src/components/PageManager.svelte`       |
| `mobile/v2/src/hnotes/{data.svelte,files,repo,store,store.test,sync}.ts` | `mobile/src/hnotes/…`       |
| `mobile/v2/src/lib/{native,selfTest}.ts`             | `mobile/src/lib/…`                               |
| `mobile/v2/src/mobile.css`                           | `mobile/src/mobile.css`                          |
| `mobile/v2/src/screens/{HnoteScreen,HnotesTab}.svelte` | `mobile/src/screens/…`                         |
| `shared/hnoteEngine/src/saveQueue{,.test}.ts`        | `mobile/src/hnotes/saveQueue{,.test}.ts`         |
| `shared/ui/src/components/{LibraryHeader,LibraryRow}.svelte` (new) | unchanged path                     |
| `shared/ui/src/features/hnotes/{HnoteList,HnotePane,PagePreview}.svelte` | unchanged path               |
| `shared/ui/src/features/notes/NotesList.svelte`      | unchanged path                                   |
| `shared/ui/src/lib/data.svelte.ts`                   | unchanged path                                   |
| `.claude/memory-bank.md` hunk                        | rewritten as the 2026-11-06 entry + this file    |

## Rebase onto #80 (infinite notes, hnotes.db v4)

20 of the 32 files overlap #80. Infinite notebooks keep every #80 rule — `layout` field and
manifest, no page indicator / page manager / add-page / overscroll / long-press delete, not a
`movePages` target, template tiles the whole canvas, `exportPagesToPdf({ tile })` strips, images
normalised against a square, `grid-dark` — alongside #73's polish:

- `HnoteScreen.svelte`: #73's `canvasReady` mount carries #80's `layout`; `pasteImage` uses
  `imageUnitAspect`; export passes `{ tile: infinite }` with #73's fresh `listPages`; `addPage`
  refuses infinite; header shows `canvas template` (→ `setPageTemplate` on the single page)
  instead of `+ page` / `pages` for infinite notes; `+ pdf` hidden for them.
- `HnotesTab.svelte`: #73's `HnoteList` with `oncreate` opening #80's create sheet (the infinite
  switch); delete goes straight to the confirm dialog (no intermediate action sheet).
- `HnotePane.svelte` / `PagePreview.svelte`: #73's retrying preview with an optional `label`, so
  an infinite note still reads "infinite canvas".
- `TwozeroHnoteGroundView.swift`: both `imageUnitIsSquare` and the undo/history callbacks are
  wired on each page view. `store.ts`: #80's v4 `layout` then #73's v5 `hnote_bookmarks`.
- `mobile/e2e/hnotes.spec.ts`: #80's infinite spec drives the direct buttons (no overflow menu);
  #73's specs create notebooks through the sheet (`newNotebook`); the first spec's "+ page"
  picker asserts #80's four labels and creates a `grid-dark` page.

## Behaviour (unchanged from #73)

- Notes and Handwritten lists share `LibraryHeader` / `LibraryRow` but keep separate lists,
  bookmarks, title search and sort preference. Mobile's Handwritten tab renders the same
  `HnoteList` as desktop with injected local mutations.
- PencilKit keeps one per-page `UndoManager` for ink, eraser sweeps, lasso edits and media.
  Two-finger double-tap and the toolbar undo call the same action; drawings in history use base
  coordinates so viewport scaling does not clear it. Image undo posts `imagesRestored` through
  `HnoteCanvas`; `restorePageImages` re-inserts rows, clears tombstones and marks the bytes dirty.
  Deleted image files stay on disk until the page/notebook is deleted so undo can restore them.
- `saveQueue.ts` serialises page saves; `flush` waits for in-flight exports and later edits.
  Leaving the screen, page operations and PDF export flush first.
- Desktop page previews keep the page aspect ratio, retry failed images, and refresh on focus /
  every 15 s while open.
- Local hnotes schema v5 adds the `hnote_bookmarks` revisioned outbox (v4 is #80's `layout`). Explicit PATCHes carry
  bookmark edits; foreground sync pulls server bookmark state while keeping pending local edits.
  The backend manifest upsert no longer overwrites `is_pinned` (`TestHnoteManifestPreservesExplicitBookmarks`).

## Verification

Recorded in the task checks and the PR body (`/tmp/pr73/pr-body.md` at port time). Pre-existing
failures on clean main (mobile `doubleTap.test`; mobile e2e notes double-tap + attachments rename;
6 desktop vitest cases in `shared/notesEngine` attachments / fileEmbedPreview / wikiLinkExtension)
are not from this branch. One assertion in `desktop/e2e/hnotes.spec.ts` was inverted once to prove
the spec can fail, then restored.
