---
id: fix-ravenh-palm-pan-glitch
date: 2026-11-07
status: superseded # by 2026-11-07-pencilkit-gesture-coordination.md (the radius / timing heuristics broke zoom + pan on device)
builds_on: [feat-ravenh-app, fix-hnote-infinite-freeform]
---

# hnotes canvas: finger and palm touches never move the canvas while the Pencil is drawing

Report (ravenh, iPad + Apple Pencil): "it glitches when i write like its moving
somewhere else. it might be related to palm rejection".

## Cause (shared canvas → both apps)
- `PKCanvasView.drawingPolicy = .pencilOnly`: PencilKit ignores the palm, so its
  `.direct` touches reach the ground `UIScrollView` (`TwozeroHnoteGroundView`).
- Its pan had `minimumNumberOfTouches` 1 and nothing refused it mid-stroke → a
  palm that shifts a few points pans the page under the stroke. Palm + knuckle
  = a pinch → since #95 every pinch frame recentres, and the release bakes a
  zoom (re-sets every page's drawing) under the Pencil.
- The ravenh host (`CanvasHost.swift`, `HnoteCanvasView` → `GroundViewHost`)
  adds no gesture of its own; the Capacitor plugin neither. Not host-specific.

## Fix (`mobile/hnotes/ravenh/Canvas/*`, copied byte-identically to `mobile/raven/ios/App/App/Hnote/*`)
- `HnoteCanvasScrollView.gestureRecognizerShouldBegin` refuses the scroll
  view's own pan/pinch while a stroke is in progress or a tainted finger is down.
- ~~Pan requires 2 touches (pan/pinch were already direct-only).~~ Reverted the
  same day ("why cant i scroll the pages with one finger now?", branch
  `fix-hnote-one-finger-pan-back`): one finger pans again with a Pencil around
  (`.pencilOnly`); the pan takes two only where a finger inks (`.anyInput`,
  `TwozeroHnoteGroundView.panTouchCount(for:)`). Palm protection is the guard
  below plus `HnoteTouchObserver`'s classification: a direct touch is a palm when
  it is down during a stroke, lands within 150 ms of a Pencil touch (before or
  after) or while the Pencil is on the glass, or reads `majorRadius` ≥ 32pt
  (fingertip ≈ 10–20pt, palm ≥ 40pt); a palm never begins a pan or pinch until it lifts.
- `HnoteTouchObserver` (passive recognizer on the ground view): fingers down
  during a stroke are palms until they lift; Pencil touch → `markPencilSeen`.
- Stroke begin cancels in-flight pan/pinch/deceleration/settle; zoom bake,
  settle and the pinch recentre are deferred to stroke end
  (`deferredBakeScale`, `settleDeferredByStroke`, `runDeferredMotionWork`).
- `HnotePencilPresence`: `.pencilOnly` if the system "Only Draw with Apple
  Pencil" toggle is on or a Pencil has ever touched/hovered (persisted), else
  `.anyInput` (finger draws, two-finger pan — the one place the pan still takes two).
- `HnoteGestureLog`: `-RAVENH_GESTURE_LOG 1` → `HNOTE_GESTURE …` NSLog lines.
- Self-test `pencilGuardSelfTest` (pages + infinite): wired into
  `ravenhTests/CanvasTests` and `HnoteCanvasPlugin.testCore`. Covers: one-finger
  pan with no stroke → moves; one-finger pan starting mid-stroke → refused;
  palm-radius touch (r48, or a fingertip spreading to r44) → refused; finger
  within the Pencil-landing window (before / after / Pencil down) → refused;
  two-finger pan → moves; pan finger count follows the drawing policy.

## Validation
- `npm run test:ravenh` (dedicated iPad Pro sim) and `npm run test:ios`
  (dedicated sim), `npm run check:mobile` (known doubleTap failure).
