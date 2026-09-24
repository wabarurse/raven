---
id: WAB-252
date: 2026-09-23
primitives: [css-scroll-containment, date-grouping, terminal-dark-ui]
builds_on: [WAB-238, WAB-243]
gotchas:
  - "Both desktops already scrolled the explorer (`.knowledge-file-scroll`) and the note (`.cm-scroller`) separately at 1280×800 in the Playwright probes; html/body were merely never sealed (`overflow: visible`), so any overflow anywhere — a short window under the editor's 240px min-height, a status line, an overlay — put a scrollbar on the whole page. Mobile had `overflow: hidden` on html/body already; desktop now does too."
  - "`.note-scroll-container { scrollbar-width: none }` was dead: that div is not the scroller (CodeMirror's `.cm-scroller` is). Removed rather than kept as a misleading rule."
  - "The date-group fold uses a `<button aria-expanded>` like the folder rows, not `<details>`: the explorer specs already drive folders by aria-expanded, and a closed group mounts nothing (Svelte `{#if}` / React `&&`)."
  - "In the flat tree folders render before loose notes, so `Projects/Nested old` lists first under File name (A to Z); the spec asserts that order."
  - "desktop/v2 `npm test` fails in a worktree on `tauriBridge.test.ts` (`Denied ID …/pdf.worker.mjs?raw`): Vite's fs.allow rejects the symlinked node_modules under the MAIN checkout. Same test passes in the main checkout; unrelated to this ticket."
---

# WAB-252 — scroll area & side bar

Linear: https://linear.app/wabarurse/issue/WAB-252/scroll-area-and-side-bar
Branch: `Fix/scroll-areas`

## Asks
1. The side bar and the note each scroll on their own; the entire app content never has a scroll bar.
2. Sorted by time (the default is modified time), the side bar groups notes by date, collapsible.
3. Mid-ticket: "follow the /terminal-dark-ui" — applied to what this ticket draws (fold rows,
   scrollbars), not as a restyle of the app (the v2 terminal-dark restyle was reverted on 09-18).

## What changed
- **Scroll containment** (`desktop/src/renderer/src/styles/global.css`, `components/notes/workspace.css`,
  shared by v1, v2 and mobile): `html, body, #root { overflow: hidden }`; `.knowledge-app`,
  `.knowledge-workspace`, `.knowledge-files`, `.knowledge-main`, `.knowledge-note-pane` are
  `overflow: hidden`, so the only scroll areas are the explorer list (`overflow-y: auto`,
  `scrollbar-gutter: stable`, no horizontal scroll) and CodeMirror's `.cm-scroller`. Scrollbars
  follow the terminal-dark recipe: 8px, square, `#3a3a3a` thumb on a transparent track.
- **Date groups** (`shared/notesEngine/src/dateGroups.ts`, framework-free): `dateBucket` →
  today · yesterday · this week (Mon–) · last week · this month · one group per month of the past
  year (`august`, `october 2025`) · one per year further back; `groupByDate` keeps row order
  inside a group (bookmarked notes still lead) and orders groups newest first; `plural`.
  Both explorers (`shared/ui/…/NotesList.svelte` pane layout, `desktop/…/NotesList.tsx`) fold the
  folder tree under a `.knowledge-date-fold` per group when sort is modified/created; a folder
  with notes in two groups shows in both. File name sort stays flat; the phone list (already
  dated per row) stays flat. v1's default sort moves from title to modified (v2 already was).
- **Fold row** (terminal-dark): chevron in a fixed column that turns 90° when open, lowercase
  11px muted label, muted `n notes` count at the right, hairline between groups, no radius.

## Verification
- Unit: `dateGroups.test.ts` (8 tests) — buckets around a fixed Wednesday, month/year labels,
  invalid dates, group order with a bookmarked old note first.
- e2e (same two scenarios in `desktop/e2e/scroll-areas.spec.ts` over Electron and
  `desktop/v2/e2e/scroll-areas.spec.ts` over the Tauri harness): 60 notes + a 150-paragraph
  note → page/app don't overflow (`body` overflow hidden), list and editor do; a wheel over one
  moves only that one. Seeded today/yesterday/45-days-ago notes → groups in order with counts,
  fold/unfold, created-time regroups, file-name sort has no groups. An inverted assertion failed.
- Full loops: root typecheck 0 · root vitest 36 files / 480 tests · Electron Playwright 47/47 ·
  desktop/v2 svelte-check 0/0, Playwright 54/54 (incl. Tauri self-test) · mobile svelte-check 0/0,
  vitest 13, Playwright 17/17. Backend untouched (go vet not run).
