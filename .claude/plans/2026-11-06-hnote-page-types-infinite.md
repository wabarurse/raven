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

### Growth behaviour (superseded 2026-11-07 — see "Freeform-style canvas")

As shipped in #80 an infinite note was one Letter-sized page growing DOWNWARD
in half-Letter steps, with page chrome around it. The owner's verdict on
device: "i dont see how its an infinite note, it should take up the entire
note area… like apple freeform". Replaced by the model below.

### Freeform-style canvas (branch `fix-hnote-infinite-freeform`)

The drawing is kept in ONE canvas-space coordinate system (natural 1× points,
origin where #80 notes started their ink, negative coordinates allowed —
PencilKit stores them as-is). The single `HnotePageView` is a square WINDOW
onto that space, `infiniteWindowSide` = 3 × the larger screen dimension on a
side, zero margins/gaps and no outline/shadow, so it fills the note area edge
to edge; `HnoteScreen` sends `pageMargin: 0, pageGap: 0` for an infinite
canvas. The window never grows: it SLIDES. `HnotePageView.setViewport(origin:
displayScale:)` maps canvas → page in one affine pass (`(p − origin) × scale`),
and the ground view's `recenterInfiniteWindowIfNeeded` (every scroll frame,
deferred while a Pencil stroke is in progress or a pinch is live) moves the
canvas origin by the viewport's drift and `contentOffset` back by the same
amount once the drift exceeds a sixth of the window — so there is always at
least half a screen of drawable room past every visible edge, in all four
directions, at any zoom. A zoom bake re-places the window around the focus
point. Nothing about the window position is persisted: a reopened note
starts with the viewport's top-left at the canvas origin (where #80 notes
drew), so no migration, no local table. `canvasUnitWidth` (Letter page width
= screen min − 32) stays the unit images are normalised against, so #80 image
geometry keeps its size and place.

The template is a `CATiledLayer`-backed `TemplateBackgroundView` with a
`canvasOffset`/`canvasScale`, so the grid is phase-locked to canvas space and
tiles the whole visible area at every pan/zoom; the grid pitch (28pt) folds by
powers of two into [14, 56) on screen so a zoomed-out canvas shows a coarser
grid rather than a mesh. Ink far from the origin stays crisp because
PencilKit renders the drawing in window coordinates, never a huge content view.

Self-test hooks on the `HnoteCanvas` plugin: `canvasRect()` (natural area
reachable so far: every window position visited ∪ the content's extent) and
`panBy({dx, dy})` (screen-point pan as if dragged, then let the window
follow).

### PDF export and previews

`HnotePageView.exportCrop` is the content's bounding box (ink + images) plus a
6 % page-width margin, widened to at least one page-width square; an empty
canvas exports a Letter rect. `exportPreviewToFile` renders that crop, so the
page preview (desktop `PagePreview`, "infinite canvas") shows the drawn
region, not the window. `exportPagesToPdf({ tile: true })` tiles that preview
into a 2-D grid of US-Letter pages (rows × columns, the narrower side fitted).

## Tests

mobile `store.test.ts` (v4 schema, layout CHECK, manifest/hydrate layout),
`e2e/hnotes.spec.ts` (picker labels, grid-dark thumbnails, manifest layout
both ways, the infinite spec: switch present only at creation, no page chrome,
template applies, tiled export), the native self-test ("PencilKit infinite canvas: fills the viewport, extends in all four
directions, canvas-space ink, grid-dark, tiled PDF": window ≥ viewport,
`panBy` left/up/right/down each extends `canvasRect`, a stroke at (−900, −700)
keeps its position across an `exportDrawingToFile` → remount round trip, the
bounding-box preview tiles into ≥ 2 Letter pages; `coreSelfTest` checks a
window slide shifts displayed ink without touching the base drawing) and the Go tests
above.

## Open choices (defaults shipped)

- `lined` hidden from the picker (one-line revert).
- ~~Vertical-only, downward growth~~ → Freeform-style sliding window (above).
- Window position is not persisted (reopen at the origin); a "last viewport"
  memory would be a local-only addition if wanted.
- No minimap / "jump to content" affordance yet for ink far from the origin.
- Desktop: one tall preview, not a page strip.

## Migration-number note

Open PR #73 (`feat/hnotes-core-polish`, to be re-ported from main) also claims
mobile `hnotes.db` user_version 4 (its `hnote_bookmarks` table). Whichever
lands second renumbers (mobile v5 / backend 0020). A simulator that ran the
other branch keeps its old v4 schema and must be reset before `test:ios`.
