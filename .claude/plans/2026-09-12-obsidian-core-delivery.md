---
id: obsidian-core-delivery
date: 2026-09-12
status: implemented-device-acceptance-pending
scope: simplified-obsidian-notes-graph-ui-desktop-mobile-and-cloud-sync
baseline_commit: 1dac44fc74b3c61344c3e1423e223c985bd8fb49
builds_on: [obsidian-core-notes-parity, obsidian-core-visual-refinement]
---

# Simplified Obsidian experience in TwoZero

The agreed target is Obsidian's core notes, graph and everyday UI/UX on desktop and iPhone, with TwoZero's cloud sync and existing HNotes, todos, events, habits and other features retained. This is a simplified implementation: filesystem vault compatibility, plugins, Canvas, Bases, Publish, and Obsidian Sync protocol compatibility are excluded.

## Differences closed in this pass

| Area | Previous gap | Delivered behavior |
| --- | --- | --- |
| Inline title | Separate fixed title consumed space while the body scrolled | Title lives inside the shared editor's document scroller on both platforms, remains independent of Markdown, and preserves folder paths when renamed |
| Desktop panes | Explorer and inspector widths were fixed | Pointer and keyboard resize controls; persisted explorer/inspector widths; resizable split pane |
| Desktop navigation | Incomplete keyboard tab handling; no-result Enter did nothing | Ctrl+Tab / Ctrl+Shift+Tab, Cmd/Ctrl+W closes a note tab, Cmd/Ctrl+N creates a note, Cmd/Ctrl+backslash toggles files; Enter creates an unmatched quick-switcher result |
| Mobile files | Flat list and a folder chooser; leaving a note to browse | Expandable nested folder tree, persisted collapse state, new folder workflow, and a Files drawer while a note remains open |
| Mobile tabs | Tab-count button reopened the generic search list | Separate open-tabs panel with note previews, active state, per-tab close and new note |
| Mobile keyboard | Navigation and formatting both consumed keyboard space | Hide bottom navigation while the software keyboard is visible; header Done and note panels explicitly blur the WebView editor before dismissing the keyboard |
| Graph interaction | Dragging pinned nodes permanently | Release dragged nodes back into the force simulation; shared desktop/mobile renderer |
| Cloud visibility | Failures disappeared into logs; Notes' compact shell lacked status | Persistent sync indicator and manual retry; offline state says Saved locally · Retry sync; native note menu includes Sync now |
| Offline delivery | Delta pull used device edit clocks and could permanently skip late uploads | Server revision cursor independent of edit clocks; transactional cursor snapshot waits for pending writes; legacy servers receive full pulls |
| Conflicts | LWW could discard competing note text | A stale upload preserves the losing local text as a syncable conflict copy; a newer upload based on stale content preserves the displaced server text |
| Sync races | Pull could overwrite a write between its dirty check and SQLite batch | Atomic SQL dirty guards, defer cursor advancement while local edits are pending, serialize push before pull, retain edits made during upload |
| Attachments | A failed download was stranded behind an advanced cursor; missing local blobs could be acknowledged | Retry uncached files independently of new deltas; missing upload bytes keep metadata queued |

The previous formatting/reference/graph implementation remains: Live Preview, Source and Reading; Markdown shortcuts, tasks, lists, tables, math, callouts, footnotes, comments, cached media, note/heading/block links, embeds, rename-safe references, search, backlinks, outline, global/local graphs, filters/groups/display/force controls and saved graph views.

## Sync implementation and compatibility

Migration `0014_sync_revisions` adds a shared sequence and indexed revisions to notes/files. Insert defaults and update triggers allocate delivery revisions. Pull briefly takes SHARE locks on both tables, observes a committed watermark and reads the delta before releasing the transaction. This avoids treating allocation order as commit order. Edit clocks continue to decide LWW; the existing updated-at trigger behavior is unchanged.

SQLite schema v3 adds the last acknowledged edit clock for conflict detection. Push responses include authoritative note rows. Notes changed after the outgoing snapshot remain dirty. Conflict copies are ordinary notes with descriptive titles and sync to the other client. This preserves text but does not attempt character-level collaborative merging. File metadata still uses LWW.

New clients use `cursor` and tolerate old servers that omit it by requesting full hydration; old clients retain the timestamp `since` endpoint. Full correctness for offline delivery and both conflict orders requires deploying the new backend and updating both clients.

`npm run test:sync` drives the actual shared sync implementation against a local Go API, PostgreSQL and MinIO with two independent SQLite stores. Set `SYNC_TEST_API_URL` to a disposable loopback API. The runner refuses non-loopback targets and intentionally seeds only that throwaway backend. Do not run it against a server containing real notes. The normal built Electron suite forces a loopback API base in isolated headless profiles.

## Verification record

- Desktop and mobile TypeScript checks: clean.
- Vitest: 27 files, 196 tests passed, including sync write/acknowledgement races, pull races, failed-sync retry, missing-upload protection and nested folder navigation.
- Final built Electron suite: all 25 tests passed, zero skips. Covers inline title rename and scrolling, file resizing, keyboard tab switching/closing, quick-switcher creation, actual offline status/manual retry, and the generated mobile rename/keyboard-blur bridge. The tab test explicitly opens a distinct note so equal-score suggestion ordering cannot turn the close-tab assertion into closing the only tab.
- Intentionally inverted the new offline-pending assertion (1 to 2): failed with received 1; restored and reran successfully.
- Real Go API + PostgreSQL + MinIO with two SQLite clients: all six scenarios passed (late offline creation, reverse edit/rename, trash/restore, both conflict orders, attachment upload/download and cache retry).
- `go vet ./...` clean. `go test ./...` passed with `TEST_DATABASE_URL` set, including the database-gated migrations, notes, Google sync, and new revision/conflict integration tests.
- Backend local Compose: built and all five services healthy; `/health` returned `{"data":{"status":"ok"}}`. Dev Compose built, reached healthy state, and was torn down with its temporary volumes.
- iOS JavaScript export passed. Native SDK/runtime and CocoaPods were missing; installed iOS 26.5 and CocoaPods, then installed the locked pods. Podfile.lock changes are four generated podspec checksums plus CocoaPods 1.17.0; dependency versions remain unchanged. Native iOS 26.5 Release simulator build passed, including the existing PencilKit module. Installed and launched it in the task-specific TwoZero Core Audit simulator. The process stayed running during the startup check; launch logs contained no app crash. The physical iPhone arm64 Release build also passed with signing disabled. Its bundle uses the production API; the simulator bundle uses only the disposable loopback API. Signing and installation on the phone remain pending.
- Computer Use: reexamined desktop Obsidian in the existing synthetic audit vault before the Mac locked. The Mac lock now prevents fresh visual inspection of TwoZero and the simulator. The user was asked to unlock the Mac and Mirroring.
- Physical iPhone: Mirroring remains at the Mac login lock, and `devicectl` reports no paired devices. User was asked to unlock it. No password was accessed or entered. A simulator check cannot replace physical-device acceptance.

## Build artifacts and installation status

- Mac: `desktop/dist/mac-arm64/TwoZero.app`, final `npm run build` succeeded. `app.asar` SHA-256: `96fdad76cc71de17046fda6db491e4fa22d9e22f994610b8732a0ba11c37eb54`. Production API is embedded; neither temporary test API is embedded. This is an unsigned local package.
- Simulator: `/tmp/twozero-core-ios-sim/Build/Products/Release-iphonesimulator/TwoZero.app`; installed and launched on TwoZero Core Audit (iOS 26.5).
- Physical-device build: `/tmp/twozero-core-ios-device/Build/Products/Release-iphoneos/TwoZero.app`; unsigned, requires normal development signing and a connected device before installation.
- The installed `/Applications/TwoZero.app` is still the earlier visual-refinement build. It was left running to preserve its session while the Mac is locked. The physical iPhone app has not been replaced.
- Temporary Go/stub APIs were stopped, both disposable Compose projects and their volumes were removed, and the task simulator was shut down after verification.
- Dokploy is documented to deploy backend changes from `main`. This pass verifies the new server locally; production deployment is not independently certified by the local checks.

## Remaining acceptance

Replace the currently running Mac app with the rebuilt package after unlocking the Mac. Install the updated app on the physical iPhone when available; compare the new native files/tabs/keyboard layout against Obsidian mobile, exercise touch selection and graph gestures, and verify a real Mac-to-phone edit with the deployed backend. Do not describe source, an iOS export, or an isolated two-client sync test as an installed iPhone result.

Folders remain title paths rather than filesystem directories, including the intentional create-a-note-in-a-new-folder workflow. The inspector combines outline and references. TwoZero's feature ribbon remains. Search and properties support the practical subset already documented in the earlier plan. These are intentional simplifications, not pending plugin/ecosystem work.
