# Hnote Canvas — 5 Bug Fixes (pre-load, crisp zoom, lasso, pull-to-add)

> On approval, copy this to `.claude/plans/2026-07-04-hnote-canvas-5-bug-fixes.md` per repo convention.

## Context

Native PencilKit engine for the GoodNotes-style hnote canvas. All logic lives in
two Swift files plus one RN driver:

- `shared/hnoteEngine/ios/HnotePageView.swift` — one page's canvas (pen/eraser/lasso/selection/export).
- `shared/hnoteEngine/ios/TwozeroHnoteGroundView.swift` — the multi-page `UIScrollView` that owns zoom/pan and stacks `HnotePageView`s.
- `shared/hnoteEngine/ios/HnotePageRecord.swift` — the per-page `Record` crossing the RN bridge.
- `shared/hnoteEngine/src/HnoteEngine.native.tsx` — RN driver (data, autosave, prop plumbing).

Five reported bugs, all confirmed against the code. Web research (Apple Dev Forums
threads [698317](https://developer.apple.com/forums/thread/698317),
[748940](https://developer.apple.com/forums/thread/748940)) confirms the current
crisp-zoom approach (`setRenderScale` bumping `contentScaleFactor`/`contentsScale`)
**cannot** force PencilKit to re-tile — the fix must be structural. User chose the
**bake-zoom-into-layout-on-release** approach for #2.

Native Swift changes require a full Xcode rebuild + reinstall (JS reload won't apply
them); verify on the real iPad using the `HNOTE_DBG` NSLog workflow (memory-bank).

---

## 1. Pre-load strokes before the page paints (currently loads on first draw)

**Root cause:** the drawing load is an imperative RN ref call fired from a *no-dependency*
`useEffect` (`HnoteEngine.native.tsx:107-119`, `ground.loadDrawingFromFile(...)`) that
races native page-view creation (`loadDrawingFromFile` rejects with `ERR_PAGE_NOT_FOUND`
until `setPages` has built the `HnotePageView`, then retries next render). Net effect:
the drawing only lands after some later relayout — often the first touch.

**Fix — make each page load its own drawing natively as part of the `pages` prop:**

1. `HnotePageRecord.swift`: add `@Field var drawingUrl: String = ""` (empty-string
   sentinel, NOT `String?` — the file's own doc comment explains nullable `@Field`s
   silently break the whole array's bridge conversion).
2. `HnoteEngine.native.tsx`: in `groundPages` (`:334-343`) send `drawingUrl: p.drawingUrl ?? ''`
   so the field is always a non-null string. Delete the imperative pre-load `useEffect`
   (`:107-119`) and the `loadedPageIds` ref — native self-loads now.
3. `HnotePageView.swift`: add `setDrawingUrl(_ path:)` — loads the file once per distinct
   non-empty path (reuse `BlobLoader.fileURL(fromPathOrUri:)` + `PKDrawing(data:)`, same as
   `loadDrawingFromFile`). Because PencilKit won't render a `.drawing` set before the view
   has real bounds, store it in a `pendingDrawing` and apply in `layoutSubviews` once
   `bounds` is non-zero (apply immediately if already laid out). Guard against clobbering
   in-progress edits (only apply the pending drawing when the canvas is still empty for that
   url).
4. `TwozeroHnoteGroundView.setPages` (`:498-502`): call `pageView.setDrawingUrl(page.drawingUrl)`
   alongside the existing `setBackgroundUrl`/`setImages`.

Keep the native `loadDrawingFromFile` async fn (still used elsewhere), just stop driving
pre-load through it.

---

## 2. Crisp ink on zoom — bake zoom into layout on release

Blur during a live pinch is inherent (scroll-view CALayer transform bitmap-scales the 1×
ink). GoodNotes' "snap crisp on release" is achieved by converting the transform-zoom into
a real layout size change on `scrollViewDidEndZooming`, so each `PKCanvasView` is physically
larger at 1× and PencilKit re-renders tiles at native resolution.

**In `TwozeroHnoteGroundView.swift`:**

1. Introduce `private var committedZoom: CGFloat = 1` — the zoom baked into layout — and a
   single `effectiveZoom` accessor = `committedZoom * scrollView.zoomScale`. Route every
   place that currently reads `scrollView.zoomScale` for geometry through it:
   `expectedContentSize` (`:287`), `updateActivePageIfNeeded` (`:374`),
   `checkOverscrollCreatePage` (`:393`), `scrollToPage` (`:590`).
2. `rebuildPageConstraints` (`:241`): base page width on `committedZoom` instead of pinning
   trailing to `contentView`. Page width = `(bounds.width - 2*pageMargin) * committedZoom`,
   centered in `contentView`; `contentView` width = `max(scrollView frame width, pageWidth + 2*pageMargin)`.
   Height multiplier unchanged.
3. New `bakeZoomIntoLayout(finalScale:)`, called from `scrollViewDidEndZooming` (`:346`):
   1. Record the content point under the viewport center **before** the reset (for focal
      preservation).
   2. `committedZoom = clamp(committedZoom * finalScale, minZoom, maxZoom)`.
   3. Reset `scrollView.zoomScale = 1`; recompute relative zoom bounds so further pinches
      compose: `minimumZoomScale = minZoom/committedZoom`, `maximumZoomScale = maxZoom/committedZoom`.
   4. `rebuildPageConstraints()` + `layoutIfNeeded()`, then restore `contentOffset` so the
      recorded content point stays under the same screen point (no jump). Respect the
      existing `updateContentInsetForCentering` centering.
4. `scrollViewDidZoom` (`:338`): drop the ineffective `updateRenderScaleForZoom(throttleStep:)`
   re-rasterize call (confirmed no-op); keep the per-page `setZoomScale(effectiveZoom)` push
   (eraser counter-scale) and `updateContentInsetForCentering`.
5. Remove/retire `setRenderScale` and `renderScaleCap`/`lastAppliedRenderScale` (dead once
   layout carries the scale); keep `HnotePageView.setZoomScale` for the eraser, fed
   `effectiveZoom`.
6. `HnotePageView.setZoomScale`: the eraser already counter-scales by `pageZoomScale`; feed
   it `effectiveZoom` so the ring stays constant on-screen through both live and baked zoom.

Risk area (call out during impl): focal-point/offset preservation, the centering
`contentInset` interplay, and `hasUserScrolledOrZoomed`. Verify no page jump on release.

---

## 3. Lasso outline: dashed border, transparent fill

`HnotePageView.setupLassoOverlay` (`:287`): change
`lassoShapeLayer.fillColor = UIColor.systemBlue.withAlphaComponent(0.15).cgColor`
→ `UIColor.clear.cgColor`. Dash pattern (`[4,3]`) and stroke already correct; `lassoShapeLayer`
is reused for the persistent selection outline, so this fixes both in-progress and committed
selection. One line.

---

## 4. Lasso: keep original stroke colors on drag + graceful deselect

**Part 1 — strokes turn white while dragging.** `beginSelectionDrag` (`:838`) rasterizes the
drag preview via `PKDrawing(strokes: selected).image(from:scale:)`. A standalone
`PKDrawing.image(...)` renders under the *current* trait collection and, in Dark Mode,
applies PencilKit's light/dark ink adaptation — the exact gotcha the canvas itself avoids
via `overrideUserInterfaceStyle = .light` (`HnotePageView.swift:203-209`), which a standalone
render does NOT inherit. Fix: force light traits when rasterizing:

```swift
let light = UITraitCollection(userInterfaceStyle: .light)
var preview: UIImage!
light.performAsCurrent { preview = PKDrawing(strokes: selected).image(from: box, scale: UIScreen.main.scale) }
```

Apply the same `performAsCurrent(light)` wrap to the other standalone rasterizations for
consistency: `copySelectionImage` (`:1063`) and the ink pass in `screenshotSelection` (`:1113`).

**Part 2 — tapping outside makes the selection vanish / feel broken.** Moves already commit on
drag `.ended` (`endSelectionDrag` rewrites stroke transforms), so data is safe; the goal is
consistent, safe deselect:

1. Add `commitAndClearSelection()` that first restores any mid-gesture drawing swap if one is
   live (`selectionDragBeforeDrawing != nil` or `resizeBeforeDrawing != nil` → restore before
   clearing) so a stray tap can never strand the hidden selected strokes, then calls
   `clearLassoSelection()`.
2. Route the blank-area **finger** tap (`handlePageTap`, `:362`) to also
   `commitAndClearSelection()` — today it only `deselectAllImages()`, so a finger tap outside
   leaves the lasso stuck; make deselect consistent across finger and pencil.
3. Leave `handleLassoPan .began`'s clear in place (a real new loop), but have it go through
   `commitAndClearSelection()` too, for the same anti-stranding guard.

---

## 5. "Release to Add New Page" must require finger lift

`checkOverscrollCreatePage` (`:393-425`) fires `onRequestCreatePage` the instant
`pull >= threshold` during `scrollViewDidScroll`, regardless of whether the finger is still
down. Change to fire only on release:

1. In `checkOverscrollCreatePage`: keep `updatePullToAddAffordance(pull:)` and set an
   `armed` flag (`pullArmedForCreate = pull >= overscrollCreatePageThreshold`), but do **not**
   call `onRequestCreatePage` here. If the user swipes back up before lifting, the next scroll
   event sees `pull < threshold` and clears `armed`, cancelling the create.
2. Implement `scrollViewDidEndDragging(_ scrollView:willDecelerate:)` — this is exactly the
   finger-lift event: if `pullArmedForCreate`, fire `onRequestCreatePage([:])` once, then reset
   `armed`/`didTriggerOverscrollCreate`. (RN's `creatingOverscrollPage` ref already dedupes.)
3. Drop the immediate-fire `if pulledPastEnd && !didTriggerOverscrollCreate` block from
   `checkOverscrollCreatePage`.

---

## Verification

Native PencilKit — must be tested on the real iPad (Product → Clean Build Folder ⇧⌘K, rebuild,
reinstall; JS reload won't apply Swift edits). Use `HNOTE_DBG` NSLog markers per memory-bank.

1. **#1:** Open an hnote with existing strokes → strokes visible immediately on open, before
   touching the canvas (add a temporary `NSLog("HNOTE_DBG preload applied \(pageId)")` in
   `setDrawingUrl`'s apply path to confirm it fires pre-touch).
2. **#2:** Pinch-zoom in and hold → blurry during pinch; lift fingers → ink snaps crisp with no
   page jump. Zoom in/out repeatedly (composed zoom) and confirm bounds/active-page/pull-to-add
   still track correctly.
3. **#3:** Draw a lasso loop → dashed blue border only, underlying notes fully visible inside.
4. **#4:** Select strokes and drag → they keep their real colors (test in system **Dark Mode**,
   which is where the white bug shows). Tap outside the box (both finger and pencil) → selection
   clears cleanly, strokes stay put in original position/color.
5. **#5:** Pull past the last page and **hold** → "Release to Add Page" shows but no page is
   created; swipe back up before lifting → cancelled, no page; pull past and **lift** → page
   created.
6. Typecheck the RN change: `cd shared/hnoteEngine && npx tsc --noEmit` (or the app's mobile
   tsconfig).

## Commit

Group logically, e.g. two commits: (a) #1+#3+#4+#5 (contained fixes), (b) #2 (zoom
rearchitecture), so the risky zoom change is bisectable. Push per user direction.
