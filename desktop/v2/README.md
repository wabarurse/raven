# TwoZero desktop v2 — Svelte + Tauri

A rewrite of the Electron/React desktop app (`desktop/`) with the same features:
Svelte 5 in the webview, Rust (Tauri 2) in place of the Electron main process, and
the terminal-dark look (Geist Mono chrome, near-black grays, hairlines, lowercase).

## Run it

```bash
cd desktop/v2
npm install                 # once (a worktree can use `make link-deps` instead)
npm run tauri:dev           # dev window; or from the repo root: make dev-desktop-v2
npm run build               # release .app/.dmg in src-tauri/target/release/bundle
```

**Which server.** The API URL is `VITE_API_URL`, read from `desktop/.env` (the same file v1
uses) or the environment, and baked into the bundle at build time — a packaged app talks to
whatever URL was set when you ran `npm run build`; unset means `http://localhost:8080`.
`make dev-desktop-v2` forces the local backend; `make dev-desktop-v2-server` uses the
`desktop/.env` URL (or `VITE_API_URL=https://… make dev-desktop-v2-server`).

`IS_DEV=true` switches to `twozero-dev.db` / `blobs-dev`, as in v1. Data lives in the app
data dir for `com.twozero.desktop.v2` (separate from v1's Electron userData).

## Checks

```bash
npm run typecheck           # svelte-check, 0 errors / 0 warnings
npm test                    # vitest: query cache, connection polling, save queue, …
npm run test:rust           # cargo test: SQLite, blob cache, deep links, PDF, headless
npm run test:e2e            # builds the debug app, then Playwright (see below)
```

From the repo root: `npm run check:v2` (first three) and `npm run test:e2e:v2`.

## How it fits together

| v1 (Electron) | v2 (Tauri) |
| --- | --- |
| `src/main/db.ts` better-sqlite3 over IPC | `src-tauri/src/db.rs` rusqlite, `db_*` commands |
| `src/main/blobs.ts` + `twozero-blob://` | `src-tauri/src/blobs.rs`, same scheme, raw-byte IPC |
| `src/main/pdf.ts` `printToPDF` | `src-tauri/src/pdf.rs`: hidden webview → AppKit print-to-file (A4) |
| `src/main/deepLink.ts`, single-instance lock | `src-tauri/src/deep_link.rs` + deep-link / single-instance plugins |
| `src/main/headless.ts` | `src-tauri/src/headless.rs` (`TWOZERO_HEADLESS`) |
| preload bridge (`window.sync`, …) | `src/lib/platform.ts` (typed `invoke`) |
| React + TanStack Query | Svelte 5 runes + `src/lib/query.svelte.ts` |

The framework-free code is reused, never forked: the shared engines in `shared/`
(sync, repo, knowledge index, workspace, CodeMirror extensions) and the plain-TypeScript
editor/attachment modules of v1 (`@v1/…` → `desktop/src/renderer/src`). `vite.config.ts`
pins every package those files import to this app's `node_modules`, resolves the bare
`@notes-engine` barrel to the React-free `src/lib/notesEngine.ts`, and stubs React for
strata-editor's unused wrapper. Dependency versions shared with v1 are pinned exactly.

## Tests

- `e2e/harness.ts` — Playwright's WebKit (Tauri's macOS engine) loads the built
  frontend; `window.__TWOZERO_BRIDGE__` stands in for Rust with the same contract
  (node:sqlite, blob dir, recorded opens/menus/clipboard). PDF export shells out to
  the real binary's `--print-pdf`.
- `e2e/tauri-binary.spec.ts` — runs the real app with `--self-test`: SQLite, blob IPC
  and the blob scheme checked inside WKWebView.
- The v1 specs are ported one-for-one under `e2e/` (same file names).

## Differences from v1

- Look: terminal-dark (one green accent, lowercase chrome). Views are tabs in the title
  bar instead of a sidebar/ribbon; the explorer, tabs, split pane, menus and dialogs
  keep v1's names, shortcuts and behaviour.
- The note "light theme" switch recolours the editor; the chrome stays dark.
- macOS only honours `twozero://` for a bundled build (`npm run build`), as with v1's
  packaged app. PDF export is implemented for macOS (v1's only packaged target); other
  platforms report "PDF export is unavailable".
