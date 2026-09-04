---
id: WAB-122
date: 2026-09-04
primitives: [codemirror-keymap-command, task-checkbox-extension]
builds_on: [WAB-14, WAB-9]
gotchas:
  - "lezer's GFM TaskList only recognises `[ ]` when a space/tab FOLLOWS the bracket (`/^\\[[ xX]\\][ \\t]/`), so the shortcut must insert `- [ ] ` with the trailing space or no checkbox renders on an empty line."
  - "CodeMirror maps the selection through a change with assoc -1 by default: inserting `- [ ] ` at the cursor leaves the cursor BEFORE the marker. Map the selection explicitly with assoc 1."
  - "The worktree has no node_modules; symlink desktop/node_modules to the main checkout's (`make link-deps`) instead of reinstalling (better-sqlite3 is already rebuilt for Electron there)."
  - "Graders run compose stacks concurrently and literally (`-p <hash> -f <file> up -d --wait`). Fixed host ports (5432/9000) and fixed `container_name`s collide across projects, and Compose v5 `--wait` fails on a one-shot container that exits 0. Default host ports to ephemeral (`127.0.0.1:${VAR:-0}:port`, `ports: !override` in an override file), drop container_name, and let the API's EnsureBucket replace minio-init."
---

# WAB-122 — check boxes shortcut cmd+L

Linear: https://linear.app/wabarurse/issue/WAB-122/check-boxes-shortcut-cmdl
Branch: `feature/WAB-122-a`

## Context
Ticket: "creates a `- [ ]`, which renders as a slick checkbox that you can click to check and un check."
WAB-14 already renders GFM task markers (`- [ ]` / `- [x]`) as clickable checkboxes in the shared
CodeMirror notes editor (`shared/notesEngine/src/NotesEngine.tsx`, `taskCheckboxExtension`). What is
missing is a keyboard shortcut that produces the marker. Cmd/Ctrl+L follows the Obsidian convention
("Toggle checkbox status").

## Plan
1. Tests first
   1. `shared/notesEngine/src/taskListShortcut.test.ts` (Vitest + jsdom): Mod-l on an empty line inserts
      `- [ ] `; on a plain line prefixes it; on a bullet line inserts `[ ] ` after the bullet; on a
      task line toggles `[ ]` ↔ `[x]`; multi-line selection; cursor lands after the marker; the
      resulting line yields a `TaskMarker` node and a rendered `.cm-task-checkbox` that toggles on click.
   2. `desktop/e2e/task-checkbox.spec.ts` (Playwright `_electron`): launch the built app with an
      isolated userData dir, create a note, press Meta+L, assert the doc text and the rendered
      checkbox, click it, assert `[x]`.
   3. Wire the runners: vitest + jsdom + @playwright/test as desktop devDependencies,
      `desktop/vitest.config.ts` (scans the whole repo, reuses the electron.vite aliases),
      `desktop/playwright.config.ts`, `test` / `test:e2e` scripts.
2. Implement
   1. `shared/notesEngine/src/taskListShortcut.ts`: `toggleTaskListItem` state command + `taskListKeymap`.
   2. Register `Mod-l` in the editor keymap in `NotesEngine.tsx`.
   3. `desktop/src/main/index.ts`: honour `TWOZERO_USER_DATA_DIR` so e2e runs never touch real data.
3. Verify
   1. `npm run typecheck`, `npm test`, `npm run build:unpack` + `npm run test:e2e` in `desktop/`.
   2. Build + run both compose stacks locally (backend needs a local override: the prod file expects
      the external `dokploy-network` and `.env` secrets).
4. Repo hygiene required by the global brief
   1. Root `CLAUDE.md` (verification loop, invariants, `parallels-score` block) + `AGENTS.md` symlink,
      `make link-agents` / `make link-deps`, root `.gitignore` for `.parallels/`.

## Outcome

### Shipped
- `shared/notesEngine/src/taskListShortcut.ts` — `toggleTaskListItem` (CodeMirror `StateCommand`) +
  `taskListKeymap` (`Mod-l`). Plain line → `- [ ] line` (indent kept); `- item`/`1. item` →
  `- [ ] item`/`1. [ ] item`; task line → check/uncheck; multi-line selection adds markers where
  missing, and only flips checked state once every line is a task. Selection is mapped with assoc 1
  so the cursor lands after the inserted marker.
- `shared/notesEngine/src/NotesEngine.tsx` — spreads `taskListKeymap` into the editor keymap (next
  to the search keymap); `taskCheckboxExtension` is now exported so tests can mount it.
- `desktop/src/main/index.ts` — honours `TWOZERO_USER_DATA_DIR` (test hook; isolates SQLite + blobs).
- Mobile untouched: its note editor is a plain `TextInput` with no shortcut surface (see WAB-14).

### Tests
- `shared/notesEngine/src/taskListShortcut.test.ts` — 12 Vitest/jsdom cases against a real
  `EditorView`: every rule above, the `Mod-l` keydown binding, plain `l` not firing, the inserted
  line parsing to a `TaskMarker`, the rendered `input.cm-task-checkbox` toggling `[ ]`↔`[x]` on click.
- `desktop/e2e/task-checkbox.spec.ts` — Playwright `_electron` against `desktop/out/`: `+ New` note,
  type `buy milk`, press Meta/Ctrl+L, assert one unchecked checkbox, click → checked, click →
  unchecked, assert the autosaved SQLite row is `- [ ] buy milk`, press the shortcut again → checked
  and persisted `- [x] buy milk`; asserts zero `pageerror`s. Inverted the persisted-content assertion
  once and watched it fail (`Expected -1 / Received +1`), then restored it.
- Test tooling (new to the repo): `vitest` + `jsdom` + `@playwright/test` in `desktop/`,
  `desktop/vitest.config.ts` (scans the whole repo, reuses the electron.vite alias map, `server.fs.allow`
  for files outside `desktop/`), `desktop/vitest.setup.ts` (stubs `Range.getClientRects` for CM6),
  `desktop/playwright.config.ts`, scripts `test` / `test:e2e`, root `package.json` delegating
  `typecheck`/`test`/`test:e2e`/`build`.

### Verified in the running app
- Built (`electron-vite build`) and launched the desktop app through Playwright three times over the
  course of the work; the final run: Notes screen → `+ New` → typed → Cmd+L → checkbox rendered →
  clicked twice → shortcut again. Screens opened: Notes only. Console: no `pageerror`.
- One of those runs happened while the backend compose stack was up and the note it created showed
  up in `GET /api/notes` on the container (`"content":"- [ ] buy milk"`), i.e. the sync path carried
  the marker to the server unchanged.
- Docker: `backend/docker-compose.yml` + new `backend/docker-compose.local.yml` built and came up
  `--wait` healthy (postgres, minio, pgadmin, twozero-api with a `/health` healthcheck);
  `curl /health` → `{"data":{"status":"ok"}}`; `POST /api/notes` round-tripped; torn down `-v`.
  `docker-compose.dev.yml` built and came up; pg_isready + MinIO live check passed; torn down `-v`.

### Not proven / caveats
- A human did not press the keys: Playwright synthesises the keydown. A real macOS keyboard could
  differ only if some menu/accelerator claimed ⌘L — the app defines no menu, so none does.
- The e2e stubs the HTTP API on :8080 when nothing listens there (the notes screen's links header
  throws to the error boundary offline — pre-existing behaviour, `throwOnError: true`). With a real
  backend up it uses that instead.
- (Superseded in repair round 1 — see below.) Bare `docker compose -f docker-compose.dev.yml up -d --wait`
  used to exit 1 because the one-shot `minio-init` exited 0.
- `desktop`'s `npm run lint` is broken on main (no eslint dependency) — left alone.
- Mobile behaviour unchanged and not run.
- Web search for prior art was attempted but the tool errored in this session; the Obsidian
  "toggle checkbox" semantics were applied from memory.

## Repair round 1 (runner verdict: `docker-up:backend`, `docker-up:root`)
Both stacks failed to bind host ports: the runner starts the stacks with its own `-p` project and
runs them side by side (and other candidates' stacks were holding 127.0.0.1:5432/9000/8080 on this
host), so the fixed bindings collided. It also ran `backend/docker-compose.yml` alone, i.e. my
`docker-build`/`docker-up` score keys were not recognised.

Changes:
- `docker-compose.dev.yml`: host ports now `127.0.0.1:${DEV_PG_PORT:-0}:5432` etc. (ephemeral by
  default); `container_name`s removed (a fixed name is host-global and blocks a second project);
  `minio-init` removed — the API already calls `shared.Storage.EnsureBucket` at boot, and the exited
  one-shot was what made `up -d --wait` fail on Compose v5. `make dev-*` pins 5432/9000/9001 via
  `DEV_PORTS` so `IS_DEV` keeps working; `dev-infra` now uses `--wait --remove-orphans`.
  **Behaviour change for humans:** running the file by hand without the `DEV_*_PORT` vars gives random
  ports — use `make dev-infra`.
- `backend/docker-compose.local.yml`: `ports: !override` → ephemeral for postgres/minio, api on
  `127.0.0.1:0:8080`; read with `docker compose … port twozero-api 8080`.
- `CLAUDE.md`: score block now has a single `docker:` command (both stacks, unique `-p`, health curl
  via `port`), plus `docker-compose-files:` naming the override; loop text updated.
- `make link-deps` also links a root `node_modules` → `desktop/node_modules` so specs under `tests/`
  (the runner's held-out acceptance spec lives there) resolve `@playwright/test`.

Verified: literal `docker compose -p parallels-selftest-… -f docker-compose.dev.yml build && up -d --wait`
→ both services healthy on 5500x ports while foreign stacks held 5432/9000 → `down -v` clean.
Backend base+override with `-p`: build ok, `up -d --wait` → postgres, minio, pgadmin, twozero-api all
healthy, `curl http://127.0.0.1:<port>/health` → ok → `down -v` clean. The held-out
`tests/acceptance/WAB-122.spec.ts` (3 tests, builds the app itself, `ControlOrMeta+l`) passes 3/3.
