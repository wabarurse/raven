---
id: feat-raven-tui-bun-opentui
date: 2026-11-19
status: building (owner 2026-11-19, branch tui-bun-opentui, one PR, owner merges)
builds_on: [feat-raven-tui-v2, feat-raven-tui]
---

# raven-tui on Bun + TypeScript + OpenTUI

Owner (2026-11-19, verbatim): "the tui that we built, it wasnt supposed to be in rust, i wanted to
use bun+ts and https://github.com/anomalyco/opentui. can you rebuild the raven-tui in that and
ensure identical functioanlity … open a pr when youre done".

## 0. Decisions in force (orchestrator defaults, not yet confirmed by the owner)

| # | decision |
|---|---|
| B1 | Behaviour reference: the Rust app at `tui-v2-owner-feedback-2` head `bfa836f8` (PR #143 = main + Nerd Font icons with `icons ascii`, editor-header lock/globe only, scrolloff 5, heading purples `#a88bfa/#bfa6fd/#d4c2ff`, Option word/line keys, pbcopy copy, per-note locks + one sync leader, date groups with folds `za zc zo zM zR` in state.json, title `raven · <title>`, j/k by drawn row). |
| B2 | The TS app replaces the Rust app in `tui/`. The Rust code stays runnable (from main, and as the extracted oracle at `/tmp/rref`) until the parity suites pass, then the final commits delete it. |
| B3 | Same binary name `raven-tui`; `make install-tui` installs a `bun build --compile` single binary to `~/.local/bin`. |
| B4 | Same on-disk formats: `~/.raven/{settings.toml,raven.db,blobs/,state.json,undo/,lock,locks/}` and `dev/`. A test opens a data dir the Rust binary wrote (`tui/test/fixtures/rust-datadir`). |
| B5 | OpenTUI's React binding (`@opentui/react`), TanStack Query for server reads, Zod for every outside value. No JSX: the owner's exact tsconfig has no `jsx` option, so views call `createElement`. |
| B6 | No Ctrl+V image paste (owner undecided). Option+V clipboard image, `:attach`, file drop stay. |
| B7 | Shared TypeScript is imported, not ported: where the Rust app ported a `shared/` module by copy (knowledge, refine core, export HTML, graph model, date groups, workspace, app/share links, tables, attachment helpers, titles, schema migrations, sync push/pull), the TS app imports the original through an adapter, and the golden expectations still run against what the app calls. Modules that need CodeMirror or the DOM are ported (the editor helpers, held to `golden/expected/editor.json`). |
| B8 | The owner's rules (no any / as / !, no useEffect for derived values or fetching, `type` + `{ok}` results, Zod, no comments, explicit checks, no floating promises) hold for every file under `tui/`. Bar: `tsc --noEmit && eslint . --max-warnings 0 && bun test` from `tui/`. The golden generators (they run the TypeScript originals and real vim, and need CodeMirror from `desktop/node_modules`) move to `scripts/tui-golden/` so the `tui/` project holds only rule-abiding code. |

## 1. Pinned versions

bun 1.4.2 (runtime + compiler), `@opentui/core` 0.9.3, `@opentui/react` 0.9.3, `react` 19.3.1,
`@tanstack/react-query` 5.108.0, `zod` 4.6.7; dev: `typescript` 6.0.3 (typescript-eslint 8.73
supports `<6.1`), `typescript-eslint` 8.73.0, `eslint` 10.15.0, `jiti` 2.7.0 (eslint.config.ts),
`@types/bun` 1.4.4, `@types/react` 19.2.7. Exact versions, `bun.lock` committed.

## 2. Architecture

- `src/core/` — no IO, port of `raven-core`: `vim/` (engine, held to vim 9.1 by the 914 golden
  cases), `editor/` (scan, inline, layout, actions, table, fold, links, complete, embed, find,
  paste, history), `icons`, `text`, `time`, `ident`. Shared TS imported through `src/shared.ts`.
- `src/store/` — port of `raven-store` on `bun:sqlite`: schema (shared `MIGRATIONS`), repo,
  paths, fsx (0700/0600), settings.toml (parse + comment-keeping set), state.json, undo files,
  data-dir and per-note locks (`flock` through `bun:ffi`), the v1 migration, sync_state.
- `src/net/` — port of `raven-net`: server resolution, the loopback / no-production / no-OpenAI
  guard, the API client (Bearer token), sync engine (+ `bind_sync_server`), scheduler, status,
  remote reads (hnotes, links: TanStack Query), OpenAI Responses client + SSE decoder.
- `src/app/` — the app state machine (port of `app.rs`, `shell/`, `commands/`, `keymap/`,
  `vim_editor.rs`, `refine.rs`, `share.rs`, `export.rs`, `settings.rs`): `update` does no IO and
  returns effects; `src/runtime/` carries them out (store, sync, index, graph, files, refine,
  export — async tasks / Bun Workers instead of threads).
- `src/view/` — rendering: every page draws into a cell grid (`Frame`) exactly like the ratatui
  views did (so snapshots compare 1:1), and `src/ui/` mounts that grid as OpenTUI React
  `<box>`/`<text>` rows; the App is read with `useSyncExternalStore`.
- `src/term/` — what OpenTUI does not do, written as escapes beside it: kitty / iTerm2 / sixel /
  half-block pictures (OpenTUI 0.9.3 has kitty and sixel but no iTerm2 and no cropped strips),
  the graphics probe, OSC 66 sized headings, OSC 52 / pbcopy, OSC 2 title push/pop, DECSCUSR.
- `src/pages/` — PDF pages to pixels: CoreGraphics through `bun:ffi`, `pdftoppm`, `qlmanage`.
- `test/` — `golden/` (vim 914, editor, every shared module), `screens/` (the Rust snapshots
  re-run on the TS view), `flows/` (keys into the real App on a temp store), `pty/` (the compiled
  binary in a pty), `perf/`, `sync/` (real Go API on docker-compose.dev.yml).

## 3. Parity inventory (from the Rust code and tests at bfa836f8)

Rust size: 86 118 lines, 917 `#[test]`, 100 screen snapshots, 914 vim cases, 16 golden files.
The feature rows are the v2 plan's V8 parity table (`2026-11-15-raven-tui-v2.md` appendix) plus
the PR #143 rows (B1). Each row is checked off in §5 with the TS test that proves it.

| area | Rust | TS | Rust tests to port |
|---|---|---|---|
| vim engine | raven-core/vim (9.6k) | src/core/vim | vim golden 914, vim/tests.rs |
| editor core | raven-core/editor (12k) | src/core/editor | editor golden, tests_* |
| knowledge / refine / export / graph model / date groups / workspace / links / tables / attachments | raven-core (8k) | shared/ imports | their golden files |
| store | raven-store (3.3k) | src/store | migrate.rs, unit tests |
| net | raven-net (3.1k) | src/net | sync.rs, remote.rs, refine unit |
| PDF pages | raven-pages | src/pages | render.rs |
| app | raven-tui/src (25k) | src/app, src/view, src/runtime | flows/*, screens/* |
| pty | tests/pty (5.8k) | test/pty | every file |
| perf | tests/perf | test/perf | budgets |

## 4. Phases (each one a commit + push on the draft PR)

- T0 plan, scaffold, golden generators moved, draft PR.
- T1 shared reuse + golden drift tests for the reused modules; core small ports.
- T2 store + Rust data-dir fixture test.
- T3 net: guard, API, sync, scheduler, refine client.
- T4 vim engine + 914 golden cases.
- T5 editor core + editor golden + unit tests.
- T6 app shell, list page, editor page, rows, popups, help, `:` commands; screen snapshots; flows.
- T7 graph page.
- T8 attachments, pictures, viewer, PDF pages, hnotes, Quick Look, clipboard.
- T9 refine, share, export, settings CLI, self-test, v1 migration, install.
- T10 pty suite, sync on the real Go API, pdf, perf; docs; delete the Rust app; mark ready.

## 5. Status

- T0 done (draft PR #145). eslint: `files: ["**/*.ts","**/*.tsx"]` added to the owner's config
  (owner: "you choose best sol"); TypeScript 5.9.3 (6.0 drops @types/bun under the exact tsconfig).
- T4 done: `src/core/vim/*`, 914/914 vim golden + the engine unit tests.
- T5 in progress: done `core/{rope,text,tables,attachments,icons,markdown}.ts`,
  `core/editor/{scan,inline}.ts`. `core/markdown.ts` is a port of pulldown-cmark 0.13.6's inline
  pass (strikethrough + wikilinks + math), checked against the real crate on 140 000 fuzzed lines
  (dev oracle `/tmp/pdump`, not committed).
- T5 done: `core/editor/{core,table,text,editor}.ts` is the Editor as a class chain
  (EditorCore = mod/view/fold/find/replace → EditorTable → EditorText = format/markup/paste/
  complete/links/embed → Editor = actions). Golden: editor, tables, attachments, knowledge,
  app-links all pass. Code-block syntax colours: `highlight.ts` is a stub (no colours yet; the
  Rust used syntect OneHalfDark) — differs until a TS highlighter is wired.
- Editor unit tests: only 5 of the 132 Rust editor tests are ported so far (test/core/editor.test.ts).
- T2 done: `src/store/*` incl. `migrate.ts` (v1 data move); every raven-store test ported
  (store.test.ts, migrate.test.ts incl. two processes racing). `test/store/rust-data-dir.test.ts`
  opens `test/fixtures/rust-data-dir` (written by the Rust app via `test/fixtures/write_fixture.rs`)
  and checks settings.toml, state.json and the undo file the TS app writes are byte-identical.
- T3 done: `src/net/{guard,server,api,wire,status,scheduler,sync,remote,openai,openaiWire}.ts`;
  loopback fake API (`test/kit/fakeApi.ts`, raw TCP so "server down" drops the socket); all of
  tests/sync.rs (25), remote.rs, guard/api/server/status/scheduler/wire/refine unit tests pass.
  `test/setup.ts` (bunfig preload) forces RAVEN_TUI_LOOPBACK_ONLY=1 and refuses any non-loopback
  fetch. Refine logic is `shared/notesEngine/src/refine.ts` imported directly (the Rust was a port).
- Rules test also bans `as`, `as const` and `!` via the TS AST (eslint allows `as const`).
- T6a done (ad0896a): `view/{buffer,screen,theme}.ts` = ratatui Buffer port, screen dump,
  theme tokens (nearest-256, COLORFGBG headings) + tests.
- T6b done (run 4): `src/app/` = keys/keymap (tables + resolver, keymap tests ported), App class
  (`app.ts` + `appCore/appEvents/appStore`), shell (pages, layout, toast, row, overlay, help),
  screens (list, note, title, completion, strip, rows, registry), vim session/keys/feed/appKeys/
  pointer, refine (Rust manager ported in `core/refineManager.ts`), export prompt, share, notelock,
  hnotes state/flow, links, sync state, commands registry + ex. `core/{time,dateGroups,shareLinks}`
  ported with golden tests. Not ported yet sit behind `app.attachHooks` (`attach/hooks.ts`,
  default no-ops): attachments/viewer/dialog/embeds, graph, hnote pane. Smoke test runs list → editor
  → insert.
- Screens: the reference snapshots (bfa836f8, copied from /tmp/rref into `tui/test/screens/snapshots`;
  the worktree's `tui/crates` is main and older) run on the TS view via `test/kit/{harness,drive,look}.ts`.
  Matching byte for byte: list (7/8, help waits on hnote commands → test.todo), editor, note, status,
  blocks, preview, 256-colour. Code blocks use shiki 4.6.0 (JS regex engine) with the OneHalfDark
  tmTheme bat/two_face embed + one alignment rule (rust macros) so colours match syntect.
- Runtime pieces done: `runtime/storeWorker.ts`, `runtime/syncWorker.ts` (handle, connection test,
  leader status file). Reference Rust tests copied to `.rs-tests/` (git-excluded) for porting.
- T9 partly done (run 4): `src/main.ts` (args, settings subcommands, HEADLESS/tty checks),
  `cli/settingsCli.ts` (prepare + v1 move, path/set/check/edit), `app/settings.ts` (effective,
  reload), `runtime/{run,loop,carry,services,terminal,screen,keys,mouse,clipboard,browser,
  refineWorker,remoteWorker,syncWorker,storeWorker}.ts`. OpenTUI core (`createCliRenderer`, a post
  process fn blits the App's cell grid; keyInput/paste/root mouse → app events; cursor style + title).
  Checked in a pty: launch, `A`, type, `:wq`, `q` → exit 0. React binding not used (B5 changed: the
  core renderer is enough and keeps the frame identical to the snapshots).
- Not ported yet (each behind `app.attachHooks` no-ops or ignored commands): attachments (attach/*,
  embeds, pictures kitty/iTerm2/sixel/half-blocks, viewer, dialog, quick look, PDF pages), graph
  (graph/* + worker + canvas), hnote pane (+ its commands; list help snapshot is test.todo), export
  worker + `core/export` HTML (golden), `--self-test`, the flows suite (`.rs-tests/flows`), the pty
  suite, perf budgets, sync on the real Go API, install target. Then delete the Rust app.
- Rust sources stripped of comments for reading: `.rs/` in the worktree (git-excluded).
- Item 1 done (run 5): attachments, pictures, viewer, PDF pages. `core/image/{raster,ink,png,decode}`
  (resize = the image crate's Triangle filter, byte-identical, checked against the real crate),
  `app/attach/*` (state, sizer, embed paint, viewer + screen, dialogs, actions, 48 commands, hooks),
  `pages/` (CoreGraphics through bun:ffi `cc` + `dlsym`, pdftoppm, qlmanage, fixture), files worker
  `runtime/files/*` (inspect, pictures, strips, page cache, PDF text through pdf.js laid out with
  pdf-extract's rules, quick look, save/open/reveal, clipboard pictures through osascript).
  Real pixels: kitty and sixel through OpenTUI's `drawImage` (zlib transport), iTerm2 escapes written
  after each frame (`runtime/pictures.ts`); the probe reads OpenTUI's terminal capabilities
  (`answersFrom`) instead of its own query (the Rust byte parser's tests do not apply). Checked in a pty:
  kitty transmit/place/delete, one iTerm2 File escape, half-block cells.
  Tests: 5 attachment screens byte-identical; flows attachments (4), note_images (6), viewer_pages (9 of 12;
  the 3 hnote-preview ones wait on the hnote pane), video (2), picture_rows (1); attach unit tests.
- Item 2 done (run 5): graph page. `app/graph/sim.ts` = port of sim.rs (Barnes-Hut over a Z-order tree,
  f32 throughout), checked against the d3 golden (graphSim); `model.ts` builds with
  `shared/graph/src/model.ts` directly (golden drift test), `canvas.ts`/`draw.ts` braille canvas,
  `flow.ts`/`focus.ts`/`screen.ts`/`commands.ts`/`install.ts`; `runtime/graphRunner.ts` steps the layout on
  the event loop (33 ms frames, 16 ms slices). Tests: 3 graph screens byte-identical; flows graph (11),
  graph_names (1), disconnected groups (1); sim, canvas, screen and worker unit tests. Checked in a pty.
  The node symbols are a copy of `shared/graph/src/core/symbols.ts` (that file needs DOM types) with a
  golden check.
- Item 3 done (run 5): hnote pane. `app/hnotes/{pane,paneActions,install}.ts` (page blocks, ink-shrunk
  pictures, captions, retry/try-again hits, scroll/page/zoom/fit, view/open/reveal/copy/quick look,
  mouse, 21 hnote commands). The list help snapshot now matches (test.todo closed: 0 todo).
  Harness: `connect(h, url)` + `net(h)` answer remote requests against the fake API. Tests: hnotes_pane and
  list_hnotes screens byte-identical; flows hnotes (7); viewer_pages now 11/11 (the two hnote ones).
- Item 4 done (run 5): export. `core/export/html.ts` = markdownToHtml/buildNoteHtml from
  shared/ui/src/lib/exportNotePdf.ts (same regexes; math as `<code>` as the Rust did; the document text
  extracted byte for byte into `document.ts`; embed sizes through shared/notesEngine/src/embedSize.ts).
  exportHtml golden: all 3059 markdown cases, documents, file names. `runtime/exportWorker.ts` prints
  through `raven-desktop --print-pdf` on its own scratch data dir (60 s timeout) or saves HTML and opens it.
  Tests: export worker unit tests (4), flow export_pdf_newlines (4 of 5; the 5th tested only the Rust
  harness's file-wait helper).


### 5.1 Desktop vs terminal (owner 2026-11-19 19:28: "the desktop app is the source of truth")

Reference is now desktop (`desktop/` + `shared/ui`, `shared/notesEngine`, `shared/graph`); the Rust
app stays a byte-level oracle for terminal formats and data files. Until the owner answers the
A/B question, A holds: the v2 terminal choices stay (vim keys, single pages with no tabs, no
settings screen, refine on OpenAI, no Google, view-only graph) and everything else follows desktop.
"golden" = the TS app is checked against expectations generated from the shared module itself
(`tui/golden/expected/*.json`, `scripts/tui-golden`).

| # | area | desktop | TS terminal app | mark |
|---|---|---|---|---|
| 1 | list order | bookmarked first, then the sort (`NotesList.svelte:63-71`) | bookmarked first, then updated (`screens/list.ts` `rebuild`) | same |
| 2 | sort | menu: updated / created / title, kept as `twozero.notes.sort` (`NotesList.svelte:53,158`, `LibraryHeader.svelte`) | updated only; the key is dropped on the v1 move (`store/migrate.ts:423`) | fixed — fixed 3/7 (3e1d6fd): `:sort updated|created|title` |
| 3 | bookmarks | row menu toggles `is_bookmarked`; a bookmarks section (`NotesList.svelte:65,128`, `LibraryHeader.svelte:27-32`) | bookmarked notes lead the list, but nothing toggles a bookmark and there is no bookmarks list | fixed — fixed 4/7 (4c0d5fa): `b`, `:bookmarks`, bookmark mark |
| 4 | trash | trash section: restore, delete forever (`LibraryHeader.svelte:28-37`) | `:trash` list, enter restores, `dd` deletes forever | same |
| 5 | list search | `searchNotes` from `shared/notesEngine/src/knowledge.ts`, ranked by score, flat (no date groups) while searching (`NotesList.svelte:64,67,91`) | same hits (shared search), but kept in date order and grouped by date | fixed — fixed 1/7 (6d6e533): ranked by score, flat |
| 6 | date groups | `groupByDate` (`shared/notesEngine/src/dateGroups.ts`), only when sorted by a time (`NotesList.svelte:91-92`) | same labels and counts (golden `dateGroups.json`); always on, since updated is the only sort | same (row 2 makes it conditional) |
| 7 | group folds | collapsed set in memory (`NotesList.svelte:55`) | kept in `state.json` (`twozero.tui.listFolds`, owner feedback #143) | differs: v2 terminal choice |
| 8 | editing keys | modeless CodeMirror key map (`shared/notesEngine/src/editorExtensions.ts`, `shared/ui/src/lib/editor/surface.ts`) | vim | differs: v2 terminal choice |
| 9 | editing behaviour | `formattingCommands.ts`, `listIndentExtension.ts`, `taskListShortcut.ts`, `tables.ts`, `listBulletStyle.ts` | same rules (golden `editor.json`, `tables.json`) | same |
| 10 | markdown rendering | live preview with strata + `shared/ui/src/lib/editor` decorations; reading mode | live preview, source and reading modes; checked against the Rust snapshots, not against a desktop render | same (no desktop golden for decorations) |
| 11 | titles, rename | `local/titles.ts`, rename rewrites links (`knowledge.ts`) | imports `local/titles`; rename golden (`rename.json`, `titles.json`) | same |
| 12 | links, backlinks | `knowledge.ts` resolve, completion, create-on-link | same parser (golden `knowledge.json`), `gr` backlinks, count in the status row | same |
| 13 | tags | `#tag`, `tag:` search (`knowledge.ts`) | same (shared search) | same |
| 14 | quick switcher | `QuickSwitcher.svelte` popup | `:e` with Tab completion (shared quick-switch ranking) | differs: v2 terminal choice |
| 15 | graph model | `shared/graph/src/model.ts`, `degree.ts`, `cohesion.ts`, d3 sim | imports the same model/degree/cohesion; sim checked against the d3 golden (`graphSim.json`) | same |
| 16 | graph defaults | `DEFAULT_GRAPH_SETTINGS`: tags off, orphans off, attachments off, labels 1 (`shared/graph/src/model.ts:15`) | tags on, orphans on (`store/settings.ts:85`) | fixed — fixed 2/7 (622dbe2): desktop defaults; an untouched Rust `[graph]` block is moved |
| 17 | graph views | scope all / notes only, local graph around a note (focus + depth), tag click filters `tag:x` (`GraphPane.svelte:33,52,71,108`); colour groups, saved views, settings pane, node drag | whole graph only, `/` filter, `[graph]` in settings.toml | colour groups / saved views / pane / drag: v2 terminal choice (view-only, no settings screen); scope and local graph: fixed 6/7 (2a54d5a): `[graph] scope`/`depth`, `:graph` in a note |
| 18 | attachments | `attachments.ts`, `embedSize.ts`, `fileUrls.ts` | same rules (golden `attachments.json`) | same |
| 19 | attachment catalog | collapsible section, sorted by name, search; a row opens the file; row actions rename and save original (`components/AttachmentCatalog.svelte:24-27,66-73`); no delete there | fixed 7/7: `:files` — the same list (sorted by name, search as you type), enter → open / rename / save original | fixed (was: differs: fix to match desktop) |
| 20 | PDFs | reader with pages and text (`shared/ui/src/lib/attachments`) | viewer pages (real pixels), pdf.js text, outline | same |
| 21 | handwritten notes | list with date groups, sort, bookmarks first, bookmark toggle, bookmarks section; pane with "link..." (the link picker: `components/LinkPicker.svelte`, POST/DELETE `/api/links`) (`features/hnotes/HnotePane.svelte:28`, `HnoteList.svelte:21-36`). Delete is not offered on desktop (`NoteScreen.svelte:427` passes no `ondelete`; only mobile does) | fixed in 5a/5b: `b`, `:bookmarks`, `:sort`, bookmark mark; `:link <name>` / `:unlink <name>` on a handwritten note with Tab completion by degree | fixed (was: differs: fix to match desktop) |
| 22 | export | `shared/ui/src/lib/exportNotePdf.ts` → `raven-desktop --print-pdf` | same HTML (golden `exportHtml.json`, 3059 cases), printed by the desktop binary or saved as HTML | same |
| 23 | sync, conflicts | `shared/notesEngine/src/sync` (`push.ts:133` conflict copy title) | port of the same queue, cursor and conflict copy (`net/sync.ts:268`) | same |
| 24 | share | `shared/ui/src/lib/shareLinks.ts`, share menu | same links (golden `shareLinks.json`), `S` share popup, `:link`, `:share` | same |
| 25 | refine | Anthropic through `desktop/src-tauri/src/refine.rs`; prompt and manager from `shared/notesEngine/src/refine.ts` | OpenAI; same prompt and manager (imports `refine.ts`) | differs: v2 terminal choice |
| 26 | settings | settings screen (server, token, key) | `~/.raven/settings.toml`, `:settings`, `raven-tui settings` | differs: v2 terminal choice |
| 27 | workspace | tabs, history, split pane (`workspace.ts`) | one page at a time, back stack, jump list | differs: v2 terminal choice |
| 28 | connections | Google connect, connections list | none | differs: v2 terminal choice |
| 29 | Linear paste | URL becomes `[title](url)` with the title from the server's Linear connection (`linearLinks.ts`) | URL formatted, no title lookup (needs the connection) | differs: v2 terminal choice |

Counts: same 14 · v2 terminal choice 9 (rows 7, 8, 14, 25-29, and the pane parts of 17) · fix to
match desktop 7 (rows 2, 3, 5, 16, 17 scope/local graph, 19, 21) — all 7 fixed (2026-11-19, 6d6e533…, see the rows).

Fix order (each a small commit with a test asserting desktop behaviour): 5 list search ranked by
score, flat → 16 graph defaults from `DEFAULT_GRAPH_SETTINGS` (graph snapshots updated, noted) →
2 `:sort updated|created|title` kept as `twozero.notes.sort`, groups only for time sorts → 3
bookmark toggle (`b`) and a bookmarks list (`:bookmarks`) → 21 hnote bookmark / delete / link →
17 graph scope and local graph from a note → 19 attachment catalog (`:files`).

### 5.2 Perf, TS next to Rust (item 8, 2026-11-19, same machine, same corpora)

TS: `npm run test:tui:perf` (compiled `dist/raven-tui`, `RAVEN_TUI_PERF=1 bun test test/perf`).
Rust: `cargo test --release -p raven-tui --test perf -- --ignored` at the same tree (log kept in the
item-8 commit message). The 5 000-note corpus is the Rust generator ported value for value (10.3 MB
of text in both).

| figure | budget | Rust | TS | |
|---|---|---|---|---|
| keystroke → frame, 10 000 lines, 200x60 | 4 ms p99 | avg 0.127, p99 0.156 | avg 0.584, p99 1.779 | within |
| full frame, 200x60, 1 001 notes | 2 ms avg | avg 0.144 | avg 0.235 | within |
| real binary typing, 10 000 lines (draw per frame) | 2 ms avg | avg 0.200, worst 10.1 | avg 0.539, worst 107.6 | avg within; one GC-sized worst |
| main() → first frame, 1 000 notes | — | median 1.01 | median 51.75 | |
| spawn → list read off the pty, 1 000 notes | 50 ms | median 18.8 | median 217.5 | **over** (Bun start + module load) |
| binary size | 15 MB | 13.87 MB | 79.63 MB | **over** (the Bun runtime is in the binary) |
| memory, 5 000 notes, one note open | 80 MB live | RSS 88.8 (live 54.1) | RSS 550.5 (150 with no notes) | **over** |
| idle, a note open, 5 s | 0 % | 0.00 s CPU, 0 bytes | 0.03 s CPU, 0 bytes | nearly (no frames; a timer wakes) |
| graph step, 5 000 nodes | 2 ms | avg 1.295 | avg 2.934 | **over** |
| graph settle, 1 000 nodes | 100 ms | median 42.2 | median 106.2 | **over** (slightly) |
| index rebuild, 5 000 notes | 50 ms | median 29.1 | median 138.9 | **over** (off the UI path) |
| search, 5 000 notes | 30 ms | median 0.5–4.7 by query | median 33.4 over the mix | **over** (worker thread in Rust; main thread here) |
| quick switch, 5 000 notes | 30 ms | median 0.18 | median 1.40 | within |

### 5.3 Items 6–10 done (2026-11-19)

- 6 flows and pty: every Rust flow, screen and pty file ported (pty on Bun.Terminal +
  @xterm/headless; a graphics terminal emulator for kitty / sixel / iTerm2 pixels). Bugs the pty
  suite found and fixed: mouse never reached the app, sixel never drew, sized headings and iTerm2
  pictures were wiped by OpenTUI's own frame, the probe used its first incomplete answer, crashes in
  input handlers were swallowed, SIGINT did not save, copies raced, title push/pop, stderr log,
  stats file. Desktop parity: §5.1 (7 fixes).
- 7 `npm run test:tui:sync`: 6 engine round trips + 1 on the binary against the real Go API, stack
  removed.
- 8 perf: §5.2. Over budget: launch, binary size, memory, graph, index, search.
- 9 `make install-tui`: compiled binary; the whole pty suite passes against it.
- 10 the Rust app removed from `tui/` (8b49377); owner 2026-11-19 23:47 then asked to archive it
  instead: it is in `archive/raven-tui-rust/`, out of every default build and check (README there);
  `npm run check:tui` green.
