---
id: WAB-243
date: 2026-09-19
primitives: [capacitor-8, svelte-5-runes, capacitor-local-plugins, wkwebview-print, pencilkit-overlay, playwright-webkit, node-sqlite]
builds_on: [WAB-238, WAB-35, WAB-6, WAB-233, WAB-236, WAB-237]
gotchas:
  - "The v2 app only existed on `feat/v2` (draft PR #49); this branch fast-forwards onto it, so the Capacitor PR contains v2's commits until #49 merges."
  - "Svelte files outside an app (shared/ui) resolve `svelte/internal/client` from their own location: `resolve.dedupe: ['svelte']` in both apps' Vite configs, not an alias (deep subpath exports). tsconfig `paths` pin `svelte`, `@lucide/svelte`, `force-graph`, `vitest` to the app's node_modules."
  - "svelte-check run from an app DOES report errors in included files outside its folder (verified by planting an error in shared/ui)."
  - "Capacitor 8 only auto-registers plugins shipped as packages: app-local plugins are registered in `MainViewController.capacitorDidLoad` (and Main.storyboard/SceneDelegate must use that subclass)."
  - "The Capacitor bridge can't carry Svelte `$state` proxies — JSON-copy props before `HnoteCanvas.update`."
  - "A native view can't live in the DOM: the PencilKit Ground view is laid over the webview at the placeholder's getBoundingClientRect (+ webview frame − scroll offset) and hidden while web sheets/dialogs cover it."
  - "ExpoModulesCore coupling was only ExpoView/AppContext/EventDispatcher/Promise/Record: `ExpoCompat.swift` + plain JSON-built record structs keep 3.4k lines of PencilKit Swift unchanged (plus UIKit's required init(coder:) and a memberwise image-record init)."
  - "UIPrintPageRenderer ignores CSS @page: exportNotePdf's `24mm 18mm` margins are set as printableRect on A4."
  - "The shared attachment viewer is a fixed overlay on <body>; on the file screen it is offset below the header via a CSS var, updated in rAF — updating it inside the ResizeObserver callback tripped the PDF reader's own observer ('ResizeObserver loop completed…')."
  - "e2e stub API: never run a spec's one-shot handler for CORS preflights (OPTIONS) — the preflight consumed the reply meant for GET /api/sync/pull."
  - "Desktop WebKit can't construct Touch objects; synthesize touch events as plain Events with a `touches` property."
  - "The v1 WAB-237 graph spec drove the RN WebView graph bundle; it now bundles the same React ForceGraph core itself with esbuild (e2e/fixtures/graphCore.tsx). Driving v1's real Graph screen instead shows two unlinked pairs drifting ~50–80px off-canvas after the first fit — existing v1 behaviour, never covered, left alone."
---

# WAB-243 — Capacitor

Linear: https://linear.app/wabarurse/issue/WAB-243/capacitor
Branch: `Feat/capacitor`

## Context
"Since we have a new v2 web using Svelte and Tauri, refactor the mobile code to use Capacitor so
that we can reuse the web components. Refactor the web components into the shared folder. Ensure
identical functionality." Follow-up from the user: the iOS build uses the desktop app's icon.

## Approach
- **shared/ui** (`@ui`): desktop v2's components, features (notes, graph, hnotes, settings) and lib
  moved with `git mv`. `lib/platform.ts` is now just the `Bridge` contract + `initBridge(native)`;
  desktop keeps `src/lib/tauriBridge.ts`, `App.svelte`, `main.ts`, `selfTest.ts`. `shared/ui/vite.ts`
  holds the alias/pin list both apps use. Mobile hooks added without changing desktop behaviour:
  `app.navigator`, `configureHnoteSource`, `NotesList layout="full"` (+ folder filter),
  `NoteEditor` `onEditingChange`/`onQuickSwitch`, `saveFile(bytes, name, mime)`.
- **mobile/** (Expo app removed): Svelte + Vite + Capacitor 8 (SPM). Screens in `src/screens`
  (Notes tab = shared NotesList; note screen = shared NoteEditor + formatting bar + bottom nav +
  sheets with shared QuickSwitcher/AttachmentCatalog/LinkPicker/NotesList drawer; file screen =
  shared viewer; Graph tab = shared GraphScreen; Handwritten tab + notebook + page manager).
  `src/hnotes` = async port of the Expo local-first hnote repo/hydrate/push/scheduler.
- **Native** (`ios/App/App`): `TwozeroNative` (SQLite in Documents/SQLite like expo-sqlite,
  Documents/ blob store, URLSession up/download, A4 PDF via offscreen WKWebView + share sheet,
  share, clipboard, open URL, self-test report) and `HnoteCanvas` (Ground view overlay, events,
  rasterizePdf / exportPagesToPdf). Same bundle id and data paths as the Expo app. Icon:
  `desktop/build/icon.icon` referenced in the Xcode project (`ASSETCATALOG_COMPILER_APPICON_NAME=icon`).
- Removed RN-only code: `mobileEntry.tsx`, `mobileBridge.ts`, `editorBridge.ts`,
  `scripts/build-mobile-web.mjs`, `shared/graph` WebView bundle/native wrapper, the RN/Expo parts of
  `shared/hnoteEngine` (Swift moved to mobile). v1 specs that drove the WebView bundles were ported
  to the mobile suite (toolbar commands, heading picker, offline PDF reader/share/page links).

## Outcome
- Root: typecheck 0 errors · vitest 31 files / 415 tests (was 34/433: the removed RN-only
  `notesEngineUtils`/graph-route tests and the hnote title test, which moved to mobile) · v1
  Electron e2e 39/39 · go vet clean, go test green.
- desktop v2: svelte-check 0/0 · vitest 5 files / 24 · cargo 22 · Playwright WebKit 46/46.
- mobile: svelte-check 0/0 · vitest 8 (store + sync on node:sqlite) · Playwright WebKit 14/14
  (notes, formatting bar, bottom nav, sheets, attachments + file screen, heading links,
  handwritten notebook + page manager + sync/hydrate, spotlight, graph tab, notes sync, retry
  pill; an inverted assertion fails as expected) · `npm run test:ios`: simulator build with the
  desktop icon compiled (`CFBundleIconName=icon`, Assets.car) and all 9 native self-test checks
  passing on iPhone 17 Pro (SQLite, batch + integer binding, blobs + webview file URLs, 5-page A4
  PDF, hnote migrations + rollback, PencilKit mount/export/save/compose, prod /health).
- Not verified: a physical device, Apple Pencil input and the share sheet UI (simulator/harness
  only); upgrading an existing Expo install in place (same bundle id and paths by design).

## Follow-up (same day): iPhone review → core features only
Walking the installed build over iPhone Mirroring produced a cut/bug/polish list. Done:
- Cut: Graph tab, floating spotlight, note tabs + back/forward bar, outline & links sheet,
  source mode, light theme, "All features", "Sync now", "Related items", "Reuse attachment",
  folder filter / new folder / collapse-all on the phone, the Handwritten "Sync" button and the
  notebook "Link…". Note actions = Find, Attach (photo/file), Bookmark, Export PDF, Delete.
- Handwritten notes now push by themselves (5 s after the last write, and on foreground when
  anything is pending); the list footer shows Synced / Waiting / Syncing / Retry like notes.
- Explicit back buttons replace the edge swipe (it selected text); the note header drops the
  duplicate title; no fold gutter on the phone (`folding={false}`; the chevron sat on the wrong
  line); formatting bar = undo, redo, heading, bold, checklist, attach (+ dismiss) and fits 390px.
- One visual language and one accent (violet) for both lists; workspace variables defined on
  `:root` so overlays on <body> aren't see-through (the review's transparent spotlight);
  long-press opens row actions (the "…" stays in the DOM, invisible); search input padding;
  tab bar contrast; sheet grab handles; notebook toolbar = icon tools + undo/redo + "⋯" on one
  row, colours/widths/page counter on the next; the retry pill only on pushed screens.
- Gotcha: after a long-press, swallow only a click on that same row within 400 ms and never one
  inside its menu — iOS usually sends no click after a long-press, so a sticky flag ate the next tap.
- B6 (notebook opening on Eraser) did not reproduce: a new notebook starts on Pen in the harness
  and the canvas receives tool=pen; the tools are now unambiguous icons. Needs a device check.
- B2 (outline listing a heading that isn't in the note) went with the outline sheet; not root-caused.
- Checks: mobile svelte-check 0/0 · vitest 8 · Playwright 12/12 · `test:ios` 9/9 · desktop v2
  svelte-check 0/0, vitest 24, cargo 22, Playwright 46/46.
