# WAB-35 — shared: hnote-performance

Ticket: two writing-experience defects in the native PencilKit hnote canvas.

## Problem A — page glitch on zoom + pan
Symptom: after a pinch-zoom, strokes/images "lag behind the movement of the page"
when you immediately pan.

Root cause: `TwozeroHnoteGroundView.bakeZoomIntoLayout` ends an edge/overscroll
zoom by easing `scrollView.contentOffset` to `settled` over 0.25s with
`.allowUserInteraction`. If the user starts panning during that window, the
settle animation and the finger BOTH drive `contentOffset` → the content appears
to lag/double-move. The zoom cover is torn down on a new gesture
(`scrollViewWillBeginDragging`/`WillBeginZooming`) but the in-flight offset
animation is never cancelled.

Fix: track the settle animation (`isSettlingOffset`); when a new drag/zoom
begins, snap `contentOffset` to the presentation-layer's current (in-flight)
value and remove the animation, so the user's gesture takes over seamlessly.

## Problem B — pencil strokes sometimes not registered (palm resting)
Root cause: the two-finger double-tap undo `UITapGestureRecognizer`
(`HnotePageView.setupUndoGesture`) has no `allowedTouchTypes`, so it accepts
Apple Pencil touches too. With a palm resting, the drawing recognizer can be
arbitrated against this multi-touch tap and stall/drop the first stroke — the
same class of bug the memory bank documents for hit-test-based finger gating.

Fix: gate the undo tap to `.direct` (finger-only) so Pencil never participates,
matching the page tap / paste / eraser / lasso recognizers already gated by
touch type.

## Steps
1. `TwozeroHnoteGroundView.swift`: add `isSettlingOffset` + cancel-on-gesture
   helper; wrap both settle animations; call helper in the two will-begin hooks.
2. `HnotePageView.swift`: `undoTap.allowedTouchTypes = [.direct]`.
3. Log to Linear (Branch Log), update memory-bank, commit, push, open PR.

Note: native Swift can't be built/run in this environment (no Xcode/iPad), so
these are code-level fixes with rationale; on-device verification is a follow-up.
Documented palm-vs-scroll-pan rejection (both are `.direct`) as a known
follow-up.
