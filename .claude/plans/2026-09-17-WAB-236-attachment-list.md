---
id: WAB-236
date: 2026-09-17
primitives: [sidebar-row-overflow-menu, collapsible-list-section, mime-kind-icon]
builds_on: [WAB-231, WAB-216, obsidian-attachments-delivery]
gotchas:
  - "`AttachmentCatalog` has two callers with opposite needs: the sidebar (collapsible, rows carry actions) and NoteScreen's `Reuse attachment` dialog (`onInsert`), where the list IS the dialog — so `onInsert` forces it expanded and drops the menu. Collapse state is keyed on `onInsert` at mount, not on a prop."
  - "The count badge next to the header would land in the toggle's accessible name; `aria-hidden` on the `<small>` plus `aria-label=\"Attachments\"` keeps `getByRole('button', {name: 'Attachments', exact: true})` working."
  - "Radix's trigger sets `data-state=open`, so the hover-reveal rule needs `[data-state=open]` as well as `:hover`/`:focus-visible` or the menu fades out while it is open."
  - "electron-vite build does NOT regenerate `mobile/src/generated/notesHtml.ts`; the root `npm run test:e2e` does. `attachments.css` is in that bundle, so the regenerated file is committed."
---

# WAB-236 — notes and attachments list

Linear: https://linear.app/wabarurse/issue/WAB-236/notes-and-attachments-list
Branch: `feature/WAB-236-a`

## Context
The attachment catalog under the note tree was always expanded, marked every row with one of two
Unicode glyphs (`▤` for PDF, `▧` for everything else), and hung two bare character buttons (`✎`, `↓`)
off each row — always visible, unlike note rows, which reveal a `…` menu on hover. The ticket asks for
the section to collapse, for real image/PDF icons, and for the notes' `…` menu to be shared with
attachments as a reusable component.

## Approach
- **`desktop/src/renderer/src/components/ui/row-actions.tsx` (new)** — `RowActions({ name, actions })`
  renders the `…` trigger (`knowledge-icon knowledge-file-more`, `aria-label={'Actions for ' + name}`)
  and one `DropdownMenuItem` per `RowAction` (`{ label, icon?, onSelect, variant?, separatorBefore? }`).
  It owns nothing else, so a row keeps its own state and mutations.
- **`NotesList.tsx`** drops its inline `DropdownMenu` block for `RowActions` with the same three items
  (Pin/Unpin, `Move to folder…`, separator, destructive `Move to trash`). Same DOM, same labels — the
  notes behaviour is unchanged, it is just the second caller of the component now.
- **`AttachmentCatalog.tsx`** — the `<h3>` became a folder-style toggle button (chevron, `aria-expanded`,
  a muted count), collapsed by default and remembered in `localStorage` under
  `twozero.attachments.collapsed`. Rows carry `data-kind` from the exported
  `attachmentKind(mimeType)` (`pdf` for `application/pdf`, else `image`, since the list only ever holds
  those two) and render lucide `FileText` / `FileImage` tinted by that kind. `✎`/`↓` moved into
  `RowActions` as `Rename` and `Save original`; the rename dialog and error handling are untouched.
- **`attachments.css`** gains the toggle, icon tints (`#e4655f` pdf, `#6aa9f5` image) and the
  hover/focus/`[data-state=open]` reveal for `.attachment-file-row .knowledge-file-more`.
- **Tests.** `AttachmentCatalog.test.tsx` (new, jsdom + `react-dom/client` `act`, same shape as
  `GraphScreen.test.ts`): kind mapping, collapsed-by-default → expand → persisted, per-row icon class +
  `data-kind` + `Actions for <name>` triggers, and the `onInsert` picker staying open and action-free.
  `desktop/e2e/attachments.spec.ts` now expands the section, asserts both icon classes, asserts the
  trigger is `opacity: 0` until the row is hovered, and renames through the menu instead of the old
  bare button.

## Outcome

### Shipped
- `desktop/src/renderer/src/components/ui/row-actions.tsx` (new)
- `desktop/src/renderer/src/components/attachments/AttachmentCatalog.tsx`, `attachments.css`,
  `AttachmentCatalog.test.tsx` (new)
- `desktop/src/renderer/src/features/notes/NotesList.tsx`
- `desktop/e2e/attachments.spec.ts`; `mobile/src/generated/notesHtml.ts` regenerated
- `.claude/memory-bank.md` WAB-236 bullet. No package script changed.

### Verified (2026-09-17, this worktree, after `make link-deps`, rebased onto `main` b0cf1d1)
- Rebase brought in WAB-234 (todos/events/habits removed), WAB-235 (note inspector removed) and
  WAB-237 (graph groups). Two conflicts, both mechanical: `.claude/memory-bank.md` (WAB-235's bullet
  and this one were inserted at the same anchor — kept both) and `mobile/src/generated/notesHtml.ts`
  (generated; took main's side, then re-ran `npm run build:mobile-web`, id `f78e03f6f644`). No source
  file conflicted: this ticket touches only the file explorer's attachment catalog.
- `npm run typecheck`: 0 errors. `npm test`: 33 files / 430 tests green.
- `npm run test:e2e` from the root: 42 specs passed, 0 skipped (1.6 min). The new unit spec was proven
  red by flipping the collapse default (`starts collapsed…` failed, 3 others passed), then restored.
- Read the spec's `attachment-catalog.png`: collapsed-then-expanded `ATTACHMENTS 2` header with chevron,
  a red `FileText` on `attachment.pdf`, a blue `FileImage` on `attachment.png`, and the open `…` menu
  showing Rename / Save original.
- `(cd backend && go vet ./... && go test ./...)`: vet clean; connections, googlesync, notes, shared,
  sync green.
- `cd mobile && npm run typecheck`: 0 errors.
- Docker (`bash -c`, `-p wab236a-*`, re-run after the rebase): `backend/docker-compose.local.yml` build
  + `up -d --wait` → minio, postgres, pgadmin, twozero-api healthy, `/health` `{"data":{"status":"ok"}}`
  (WAB-234 dropped the worker service); `backend/docker-compose.yml` + the local overlay: same;
  `docker-compose.dev.yml`: postgres + minio up. All `down -v --remove-orphans`; `docker compose ls -a`
  shows no `wab236a` stacks.

### Not proven
- Mobile: the catalog is desktop-only UI (`mobile/src/app/(tabs)/notes`) has its own list, so nothing
  changed there; only the regenerated WebView bundle carries the new CSS, and no phone was run.
- Light theme: the two icon tints are fixed hex values that were picked against the dark workspace;
  they are not overridden under `.knowledge-theme-light`.
- Deleting an attachment is still not offered anywhere (`useDeleteFile` exists but soft-deletes with no
  restore UI), so the menu stops at Rename / Save original.
- Linear writeback: no connection verified for this issue UUID/project was available, so no
  `[Branch Log]` comment was posted; this file is the branch log.
