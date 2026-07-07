# 2026-07-04 — Hnote primary-tool consistency fixes

Fix three defects in the hnote canvas so pen/eraser/lasso behave identically on
every stroke, and selections never leak into exports.

## Root causes (verified)

1. **Eraser/lasso only work on "recently drawn" strokes** — the hit-tests
   (`HnotePageView.strokeHit` and the lasso capture loop in `finishLassoLoop`)
   read `strokePoint.location` straight from `stroke.path`, which is in the
   stroke's LOCAL space and does NOT include `stroke.transform`. After any zoom,
   `setDisplayScale` rescales the whole drawing via `PKDrawing.transformed(using:)`,
   which bakes the scale into each existing stroke's `transform` (path points stay
   in base coords). Strokes drawn AFTER that bake have an identity transform, so
   they still hit-test correctly — hence "only recent strokes work." Fetched/older
   strokes carry a scale transform the hit-test ignores → misses. (Apple's own
   PKStroke API keeps `path` / `transform` / `renderBounds` separate; the transform
   must be applied to path points manually.)
2. **Lasso shows up in exported PDF** — the PDF is composed from each page's saved
   preview PNG, and previews are rendered with `drawHierarchy(in:bounds:)` in
   `exportPreview` / `exportPreviewToFile`, which paints the ENTIRE view tree
   including `lassoOverlay` (dashed selection outline) and `selectionBoxView`. A
   move/duplicate/recolor on a selection schedules a save whose preview is captured
   while the selection chrome is still visible.
3. **Image selection uses a solid border** — `ImageLayerView.setSelected` sets
   `layer.borderWidth = 2` (a solid CALayer border). The lasso uses a dashed
   `CAShapeLayer` (`lineDashPattern = [4,3]`); image selection should match.

## Steps

1. **Make stroke hit-testing transform-aware** (`HnotePageView.swift`)
   1. In `strokeHit(_:near:radius:)`, transform each point:
      `let loc = strokePoint.location.applying(stroke.transform)` before the
      distance check.
   2. In `finishLassoLoop()`, change the capture predicate to
      `stroke.path.contains { path.contains($0.location.applying(stroke.transform)) }`.
   3. This makes pen/eraser/lasso consistent across fetched, zoom-rescaled, moved,
      duplicated, and resized strokes (all of which carry non-identity transforms).
      `renderBounds`-based code (`eraseStrokes` bounds guard, `selectionBoundingBox`)
      already accounts for the transform and is untouched.

2. **Exclude selection/tool chrome from preview rendering** (`HnotePageView.swift`)
   1. Add a small helper `renderingWithoutChrome(_:)` that hides `lassoOverlay`,
      `selectionBoxView`, and `eraserOverlay`, runs the render body, then restores
      their prior `isHidden` state (via `defer`).
   2. Wrap the `drawHierarchy(in: self.bounds, afterScreenUpdates: true)` calls in
      both `exportPreview` and `exportPreviewToFile` with it, so a saved preview
      (and therefore the exported PDF) never contains the lasso outline, selection
      box, or eraser ring — regardless of what tool/selection is active at save time.

3. **Dashed image-selection border** (`HnotePageView.swift`, `ImageLayerView`)
   1. Add a `selectionBorderLayer = CAShapeLayer()` sublayer configured like the
      lasso: `strokeColor = systemBlue`, `fillColor = clear`, `lineWidth = 1.5`,
      `lineDashPattern = [4, 3]`, `isHidden = true`.
   2. Size it in `layoutSubviews` (`frame = bounds`, `path = UIBezierPath(rect: bounds)`).
   3. In `setSelected`, replace `layer.borderWidth = selected ? 2 : 0` with
      `selectionBorderLayer.isHidden = !selected` (keep the handles as-is).

## Verification
- Native Swift change → full Xcode rebuild + reinstall on the iPad (Metro reload
  won't apply it). Clean Build Folder if an incremental build ignores the dev-pod edit.
- Manual checks: (a) reopen a saved note, zoom in/out, confirm eraser + lasso now
  hit the pre-existing strokes; (b) lasso a region, move it, export PDF → no dashed
  outline/box in the PDF; (c) tap an image → dashed blue border matching the lasso.

## Notes
- No changes needed on the RN/TS side or the data model.
- `exportDrawing*` (raw PKDrawing) paths are unaffected — chrome is view-only and
  never part of the drawing.
