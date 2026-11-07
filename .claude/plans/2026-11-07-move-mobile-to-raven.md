---
id: chore-move-mobile-to-mobile-raven
date: 2026-11-07
status: implemented
builds_on: [feat-ravenh-app, feat-sync-auth-token]
---

# chore: move the Capacitor notes app to `mobile/raven/`

Owner (2026-11-07): "rename it to raven". The ravenh plan had pencilled in
`mobile/notes`; the chosen name is `raven`, matching the app's display name.
Layout after this change:

```
desktop/          Svelte + Tauri
mobile/raven/     Svelte + Capacitor notes app "raven"   (was mobile/)
mobile/hnotes/    SwiftUI handwritten-notes app "ravenh" (unchanged)
```

## What moved

`git mv` of everything under `mobile/` except `mobile/hnotes/` — history
follows (all renames, similarity 100 % except the files below). Not touched:
bundle id, display name, on-device `Documents/` layout, server URLs, the
Handwritten tab (separate decision), `desktop/`, anything inside
`mobile/hnotes/` other than comment paths.

## References fixed

| Where | Change |
| --- | --- |
| root `package.json` | `check:mobile`, `test:e2e:mobile`, `test:ios` → `npm --prefix mobile/raven` |
| `scripts/link-deps.mjs` | links `mobile/raven/node_modules`; falls back to the main checkout's old `mobile/node_modules` until it is moved |
| `Makefile` | `dev-mobile` / `dev` → `cd mobile/raven` |
| root `.gitignore` | `mobile/raven/node_modules` (the link is a symlink, so the app's own `node_modules` rule does not match it) |
| `mobile/raven/tsconfig.json`, `vite.config.ts`, `vitest.config.ts` | `../shared` → `../../shared` |
| `mobile/raven/e2e/video-attachments.spec.ts` | `../../../tests/fixtures/video.mp4` |
| `mobile/raven/ios/App/App.xcodeproj` | `icon.icon` reference gains one `../` (`../../../../../desktop/src-tauri/icons/icon.icon`) |
| `CapApp-SPM/Package.swift` | no change needed: `../../../node_modules/@capacitor/*` is relative to the package and `mobile/raven/node_modules` sits at the same depth; `cap sync` regenerates it |
| `mobile/raven/scripts/ios.mjs`, `e2e/harness.ts` | no change: paths are relative to their own file |
| CLAUDE.md (AGENTS.md symlink, mode 120000), README, `mobile/raven/README.md` | paths + the two-app layout table |
| comments | `shared/ui/src/lib/platform.ts`, `desktop/e2e/attachments.spec.ts`, `backend/internal/hnotes/sync_service.go`, ravenh Swift headers (`HnotePageView.swift` kept byte-identical in both apps), `mobile/raven/e2e/ref-shots.mts` |

Older plan files keep their historical `mobile/…` paths on purpose.

## After pulling (local checkout)

- `mobile/node_modules` is left behind as an untracked dir:
  `mv mobile/node_modules mobile/raven/node_modules` (or `cd mobile/raven && npm install`).
  Worktrees' `make link-deps` work either way (fallback above).
- Open Xcode from `mobile/raven/ios/App/App.xcodeproj`; a stale
  `mobile/ios/DerivedData` / `mobile/ios/App/App/public` is harmless, delete at will.
- `cd mobile/raven && npx cap sync ios` once (regenerates `CapApp-SPM/Package.swift`
  and copies `dist/`); `npm run test:ios` does it itself.

## Verification

See the PR description for the run log.
