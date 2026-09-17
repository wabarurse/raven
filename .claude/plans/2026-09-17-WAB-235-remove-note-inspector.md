---
id: WAB-235
date: 2026-09-17
primitives: [note-workspace-layout, electron-playwright-route-stub]
builds_on: [WAB-228, WAB-224, WAB-217]
gotchas:
  - "`legacy-wiki-links.spec.ts` navigated Alpha → Beta by clicking a Related item *inside* the inspector. Removing the sidebar breaks it silently-looking (`toHaveCount(0)` would have passed); the fix is to navigate through the file explorer (`complementary` \"Note files\"), which pushes the same back-history entry."
  - "The status bar's backlink count is *references*, not source notes: TZ Reference links TZ Target twice (`[[…|alias]]` + `![[…]]`), so the footer reads `2 backlinks`, not 1."
  - "`noteExcerpt` and `useLinksForEntity` look dead after the aside goes, but both are still used elsewhere (`EditorSurface.tsx`, `LinkPicker.tsx`, mobile). Only the NoteScreen imports come out."
  - "`L=\"docker compose …\"; $L up` fails under zsh (no word splitting). Run the compose loop under `bash -c`."
---

# WAB-235 — remove the right sidebar for the note

Linear: https://linear.app/wabarurse/issue/WAB-235/remove-right-side-bar-for-the-note
Branch: `feature/WAB-235-a`

## Context
The note workspace had an `<aside aria-label="Note inspector">` docked on the right of the editor pane,
opened from a `PanelRightClose` button in the tab bar ("Toggle right sidebar") and from the note options
menu ("Outline & links"). It listed the note's headings (the "titles and subtitles" the ticket names),
plus Tags, Aliases, Backlinks, Outgoing links, Unlinked mentions and Related items, and had its own
resize handle with a persisted width (`twozero.notes.inspectorWidth`).

The ticket asks for the whole right sidebar to go, identifying it by its outline section. Nothing else
in the app renders that aside, and the information it carried is still reachable: headings by scrolling
or the local graph, backlink *count* in the status bar, links through the graph screen.

## Approach
- **`desktop/src/renderer/src/features/notes/NoteScreen.tsx`** — delete the `<aside>` and everything that
  only fed it: `inspector` / `inspectorWidth` state, the `useLinksForEntity` "related items" query (its
  `enabled` flag was the inspector toggle), the tab-bar toggle button, the "Outline & links" menu item, and
  the now-unused `noteExcerpt` / `useLinksForEntity` / `List` / `PanelRightClose` imports. `buildNoteIndex`
  stays: the quick switcher and the status-bar backlink count still use the index.
- **`desktop/src/renderer/src/components/notes/workspace.css`** — drop `.knowledge-inspector`, its `h3` rule
  and its `@media(max-width:1000px)` width; `position:relative` and the resizer offset keep only
  `.knowledge-split`.
- `PaneResizeHandle`'s `reverse` prop is now unused by callers but stays — it is a generic component with a
  default, and removing it is outside the ticket.
- Mobile is untouched. `mobile/src/app/notes/[id].tsx` shows outline/links in a bottom sheet panel, not a
  right sidebar, so the ticket does not describe it.
- **Tests.** `desktop/e2e/notes-core.spec.ts` now asserts the removal where it used to open the inspector
  (no "Outline & links" button, no "Note inspector" complementary) and keeps backlink coverage through the
  status bar. `desktop/e2e/legacy-wiki-links.spec.ts` navigates through the file explorer instead of a
  Related item; the offline "Related items are unavailable offline." assertion is gone with the feature.

## Outcome

### Shipped
- `desktop/src/renderer/src/features/notes/NoteScreen.tsx` (aside, state, toggle, menu item, imports)
- `desktop/src/renderer/src/components/notes/workspace.css` (4 inspector rules)
- `desktop/e2e/notes-core.spec.ts`, `desktop/e2e/legacy-wiki-links.spec.ts`
- `.claude/memory-bank.md` WAB-235 bullet. No package script changed.

### Verified (2026-09-17, this worktree, after `make link-deps`)
- `npm run typecheck`: 0 errors.
- `npm test`: 30 files / 416 tests green.
- `npm run test:e2e` from the root: 38 specs passed, 0 skipped (1.4 min). The first run failed exactly
  where the inspector was being driven (`legacy-wiki-links` ×2, `notes-core`), which is the removal proving
  itself; `graph-names` flaked once with `ERR_CONNECTION_REFUSED` and passed alone and on the rerun.
- Read the spec's screenshot (`twozero-visual-workspace-final.png`): the tab bar's right end now holds only
  the local-graph icon, and the editor column runs to the window edge with no aside or border.
- `(cd backend && go vet ./... && go test ./...)`: vet clean; connections, googlesync, notes, shared, sync green.
- Docker (`bash -c`, `-p wab235*`): `backend/docker-compose.local.yml` and `backend/docker-compose.yml`
  each build + `up -d --wait` → `/health` `{"data":{"status":"ok"}}`; `docker-compose.dev.yml` build + up,
  postgres + minio running. All torn down with `down -v --remove-orphans`.

### Not proven
- The backend was not touched, so the container runs only confirm the stacks still build and answer
  `/health`; they exercise nothing about this change.
- Mobile was not run (no headless proxy) and was not changed.
- A user's stored `twozero.notes.inspectorWidth` localStorage key is left behind rather than cleaned up;
  it is simply never read now.
- Linear writeback: no connection verified for this issue UUID/project was available, so no `[Branch Log]`
  comment was posted; this file is the branch log.
