---
id: fix-ravenh-title-edit-glitch
date: 2026-11-09
status: implemented
---

# ravenh: notebook title rename feels native

Report: "changing the title of the note is really glitchy, can you investigate and fix".

The only place a title is edited is the notebook header (`hnote-title`); the list row menu,
the create sheet and the tab label have no rename. Reproduced on the iPad Air 11" simulator:
- a tap (or stroke) on the canvas did not end the rename: the keyboard stayed up, the field stayed
  open, and the tap inked a dot under it (focus loss never happens — PencilKit doesn't take first
  responder);
- leaving with the field open (back, library tab, another tab) dropped the edit: the draft was
  `@State` in a view torn down before any focus-loss commit could run;
- clearing the field renamed the notebook to the next default `new hnote (N)`;
- a commit ran `edit` → `reloadPages()` → `canvas.setPages` and re-scheduled page composites
  for a title change; a remote rename never reached an open notebook's header.

Fix: `Screens/TitleEditor.swift` (draft + one commit; own ObservableObject, not forwarded through
`NotebookModel`, so keystrokes re-render only the title field). `NotebookModel.beginTitleEdit` /
`commitTitle` (also from `leave()` and backgrounding); `rename` writes the hnote row only. A
`TitleEditShield` over the tool row + canvas commits on the first touch while renaming. Empty → keeps
the current name. `app.$hnotes` updates the header title; the draft is never touched by sync.

Tests: `ravenhTests/TitleEditorTests`, `ravenhUITests/TitleEditTests` (fast typing with deletes,
return / canvas tap / library commits, header + tab + row, relaunch, mounts/reloads/strokes unchanged).
