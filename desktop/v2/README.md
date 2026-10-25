# TwoZero desktop v2 — Svelte + Tauri

A rewrite of the Electron/React desktop app (`desktop/`) with the same features:
Svelte 5 in the webview, Rust (Tauri 2) in place of the Electron main process, and
v1's Obsidian-like look, drawn with v1's own stylesheets (`global.css` Tailwind tokens,
`workspace.css`, `notes.css`, `attachments.css`) and class names.

## Run it

```bash
cd desktop/v2
npm install                 # once (a worktree can use `make link-deps` instead)
npm run tauri:dev           # dev window (real server); or from the repo root: make dev-desktop-v2
npm run build               # release .app/.dmg in src-tauri/target/release/bundle (needs Xcode 26+ for the icon, like v1)
```

**Which server.** First match wins: Settings → Server (per device, applied on restart);
`VITE_API_URL` baked in at build time from `desktop/.env` (the same file v1 uses — a git
worktree without one falls back to the main checkout's) or the environment; else
`http://localhost:8080`. `make dev-desktop-v2` runs against that server;
`make dev-desktop-v2-local` forces the local stack with `IS_DEV=true`. A packaged build
(`npm run build`) keeps the URL that was set when it was built.

`IS_DEV=true` switches to `twozero-dev.db` / `blobs-dev`, as in v1. Data lives in the app
data dir for `com.twozero.desktop.v2` (separate from v1's Electron userData).

**Icon.** The macOS icon is the Icon Composer file `src-tauri/icons/icon.icon` (the iOS app's Xcode project references the same file), compiled by
`scripts/mac-icon.mjs` (Tauri's beforeBundleCommand, `xcrun actool`) into `Assets.car` +
`CFBundleIconName` (`src-tauri/Info.plist`); `src-tauri/icons/icon.icns` is actool's fallback
rendering of the same file, and the PNG/ICO sizes are rendered from it.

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
| preload bridge (`window.sync`, …) | `src/lib/tauriBridge.ts` (typed `invoke`), implementing the shared `Bridge` |
| React + TanStack Query | Svelte 5 runes + `shared/ui/src/lib/query.svelte.ts` |

The screens, components and data layer live in `shared/ui` (WAB-243), shared with the
Capacitor mobile app; this package holds the desktop shell (`src/App.svelte`, `src/main.ts`)
and the Tauri bridge. The framework-free code is reused, never forked: the shared engines in `shared/`
(sync, repo, knowledge index, workspace, CodeMirror extensions) and the plain-TypeScript
editor/attachment modules in `shared/ui/src/lib/{editor,attachments}`. `vite.config.ts`
pins every package those files import to this app's `node_modules`, resolves the bare
`@notes-engine` barrel to the React-free `src/lib/notesEngine.ts`, and stubs React for
strata-editor's unused wrapper (those rules are `shared/ui/vite.ts`, used by both apps).
Dependency versions shared with v1 are pinned exactly.

## Tests

- `e2e/harness.ts` — Playwright's WebKit (Tauri's macOS engine) loads the built
  frontend; `window.__TWOZERO_BRIDGE__` stands in for Rust with the same contract
  (node:sqlite, blob dir, recorded opens/menus/clipboard). PDF export shells out to
  the real binary's `--print-pdf`.
- `e2e/tauri-binary.spec.ts` — runs the real app with `--self-test`: SQLite, blob IPC
  and the blob scheme checked inside WKWebView.
- The v1 specs are ported one-for-one under `e2e/` (same file names).

## Differences from v1

- Look: the same as v1 (ribbon beside Notes/Graph, collapsible sidebar elsewhere). Window
  dragging uses Tauri's `data-tauri-drag-region` where v1 used `-webkit-app-region`.
- macOS only honours `twozero://` for a bundled build (`npm run build`), as with v1's
  packaged app. PDF export is implemented for macOS (v1's only packaged target); other
  platforms report "PDF export is unavailable".
