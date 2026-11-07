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
- **`coordinateWithPencilKit(page)`** (`TwozeroHnoteGroundView`): the ground scroll view's
  `panGestureRecognizer` and `pinchGestureRecognizer` `require(toFail: page.drawingGestureRecognizer)`
  (`PKCanvasView.drawingGestureRecognizer`, public since iOS 13; verified on iOS 26 sim: it sits on
  PencilKit's `PKTiledGestureView`, `allowedTouchTypes` = `[pencil]` under `.pencilOnly`, `[direct,
  pencil, pointer]` under `.anyInput`, and the pan/pinch show up in its `must-fail-for` set). Wired
  for every page as it is created (pages persist; an infinite note is one page), so page changes and
  window slides need no re-wiring; a requirement cannot be withdrawn, so each recognizer is wired
  once (`coordinatedDrawingRecognizers`). With `.pencilOnly` the drawing recognizer never receives a
  finger, so UIKit does not hold the pan up: no finger-scroll latency (the matrix measures real
  drags on the simulator, where every touch is a finger). The `shouldReceive touch:` fallback was
  therefore not needed (and UIScrollView's own recognizers refuse a custom delegate anyway).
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
  page centring, PencilKit state).
- Capacitor: new XCUITest target `mobile/raven/ios/App/ravenUITests` (same matrix driven through the
  web UI; `HnoteCanvasPlugin` lays a native test-ink / hold-stroke / readout strip over the canvas
  under `-RAVENH_UI_TEST 1`; `TwozeroNativePlugin.config` honours `-RAVEN_TEST_API_URL` so the run
  pins a closed loopback port). `scripts/ios.mjs ui-test|test`; `npm run test:ios` = self-test + matrix.
- `npm run test:ravenh` runs it (`test.mjs matrix` for the matrix alone); `RAVEN_IOS_VIDEO=<mp4>`
  records the simulator in both scripts.

## Validation
- `npm run test:ravenh` and `npm run test:ios` on dedicated iPad Pro 13" (M5) iOS 26.5 simulators
  (deleted after), the matrix also on an iPhone 17 simulator for both apps; `check:mobile` (svelte-check
  0/0, vitest 44/45 — the known pre-existing doubleTap failure, identical on main).
- Videos + frame sheets: `~/.orca/projects/orch-peg6/tool-outputs/evidence-gesture-matrix/`.
