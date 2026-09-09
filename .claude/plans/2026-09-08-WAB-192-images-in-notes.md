---
id: WAB-192
date: 2026-09-08
primitives: [obsidian-embed-sizing, codemirror-block-widget-live-preview, embed-lightbox]
builds_on: [WAB-14, WAB-123, WAB-176, WAB-178]
gotchas:
  - "@codemirror/view 6.43 hangs the view off `.cm-content` as `el.cmTile.root.view`, not `el.cmView.view`; an e2e helper that reaches the EditorView from the page must try both."
  - "A markdown image URL that contains `)` (an SVG data URI with `url(#g)`, say) ends the `![](…)` match early — keep test fixtures paren-free; real uploads are proxy URLs and never hit this."
  - "Playwright `page.mouse` events do not auto-scroll: `scrollIntoViewIfNeeded()` the resize handle first or a 600px PDF frame puts it below the viewport and the drag silently does nothing."
  - "The `![alt](data:…)` source line wraps over many visual rows, so ArrowDown counts do not leave it; click the target line instead."
  - "jsdom has no layout: the widget's resize maths reads `getBoundingClientRect().width || parseFloat(style.width)` so unit tests can stub the rect per element, and a 0 text width means 'no cap'."
---

# WAB-192 — images in notes

Linear: https://linear.app/wabarurse/issue/WAB-192/images-in-notes
Branch: `feature/WAB-192-a`

## Context

Images (and PDFs) dropped into a desktop note rendered as a fixed 320×240 thumbnail. The corner
drag-resize only touched inline DOM styles, so the moment the widget was rebuilt — clicking the
image (which dropped the cursor into its line and swapped the widget for the raw `![…](…)` link),
arrowing down onto the line, or reopening the note — the size snapped back. Clicking an image had no
preview; it just exposed the markdown.

The ticket asks for Obsidian's strategy. Obsidian keeps the display size *in the markdown* as
`![alt|640](src)` (width, aspect kept) or `![alt|640x480](src)`, and in Live Preview an embed on
the active line shows its source **and** stays rendered underneath.

## Approach

- **`shared/notesEngine/src/embedSize.ts`** (platform-agnostic): `parseEmbedAlt` /
  `formatEmbedAlt` split and rebuild the `label|WxH` alt suffix; `withEmbedSize` rewrites one
  embed string; `resizeEmbedInMarkdown` rewrites the first embed with a given raw alt+src inside a
  whole note (for renderers with no source offsets, i.e. mobile). Exported from `@notes-engine`.
- **`fileEmbedPreviewExtension.ts`** (desktop CodeMirror widget, rewritten):
  - default wrapper is `display:block; width:100%` → the width of the text column; `|W` pins the
    width (capped by `max-width:100%`), `|WxH` also pins the height. Image height is `auto`
    (aspect kept); PDFs keep a 600px frame unless `|WxH` says otherwise.
  - the resize handle updates the DOM live and, on mouseup, dispatches a doc change that writes
    `|W` (images) or `|WxH` (PDFs) via `withEmbedSize`. The embed is located from the widget DOM
    with `view.posAtDOM`, so stale positions never matter. The width is capped at the text column.
  - active line: instead of dropping the decoration, the widget is emitted as a **block widget
    after the line** (`Decoration.widget({block:true, side:1})`), so the source is editable while
    the image stays visible at its saved size. `eq` no longer includes `from`, so typing above an
    image does not rebuild it.
  - `ignoreEvent` returns true for everything but the caption; the `<img>` swallows mousedown and
    its click opens the lightbox. Clicking the caption still places the cursor (= reveal source).
  - both kinds get a `⤢` "Open preview" button; the PDF iframe eats clicks so that is its entry.
- **`imageLightbox.ts`**: single `role="dialog"` overlay on `document.body`; wheel / `+` `−` / `1:1`
  / keyboard (`+ - 0`) zoom, drag to pan, double-click toggles 2×, Escape / ✕ / backdrop click
  closes. The same overlay hosts an `<iframe>` for PDFs.
- **`desktop/src/renderer/src/lib/exportNotePdf.ts`**: the export's inline image regex now
  strips the size suffix from `alt`, emits `width`/`height` attributes, and turns the PDF marker
  (`"open:<url>"` title, previously left as raw text) into a link.
- **Mobile** (`NoteEmbedViews.tsx`, `NotesEngine.tsx`): the render rule parses the alt with
  `parseEmbedAlt` (caption shows the label, not `|640`), seeds the resizable frame with the persisted
  size (never wider than the text), and on pan release writes `|WxH` back into the note through
  `resizeEmbedInMarkdown` + the existing autosave. Typecheck only — see below.

Why alt-suffix rather than a side table or HTML `<img width>`: it is what Obsidian does (the
ticket's explicit ask), it survives sync/export/mobile unchanged because it *is* the note text,
and it needed no schema or backend change.

## Tests

- `shared/notesEngine/src/embedSize.test.ts` — 15 unit tests for the four helpers.
- `shared/notesEngine/src/fileEmbedPreviewExtension.test.ts` — 11 tests on a real `EditorView`
  (jsdom): text-width default, `|W` / `|WxH` applied, caption/alt cleaned, widget kept on the
  active line with the source visible, drag → `|250` written and re-rendered, minimum width, click
  → dialog with zoom/wheel/buttons/Escape and the cursor untouched, PDF variant (`|WxH`, `⤢`).
- `desktop/e2e/note-images.spec.ts` — 2 Playwright specs against the **built** app: image is the
  text column width (±2px), click opens the dialog and `.cm-content` never shows `![cat`, wheel and
  `+` change `data-scale`, drag −150px writes `![cat|N](` into the doc *and* the SQLite mirror,
  ArrowDown onto the line shows the source with the image still at N px, leaving keeps N, creating
  another note and reopening the first restores N. PDF spec: text width, 600px frame, drag
  (−100,−200) → `|Wx400`, `⤢` opens the iframe dialog. Proven able to fail: inverting the
  `toContain('![cat|N](')` assertion went red, then restored.

## Outcome

Verification loop (repo root, 2026-09-08):

| check | result |
| --- | --- |
| `npm run typecheck` | 0 errors |
| `npm test` | 10 files / 100 tests green (was 61) |
| `npm run test:e2e` | 6 specs / 9 tests green (7 pre-existing + 2 new), none skipped |
| `cd backend && go vet ./... && go test ./...` | vet clean; connections, googlesync, shared green |
| `cd mobile && npm run typecheck` | 0 errors |

Ran the built app headlessly (Playwright `_electron`, isolated userData) and looked at screenshots:
Notes → `+ New` → typed a title, inserted `![beach.png](data:image/svg+xml,…)` through the
editor → the image filled the text column with caption and `⤢`; dragged the corner 400px left →
the note read `![beach.png|274](…)`; ArrowDown ×2 onto that line showed the source with the image
still rendered beneath at 274px; clicked the image → full-screen dialog, wheel → `125%`, caption
`beach.png`; Escape closed it. No `pageerror` / fatal `console.error` in either e2e spec.

Not proven:
- **Docker (`docker-build` / `docker-up`)**: no `docker` binary exists on this machine (no Docker
  Desktop, colima, podman or orb), so none of the three compose stacks were built or run. The
  change touches no backend, Dockerfile or compose file.
- **Mobile at runtime**: no headless driver; only `tsc` covers the RN embed changes. The pan
  release → `|WxH` write path and the `react-native-markdown-display` `alt` attribute carrying
  the raw `label|W` text are untested on a device.
- **Real uploads**: the e2e uses data-URI images/PDFs. Drop/paste of a real file goes through the
  unchanged `fileEmbedExtension` → `markdownFor`, which still emits a size-less embed (= text width).
- The PDF `<iframe>` inside the lightbox relies on Chromium's built-in viewer for in-document zoom;
  the overlay's own zoom scales the frame.
