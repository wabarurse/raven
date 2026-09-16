---
id: WAB-228
date: 2026-09-16
primitives: [notes-workspace-tabs, split-pane, html5-drag-and-drop]
builds_on: [WAB-216, WAB-224]
gotchas:
  - "Never put text/plain on a dragged tab's DataTransfer: CodeMirror's drop handler inserts getData('Text') into the note. A custom type (application/x-twozero-note-tab) is invisible to it."
  - "Chromium hides dataTransfer.getData() during dragover (protected mode); mirror the dragged id in React state at dragstart and use dataTransfer.types for the gate. Keep the getData fallback on drop so a synthetic drop with no dragstart still works."
  - "Playwright's dragTo drops at the target's exact centre, so a left/right midpoint rule for tab reordering is a coin flip in tests. Use slot semantics instead: the dragged tab takes the target's index."
  - "Hide the pane drop overlay while the pointer is over the tab strip, otherwise 'Drop to open in split pane' shows while the user is only reordering tabs."
---

## Context
WAB-228 (empty description): "split screen by dragging and dropping the tabs". The desktop notes
workspace already had tabs (`NotesWorkspace` in `shared/notesEngine/src/workspace.ts`) and a
"Split right" menu item that opens a second editor pane whose note is chosen from a `Split note`
select. There was no way to reach the split by direct manipulation, and tabs could not be reordered.

## Approach
- **Pure state in shared code** (`shared/notesEngine/src/workspace.ts`), unit-tested first:
  - `reorderTab(workspace, id, target, side)` moves a tab next to another tab.
  - `splitFromTab(workspace, id, split)` returns the new `{ workspace, split }` for a tab dropped on
    the editor. An inactive tab simply becomes the split note. The active tab is moved to the split
    and the main pane goes to the note that was already split (a swap) or to the nearest tab, so the
    two panes are never the same note. One tab, an unknown id, or the already-split tab is a no-op.
- **Desktop UI** (`desktop/src/renderer/src/features/notes/NoteScreen.tsx`, `workspace.css`):
  - Every tab is an HTML5 drag source carrying `application/x-twozero-note-tab`.
  - The tab strip accepts drops to reorder (slot semantics: the dragged tab takes the target's
    index, target shifts toward the vacated slot); an accent bar previews the slot.
  - The pane group accepts drops anywhere and opens the tab in the split pane; while a tab is being
    dragged over the editor a full-height overlay captures the drag (so CodeMirror never sees it)
    and highlights the right half with "Drop to open in split pane". With a split already open the
    highlight matches the split pane's width.
  - Drop state is cleared on drop, on dragend, and when the strip is left.
- The split note is still not persisted across reloads (unchanged from before).

## Outcome
Shipped: draggable tabs, drop-to-split, drop-to-reorder, drop overlay, unit tests and an e2e spec.
- `shared/notesEngine/src/workspace.test.ts`: 5 new cases for `reorderTab`/`splitFromTab` (seen
  red before the helpers existed).
- `desktop/e2e/tab-drag-split.spec.ts`: builds three notes, opens them as tabs, drags the inactive
  tab onto the editor (`Split note` select shows it, two editors, active tab unchanged), drags the
  active tab onto the pane group (panes swap), drops a tab on another tab (order `[gamma, alpha,
  beta]` on screen and in `localStorage` workspace), closes the split, asserts no page/console
  errors. Seen red (split select never appeared) before the implementation, green after.
- Ran in the built headless app via a throwaway spec with real mouse down/move/up and screenshots:
  mid-drag shows the dimmed source tab and the right-half overlay; after drop the main pane shows
  the active note and the split pane the dropped note; hovering a tab shows the slot indicator.
Verification: `npm run typecheck` 0 errors; `npm test` 29 files / 220 tests green; `npm run test:e2e`
all specs green including the new one; `go vet` + `go test ./...` green; all three compose stacks
built and reached healthy (`/health` returned ok) with unique `-p` names, then were removed.
Not proven: behaviour with a real trackpad/OS drag image (Playwright drives Chromium's drag
interception, not the OS), and mobile is untouched (no tab bar there). Linear writeback was not
performed: no connection verified for this issue UUID was available in this run.
