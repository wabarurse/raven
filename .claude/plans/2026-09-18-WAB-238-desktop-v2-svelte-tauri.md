---
id: WAB-238
date: 2026-09-18
primitives: [tauri-2, svelte-5-runes, rusqlite, wkwebview-print, playwright-webkit, node-sqlite]
builds_on: [WAB-178, WAB-179, WAB-192, WAB-228, WAB-231, WAB-233, WAB-235, WAB-236, WAB-241]
gotchas:
  - "strata-editor's module imports React at load time (its MarkdownEditor wrapper) even though v2 only uses the framework-free `createEditor`. v2 aliases `react` / `react/jsx-runtime` to `src/lib/stubs/react.ts` instead of shipping React."
  - "The shared `@notes-engine` barrel exports React hooks. In v2 the bare specifier resolves (regex alias, exact match only) to `src/lib/notesEngine.ts`, a React-free re-export; subpaths still resolve into shared/. `sync/status.ts` imported React for its hook, so the store moved to `sync/statusStore.ts` and pull/push/scheduler import that."
  - "Files imported from outside desktop/v2 (shared/, the @v1 modules) would otherwise resolve their own @codemirror/* copies; every such package is aliased to desktop/v2/node_modules, and the versions shared with v1 are pinned exactly (pdfjs 6.3 changed types the reused reader relies on)."
  - "base.css's global `button`/`input` rules would restyle CodeMirror's and pdf.js's own widgets (inline title, table cells, search panel); it is wrapped in `@layer base`, so any unlayered stylesheet outranks it. v1's notes.css/attachments.css are reused and restyled by `:root`-prefixed unlayered overrides."
  - "`[hidden]` loses to base.css's `input { display: block }` — the hidden file input showed as a full-width 'Choose Files' row until app.css restored `[hidden] { display: none !important }`."
  - "WKWebView prints via AppKit: `printOperationWithPrintInfo:` with NSPrintSaveJob + NSPrintJobSavingURL, run modally for the hidden window. The print view has no frame until `setFrame(webview.bounds)`; the op has no completion callback here, so the command polls the file until it is a complete, size-stable PDF (`%%EOF`)."
  - "node:sqlite binds every JS number as REAL; the e2e harness passes integers as BigInt so it binds like rusqlite (INTEGER)."
  - "Playwright can't drive a Tauri window on macOS. e2e runs the built frontend in Playwright WebKit with a stand-in bridge; the real binary is exercised through `--self-test` (SQLite, raw-byte blob IPC, the blob scheme inside WKWebView) and `--print-pdf`."
  - "Two components mounting the same query at once fetched twice: joining an in-flight fetch must not also queue a refetch — only an invalidation does (`Entry.fetch(force)`). Found by the unit test."
---

# WAB-238 — desktop v2 in Svelte + Tauri

Linear: https://linear.app/wabarurse/issue/WAB-238/write-a-v2-version-of-the-desktop-app
Branch: `feat/v2`

## Context
"Create a new v2 folder in the desktop folder, use Svelte and Tauri and the terminal-dark-ui
style. Ensure identical functionality." v1 = Electron main (SQLite, blob cache + scheme, PDF,
deep links, headless, image context menu) + React renderer (notes workspace, graph, handwritten
notes, settings, spotlight).

## Approach
- `desktop/v2/src-tauri`: Rust ports of every main-process module with unit tests (22):
  `db.rs`, `blobs.rs`, `pdf.rs`, `deep_link.rs`, `headless.rs`, `files.rs` (save original).
  Plugins: deep-link, single-instance, dialog, opener, clipboard-manager. `--print-pdf` and
  `--self-test` CLI modes for automated checks.
- `desktop/v2/src`: Svelte 5 screens mirroring v1 one-for-one (notes workspace with tabs, drag
  reorder/split, history, quick switcher, attachments, export; graph on `force-graph`; handwritten
  notes; settings + Google connect polling; spotlight), a small query cache replacing TanStack
  Query, and `lib/editor/surface.ts` porting EditorSurface without React.
- Reuse, not copies: shared engines + v1's plain-TS modules (`@v1/*`). Two shared refactors
  (statusStore, editorExtensions) keep v1 behaviour and its tests unchanged.
- Style: first shipped in the terminal-dark-ui style; the user preferred v1's Obsidian-like UI,
  so v2 now imports v1's global.css (Tailwind v4 tokens), workspace.css, notes.css and
  attachments.css and reuses v1's markup/class names. Tauri ignores `-webkit-app-region`, so
  drag areas carry `data-tauri-drag-region`.
- Root: `npm run check:v2`, `npm run test:e2e:v2`, `make dev-desktop-v2`, link-deps covers
  `desktop/v2`, v1 vitest excludes `desktop/v2/**`.

## Outcome
- v2: svelte-check 0 errors / 0 warnings · vitest 4 files / 20 tests · cargo test 22 · Playwright
  WebKit 30 spec files / 45 tests (all v1 specs ported except the mobile-bundle and Electron
  window ones, plus spotlight/hnotes/explorer/native and the real-binary `--self-test`; PDF export
  goes through the real binary's `--print-pdf`).
- v1 after the shared refactors: typecheck 0 errors · vitest 34 files / 433 tests · Electron e2e
  43/44 — `note-images` "Copy Image … data note embed" fails on a ResizeObserver console error;
  it fails identically on an untouched checkout of the branch base (pre-existing).
- go vet clean, go test green (unchanged backend).
- Known: one `attachments` run failed once (exported PDF link "Page 1 of 2") while three
  Playwright sessions ran in parallel; not reproduced in 30 serial runs.
- `mobile/src/generated/notesHtml.ts` regenerated by `npm run test:e2e` (shared module moves).

## Follow-ups (same day)
- Server: a worktree has no desktop/.env, so v2 always fell back to localhost. `vite.config.ts`
  now falls back to the main checkout's `desktop/.env` (like link-deps), Settings → Server
  overrides the URL per device, and `make dev-desktop-v2` targets the real server
  (`dev-desktop-v2-local` = local stack). `--self-test` now also checks `/health` and
  `/api/sync/pull?since=now` from inside WKWebView (optional checks — a down server doesn't fail
  the run); verified 200 against the real server with the debug build. Gotcha: headless runs
  with a temp data dir force a loopback API (v1 rule), so self-test is exempt.
- UI: every screen now uses the Obsidian workspace shell (ribbon + explorer-style pane + tab
  bar + status bar). Handwritten and Settings moved off the shadcn sidebar; spotlight and the
  link picker use the quick-switcher frame; `src/workspace-extras.css` holds the few new rules,
  written in workspace.css's variables.
