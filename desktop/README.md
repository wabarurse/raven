# raven desktop — Svelte + Tauri

Svelte 5 in the webview, Rust (Tauri 2) for the native half. The screens, components and
data layer are `shared/ui` (shared with the iOS app); this package is the desktop shell
(`src/App.svelte`, `src/main.ts`, `src/app.css`), the Tauri bridge (`src/lib/tauriBridge.ts`)
and the Rust side (`src-tauri/src`).

## Run it

```bash
cd desktop
npm install                 # once (a worktree can use `make link-deps` instead)
npm run tauri:dev           # dev window (real server); or from the repo root: make dev-desktop-server
npm run build               # release .app/.dmg in src-tauri/target/release/bundle (needs Xcode 26+ for the icon)
```

**Which server.** First match wins: Settings → Server (per device, applied on restart); the
URL baked in at build time. A build resolves that URL (`shared/ui/src/lib/apiUrl.ts`, shared
with mobile) as `VITE_API_URL` from the environment or `desktop/.env` (optional, see
`.env.example`; a git worktree without one falls back to the main checkout's) → `http://localhost:8080`
when `IS_DEV=true` → **production** (`https://twozero-api.wq0x2e82a.com`). A release build that
resolves to a loopback address prints a loud warning: an installed app pointed at localhost
never syncs (that happened once — the old default was localhost). `make dev-desktop-server`
runs against the resolved server; `make dev-desktop` forces the local stack with `IS_DEV=true`.
A packaged build (`npm run build`) keeps the URL that was set when it was built.

`raven --self-test` keeps the build's server for its two reachability checks; the e2e suite pins
it to a loopback fake with `RAVEN_TEST_API_URL` so tests never touch production.

`IS_DEV=true` switches to `twozero-dev.db` / `blobs-dev`. Data lives in the app data dir for
`com.twozero.desktop.v2` (the Tauri identifier; keep it, it is where users' data already is).

**Icon.** The macOS icon is the Icon Composer file `src-tauri/icons/icon.icon` (the iOS app's
Xcode project references the same file), compiled by `scripts/mac-icon.mjs` (Tauri's
beforeBundleCommand, `xcrun actool`) into `Assets.car` + `CFBundleIconName`
(`src-tauri/Info.plist`); `src-tauri/icons/icon.icns` is actool's fallback rendering of the same
file, and the PNG/ICO sizes are rendered from it.

## Checks

```bash
npm run typecheck           # svelte-check over src/ + shared/ui, 0 errors / 0 warnings
npm test                    # vitest: src/, shared/ui, shared/notesEngine, shared/graph
npm run test:rust           # cargo test: SQLite, blob cache, deep links, PDF, headless
npm run test:e2e            # builds the debug app, then Playwright (see below)
```

From the repo root: `npm run check` (first three) and `npm run test:e2e`.

## How it fits together

| Piece | Where |
| --- | --- |
| On-device SQLite mirror | `src-tauri/src/db.rs` (rusqlite, `db_*` commands) |
| Blob cache + `twozero-blob://` | `src-tauri/src/blobs.rs` (raw-byte IPC) |
| PDF export | `src-tauri/src/pdf.rs`: hidden webview → AppKit print-to-file (A4) |
| "Save original" | `src-tauri/src/files.rs` |
| `twozero://` deep links | `src-tauri/src/deep_link.rs` + deep-link / single-instance plugins |
| ✦ Refine (Anthropic key + call) | `src-tauri/src/refine.rs`, prompts in `src/lib/claudeRefine.ts` |
| Headless runs | `src-tauri/src/headless.rs` (`RAVEN_HEADLESS`) |
| Bridge to all of the above | `src/lib/tauriBridge.ts` (typed `invoke`), implementing the shared `Bridge` |
| State | Svelte 5 runes + `shared/ui/src/lib/query.svelte.ts` |

The framework-free code is reused, never forked: the shared engines in `shared/` (sync, repo,
knowledge index, workspace, CodeMirror extensions) and the editor/attachment modules in
`shared/ui/src/lib/{editor,attachments}`. `vite.config.ts` pins every package those files import
to this app's `node_modules` and stubs React for strata-editor's unused wrapper (those rules are
`shared/ui/vite.ts`, used by both apps).

## Tests

- `e2e/harness.ts` — Playwright's WebKit (Tauri's macOS engine) loads the built
  frontend; `window.__RAVEN_BRIDGE__` stands in for Rust with the same contract
  (node:sqlite, blob dir, recorded opens/menus/clipboard). PDF export shells out to
  the real binary's `--print-pdf`.
- `e2e/tauri-binary.spec.ts` — runs the real app with `--self-test`: SQLite, blob IPC
  and the blob scheme checked inside WKWebView.
- Behaviour shared with the phone is driven from `tests/` (e.g. `tableNavigation.ts`).

## Platform notes

- Window dragging uses Tauri's `data-tauri-drag-region`.
- macOS only honours `twozero://` for a bundled build (`npm run build`). PDF export is
  implemented for macOS; other platforms report "PDF export is unavailable".
