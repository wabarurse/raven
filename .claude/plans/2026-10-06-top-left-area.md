---
id: fix/top-left-area
date: 2026-10-06
primitives: [mockup-pick, tauri-overlay-titlebar, text-tabs]
builds_on: [WAB-238, WAB-252]
gotchas:
  - "The 'removed buttons' (folders, New folder, Collapse all, Quick switcher) were NOT on main when this was built — they were uncommitted work in the `fix-scroll-top-tabs` worktree. This branch removes New folder / Collapse all / the search tab from the desktop explorer itself; expect a conflict in NotesList.svelte when that branch lands, resolved in favour of the flat list."
  - "Spotlight (`Spotlight.svelte`) matches note TITLES only; the explorer's search tab was the only body-text search on desktop. The user chose spotlight as the only search anyway. notes-core.spec now searches a title through spotlight."
  - "Tauri's `trafficLightPosition` {x, y}: x is the close button's left edge, but y is NOT a top inset — tao's `inset_traffic_lights` resizes the title-bar container to (button height + y) and leaves the buttons' bottom offset alone, so y ends up ≈ the lights' centre line. y: 12 put them HIGHER than default (user: 'not fixed'); y: 19 centres them on the 38px strip. macOS Tahoe draws 14px lights 23px apart, so with x: 10 they end at x≈70. Playwright (WebKit) cannot see this; only the real window can."
  - "`.knowledge-file-tabs` / `.knowledge-file-actions` / `.knowledge-reopen` / `.knowledge-collapse` stay in workspace.css because v1's NotesList.tsx and mobile's full layout still use them; v2's pane uses the new `.knowledge-file-strip` / `.knowledge-file-places` (workspace-extras.css)."
  - "mockup-pick gallery: `desktop/v2/mockup-pick/` served by `npx vite --port 5199` from desktop/v2 (Vite serves any folder's index.html; Tailwind's `@source './'` in app.css only scans src, so gallery styles went in a plain CSS file). Deleted after the pick; git history (this commit's parent) has nothing — the gallery was never committed."
---

# Top-left area (desktop v2)

**Problem.** The window corner was three unrelated things fighting: the macOS traffic lights sat above the explorer's icon row and across the ribbon's divider; the explorer had a row of icon-only section tabs (files, search, bookmarks) plus a second, centred row of actions; the sidebar toggle jumped from the explorer's right edge to the tab bar's left when hidden; Trash hid in the footer.

**Process.** `/mockup-pick`: 7 layout variants (A–G), then 6 "logical" ones (H–M) each built on one rule about where a control belongs, rendered live with the app's real stylesheets at `desktop/v2/mockup-pick/`. Picked **L — "words, not icons"**, minus its search field (spotlight is the only search now).

**Result.**
- Title strip (38px): lights · sidebar toggle (pinned, `NoteScreen`) · … · new note (`SquarePen`).
- Places row: `Notes | Bookmarks | Trash` text tabs, accent underline, sort menu at the right.
- List, then footer: vault name + sync status (no Trash button).
- Ribbon: divider starts under the strip; current page has a background.
- `tauri.conf.json`: `trafficLightPosition: {x: 7, y: 12}`.

**Specs.** `desktop/v2/e2e/explorer.spec.ts` (strip holds one button, no search/folder buttons, tabs text, Trash via tab, toggle keeps its bounding box across hide/show), `notes-core.spec.ts` (no searchbox; spotlight finds a title).

## Round 2 — options surface (same branch)

Second `/mockup-pick`: six forms for the note's ⋯ menu + graph settings built from the same parts, each mock also showing the ONE tab strip (note / handwritten / graph tabs told apart by icon). Picked **A — sectioned menu**.

Built: `OptionSection`, `OptionSwitch` (`closes` prop for layout switches like Split right), `Segmented`, `OptionSlider` in `shared/ui/src/components/ui/`; `.knowledge-options` + `.knowledge-option-*` / `.knowledge-seg` styles in workspace-extras.css. NoteScreen's menu: View (segmented mode, Formatting toolbar, Split right) · Insert (Attach, Reuse, Refine) · Share (Public link switch, Open in browser, Export PDF…) · Go (Quick switcher ⌘O, Local graph). GraphScreen: the sliders button is now a `Menu` trigger holding Scope / Filters / Groups / Display / Forces / Saved views / Restore defaults; the absolute aside is gone.

Gotchas: a switch keeps the Menu open, so a spec that flips one and then clicks elsewhere must press Escape or the backdrop eats the click (graph-names, note-public-link). The debug Tauri binary EMBEDS the frontend at compile time — `npm run build:web` alone does not update `--self-test` (tauri-binary.spec); rebuild with `tauri build --debug --no-bundle`. The single tab strip is NOT built yet.

## Round 3 — one tab strip (same branch)

Notes, handwritten notes and the graph share NoteScreen's tab strip, told apart by tab icon. Workspace ids carry the kind (`tabKind`), the old HnoteScreen split into `HnoteList` (sidebar slot) + `HnotePane`, GraphScreen became `GraphPane` with a `focus` prop (Local graph). App.svelte routes notes/hnotes/graph to NoteScreen. The rail follows the active tab's kind; Graph on the rail opens the graph tab.

Gotchas: `{@render pane(selectedNote.id)}` crashed ("undefined is not an object (evaluating get(selectedNote).id)") when a non-note tab became active — a snippet argument re-evaluates while its `{:else if}` branch tears down; pass the derived `selectedNoteId` instead. `app.openRequest` exists because an effect keyed on `selectedByView.hnotes` cannot tell "spotlight opened the same note again" from "the rail was clicked". The debug binary embeds dist: after frontend changes, `tauri build --debug --no-bundle` before `tauri-binary.spec`.
