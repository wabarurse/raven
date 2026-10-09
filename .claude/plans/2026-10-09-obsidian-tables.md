---
id: feat/obsidian-tables
date: 2026-10-09
primitives: [codemirror-block-widget, contenteditable-cell, native-context-menu]
builds_on: [2026-09-12-obsidian-desktop-parity]
gotchas:
  - "The table widget sits inside CodeMirror's contenteditable content, so the wrapper is `contenteditable=false` and only the focused cell is `contenteditable=true` (set as ATTRIBUTES — jsdom has no `contentEditable` property, and the unit test runs there). `WidgetType.ignoreEvent` stays true: CodeMirror ignores every event inside the table, including its own `domEventHandlers`, so link/wiki-link clicks in cells are handled by the widget through `openLink` / `openWiki` options."
  - "While a cell is focused `view.hasFocus` is false (activeElement is the td, not the content), so CodeMirror never resets the DOM selection out of the cell. The decoration StateField only rebuilds on `docChanged` (or a mode change) — rebuilding on every transaction would replace the widget DOM and drop the focused cell on a mere cursor move."
  - "Every menu action is bound to the table *as it was when the menu opened* (commit checks the doc slice still equals the widget's original text); an edit rebuilds the widget, so a test that runs two actions must re-open the menu between them."
  - "A `|` inside a cell is written `\\|`; wiki links in a table therefore read `[[Note\\|alias]]`, and the cell renderer's wiki pattern allows that backslash before the pipe."
  - "Caret placement on click: `caretRangeFromPoint` gives an offset in the RENDERED text, which only equals a source offset when the cell has no markup — else the caret goes to the end."
---

# Obsidian-style tables in live preview

**Problem.** A table in live preview rendered as a grid of `<input>`s with ten buttons under it ("Add row", "Delete column", "Sort column"…). The user wants Obsidian's behaviour: the table just renders inside the dynamic markdown view, cells are edited in place, and the row/column operations live in a right-click menu. Separately, the Refine prompt only mentioned tables in passing.

**Result.**
- `desktop/src/renderer/src/components/notes/editableTables.ts` (shared with desktop v2 and mobile through `@v1`): a `th`/`td` grid, each cell rendered from its markdown (`renderCellMarkdown`: bold/italic/strike/highlight/code/`<br>`, `[text](url)`, bare URLs, `[[wiki|alias]]` as `.cm-wikilink[data-wikilink-target]` so the surfaces' label resolver styles them too). Focusing a cell swaps in its source text and makes it editable; blur writes it back through `serializeTable`. Keys: Tab / Shift-Tab (next/previous cell, a new row after the last cell), Enter (cell below, a new row after the last row), Shift-Enter (`<br>`), arrows at the cell edges, Escape (back to the editor), ⌘B / ⌘I wrap the selection. Right-click: Insert row above/below, Delete row, Move row up/down, Insert column left/right, Delete column, Move column left/right, Align left/center/right — disabled where they make no sense (header row, first/last column, current alignment). Sort column is gone (Obsidian has none).
- The menu is pluggable: desktop v2 passes the Bridge's native `contextMenu` (the same path as "Copy Image"), v1 and the unit tests use the widget's own DOM menu (`.knowledge-context-menu.notes-table-menu[role=menu]`). `surface.ts` reads the bridge lazily (`nativeMenu()`), so a surface without a bridge still works.
- `notes.css`: the live table now looks like the reading-view one (same borders/padding/header), a focused cell gets an inset accent ring, `.notes-table-tools` is gone.
- `shared/notesEngine/src/refine.ts`: the system prompt tells the model to always look for a chance to use a table (comparisons, name/value pairs, pros and cons, the same details for several items), with a header row and short cells.

**Specs.** `desktop/src/renderer/src/components/notes/editableTables.test.ts` (render, edit/blur, unchanged focus, Tab/Enter/arrows + new rows, menu items and their enabled state, DOM fallback menu, link clicks, focus kept across cursor moves), `desktop/v2/e2e/tables.spec.ts` (native menu through the harness, persisted markdown, reading/source modes), `desktop/e2e/tables.spec.ts` (v1, DOM menu), `refine.test.ts` (prompt wording).
