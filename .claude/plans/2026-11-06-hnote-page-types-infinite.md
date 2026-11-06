---
id: feat-hnote-page-types-infinite
date: 2026-11-06
status: implemented
builds_on: [hnotes-local-first, WAB-216]
---

# Handwritten notes: page types (blank, grid) × (light, dark) and infinite notes

Owner's ask: "(blank, grid) x (dark, light) + infinite pages" — a page-type
picker with four entries, and an "infinite note" switch at creation that can
never be turned back into a normal notebook; the page styles still apply to
the infinite canvas.

## Page types — no migration

The per-page `hnote_pages.template` column (mobile v2 / server `0009`) already
held `'blank' | 'dark' | 'grid' | 'lined'`. The picker now offers
`blank` (blank light), `grid` (grid light), `dark` (blank dark) and the one new
value `grid-dark` (grid dark). Rendering splits the value into fill and
pattern — a dark fill is `'dark'` or any `-dark` suffix, the pattern is the
prefix — in `HnotePageView.swift` (`isDark` / `pattern`; dark grid lines are
gray 0.32) and in the PageManager thumbnail CSS (`data-template=grid-dark`,
`rgba(255,255,255,.22)` lines). `lined` is hidden from `PAGE_TEMPLATES` but
existing lined pages render unchanged; the comment in
`mobile/src/hnotes/constants.ts` says how to put it back.

## Infinite notes — `hnotes.layout`

A notebook-level column, `layout TEXT NOT NULL DEFAULT 'pages'
CHECK (layout IN ('pages','infinite'))`:

- backend migration `0019_hnote_layout` (up/down); `NormalizeLayout` maps
  anything but `infinite` to `pages`; `POST /hnotes` honours it; the PATCH
  allow-list does not include it; the sync upsert INSERTs it and the
  `ON CONFLICT` branch never touches it, so no manifest can flip a notebook.
  `sync_service_test.go` pins all of that (two tests need `TEST_DATABASE_URL`).
- mobile `hnotes.db` user_version 4 (same ALTER + CHECK); `repo`, `sync`
  (manifest both directions, pre-layout servers default to `pages`), `Hnote`
  type, `createHnote(layout)`.
- shared `Hnote.layout` / `HnoteLayout` in `data.svelte.ts`; the desktop
  `HnotePane` stays view-only and shows the single preview at its natural
  (tall) height with "infinite canvas" wording.

The switch (`role="switch"`, "infinite note") exists only in the HnotesTab
create sheet; after creation nothing in the UI, the API or sync can change it.

### Growth behaviour

An infinite note is one page whose height, in multiples of the page width, is
stored in the existing page-widths array (start 11/8.5 = Letter). The ground
view grows it DOWNWARD in half-Letter steps whenever ink or an image comes
within a quarter Letter-height of the bottom (`growInfiniteCanvasIfNeeded`,
fed by `onContentExtentChanged`). The template pattern tiles the whole canvas.
Page indicator, PageManager, add-page, overscroll-to-add and the two-finger
long-press delete are all disabled for infinite notes. Images dropped on an
infinite canvas are normalised against a square of page width.

### PDF export

`exportPagesToPdf({ tile: true })` slices the tall canvas into US-Letter
strips, so an infinite note exports as N portrait pages (the self-test
asserts 2 pages after growth from 503 to 742 pt).

## Tests

mobile `store.test.ts` (v4 schema, layout CHECK, manifest/hydrate layout),
`e2e/hnotes.spec.ts` (picker labels, grid-dark thumbnails, manifest layout
both ways, the infinite spec: switch present only at creation, no page chrome,
template applies, tiled export), the native self-test (new "PencilKit infinite
canvas: grid-dark template, grows with ink, tiled PDF" check) and the Go tests
above.

## Open choices (defaults shipped)

- `lined` hidden from the picker (one-line revert).
- Vertical-only, downward growth; horizontal growth would also need a width.
- Desktop: one tall preview, not a page strip.

## Migration-number note

Open PR #73 (`feat/hnotes-core-polish`, to be re-ported from main) also claims
mobile `hnotes.db` user_version 4 (its `hnote_bookmarks` table). Whichever
lands second renumbers (mobile v5 / backend 0020). A simulator that ran the
other branch keeps its old v4 schema and must be reset before `test:ios`.
