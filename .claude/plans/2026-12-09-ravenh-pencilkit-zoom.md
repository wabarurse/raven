---
id: plan-ravenh-pencilkit-zoom
date: 2026-12-09
status: built on branch ravenh-pencilkit-zoom (base ravenh-pen-zoom-eraser-touch 6bec2b2f). Round 1 reviewed (mechanism holds: recorded width 3.90 page units at every zoom); round 2 (translation anchor for negative canvas coordinates, no render wait on zoom) written by the implementer without building; the reviewer builds, tests and measures; no PR, owner iPad test first
builds_on: [plan-ravenh-goodnotes-feel]
---

# ravenh: page-fixed pen ink by letting each page's PKCanvasView own the zoom

Owner (2026-12-09): the pen and eraser must be fixed on the page — "the line that was drawn zoomed
out is thicker" — Goodnotes' behaviour: a line has the same page thickness at every zoom, while it is
drawn, and does not change at lift.

## Root cause (reviewer measurements, notebook pages 098f3778 and db222df1)

PencilKit's `.pen` records about 3 canvas points of line whatever tool width it is given
(tool ×11 moved the recorded size 3.09 → 3.61 on the simulator; ∝ tool^0.05–0.27). ravenh baked the
zoom into the drawing (`drawing.transformed(by: displayScale)` on every zoom), so a canvas point was a
screen point and every line came out ~3 screen points: its page width ∝ 1/zoom. Owner's iPad, 4234
strokes at baked zoom 0.63–5.0: page width 4.43 → 0.92. Probe P1: a PKCanvasView that zooms ITSELF
records the same page size at zoomScale 1, 2, 4 (3.116 for tool 1.5), live = committed, crisp at 4×.

## Design (B in the P1 note)

- A page's `PKDrawing` is in page (canvas-space) coordinates always. `HnotePageView.setViewport` /
  `setDisplayScale` set the canvas's `zoomScale = displayScale` and
  `contentOffset = visible frame origin + canvasOrigin × displayScale`, `contentSize` (scaled points)
  to the window's far edge, a `contentInset` where an infinite canvas's origin is negative
  (`applyCanvasGeometry`, diff-based). Its own scroll and pinch are off. No `drawing.transformed`
  on the zoom path; a zoom change or a window slide never re-sets the drawing (`drawingReloadCount`).
- The page view's own coordinates stay "screen points at rest" (bounds = page × zoom), so image
  layers, the ring, the selection box, overlays and the ground view are unchanged. Touches cross into
  the canvas's coordinates with `naturalPoint(fromPage:)`, a view-space transform into the canvas's
  with `naturalTransform(forPage:)`.
- Eraser: overlay `StrokeEraser` radius = `EraserConfig.pageRadius` (width / 2 page points, plain);
  ring = page radius × zoom; partial eraser tool width = page width (clamped), tap path in page
  points. Lasso hit-test, selection box, drag / duplicate / resize, paste, screenshot / copy,
  scribble detector (given screen points), export / preview (`drawing.image(from: natural crop)`),
  `contentExtentNatural`, appendStroke and the test helpers all follow.
- `PenFactory.tool(for:)` = the nib's nominal width, clamped; `correctPenWidthIfCapped`,
  `widthCorrection`, `intendedWidth`, `resized` and the Debug log's `stale` / `correction` columns are
  gone. `DrawingSnapshot` is a value copy (display-to-base is identity).
- Unchanged: no re-set or remount while writing (WriteStabilityTests), touch-down erase, eraser
  lifecycle, per-frame erase apply, one undo per erase gesture, the zoom cover / awaited re-render
  flow in `TwozeroHnoteGroundView` (its per-page call is now a canvas zoom), the StrokeLog columns
  `sizePage` (recorded, page points) and `sizeCanvas` (that × displayScale), saved files and sync.

## Round 2 (after review of 0f1645dd → e196c46b)

1. Infinite canvas at negative canvas coordinates was broken: PencilKit's content starts at (0, 0)
   and neither renders nor takes ink left of or above it (a `contentInset` only makes negative
   offsets legal scroll positions): a line wholly at x<0 or y<0 was not recorded, one that started
   there was dropped whole, and a notebook saved at 6bec2b2f with such ink reloaded with strokes
   that were neither visible nor erasable. Fix: the canvas holds the drawing in CONTENT coordinates =
   base + `canvasAnchor` (translation only: widths unchanged). The contentInset is gone.
   Chosen over "translate by −canvasOrigin on every window slide" (6bec2b2f's way, minus the scale)
   because that re-sets the drawing at every slide (15–37 ms and a cover on dense pages), whereas the
   anchor is re-set only when the window leaves a wide band.
   - Anchor rule (`desiredAnchor`): zero on a paged notebook; infinite: keep (origin + anchor) in
     8192…32768 per axis (round 3: the low margin was 4096), else anchor = round(20480 − origin). `contentSize` = (origin + anchor) ×
     zoom + the window, so it stays about four windows however far the user pans.
   - Everything stored, saved, synced, exported, undo-snapshotted, clipboarded and logged is BASE
     (byte-compatible with notebooks saved before). `DrawingSnapshot` holds the anchor it was taken
     under, so a snapshot from before a re-anchor still restores. Conversions: `contentPoint`,
     `pagePoint(fromContent:)`, `pageRect(fromContent:)`, `contentRect`, `pageFromContent`,
     `contentTransform(forPage:)` beside the base `natural…` ones.
   - When a re-anchor happens (each is ONE drawing re-set, and none for an empty page): at a note's
     first window placement if it already has ink and the anchor is not yet right (a load applies the
     anchor wanted at the time, so normally none); after a pan of about 12 000 canvas points in one
     direction from where the anchor was last set; when the layout switches paged ↔ infinite.
     Never during a stroke, an erase or a lasso drag, nor for 0.3 s after one (PencilKit may report a
     stroke's change after the lift); it waits (`reanchorPending`) and lands at the end. Normal
     writing and window slides inside the band do not re-anchor.
2. PencilKit never reports a finished render after a canvas zoom change, so the zoom cover waited
   out its 1.5 s `sharpenTimeout` on every release. A zoom no longer re-sets a drawing: the cover is
   held `zoomOnlyCoverHold` (50 ms, raised to 300 ms by the review: a 50 ms hold faded into half-drawn tiles at 3000 strokes) and faded; the awaited flow stays where a drawing really was
   re-set (a re-anchor). `zoomCover=` in the readout is its truthful opacity.
3. `testAStrokeIsMeasuredInPagePointsAtEveryZoom` (a constant) replaced by a conversion test; the
   real recording assertion lives in the UI test.

Round 3 (after review of 76ba42f6 → 6b58c19a, reviewer commits f349cbd4, 83fd9a9b, 6b58c19a kept):
- A re-anchor is covered and waits for REST. The reviewer saw the ink blank for 2 frames and fill in
  over ~140 ms at 3000 strokes, once per 12–16k points of travel. `HnotePageView.reanchorGate`
  (ground: no finger, deceleration, pinch, settle, slide, stroke or cover; a bake counts as rest, with its
  own cover) is polled every 0.12 s; `onWillReanchor` makes the ground freeze the screen under its
  snapshot cover before the re-set (`coverForReanchor`, `reanchorCoverCount`), lifted by the page's
  render callback (capped by `sharpenTimeout`). A stroke, pan or pinch beginning drops it (as for the
  zoom cover); the re-set has already happened, so a stroke begun then is recorded in the new anchor's
  coordinates, never offset or lost.
- A lasso selection drag or resize sets `isInkingInProgress` like a stroke: the ground view no longer
  slides the window under it and a re-anchor waits (the drag used to be put back by the slide).
  The flag is cleared on every end, even when the selection was dropped mid-gesture.
- Item 3 (a fling during the settle pushing the window below content 0): chosen = widen the low margin
  (anchorMin 4096 → 8192, target 20480) AND an urgent path: if the visible canvas (the viewport frame)
  would need content nearer 0 than `anchorUrgentMargin` = 256 the re-anchor goes ahead mid-motion,
  uncovered (a cover would ghost over a pan), still never inside a stroke, a gesture or the 0.3 s
  settle. Why not clamp the pan: the ground view owns the scroll physics. Why this is safe: at the 0.5×
  zoom floor a window point is 2 canvas points, so 8192 − 256 canvas points take ≥ 3950 screen points
  of travel; the settle is 0.3 s (fastest fling ≈ 8000 pt/s ≈ 2400 pt), and the retry poll is 0.12 s, so
  the urgent trigger fires before ink can need content < 0; the only ink hidden in the worst case is
  beyond the viewport.
- Tests: `PencilKitZoomTests` (re-anchor waits for rest and asks for the cover before the re-set; urgent
  does not wait; waits for a lasso drag and resize; the real 0.3 s settle keeps a late stroke; the
  zoom-only cover hold lower bound), `ViewportTests.testAReanchorIsCoveredAtRestAndTheCoverLifts`
  (ground), `EraserMatrixTests` (negative-coordinate ink is DRAWN: changed pixels at each line's rect;
  the pinch cover test asserts `sharpenMs` ≥ 250 and no timeout). Counting half-drawn frames after a
  pinch at 3000 strokes needs the reviewer's video method; no in-app test does it.

Round 3 review (reviewer, on 81584a5a): compile fix (the new tests sat inside a `PKStroke` extension);
two test fixes (the negative-ink pixel check drew near-white ink on the white test page: 0 px; the
cover test raced PencilKit's render callback). Measured (iPhone 17 simulator, video + red-bordered
probe cover): the render callback arrives 47 ms (300 strokes) / 157 ms (3000) after a re-set, but
the tiles are not on screen yet — lifting the cover then showed the ink 100 % / 88 % missing for
~100 ms. Fix: `TwozeroHnoteGroundView.reanchorCoverHold` 0.5 s from the re-set (also under a bake's
cover); 0 bad frames at 300 and 3000 strokes after it. And `reanchorIfNeeded` no longer drops a lasso
selection: a selection made while the re-anchor waited for rest was cleared 0.3 s after it was drawn.

Reviewer commits kept: f4b6e0cf (partial eraser width is in screen points: `partialEraserWidthIsScreen`),
ced1d830 (`applyHistoryDrawing`), e196c46b (a stroke begun right after a pinch drops the cover).

## Tests (written, not run)

- Unit: `PencilKitZoomTests` (no re-set on zoom, three zooms; infinite slide = contentOffset; lasso and
  eraser in page coordinates at three zooms; undo across a zoom), `CanvasModelTests` (pen tool = nominal
  width, eraser page radius / ring), `EraserOverlayTests` (page radius equal at three zooms, ring
  = width × zoom, partial width), `StrokeLogTests`, the in-app `coreSelfTest`.
- UI: `EraserMatrixTests.testRecordedPenWidthIsPageFixed…` (paged + infinite: the RECORDED stroke's
  `inkPage` equal at the fit, zoomed and zoomed again; `reloads` unchanged across a pinch and a line).
  The tool width is deliberately not asserted.

Round 2 tests: `PencilKitZoomTests` (strokes at negative coordinates kept in base coordinates, a
fixture saved with negative ink loads / renders in positive content space / erases / lassos / saves
back identical strokes, no re-anchor mid-stroke and exactly one at its end, undo across a re-anchor,
a paged page never re-anchors, the conversions at three zooms and after a slide);
`EraserMatrixTests.testInkAtNegativeCanvasCoordinatesIsRecorded` and `testThePinchCoverIsGoneWithinAFewFrames`.

## Unverified (the reviewer's checklist)

1. Does `PKCanvasView.zoomScale = x` take effect with our delegate (no `viewForZooming`)? Readout
   `canvasZoom=` / `canvasZoomScale`. Never implement `viewForZooming` on the page view.
2. `contentSize` units after a zoom change (scaled points assumed; `applyCanvasGeometry` overwrites it
   after setting the zoom); whether PencilKit clamps `contentOffset` or clips strokes outside
   `contentSize` (infinite canvas, negative origin, `contentInset`).
3. Touch mapping of PencilKit's own recogniser under a programmatic zoomScale inside the ground view.
4. `HnotePageView.partialEraserWidthIsScreen`: PKEraserTool width in page or screen points under
   zoomScale (assumed page). Compare the ring with the erased area.
5. Whether PencilKit reports `canvasViewDidFinishRendering` after a zoom change (the ground view's
   cover waits for it, capped at `sharpenTimeout` 1.5 s).
6. Tile re-render cost on zoom at 3000 strokes, 5×; memory at the zoom ceiling.
7. Tool width still moves the recorded size only weakly (P1 finding 4): the 2/5/10 presets are close
   with `.pen`. Not addressed here (a constant lift scale was rejected: no lift-time resize).
