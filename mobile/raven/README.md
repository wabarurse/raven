# raven mobile — Svelte + Capacitor

The iOS app (WAB-243): the Svelte UI from `shared/ui` — the same components the desktop
renders — in a Capacitor shell, with phone layouts in `src/screens`. It keeps to the core:
write and read notes, find a note, handwritten notes, sync. It replaces the Expo/React Native
app and ships under the same bundle id
(`com.wabarurse.twozero2`), reading the same on-device databases and files, so an update
keeps unsynced notes and handwritten pages.

## Run it

```bash
cd mobile/raven
npm install                 # once per checkout
npm run ios                 # vite build → cap sync → build + run on a simulator/device (asks for a target)
npm run open                # the Xcode project (ios/App/App.xcodeproj; Swift Package Manager; target + scheme `raven`)
```

From the repo root, `make dev-mobile` builds against the local stack
(`VITE_IS_DEV=true`, `VITE_API_URL=http://<LAN IP>:8080`). Without `VITE_API_URL` a build talks
to `http://localhost:8080` under `VITE_IS_DEV=true` (the simulator; a phone's localhost is not the
Mac, hence the LAN IP) and to production otherwise — the same rule as the desktop
(`shared/ui/src/lib/apiUrl.ts`). Both are baked in by `vite build` (see `.env.example`).

## Checks

```bash
npm run typecheck           # svelte-check, 0 errors / 0 warnings
npm test                    # vitest: the local-first handwritten store + sync on node:sqlite
npm run test:e2e            # build, then Playwright WebKit at 390×844 over e2e/harness.ts
npm run test:ios            # build + cap sync + simulator build, then the app's native self-test
```

## How it fits together

| Piece | Where |
| --- | --- |
| Screens (Notes, note, file, Handwritten, notebook) | `src/screens`, built from `shared/ui` components |
| Platform bridge (SQLite, blobs, PDF, share, links) | `src/lib/capacitorBridge.ts` → `ios/App/App/Native/TwozeroNativePlugin.swift` |
| Handwritten notes store + sync (local-first) | `src/hnotes` (`hnotes.db`, `Documents/hnotes/…`) |
| PencilKit canvas | `ios/App/App/Hnote/` (the Expo module's views) via `Native/HnoteCanvasPlugin.swift` |
| App icon | `desktop/src-tauri/icons/icon.icon` (the desktop app's Icon Composer file), referenced by the Xcode project |

The PencilKit view is native, so it can't live in the DOM: `HnoteScreen.svelte` measures a
placeholder and the plugin lays the view over the webview there, hiding it while a web sheet
is open. `--raven-self-test` (a launch argument, used by `scripts/ios.mjs`) makes the real app
check SQLite, the blob store and its webview URLs, paginated PDF export and the canvas, then
write `Documents/self-test.json`.
