# 2026-07-03 — Hnote Canvas Render Fixes (zoom blur, eraser scaling, lasso screenshot)

Native PencilKit engine: `shared/hnoteEngine/ios/{HnotePageView,TwozeroHnoteGroundView}.swift`.
All three issues already have partial engineering; this pass targets the real gaps.
Native Swift changes require a full Xcode rebuild + reinstall (per memory-bank).

Order (per user): **#2 → #3 → commit + push → #1 rearchitecture.**

## 1. Fix #2 — Eraser radius stays constant on screen (clear-cut bug)
   1. Root cause: `eraserRadius = 11` is in *page* points inside the zoomed
      content view, so at 3× zoom the ring renders at 33 screen points.
   2. `HnotePageView`: rename intent to `eraserBaseRadius = 11` (screen pts), add
      `private var pageZoomScale: CGFloat = 1`, and a `setZoomScale(_:)` setter.
   3. Add computed `effectiveEraserRadius = eraserBaseRadius / pageZoomScale`; use
      it in BOTH `showEraserCursor` (visual ring, and divide `lineWidth` by zoom so
      the outline stays crisp/constant) and `eraseStrokes`/`strokeHit` (hit radius),
      so visual and collision stay locked together.
   4. `TwozeroHnoteGroundView`: call `pageView.setZoomScale(scrollView.zoomScale)`
      for every page from `scrollViewDidZoom`, `scrollViewDidEndZooming`, and
      `setPages` (freshly added page inherits current zoom).

## 2. Fix #3 — Fast lasso screenshot + Confirm/Cancel preview overlay
   1. Perf: replace `drawHierarchy(in: bounds, afterScreenUpdates: true)` (whole-page
      synchronous off-screen re-commit — the slow path) with a **composited render
      over `captureRect` only**:
      1. Fill white → draw `backgroundImageView` (if any, `afterScreenUpdates:false`)
         → draw each `ImageLayerView` back-to-front (`afterScreenUpdates:false`,
         respects their transforms) → draw `canvasView.drawing.image(from:captureRect)`
         last (ink on top, GPU-backed, no tree commit).
      2. This also fixes a latent bug: the blue lasso outline (`lassoShapeLayer`) is
         currently captured — compositing simply omits all selection chrome.
   2. Preview overlay (Confirm/Cancel): new `presentScreenshotPreview(_ image:)` that
      builds a dimmed screen-space card on `self.window` (NOT inside the zoomed page)
      showing the captured image + "Share" and "Cancel" buttons.
      1. Share → write temp PNG + fire existing `onSelectionScreenshot` (share sheet).
      2. Cancel → dismiss overlay, keep selection.
   3. `screenshotSelection()` now renders the composite then calls
      `presentScreenshotPreview` instead of writing/firing immediately.

## 3. Verify, commit, and push (#2 + #3)
   1. Build the pod target / typecheck; on-device visual check of eraser + screenshot.
   2. `git` add the two Swift files, commit, push to `main`.

## 4. Fix #1 — Rearchitect so PKCanvasView re-tiles crisply on zoom (LAST)
   1. Evidence (Apple Developer Forums): bumping `contentScaleFactor` / `contentsScale`
      — exactly what `setRenderScale` does today — does NOT re-rasterize PencilKit ink;
      the scroll view's CALayer transform bitmap-scales the 1× render regardless.
   2. Approach: make each **`PKCanvasView` the view that actually zooms** so PencilKit
      sees the scale change and re-renders its tiles at native resolution, instead of
      zooming a wrapper `contentView` whose transform just stretches a bitmap.
      1. Investigate the minimal restructure of the scroll-view hierarchy in
         `TwozeroHnoteGroundView` (multi-page stack complicates the single
         `viewForZooming` model — options: per-page transform on zoom-end, or a
         `PKCanvasView`-hosted zoom path). Confirm on-device that ink sharpens.
      2. Keep the PDF-background caveat: rasterized PNG backgrounds can only sharpen
         to their own DPI (documented in memory-bank).
   3. Separate commit + push once verified.
