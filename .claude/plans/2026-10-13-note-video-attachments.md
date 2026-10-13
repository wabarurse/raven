---
id: feature/note-video-attachments
date: 2026-10-13
status: implemented
builds_on: [obsidian-attachments-delivery, WAB-238, WAB-243]
---

# Video attachments in notes

Desktop (Electron and Tauri) and mobile now accept videos through the existing
attachment pickers and paste/drop path. Inline native playback controls,
aspect-preserving `|width` resizing, expanded previews, attachment reuse,
rename and original sharing all reuse the image attachment infrastructure.
SQLite, blob caching, upload scheduling and stable file URLs are unchanged.

`attachmentTypes.ts` owns MIME inference and picker/catalog classification.
`fileUpload.ts` removes the duplicated React/Svelte byte readers and validates
videos against the sync endpoint's existing 64 MiB limit before persistence.
A web File above that limit is rejected before reading its bytes. Import errors
show the reason; unsupported codecs offer the original for saving.

Video embeds use `![label|width](stable-url "video")`. Stored MIME metadata wins
over display filenames; the title marker preserves video type before metadata
arrives and in public pages/PDF exports. The existing shared image preview
loads and reference-counts the same object URL for inline and expanded players.
Closing or destroying a player pauses it and releases its source. Video controls
retain their mouse/touch/keyboard behavior instead of receiving image zoom/pan.

Public notes render `<video controls playsinline>`; the file content endpoint
now supports byte ranges for playback and seeking. Note PDF exports link to the
original video. Playback depends on codecs supported by the device/browser;
there is no transcoding or streaming-storage redesign in this change.

The v2 Vitest config reuses the dev server's filesystem allowlist so PDF.js's
raw worker import resolves through worktree-linked dependencies.

## Verification

The synthetic `tests/fixtures/video.mp4` is a two-second H.264 gradient clip.
All three app specs decode it, play, seek, expand and close. Desktop specs
resize, reload offline and reuse it; Tauri also renames it without an extension;
mobile uses its media picker, reading view, attachment screen and share bridge.
Unit coverage includes paste/drop, MIME fallbacks, stable references, resizing,
offline bytes after rename, oversized import rejection and PDF export links.
Backend tests cover video share markup and HTTP range responses.

The mobile E2E width assertion was deliberately changed from 320 to 321; it
failed on the actual decoded 320-pixel fixture, then was restored.
The iOS simulator build and native self-test passed in an isolated temporary
simulator. This does not claim physical iPhone picker or codec validation.

Validation results:
- TypeScript/Svelte checks: zero errors or warnings in all three apps.
- Root Vitest: 41 files / 460 tests; Tauri/shared UI: 8 files / 40 tests;
  mobile: 2 files / 13 tests; Rust: 27 tests passed.
- Full Tauri E2E: 90 passed, zero skips. The video expand button stays in
  the caption, clear of WebKit's native controls.
- Full Electron E2E: 80 passed, one pre-existing failure in the data-URL
  Copy Image test (ResizeObserver loop console errors). A clean archive of
  main at `29f52bf` reproduces the same failure (3 other image tests passed).
  Final image/PDF attachment and video specs both pass.
- Full mobile E2E: 18 passed, zero skips.
- Go vet and all Go tests passed, including new range and public video cases.
- Native iOS build and simulator self-test passed; the temporary simulator was
  deleted afterward. Generated Xcode package paths/build-info were not retained.
