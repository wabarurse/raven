# WAB-14 — shared: notes-qol

Linear: https://linear.app/wabarurse/issue/WAB-14/shared-notes-qol
Branch: `wabarurse/wab-14-shared-notes-qol`

## Ticket
Small QOL fixes in the notes area:
- Markdown checkboxes: `- [ ]` renders empty checkbox, `- [x]` renders checked.
- Find-in-note (Cmd/Ctrl-F).
- Better pinned-note icon; each note gets a `…` dropdown with Pin / Move to trash.
- Trash feature (notes already carry `deleted_at` / local `is_deleted`).
- More intuitive UI for the link function.

## Decisions (confirmed with user)
- Checkboxes: **surgical checkbox-only CodeMirror extension** (NOT full `wysiwygExtension`).
- Trash: **view + restore + delete forever** (delete forever = local hard delete).
- Link UI: **inline linked-list panel** in the note view with `+ Add link` opening the existing search picker.

## Steps
1. Desktop `taskCheckboxExtension()` in `components/NotesEngine.tsx` (ViewPlugin over `TaskMarker` nodes) + click handler toggling `[ ]`↔`[x]`; CSS in `styles/global.css`.
2. Find-in-note: add `@codemirror/search`, wire `search({top:true})` + `searchKeymap`.
3. `…` dropdown: add `@radix-ui/react-dropdown-menu` + `components/ui/dropdown-menu.tsx`; `NotesList` gets lucide Pin toggle + `…` menu (Pin/Unpin, Move to trash).
4. Trash: shared repo `listTrashedNotes`/`restoreNote`/`hardDeleteNote` + hooks; desktop trash view with Restore / Delete forever.
5. Inline links panel in `NoteScreen.tsx` (existing links visible + navigate + remove; `+ Add link` opens `LinkPicker`).
6. Mobile: checkbox render rule in `react-native-markdown-display` (view mode only).
7. Verify (typecheck + build), CodeRabbit, Linear log, commit, push, PR.

## Notes / caveats
- Mobile note editing is a plain TextInput → checkboxes only *render* in view mode.
- Delete-forever is a local hard delete; a synced deleted row won't reappear once its soft-delete has been pulled past the cursor (fine for single-user).
