---
id: chore-three-apps-only
date: 2026-11-28
status: PR open (branch trim-to-three-apps, owner merges)
builds_on: [feat-raven-tui-bun-opentui, feat-ravenh-app, raven-notes-swift]
---

# Three apps only

Owner (2026-11-28, verbatim): "there should only be 3 app in this project, two mobile (one notes one
hnotes) both the swift version and one tui. can you delete everything else."

The three: raven native (`mobile/notes`, SwiftUI notes — https://github.com/wabarurse/raven/pull/146,
not on main when this branch was cut), ravenh (`mobile/hnotes`), raven-tui (`tui/`).

## Deleted
- `desktop/` (Svelte + Tauri), `mobile/raven/` (Svelte + Capacitor), `shared/ui/` (the Svelte UI only
  those two rendered), `archive/raven-tui-rust/`, `tests/` (desktop/mobile e2e fixtures + matrix),
  `scripts/link-deps.mjs` (worktree node_modules links for desktop/mobile).
- Root npm scripts typecheck, test, test:rust, check, test:e2e, build, check:mobile, test:e2e:mobile,
  test:ios, link:deps, test:tui:pdf and every `pre*` link-deps hook; Makefile dev-desktop,
  dev-desktop-server, dev-mobile, link-deps, require-lan-ip / LAN_IP (`make dev` = dev-backend now).
- `tui/scripts/export-pdf.ts` (test:tui:pdf needed a desktop debug build).
- From `shared/notesEngine`: only modules that were CodeMirror / DOM editor code and reached by nothing
  left (checked by an import walk from tui/src, tui/test, tui/scripts, scripts/tui-golden,
  scripts/tui-sync, scripts/verify-notes-sync.ts and #146's scripts/notes-swift-golden):
  fileEmbedExtension, fileEmbedPreviewExtension, imageLightbox, linkExtension, refineHighlight,
  simpleSearchPanel (+ their tests). `editorExtensions.ts` and `listIndentExtension.ts` STAY: the
  terminal app's editor golden (`scripts/tui-golden/editor.ts`) runs them. `noteFiles.ts` stays (not
  editor code).
- golden generators `scripts/tui-golden/exportHtml.ts`, `shareLinks.ts`, `runes.ts` (they ran
  `shared/ui` code).

## Moved / re-homed
- App icon `desktop/src-tauri/icons/icon.icon` → `mobile/icon.icon`; ravenh's pbxproj path
  `../../desktop/src-tauri/icons/icon.icon` → `../icon.icon` (relative to `mobile/hnotes`). #146's
  `mobile/notes/ravenNotes.xcodeproj/project.pbxproj` needs the same one-line change.
- Fixtures: `desktop/e2e/fixtures/attachment.{png,pdf}` and `tests/fixtures/video.mp4` →
  `tui/test/fixtures/`.
- `tui/test/desktop/` → `tui/test/parity/` (they compare with shared/ engines, which stay).
- Engine tooling: `shared/package.json` + `shared/bun.lock` (CodeMirror, @lezer, d3-force-3d,
  rolldown, vitest, jsdom — the exact versions desktop/node_modules had) and
  `shared/vitest.config.ts` / `vitest.setup.ts` (the desktop's jsdom setup). `npm run test:shared`;
  `check:tui` runs it first. `scripts/tui-golden/run.mjs` and `scripts/verify-notes-sync.mjs` resolve
  rolldown from `shared/`; bare imports of the golden generators resolve from `shared/node_modules`
  (`resolve.modules`).

## Frozen (desktop / shared-ui values that tui tests read from source)
- `tui/test/net/guard.test.ts`: PROD/LOCAL API URLs and the loopback rule (http|https on localhost,
  127.0.0.1, [::1]) are literals now.
- `tui/test/view/theme.test.ts`: the seven `--workspace-*` tokens of `workspace.css` are a literal.
- `tui/test/app/syncState.test.ts`: the desktop sync pill's labels (`SyncStatus.svelte`) were already
  asserted on the app; the source cross-check is replaced by `TRANSIENT_MS === 500`.
- `tui/golden/expected/exportHtml.json`, `shareLinks.json`: kept at their last generated output,
  never regenerated or compared (`FROZEN` in run.mjs; `--write` keeps them). tui's golden tests still
  hold the app to them.

## Fixed on the way
- `shared/notesEngine/src/attachments.test.ts` "concurrent readers download only once" failed on main
  too (vitest 4's spyOn on an existing vi.fn keeps its earlier call): `mockClear()` after the spy.

## Left on purpose
- tui's runtime "export pdf…" still uses an installed `raven-desktop` when found (else HTML) — a
  product decision for the owner, not changed here.
- History in `.claude/memory-bank.md` and `.claude/plans/` keeps the old paths.

## Merge order
Easier: merge #146 first, then rebase this branch (root package.json and CLAUDE.md conflict;
this branch then also moves #146's icon path and its golden runner to `shared/`).

## Round 2 — no shared/ (owner 2026-11-29)

Owner: "what are we putting the shared then? if theres nothing we can just remove it", then "i dont
see how the swift notes app and the tui app can share anything". The three apps share only the API.

### Moved into raven-tui (`tui/src/engine`, rewritten to the tui rules: no comments, no `as` / `!`,
strict booleans; behaviour unchanged)
- `shared/notesEngine/src/local/schema.ts` (MIGRATIONS only; `migrate` dropped) → `engine/schema.ts`
- `local/titles.ts` → `engine/titles.ts`; `knowledge.ts` → `engine/knowledge.ts`
- `refine.ts` → `engine/refine.ts` (without `RefineManager` / `lazyModel` / `isRefineBusy`; tui has its own manager)
- `embedSize.ts` → `engine/embedSize.ts`
- `shared/graph/src/{model,degree,cohesion,types}.ts` → `engine/graph/` (without `parseGraphViews`,
  `createCohesionForce`, `graphLabelFontSize`, `GraphProps`)
- tests: knowledge, refine (minus RefineManager), embedSize, graph model / degree / cohesionStrength
  → `tui/test/engine` (bun:test; 75 tests)

### Deleted (nothing in tui used them)
notesEngine: apiFetch, appLinks, attachments, attachmentTypes, constants, dateGroups (tui has its own
`core/dateGroups`), editorExtensions, fileUpload, fileUrls, formattingCommands, index, linearLinks,
listBulletStyle, listHangingIndent, listIndentExtension, noteFiles, tables, taskListShortcut, types,
workspace, local/{adapter,repo}, sync/{pull,push,request,scheduler,statusStore,wire} and their tests;
graph: core/symbols, index. Plus `shared/package.json`, `bun.lock`, the vitest config,
`scripts/verify-notes-sync.*` (`test:sync`) and `scripts/tui-sync/second-client.ts`.

### Frozen goldens (generator deleted, expectation kept, still replayed by tui/test/golden)
appLinks, attachments, dateGroups, editor (CodeMirror), graph, graphSim (d3-force-3d), knowledge,
refine, rename, schema, tables, titles, workspace (+ exportHtml, shareLinks from round 1). Only
`vim.json` is still generated (`scripts/tui-golden/vim.mjs`, the real vim).

### Re-pointed
- `test:tui:sync`'s second device is now a second terminal device (`tui/test/kit/secondClient.ts`,
  tui's own Store + Engine) instead of the TypeScript engine.
- tui tests that read engine sources: `net/sync.test.ts` keeps the statement list as literals (checks
  the tui port only); `net/units.test.ts` freezes `PUSH_DEBOUNCE_MS = 1500`; `parity/listSort.test.ts`
  uses tui's own `core/dateGroups`.

### #146 follow-up
The Swift notes app keeps `mobile/notes/golden/expected` as frozen fixtures; `scripts/notes-swift-golden`
and the `test:ravennotes:golden` / `pretest:ravennotes:golden` scripts are deleted; `SyncGoldenTests` /
`KnowledgeGoldenTests` keep replaying the committed files.
The Swift tests also read raven-tui's goldens (`Golden.tui(...)` in `ravenNotesTests/TestSupport.swift`):
copy `tui/golden/expected/{knowledge,rename,schema,titles}.json` and `tui/golden/cases/{schema,titles}.json`
into `mobile/notes/golden/{expected,cases}/`, switch `KnowledgeGoldenTests` / `SchemaTests` to
`Golden.notes(...)` and delete `Golden.tui`, so the Swift app reads nothing under `tui/`.

## Round 3 — after #146 merged (fe555ab, 2026-11-30)
Merged main into this branch (merge commit; force-push is not allowed). Conflicts: `package.json`
(kept `test:ravennotes` + `test:ravennotes:sync`, dropped `test:ravennotes:golden`, its link-deps
pre-hook and `test:sync`) and `CLAUDE.md` (verification loop). Then the #146 follow-ups, done here:
icon path `../icon.icon` in `mobile/notes/ravenNotes.xcodeproj/project.pbxproj`; `scripts/notes-swift-golden`
deleted; `mobile/notes/golden` frozen and self-contained (copied in `expected/{knowledge,rename,schema,titles}.json`,
`cases/{schema,titles}.json` from `tui/golden`); `Golden` reads only `mobile/notes/golden` (`Golden.tui`
deleted); comments naming `shared/`, `mobile/raven`, the desktop icon path or the golden generator reworded.
`mobile/notes` now reads nothing outside itself except `mobile/icon.icon` (and `test:ravennotes:sync`
builds the Go API from `backend/` with `docker-compose.dev.yml`, as raven-tui's does).
