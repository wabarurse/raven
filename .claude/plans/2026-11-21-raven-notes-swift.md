---
id: raven-notes-swift
date: 2026-11-21
status: P1 to P4 built and checked on the simulator (2026-11-22); not run on a device; draft PR #146, owner merges
builds_on: [feat-ravenh-app, api-token, move-mobile-to-raven]
---

# raven native: the notes app in SwiftUI

Owner (2026-11-21): "can you work on creating a swift app for the notes app as well." The Capacitor
notes app (`mobile/raven`) feels racy and glitchy; the handwriting app (`mobile/hnotes`, "ravenh") is
already native. This reverses "notes stays Svelte + Capacitor". The point is a clean, smooth feel.

## What is built

A new SwiftUI app in `mobile/notes/` (project `ravenNotes.xcodeproj`, scheme `ravenNotes`, iOS 17+,
iPhone + iPad, no third-party dependencies, no web view). It lives next to the Capacitor app and
ravenh; neither is touched. Its own container, its own `Documents/SQLite/twozero.db`; nothing
migrates, the server hydrates it on first launch.

- **Data and sync** are a Swift port of `shared/notesEngine` (`local/schema.ts`, `local/repo.ts`,
  `local/titles.ts`, `sync/push.ts`, `sync/pull.ts`, `sync/scheduler.ts`, `sync/statusStore.ts`,
  `apiFetch.ts`): same tables, same wire shapes, same conflict rules (local dirty rows win a pull,
  the server's canonical row wins a push and the losing text is kept as a "(conflict copy …)",
  flags cleared only if `updated_at` is unchanged, cursor held while anything is dirty). The bearer
  token is in the Keychain and goes on every API call, never to another origin.
- **Look** = the raven app: `mobile/raven/src/mobile.css` + `shared/ui/src/styles` tokens, type and
  lowercase chrome (the tokens, chrome and Lucide glyph files start as copies of ravenh's `UI/`).
  No press highlight, no racy motion: navigation is the system push, sheets only fade and slide.
- **Scope** = the phone notes app's core. No Handwritten tab, graph, spotlight, tabs, outline.

## Phases (one draft PR, pushed to as phases land; not merged by an agent)

| phase | what | what it proves |
| --- | --- | --- |
| P1 | project, store, sync client, notes list | the port is faithful: unit tests replay golden fixtures generated from the TypeScript engine (schema, titles, date groups, push/pull scenarios incl. races and conflict copies); list shows synced notes |
| P2 | note screen + native markdown editor | a note can be read and edited natively: live-styled markdown, reading toggle, formatting bar, title rename (rewrites wiki links like the engine), autosave queue |
| P3 | attachments (image, PDF), search, bookmarks, trash, settings sheet | feature parity with the phone app's core |
| P4 | polish, XCUITest suite on the simulator, root `npm run test:ravennotes` | the flows a user taps work end to end against a loopback fake API |

## Risks

- **The native markdown editor (largest).** CodeMirror + strata-editor give live preview for free;
  UIKit does not. Plan: one `UITextView` on TextKit, the markdown text stored unchanged, restyled
  per edited paragraph by a small line-based markdown styler (headings, bold/italic/strike/highlight,
  inline and fenced code, links, wiki links, quotes, lists, task boxes). Syntax marks are dimmed on
  the caret's line and hidden elsewhere, like live preview. Known gaps to decide later, not hidden:
  tables (shown as monospaced source in editing; rendered in reading view only if time allows),
  math, callouts, embeds of other notes, folding. IME/dictation, undo grouping and caret jumps while
  restyling are the classic failure modes: restyle only attributes, never replace text, and cover it
  with unit tests on the styler plus UI tests typing on the simulator.
- **Port drift.** `shared/notesEngine` stays the source of truth; the Swift port is checked against
  generated fixtures (`scripts/notes-swift-golden`, expectations in `mobile/notes/golden/expected`,
  plus the terminal app's existing `tui/golden/expected` for knowledge/date groups/titles/schema).
  A change in `shared/` that Swift has not followed fails `npm run test:ravennotes:golden`.
- **Duplication with ravenh.** SQLite wrapper, ApiClient, Keychain token, Theme/Chrome/Lucide are
  copied, not shared (two Xcode projects, no Swift package yet). A later ticket can extract a local
  package once both apps are stable.
- **Only the simulator.** Nothing here runs on a real iPhone/iPad by an agent: keyboard feel, scroll
  smoothness, Keychain on device, photo/file pickers and a real sync against production are the
  owner's to check.
- **No production in tests.** Unit tests use an in-process transport fake / URLProtocol; UI tests pin
  `RAVEN_TEST_API_URL` to loopback; the unit-test host never syncs. Debug builds default to
  `http://localhost:8080` unless a server is set; only Release defaults to production.
- **E2E encryption** (PRs #139–#141, unmerged) is not wired. The sync client keeps note content
  behind one encode/decode seam (`NoteWire`) so E4+ can add it without reshaping the store.

## State after P4 (2026-11-22, simulator only)

Checks: `npm run test:ravennotes` (unit 51, UI 15), `npm run test:ravennotes:golden` (sync +
attachments against the TypeScript engine), `npm run test:ravennotes:sync` (the app against the real
Go API on a throwaway stack: token, notes both ways, a picture through MinIO).

Next to the phone app (`mobile/raven`), still missing or different:

- Tables, math, callouts and embeds of other notes show as Markdown source.
- While editing, the caret's line shows its source (a task's `- [ ]`, a picture's embed).
- Find in note is the system find bar; its done button stays blue (window tint does not reach it).
- Photos from the picker have no file name: `photo.jpg` / `video.mov`.
- The exported PDF keeps a task's `[ ]` and a code block's fence lines as invisible text.
- No Handwritten tab (by decision).

Found on the way and fixed: a note was styled twice on opening; a video pulled from the server
could not be played, because the cache keeps pulled files as `original.bin` and the player goes by
the extension (`AppModel.namedFile`). The second was hidden by a UI test that only checked that the
player existed: look at the screenshot, or assert what the user sees.

Not checked by anything: a real iPhone or iPad, iPad layout, IME and dictation, the Files picker
(the simulator's cannot be driven), actual video playback (only that the player accepts the file),
the app's own upload of a file to the real API (done against the fake API only), Release build
against production.

## Open owner decisions (defaults in force)

1. Separate app next to the Capacitor one, working name "raven native", bundle id
   `com.twozero.raven.native`: default yes. (Name and bundle id are one build setting + Info.plist.)
2. No data migration from the Capacitor app (pull everything from the server): default yes.
3. Fully native editor, no WKWebView/CodeMirror: default yes.
4. Scope = phone core, no Handwritten tab: default yes.
5. List layout: flat rows with a date like the phone app today (date groups are ported and tested,
   one flag turns them on): default flat.
6. Debug builds talk to localhost, Release to production: default yes.
