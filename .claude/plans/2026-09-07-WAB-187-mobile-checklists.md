---
id: WAB-187
date: 2026-09-07
primitives: [mobile-notes-editor, gfm-task-lists, live-markdown-preview]
builds_on: [WAB-122, local-first-notes-sync]
gotchas:
  - "react-native-markdown-display does not include a GFM task-list plugin; keep persisted note content as ordinary - [ ] Markdown and adapt only the render input."
  - "The mobile app has no agent-runnable UI driver; pure editor transforms, mobile typecheck, and an iOS Expo export are the available automated proof."
---

# WAB-187 — check lists in mobile app

Linear: https://linear.app/wabarurse/issue/WAB-187/check-lists-in-mobile-app
Branch: `feature/WAB-187-b`

## Context

Mobile notes had mutually exclusive View and Edit modes. Users had to tap Edit to expose a raw
Markdown `TextInput`, then Done to see formatted output. Task markers written on desktop displayed
as inert Unicode glyphs on mobile, and mobile had no way to create them from the toolbar.

## Acceptance criteria

1. The mobile note editor has no Edit/Done mode switch and is immediately editable.
2. Formatted Markdown updates while content changes, without waiting for an explicit action.
3. A visible Checklist action creates `- [ ] ` tasks at the cursor or across selected lines.
4. Existing bullets, ordered-list prefixes, indentation, and existing task markers are preserved.
5. Rendered task boxes are accessible and tappable; tapping updates and autosaves the GFM marker.
6. Existing photo/file insertion and local-first note autosave behavior keep working.

## Plan

1. Extract platform-neutral checklist insertion, render adaptation, and task-toggle helpers with
   focused Vitest coverage.
2. Replace the mobile editor mode switch with an always-active source editor and live formatted
   pane, then wire the Checklist action and interactive renderer rules.
3. Flush pending autosaves when leaving a note now that Done no longer performs that flush.
4. Run the complete repo checks, mobile bundle/type checks, and every standalone compose stack.
5. Commit, push, and log the outcome to Linear; leave PR creation to the candidate runner.

## Outcome

- Mobile notes now open directly into an always-active multiline editor. A formatted pane renders
  from the same state on each keystroke; the old Edit/Done mode and empty-state gate are gone.
- Added a Checklist toolbar action that converts the current line or every selected line to GFM
  tasks. Existing tasks are idempotent, while bullet/ordered prefixes and indentation stay intact.
- Preview task markers render as accessible, tappable checkboxes without changing persisted
  Markdown. Taps update the original `[ ]` / `[x]` marker and follow the same debounced local-first
  autosave path as typing. Pending changes also flush when the note unmounts, replacing Done's
  previous flush behavior.
- Added eight Vitest cases for insertion/selection mapping, multi-line and list behavior, private
  render-link validation, and checked-state toggling.
- Green: targeted mobile ESLint; mobile TypeScript; iOS Expo/Metro export; root typecheck; Vitest
  (8 files / 74 tests); Playwright (7/7); Go vet/tests; standalone local backend compose;
  standalone base backend compose; and dev compose. Both backend stacks returned `/health` OK;
  the dev stack passed a real `SELECT 1` and MinIO live probe. All stacks were torn down with their
  volumes.
- Not proven on a physical iOS device because the repository has no headless mobile UI proxy. The
  successful iOS export emitted the pre-existing Tamagui static-extraction warnings and still
  produced the Hermes bundle.
