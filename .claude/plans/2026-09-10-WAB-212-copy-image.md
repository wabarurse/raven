---
id: WAB-212
date: 2026-09-10
primitives: [embed-lightbox, electron-native-clipboard]
builds_on: [WAB-192, WAB-178]
gotchas:
  - "Playwright cannot select native Electron menu items through page locators. Capture Menu.prototype.popup in the test and invoke the real menu item's click handler; leave hit testing and clipboard writes real."
  - "After + New, the previous CodeMirror view can briefly remain visible. Wait for an empty document before injecting fixture markdown."
---

# WAB-212 — copy image

Linear: https://linear.app/wabarurse/issue/WAB-212/copy-image
Branch: `feature/WAB-212-a`

## Context

The supplied authoritative ticket asks to copy an image inside a note. Desktop rendered images
and opened previews, but had no image context menu.

## Approach

- `desktop/src/main/imageContextMenu.ts` installs a native **Copy Image** context-menu action.
  Electron supplies the clicked image coordinates and `hasImageContents`; unloaded images have
  the action disabled, and non-image contexts are left alone. The action calls
  `webContents.copyImageAt`, copying decoded pixels without fetching a URL, exposing new IPC,
  changing selection, or editing note content. It guards against a closed web contents.
- `desktop/src/main/index.ts` installs the handler on each new main window. It works for both
  the note embed and its enlarged preview, including images served by `twozero-blob://` offline.
- `desktop/src/main/imageContextMenu.test.ts` covers the native handler and disabled/non-image/
  closed-window cases. `desktop/e2e/note-images.spec.ts` adds two built-app clipboard cases.

No dependencies, schemas, renderer/shared/mobile code, compose files, or package scripts changed.

## Outcome

- `make link-deps`; `npm run typecheck`: zero errors.
- `npm test`: 16 files / 147 tests passed, no unhandled errors. The new suite was observed failing
  before implementation because the handler module did not exist.
- `npm run build`: passed; produced the local unsigned macOS package.
- `npm run test:e2e`: 17 passed, zero skipped. In headless Electron with isolated SQLite/blob
  storage, opened Notes, clicked + New, inserted a 120px-wide image, right-clicked it, invoked
  Copy Image, opened its preview, and repeated. Both data-URI and cached-image cases produced
  the original 400×300 image and expected pixel color on the OS clipboard. Editor text and
  persisted SQLite content stayed unchanged. No unexpected renderer errors; inspected the
  screenshot showing the cached image still rendered in Notes after copying.
- The new e2e failed on the missing Copy Image menu before implementation. After implementation,
  inverted the unchanged-document assertion, observed failure, and restored it before the full run.
- `(cd backend && go vet ./... && go test ./...)`: passed.
- Built and ran all three compose projects independently with unique `wab212a-{local,base,dev}`
  project names and ephemeral ports. `up -d --wait` passed for each; both backend `/health`
  endpoints returned `{"data":{"status":"ok"}}`. Inspected API/worker logs; dev Postgres accepted
  connections and MinIO reported ready. Removed all three projects and their volumes afterward.
- `git diff --check` passed; AGENTS.md remains a mode-120000 symlink. No `.env` was created.

Native menu presentation is intercepted in e2e to keep the user's screen undisturbed; the real
menu item and Electron clipboard implementation execute. Manual native-menu selection, pasting
into third-party applications, Windows/Linux runtime, and mobile were not verified. Docker checks
use local defaults and do not cover production secrets, Dokploy networking, or external integrations.
The existing database-gated Go migration tests still require TEST_DATABASE_URL to exercise their
optional path. Linear writeback was not performed: no connection was verified for the supplied
issue UUID and project. The supplied snapshot was used without re-fetching ticket context.
