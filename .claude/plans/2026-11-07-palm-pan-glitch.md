---
id: fix-ravenh-palm-pan-glitch
date: 2026-11-07
status: implemented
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
- Pan requires 2 touches (pan/pinch were already direct-only).
- `HnoteTouchObserver` (passive recognizer on the ground view): fingers down
  during a stroke are palms until they lift; Pencil touch → `markPencilSeen`.
- Stroke begin cancels in-flight pan/pinch/deceleration/settle; zoom bake,
  settle and the pinch recentre are deferred to stroke end
  (`deferredBakeScale`, `settleDeferredByStroke`, `runDeferredMotionWork`).
- `HnotePencilPresence`: `.pencilOnly` if the system "Only Draw with Apple
  Pencil" toggle is on or a Pencil has ever touched/hovered (persisted), else
  `.anyInput` (finger draws, two-finger pan).
- `HnoteGestureLog`: `-RAVENH_GESTURE_LOG 1` → `HNOTE_GESTURE …` NSLog lines.
- Self-test `pencilGuardSelfTest` (pages + infinite): wired into
  `ravenhTests/CanvasTests` and `HnoteCanvasPlugin.testCore`.

## Validation
- `npm run test:ravenh` (dedicated iPad Pro sim) and `npm run test:ios`
  (dedicated sim), `npm run check:mobile` (known doubleTap failure).
