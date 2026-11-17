---
id: fix-hnote-gestures-pencilkit-coordination
date: 2026-11-07
status: implemented
builds_on: [fix-ravenh-palm-pan-glitch, fix-hnote-one-finger-pan-back]
supersedes: [2026-11-07-palm-pan-glitch.md]
---

# hnotes canvas: coordinate pan/pinch with PencilKit's drawing gesture; gesture regression matrix

Report (ravenh, iPad + Apple Pencil, after #97/#98): "ok now i cant zoom + pan. can you check for
regressions before you merge a pr? you need to be smarter on how palm rejection works".

## Cause
#97's palm classifier (`HnoteTouchObserver`) guessed from the touch: a direct touch was a "palm" when
it read `majorRadius` ≥ 32pt (at landing or later), landed within 150 ms of a Pencil touch, or was
down during a stroke, and a palm refused the pan/pinch until it lifted. On the device a flat
fingertip, a spreading finger or the second finger of a pinch landing just after a Pencil lift
tripped it, so pinch-zoom and pan were refused. Guessing at the touch was the wrong model.

## Fix — PencilKit's own model (WWDC20 "What's new in PencilKit": `PKCanvasView` is a scroll view;
## with `.pencilOnly` fingers scroll, the Pencil draws, PencilKit arbitrates)
Shared canvas (`mobile/hnotes/ravenh/Canvas/*` = `mobile/raven/ios/App/App/Hnote/*`, byte-identical):
- **Removed**: `HnoteTouchObserver` and every radius / timing heuristic (`palmRadius`,
  `pencilLandingWindow`, `isPalmRadius`, taint bookkeeping, `shouldBlockMotion`, `motionBlocked`).
- **The failure requirement on PencilKit's drawing recognizer** — `HnoteCanvasScrollView`
  implements `gestureRecognizer(_:shouldRequireFailureOf:)` for the scroll view's own pan and pinch
  (UIKit made the scroll view their delegate; `UIScrollView` has no implementation of that method of
  its own — the self-test checks) and answers yes when the other recognizer is the
  `PKCanvasView.drawingGestureRecognizer` of a page currently in the document
  (`TwozeroHnoteGroundView.isLiveDrawingRecognizer`, a lookup in the live page set). So neither can
  begin while PencilKit is still deciding, and both fail when it recognises a stroke. Verified on the
  iOS 26 sim: the recognizer sits on PencilKit's `PKTiledGestureView`, `allowedTouchTypes` =
  `[pencil]` under `.pencilOnly`, `[direct, pencil, pointer]` under `.anyInput`; the `.anyInput`
  matrix case asserts UIKit really consults the answer during real touches (`rqf=` in the readout).
  With `.pencilOnly` the drawing recognizer never receives a finger, so UIKit does not hold the pan
  up: no finger-scroll latency (the matrix measures real drags on the simulator). The
  `shouldReceive touch:` fallback was therefore not needed.
  *History*: PR #99's first head wired this with a static `require(toFail:)` per page
  (`coordinateWithPencilKit`); the independent review found that a requirement is permanent and
  retains the recognizer, so every page deleted in a session kept its `PKCanvasView` alive until the
  notebook closed (`pan._failureRequirements` = 42 after 40 add/remove cycles). Replaced with the
  lazy delegate answer; `pencilGuardSelfTest` now churns 40 pages and asserts each deleted page and
  its recognizer deallocate (`CanvasTests.testDeletedPagesAreReleasedAndLeaveNoFailureRequirement`).
- **`HnoteCanvasScrollView.strokeActive`**: pan/pinch are refused in `gestureRecognizerShouldBegin`
  while PencilKit reports a stroke in progress (`canvasViewDidBeginUsingTool` … `DidEndUsingTool`,
  eraser / lasso pans) — the requirement alone stops covering the stroke once the drawing recognizer
  has recognised. Decisions are keyed on `UITouch.type` and PencilKit state only.
- Kept: stroke-begin cancels an in-flight pan/pinch/deceleration/settle; zoom bake, settle, pinch
  recentre and the infinite window slide wait for the Pencil to lift; `HnotePencilPresence`
  (`.pencilOnly` when the system toggle is on or a Pencil has been seen — now via
  `HnoteTouchTypeWatcher`, which reads only `UITouch.type` — else `.anyInput`, where PencilKit's one
  finger draws / two fingers scroll applies and, the canvas's own scrolling being off, the two-finger
  pan / pinch is our outer scroll view's: `panTouchCount(for: .anyInput) == 2`).
- `-RAVENH_GESTURE_LOG 1` now logs each touch's type (pencil / direct / pointer), pan/pinch
  begin/end/refused, stroke begin/end, zoom bakes, window placements and settles, each with the
  drawing recognizer's state, the drawing policy and the stroke flag — no radii.
- `pencilGuardSelfTest` rewritten (ravenhTests/CanvasTests + HnoteCanvasPlugin.testCore): the
  requirement is wired for every page (incl. one added later), pan/pinch refused mid-stroke, nothing
  moves / slides / bakes under a stroke, everything resumes the moment it ends, stroke mid-pan stops
  the pan, policy + finger count.

## Regression matrix (mandatory for every canvas change; both apps)
- `mobile/hnotes/ravenhUITests/GestureMatrixTests.swift` + `MultiTouch.swift` (XCTest's own event
  synthesizer, the private `XCSynthesizedEventRecord` / `XCPointerEventPath` WebDriverAgent uses, so
  two-finger drags and pinch→pan / pan→pinch in ONE touch sequence are real touches). Paged notebook
  and infinite note under `.pencilOnly` (`-hnote.pencilSeen 1`): pinch out zooms in; one-finger drag
  up / left moves; two-finger drag moves; "hold stroke" hook (PencilKit's stroke-in-progress for 4 s)
  → a drag and a pinch move nothing, a drag right after moves; pinch→drag; drag→pinch; pinch in zooms
  out and the page stays centred (#95); drag after pinch; pull-to-add adds a page (paged); the
  test-ink hook lands a stroke after every step. Readout: the `gesture-readout` label
  (`TwozeroHnoteGroundView.gestureReadout`: offset, zoom, natural centre, content, pages, strokes,
  page centring, PencilKit state, `rqf`).
- `.anyInput` case (review of #99; `testAnyInputFingerInksTwoFingersPanPinchZooms`, both apps, an
  infinite note with `-hnote.pencilSeen 0`): one finger inks and moves nothing, two fingers pan and
  do not ink, pinch out / in zooms, one finger still inks after the motion, and `rqf` moved.
- Capacitor: new XCUITest target `mobile/raven/ios/App/ravenUITests` (same matrix driven through the
  web UI; `HnoteCanvasPlugin` lays a native test-ink / hold-stroke / readout strip over the canvas
  under `-RAVENH_UI_TEST 1`; `TwozeroNativePlugin.config` honours `-RAVEN_TEST_API_URL` so the run
  pins a closed loopback port). `scripts/ios.mjs ui-test|test`; `npm run test:ios` = self-test + matrix.
- `npm run test:ravenh` runs it (`test.mjs matrix` for the matrix alone); `RAVEN_IOS_VIDEO=<mp4>`
  records the simulator in both scripts.
- The UI-test hooks are Debug-only (`#if DEBUG`: `HnoteCanvasPlugin` strip, `TwozeroNativePlugin`
  `-RAVEN_TEST_API_URL`, ravenh `AppConfig.isUITest` / `resetAtLaunch`); both scripts build Debug.
- `CanvasTests.testEraserAndLassoPansDeferTheWindowSlide` (the #85 follow-up) is back: eraser / lasso
  pans set the same `isInkingInProgress` that defers the slide and refuses the document pan / pinch.
- iPhone flake (re-review of #99, pre-existing at 5be7005): two modes, both in the test, neither in the app.
  (a) `readout(where:)` returned on the first match, so pull-to-add was read while the new page was
  transiently active (on a 715pt viewport both pages fit and the #95 centring hands `active` back) and
  the next gesture could start while the app was still settling. Now every readout must also be
  unchanged across two samples 0.4 s apart. (b) A bare synthesized pinch under-zoomed (~1.15× instead
  of ~1.5×) now and then. Measured with the touch watcher's `moves=`/`spread=` log: XCTest's synthesizer
  plays a path whose centroid does not move in ~0.17 s (9 touch frames) regardless of the requested
  duration (0.5 s and 1.0 s alike; a 1-finger drag of 2 s plays in 1.24 s, a two-finger drag of 1 s in
  0.7 s), and the final spread always arrives. UIKit's pinch scales from the spread at the frame it
  begins (frame 3 of 9 → 283/190 = 1.4925, the number every good run shows); a ~100 ms main-thread stall
  at touch-down coalesces the early frames into one jump and the baseline lands near the end (→ 1.15).
  A real pinch spans 300 ms+ and never hits this; no app change. `MultiTouch.pinch` / `pinchThenDrag`
  now lead in with a 24pt two-finger drift (centroid motion → played in real time; the spread is
  constant through any stall; the pinch begins when the spread starts changing: 1.764 on 7 of 8
  tries vs 1.42–1.71 before). `dragThenPinch`, which already had a drag lead-in, never flaked.
  Scratch evidence: `evidence-gesture-matrix/fix99/pinchloop*.log`.

## Validation
- `npm run test:ravenh` and `npm run test:ios` on dedicated iPad Pro 13" (M5) and iPhone 17 iOS 26.5
  simulators (deleted after), the matrix 3/3 consecutive runs per device per app; `check:mobile` (svelte-check
  0/0, vitest 44/45 — the known pre-existing doubleTap failure, identical on main).
- Videos + frame sheets: `~/.orca/projects/orch-peg6/tool-outputs/evidence-gesture-matrix/`.
