---
id: WAB-234
date: 2026-09-17
primitives: [golang-migrate-destructive-migration, electron-playwright-route-stub]
builds_on: [WAB-177, WAB-181, WAB-188, WAB-230]
gotchas:
  - "`event` is a minefield for grep: DOM/RN handlers (`addEventListener`, `nativeEvent`, `LayoutChangeEvent`) outnumber the entity by 10:1. Search for the entity as `'event'`/`event:`/`useEvents` and filter the DOM noise, or you will delete the editor."
  - "Markdown task checkboxes (`- [ ]`, `Mod-l`, `task:todo` search) belong to NOTES, not to the todos feature. `shared/notesEngine/src/taskListShortcut.ts` and `knowledge.ts` stay."
  - "Narrowing a CHECK constraint fails on existing rows: delete the links pointing at the dropped entity types BEFORE `ADD CONSTRAINT`, in the same migration."
  - "`L=\"docker compose …\"; $L up` fails under zsh (no word splitting). Run the compose loop under `bash -c`."
---

# WAB-234 — remove todo, events, habits and everything associated with it

Linear: https://linear.app/wabarurse/issue/WAB-234/remove-todo-events-habits-and-everything-associated-with-it
Branch: `feature/WAB-234-a`

## Context
Ticket body was empty: remove the three task-style entities and everything hanging off them. They reached
across the whole repo — three Go packages + routes, four DB tables, the `links` entity vocabulary, the Google
Calendar/Tasks worker that existed only to publish them, both clients' tabs/screens/hooks, the graph, spotlight
and link picker. TwoZero is a notes / handwritten-notes / files app after this.

## Approach
- **Backend.** Deleted `internal/todos`, `internal/events`, `internal/habits` and their `cmd/api` route
  registrations. `internal/links/service.go`'s `validEntityTypes` is now `note|hnote|file|email`.
- **Google delivery went with them.** `internal/googlesync` only ever published events, todos and habit
  completions, so it cannot exist without them; `cmd/worker` ran nothing else, so the binary, both compose
  `twozero-worker` services and `GOOGLE_SYNC_INTERVAL` are gone. The Google **connection** (OAuth in
  `internal/connections`, Settings → Google) is deliberately KEPT as an account link — same call WAB-230 made
  about the Linear backend: removing it is a bigger, riskier diff than the ticket asks for, and it would leave
  Settings empty. It no longer drives any sync; README says so.
- **Migration `0017_remove_todos_events_habits`.** Deletes links referencing the three types, narrows both
  `links` CHECK constraints, drops the three `updated_at` triggers, then drops `habit_entries`, `habits`,
  `events`, `todos`. The down file recreates the post-0011 schema (not the data) and re-widens the constraints,
  so `migrate down` still walks the whole history. Migrations 0001–0012 are untouched history.
- **Shared.** `EntityType` (`shared/notesEngine/src/types.ts`) is `note|hnote|file|email`; the graph's typed
  reference regex in `shared/graph/src/model.ts` follows. Same narrowing in the desktop wiki-link and editor
  entity regexes.
- **Desktop.** Deleted `features/{todos,events,habits}` and `hooks/use{Todos,Events,Habits}.ts`; removed the
  three sidebar tabs, the `View` union members, the `VIEW_FOR_ENTITY` entries, the graph's three entity sources
  and error flags, and the entity rows from the spotlight, link picker and note-links header.
- **Mobile.** Deleted the three tab routes, the three detail routes, the three hooks and `HabitHeatmap.tsx`;
  trimmed `(tabs)/_layout.tsx`, `_layout.tsx`, the graph screen, `features/graph/data.ts` routes and the API types.
- **Tests.** New `TestRemoveTodosEventsHabitsMigration` (DB-gated, like its neighbours) proves the drop, the link
  purge, the rejected `todo` link and the down/up round trip. New `desktop/e2e/todos-events-habits-removed.spec.ts`
  drives the built app: no Todos/Events/Habits buttons, all surviving views present, spotlight placeholder and
  results free of them, no request to the removed endpoints, and a note still renders a markdown task checkbox.
  Existing unit specs that used `todo`/`event`/`habit` as sample entity types were re-pointed at `hnote`/`file`.

## Outcome
- `npm run typecheck` (desktop node+web) and `cd mobile && npm run typecheck`: 0 errors.
- `npm test`: 30 files / 416 tests green.
- `npm run test:e2e`: 41 tests across 24 specs green (3 of them the new WAB-234 spec; inverted one assertion once to
  prove it can fail).
- `cd backend && go vet ./... && go test ./...`: vet clean, all packages green. With `TEST_DATABASE_URL` pointed
  at the local compose Postgres the five DB-gated migration tests pass, including the new one.
- Containers actually run: `backend/docker-compose.local.yml`, `backend/docker-compose.yml` and
  `docker-compose.dev.yml` each `build` + `up -d --wait` healthy. On the local stack `/health` is ok,
  `/api/todos|events|habits` answer 404, `/api/notes|hnotes|links|files|connections` answer 200, `\dt` shows the
  four tables gone and the CHECK constraints narrowed. Not covered locally: Traefik routing, the Dokploy
  network, real Google OAuth credentials.
