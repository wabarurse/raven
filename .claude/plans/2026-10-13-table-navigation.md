---
id: fix/table-navigation
date: 2026-10-13
primitives: [codemirror-block-widget, contenteditable-cell, pointer-selection, atomic-ranges]
builds_on: [2026-10-09-obsidian-tables]
gotchas:
  - "Commit a cell before CodeMirror starts a mouse selection in the surrounding text. Committing on the subsequent blur maps an already-created mouse selection through the whole-table replacement and can select/delete the rest of the note."
  - "Keep table DOM for nonstructural edits via WidgetType.updateDOM. Replacing it during cell blur destroys the next click's target. Every listener must read the updated table model, not a captured cell value or document offset."
  - "CodeMirror block widgets must not have vertical margins. Use internal padding and requestMeasure when rendered/source content or typing changes their height."
  - "Electron and WebKit have separately installed Playwright versions. The shared behavior matrix receives the runner/assertion functions; only their common Page/Expect API is cast at the WebKit harness boundary."
---

# Table clicks and navigation

## Evidence and scope

The initial Computer Use comparison could not reach either installed app's test window: Obsidian repeatedly timed out; `/Applications/twozerov2.app` returned `cgWindowNotFound`. The inventory did identify both running apps. The user was asked to expose/unlock the windows, with no response during that initial work. No live Obsidian parity claim is made. The later click-below-table follow-up was verified in the user's Twozero test note as recorded below.

Instead, reproduced the failures against the built app in the existing isolated WebKit and Electron harnesses. The initial eight WebKit cases failed seven times on the original implementation: switching cells after an edit lost focus, arrows could not enter/exit reliably, and moving right into the next cell put the caret at the wrong edge. A longer-cell test additionally reproduced replacement of the trailing paragraph after clicking into it and typing one character.

## Changes

- Reuse the table and cell DOM for content/alignment/position changes; rebuild only for structural row/column changes. Preserve pending edits when text elsewhere shifts a table.
- Commit pending cell edits before CodeMirror captures a mouse/touch selection in the main text, keeping ordinary click, drag, and double-click handling in CodeMirror.
- Register table ranges as atomic for main-editor movement and supply arrow bindings to enter the appropriate cell. Leaving a table explicitly selects the neighboring text; a table at a document boundary gets one editable newline when exiting. Escape and Shift-Tab from the first cell have safe exits.
- Left/right transitions land at the end/start of the destination. Up/down move through wrapped text before changing cells and enter the appropriate visual line at the same horizontal coordinate. Selection collapse and modified arrows do not trigger cell transitions; Home/End support selection extension. Composition keys are left alone.
- Map rendered cell characters to source offsets for precise clicks through formatting and escaped pipes.
- Re-measure changing table heights and use padding instead of unsupported block-widget margins.
- Keep a cell editable after alignment changes and save its edit before opening a link in another cell.
- Use the Vite app's existing allowed source/dependency roots in v2 Vitest, so linked worktree dependencies resolve the PDF worker's `?raw` import.

## Regression coverage

`tests/tableNavigation.ts` supplies the same 20 cases to both built-app harnesses; each also runs the pre-existing table editing/menu test. The matrix covers text/table/text, image/text/table/image/text (including image preview), multiple tables, empty cells, wrapped/tall cells, exact formatted-text clicks, all four boundary arrows, table-only notes, Shift-Tab/Escape, selection and modified arrows, row boundaries, and Shift-Enter. Persistence assertions read SQLite. Four additional unit tests cover DOM reuse, shifted offsets with a pending edit, continued editing after alignment, and saving before opening a link. An assertion was temporarily inverted and failed, then restored.

## Validation

- Root typecheck: pass; Vitest: 38 files / 452 tests, no unhandled errors.
- Electron targeted table suite: 21/21 pass. Full root e2e: 71/72 pass; the sole failure is the baseline image observer error below.
- Desktop v2: svelte-check 0 errors / 0 warnings; Vitest 40 tests pass; Rust 27 tests pass.
- WebKit targeted table + reading-selection suites: 22/22 pass. Full v2 suite: 80/81 pass; the reading-selection screenshot equality assertion failed once and passed on its targeted rerun (text selection and computed selection color had passed).
- Go vet and all Go tests: pass.
- Mobile: svelte-check 0/0, 13 unit tests pass; 16/17 e2e pass. The first-launch setup-label test also fails on a clean archive of the base commit.
- Electron's existing data-image Copy Image test emits `ResizeObserver loop completed with undelivered notifications` when run after the other image tests. Reproduced in the clean base archive: 3/4 image tests pass, the same test fails. It passes in isolation on the base archive. No unrelated image observer or mobile startup changes are included.
- No native iOS or container changes; simulator/container validation was not needed for these DOM-editor fixes.

## Follow-up: click below a final table

The user reported that clicking empty space below a table still could not start a paragraph. Computer Use was available for this follow-up: the running local app visibly placed the cursor in `test` above the final table after clicking below it. The table occupied the document's final range, leaving no text line for CodeMirror to select. Widget padding also ignores CodeMirror events, so it needed the same handling as the content and scroll-area whitespace.

A lifecycle-managed capture listener handles an unmodified primary click beneath the final grid. It commits any pending cell edit and creates one editable newline with its selection in a single transaction; keyboard exits share the same helper. Cell clicks, modifier selections, scrollbars, reading mode, and documents with existing trailing text/lines retain their existing handling.

Added eight shared cases (28 navigation cases per engine total): bottom padding, nearby and distant blank space, a table-only note, committing an edited cell before the click, and three existing trailing-line/text variants. The pre-fix WebKit build failed the five missing-line cases and passed the three existing-line cases.

Rebuilt and reopened the local macOS bundle. Using Computer Use on `table test`, clicked below the table, observed the caret below it, typed `click below works`, and verified the text rendered below the grid. Undid the temporary text, leaving a blank editable line and the table intact.

Follow-up verification: all 58 table checks passed across the two engines. Full WebKit suite: 89/89 passed, including the native binary self-test. Full Electron suite: 79/80 passed; the same baseline data-image Copy Image ResizeObserver error remains. Root typecheck and 452 unit tests passed; v2 svelte-check 0/0 and 40 unit tests passed; mobile svelte-check 0/0 and 13 unit tests passed; Go vet/tests passed. No skipped tests. Rust code is unchanged from the prior 27-test pass.
