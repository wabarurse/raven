---
id: WAB-198
date: 2026-09-09
primitives: [embed-lightbox, wheel-zoom-normalisation]
builds_on: [WAB-192]
gotchas:
  - "A physical mouse scroll is not one `wheel` event: Chromium smooth scrolling and trackpads deliver a burst, so a per-event fixed step multiplies up fast. Zoom must be proportional to `deltaY`, never `sign(deltaY) * STEP`."
  - "`deltaMode` differs by browser: Chromium/Electron report pixels (one notch ≈ 100), Firefox lines (≈3 per notch). Normalise before scaling or the same code is 40× more sensitive in one of them."
  - "Playwright `page.mouse.wheel(0, -100)` in Chromium is exactly one `wheel` event with `deltaY: -100, deltaMode: 0` — the e2e expectation is the same `1.1052` the jsdom test sees."
  - "This grading checkout was the main worktree with no node_modules, no Docker, no Go and `ELECTRON_SKIP_BINARY_DOWNLOAD=1`; `npm ci` in desktop/ and mobile/ fixes typecheck + vitest (the two mobile specs need `expo/tsconfig.base`), but Electron cannot launch (25 missing shared libraries, no X server, no root), so test:e2e is unprovable here."
---

# WAB-198 — image zoom is too strong

Linear: https://linear.app/wabarurse/issue/WAB-198/image-zoom-is-too-strong
Branch: `feature/WAB-198-a`

## Context

The WAB-192 lightbox (`shared/notesEngine/src/imageLightbox.ts`) handled `wheel` by applying the
toolbar's 25% step (`ZOOM_STEP = 1.25`) once per event, in the direction of `deltaY`. One physical
scroll arrives as many events, so one flick ran the scale from 25% to the 800% ceiling.

## Approach

- `wheelZoomFactor(e)` (exported, pure): normalises `deltaMode` (line → 40px, page → 800px) and
  returns `exp(-px * 0.001)`, i.e. ~10% per 100px notch, symmetric in both directions, `1` for a
  zero/NaN delta. The factor is clamped to `[1/ZOOM_STEP, ZOOM_STEP]` so a single event can never
  do more than one button press no matter how large its delta (trackpad flicks).
- The wheel listener now calls `zoomBy(wheelZoomFactor(e))`. Buttons, keyboard `+`/`-`/`0` and the
  double-click 2× toggle are unchanged, as are `MIN_SCALE` / `MAX_SCALE`.

## Tests

- `shared/notesEngine/src/imageLightbox.test.ts` (new, 7 tests): notch ≈ 1.105 and < 1.25,
  distance-proportional and symmetric, single huge delta capped at 1.25, line/page delta modes,
  and against the real overlay: one notch → `data-scale` 1.1052 with the event consumed, ten
  10px sub-events ≈ one notch, ten notches stays under 3.1×, and the 0.25–8 range still clamps.
- `fileEmbedPreviewExtension.test.ts` and `desktop/e2e/note-images.spec.ts`: expectations updated
  from 1.25 / 1.5625 to 1.1052 / 1.3815 (wheel notch, then the 25% button).

## Verification

typecheck 0 errors · vitest 13 files / 129 tests green · e2e, go and docker not runnable on this
machine (see gotchas); backend untouched.
