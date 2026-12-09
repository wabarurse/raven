---
id: plan-ravenh-pencilkit-zoom
date: 2026-12-09
status: built on branch ravenh-pencilkit-zoom (base ravenh-pen-zoom-eraser-touch 6bec2b2f), written by an implementer who did not build or run anything; the reviewer builds, tests and measures; no PR, owner iPad test first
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

## Tests (written, not run)

- Unit: `PencilKitZoomTests` (no re-set on zoom, three zooms; infinite slide = contentOffset; lasso and
  eraser in page coordinates at three zooms; undo across a zoom), `CanvasModelTests` (pen tool = nominal
  width, eraser page radius / ring), `EraserOverlayTests` (page radius equal at three zooms, ring
  = width × zoom, partial width), `StrokeLogTests`, the in-app `coreSelfTest`.
- UI: `EraserMatrixTests.testRecordedPenWidthIsPageFixed…` (paged + infinite: the RECORDED stroke's
  `inkPage` equal at the fit, zoomed and zoomed again; `reloads` unchanged across a pinch and a line).
  The tool width is deliberately not asserted.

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
