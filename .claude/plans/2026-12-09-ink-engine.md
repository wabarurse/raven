---
id: ink-engine
date: 2026-12-09
status: PR 1 (plan + step 1, page movement) written, not yet built or run by anyone; a reviewer builds and measures it next; owner merges
builds_on: [feat-ravenh-app, ravenh-goodnotes-feel]
---

# ink engine: a handwriting engine in Swift + Metal

Owner (2026-12-09, verbatim): "lets build thi engine from the ground up in swift and metal ... heres
the progression i want to follow: 1. page movement. panning, zooming, panning + zooming, snapping back
to the middle, life up for a new page. all of these movement features must be solid and snappy.
2. page movement containing content. pen strokes that exist on a page must be one with the page.
there shouldnt be any glitching when performing any of the above movements. 3. pen. smooth writing,
pressure, interaction with page should be seamless. a page should be able to handle thousands of
strokes with no issues. configureable via tip sharpness, oressure sensitivity, thickness, color
4. eraser. smooth experience, erasing thousands of strokes should also be seamless. configureable via
thickness 5. lasso tool. moving text should be seamless, should be able to carry thousands of strokes
at onces with no problem. take screenshot, cut, copy, delete, resize, etc.. should all work 6. images
on pages. same behavior as a stroke on a paper, is a property of the page, strokes can exist on top of
it. resizing and moving should feel seamless 7. pdfs as pages. pdfs behave exactly like pages. apply
proper layers of abtractions, follow oop and solid principles. also utilize common design patterns
like (observer, decorator, factory) where applicable. create a stack of prs to build this new engine,
with every pr, i will install (new app) on my ipad and rigousously tests so we can iterate."

Readings (the orchestrator's, the owner may correct them): "(new app)" = a separate app with its own
bundle id, installed beside ravenh, so ravenh and his notebooks are untouched: **ravenink**
(`mobile/ink/`, `com.twozero.ravenink`). "life up for a new page" = pull up past the end of the last
page and release: a page is added (as ravenh's pull-to-add-page does).

Why: ravenh's PencilKit canvas could not keep pen width fixed on the page across zoom and glitched on
zoom (PencilKit tiles and a zoom baked into the strokes). The study of Goodnotes web (notebook pages
page-ba8bb900, page-72621f49, page-5110fcb2) gave the *ideas* used here: ink in page units, zoom as a
camera applied at draw time, a signed-distance shader per stroke segment. No code, shader text or
constant tables were taken from it; every shader here is written fresh.

## 1. Layers (one-way: a layer knows only the ones above it in this list)

```
InkCore    pure Swift (Foundation + simd; no UIKit, no Metal). Document and page model, notebook layout,
           Camera, CameraLimits, movement physics (MovementController), frame statistics, diagnostics.
           `swift test` runs its XCTests on the Mac in seconds.
InkRender  Metal. Shaders, MetalContext, page-layer renderers behind one protocol, NotebookRenderer.
           Knows InkCore. Knows no UIKit.
InkUI      UIKit (compiled only where UIKit exists). Metal-backed view, finger recognizer, display link,
           NotebookViewController, pull-to-add hint, debug HUD, test readout. Knows InkCore + InkRender.
ravenink   the host app: SwiftUI shell, launch flags, Debug HUD toggle. Knows InkUI (+ InkCore).
```
Later steps add targets only when a layer earns it: `InkInput` (touch/Pencil samples to stroke points),
`InkStroke` (stroke model + fitting, still pure) between InkCore and InkRender. No layer imports upward;
InkCore never imports anything platform-specific, so every behaviour that can be a pure function is
tested without a simulator.

## 2. The coordinate rule

All model data is in **page units** (a page is 595 x 842, A4 in points; origin top-left, y down).
Zoom and pan exist in exactly one place, `Camera`:

    view point = (notebook point - centre) * zoom + viewport / 2

`centre` is a notebook-space point (pages stacked in one space by `NotebookLayout`), `zoom` is screen
points per page unit. They are applied at draw time (the page's origin and scale go to the vertex
shader as uniforms; Doubles are narrowed to Float only after subtracting the camera, so a thousand-page
notebook does not lose precision) and are never written into data. Consequences that every later step
inherits: stroke width and eraser size are page units (fixed on the page at every zoom); nothing is
re-rasterised or rebuilt when the zoom changes (the cost of a pinch is one uniform change); a page and
what is on it can never disagree during a movement because they are drawn by the same pass with the
same camera. Storing the *centre* (not an offset) makes rotation and resize keep the point under the
screen centre for free.

## 3. Key protocols and types

| Type | Layer | Role |
|---|---|---|
| `Document` (class), `Page`, `PaperSpec`, `Ruling`, `PaperTemplate` | Core | the notebook as data; `addPage()` notifies `DocumentObserver`s |
| `NotebookLayout` (value) | Core | page frames in notebook space, content rect, binary-search `visibleFrames(in:)` |
| `Camera` (value), `CameraLimits` (value) | Core | the camera; zoom range (fit..6x fit) and, per zoom, the allowed centre range per axis (a single point when the content is narrower than the screen) |
| `CameraSource` + `CameraObserver` | Core | anything that produces cameras; the renderer, HUD and pull hint depend on this, not on the physics |
| `MovementController` | Core | fingers in, camera out: the physics driver (see 5) |
| `NotebookSession` | Core | wires document, layout and controller; the only object that knows all three |
| `FrameStatistics`, `DiagnosticsSnapshot` | Core | fps, worst frame, dropped; the flat `key=value` readout |
| `PageLayerRenderer` (protocol) | Render | one drawable aspect of a page: `encode(frame, into encoder)` |
| `PageLayerFactory` (protocol) | Render | `makeRenderer(for paper:)`: the layer stack of a page |
| `NotebookRenderer` | Render | visible pages x their layers over the ground colour, for one camera |
| `NotebookViewController`, `MovementGestureRecognizer`, `RenderLoop` | UI | host, touch input, the sleeping display link |

## 4. Patterns: where, and where not

- **Observer**: `ObserverList` (weak) in `Document` and `MovementController`. A camera or document
  change wakes the display link, moves the pull hint, refreshes the HUD. Weak so views never need to
  unsubscribe. Later: tool and selection changes drive the toolbar.
- **Factory**: `PaperTemplate.makePaper()` (template name to `PaperSpec`; PDF and image papers later),
  `PageLayerFactory` (paper to layer stack; the default one builds fill, ruling, shadow; step 2 adds a
  stroke layer by wrapping it), later `ToolFactory`.
- **Decorator**: `GridRulingDecorator` and `PageShadowDecorator` wrap a `PageLayerRenderer` and draw
  before/after it, so ruling and shadow compose over any paper fill. Later: tip modifiers
  (sharpness, pressure curve) wrapping a base `PressureCurve`.
- **Strategy / state**: step 3 on: `Tool` (pen, eraser, lasso, hand) is a strategy chosen by a
  `ToolController` and each tool is a small state machine over input samples. Not used in step 1:
  `MovementController` has three phases (idle, touching, free), and a three-case enum is clearer than
  state objects.
- **Command**: step 3 on, for undo/redo (`Command.apply/revert`; "add stroke", "erase set", "move
  selection").
- Deliberately **not** patterns: the physics pieces (`RubberBand`, `Decay`, `Spring`) are pure
  functions in enums; `NotebookSession` is plain composition, not a mediator hierarchy.

## 5. Step 1 design, and one override of the recommendation

**Physics: our own driver, not an invisible UIScrollView** (the orchestrator recommended the latter
and said to overrule with reasons). Reasons:
1. ravenh's trouble was never UIScrollView's physics; it was UIScrollView's *recognizers sharing
   touches with the canvas* (palm, Pencil, "wait for PencilKit" failure requirements, three PRs of it).
   Step 3 puts a Pencil on this same view. Owning the one recognizer (direct touches only) removes the
   problem class instead of managing it.
2. UIScrollView zoom + inset-centring (needed so a page narrower than the screen springs back to the
   middle) is the known fragile part (ravenh's per-frame recentre, PR #95); with our own model "the
   centre range collapses to a point" is one line (`CameraLimits.centreRange`) and tested.
3. Nothing in this PR can be run by its author. Deterministic physics on a fake clock can be replayed
   by unit tests (`MovementTests`: pan is exact, pinch keeps the point under the fingers, flick travel,
   same result at 60 and 120 Hz, interruption, pull threshold, rotation); UIScrollView's behaviour can
   only be observed on a device.
4. One model for every gesture: the page point first touched stays under the fingers' centroid, at a
   zoom that follows their spread. One-finger pan, two-finger pan, pinch and pinch-plus-pan are the same
   code, exact by construction, with no slop (the content never lags the finger).
What we keep from UIKit: its constants. Rubber band `(1 - 1/(x*0.55/d + 1)) * d`; deceleration 0.998 per
millisecond (closed form, so frame-rate independent); bounce-back is a critically damped spring (no
wobble). Feel is tuned by the owner on the iPad; the constants are named values in `Physics.swift` and
`MovementController`. The seam stays: `CameraSource` is what the renderer reads, so a UIScrollView-backed
driver can still replace `MovementController` if the owner's iPad says ours feels worse.

Behaviours (all in `MovementController` + `CameraLimits`): fit-to-width at launch; zoom range fit to
6x fit, rubber-banded in log-zoom past either end and springing back about the pinch point; below the
fit, or whenever the content is narrower than the screen on an axis, the centre range is the middle
only, so it springs back there and stays; edges: content edge may reach the screen edge, no further, with
rubber band while dragging and spring after a fling; rotation/resize keep the centre (a page that was at
the fit stays at the new fit); any new touch stops everything where it is; pull past the bottom edge of
the last page by 100 pt (displayed, after the band) for 120 ms arms a page (the dwell keeps a flick at
the end from adding pages), release while armed adds it
(`NotebookSession`), pulling back before release cancels; after the add the camera glides to the new page.
Rendering: on demand (the CADisplayLink is paused unless the camera or document changed or physics runs),
`preferredFrameRateRange` 60-120; paper = fill with analytically antialiased edge, grid ruling with exact
box-filter coverage in device pixels (crisp at every zoom, fades out instead of moire when cells shrink to a
few pixels), soft page shadow; a 20-unit gap between pages.

## 6. The PR stack

Each PR is built on the previous, installed as ravenink on the owner's iPad (iPad Pro 11-inch 2018, A12X,
120 Hz), and tested by the owner before the next starts. Global budget for every PR: **120 Hz while
moving (8.3 ms per frame, CPU part under 5 ms), no hitch beyond 1.5 slots (12 ms), nothing redrawn while
idle (0 frames/s, display link paused), thousands of strokes per page (from step 3), cold launch to first
frame under 1 s.** Every PR ships the HUD numbers and its UI-test gesture matrix.

1. **Page movement** (this PR). Adds: everything in 5; HUD, readout, launch flags. iPad test: pan,
   fling, pinch both ways, pinch + pan, zoom past both limits, shove the page off-centre below fit, pull
   up at the end to add a page and interrupt every motion with a touch; rotate; watch the HUD. Budget:
   the global one, with an empty grid page (3 draws per visible page, at most 3 pages visible).
   Risks: the feel of our physics against UIScrollView (constants are guesses); touch-timestamp vs
   display-link time bases (guarded: step clamps dt); main-thread rendering (fine now, revisit at 3).
2. **Content on pages** (page movement containing content). Adds: the stroke data model in page units
   (compact column arrays: points, per-node radius), a `StrokeLayer` renderer (decorator over the
   default stack: strokes under the same page transform), a debug "scatter 5,000 strokes" action, a
   test-only way to draw with a finger, per-page vertex buffers. iPad test: the same movements with
   thousands of strokes on pages; strokes never slide against the paper at any frame. Budget: same
   120 Hz with 5,000 strokes on screen; zoom costs one uniform change (no re-raster); idle 0. Risks:
   upload and draw cost of many strokes (batching, culling by page and by visible rect; tiles cached
   only if measurement demands it); precision (handled by subtracting the camera on the CPU).
3. **Pen** (split if too big: 3a input + live stroke + width/pressure, 3b the configuration
   panel). Adds: Pencil input (coalesced and predicted touches, force, altitude, azimuth) into a point
   pipeline; fit to quadratic segments with a radius per node; the segment-SDF shader (instanced quads, 1
   device-pixel AA band, round caps and joins free); live stroke in the same data and shader as committed
   (only a predicted tail differs, so nothing changes at pen-up); `PenConfiguration` (tip sharpness,
   pressure sensitivity curve, thickness, colour) with decorators over a base pressure curve; the first
   `Command`s (undo/redo); the `Tool` strategy. iPad test: write, signature, fast scribble, zoom in and
   write fine, change each setting and compare. Budget: input-to-glass latency no worse than
   PencilKit's (measure both, same iPad, 240 Hz touch capture vs frame time; target one frame plus
   prediction), 5,000 strokes at 120 Hz, pen-up O(1). **Risk, the big one: pen latency against
   PencilKit.** PencilKit uses a private fast path (front-buffered, system-prediction); we cannot match it
   with a plain CAMetalLayer unless we (a) render the live stroke alone in a small separate layer drawn on
   the touch callback (not on the display link), (b) use `UITouch.predictedTouches`, (c) keep the main thread
   free (move the live stroke on its own thread or at least its own cheap pass), (d) consider
   `CAMetalLayer.presentsWithTransaction = false` with `maximumDrawableCount = 2`. Measure first: the
   step starts with a latency prototype and the numbers go in the PR. Other risks: stroke fitting quality,
   pressure feel (owner-tuned).
4. **Eraser**. Adds: whole-stroke erase by hit test on the same geometry (spatial grid per page),
   partial erase by geometric split (circle against segment) as an option, thickness in page units,
   `EraseCommand`. iPad test: erase through thousands of strokes; the strokes vanish as the eraser passes
   (ravenh's bug was that they only vanished at lift). Budget: hit test under 1 ms per move on a page of
   5,000 strokes, 120 Hz while erasing, visual update the same frame. Risks: hit-test cost, split
   producing degenerate segments.
5. **Lasso** (5a select + move + resize, 5b clipboard: cut, copy, paste, delete, screenshot). Adds:
   lasso path, selection set, transform handles, selection drawn as a transformed instance of the stroke
   buffers (a matrix uniform, not a rewrite: moving 5,000 strokes is one uniform); commit on release;
   `Pasteboard` for stroke data and a PNG screenshot of the selection (offscreen render through the same
   renderer). iPad test: lasso thousands, drag, scale, rotate, cut/paste across pages, screenshot.
   Budget: moving a 5,000-stroke selection at 120 Hz. Risks: hit-testing a lasso against thousands of
   strokes (grid + early outs), cross-page moves.
6. **Images**. Adds: `ImageItem` in page units (a textured quad layer, below or above strokes by z),
   pinch/drag/resize with the lasso's handles, texture cache with downsampled mips. iPad test: place
   photos, move/resize while zooming, draw on top and underneath. Budget: 20 images per page at 120 Hz;
   decode off the main thread. Risks: memory (mip pyramid, eviction), colour management.
7. **PDFs as pages**. Adds: `PaperSpec.pdf(page)` as a paper, rasterised by tile at the zoom in view
   (the one place that re-rasterises, off-thread, with the previous resolution shown until the new tile
   is ready: no flash), import, export. iPad test: import a 50-page PDF, zoom hard, write on it, behaves
   exactly like a page. Budget: no frame over 12 ms while tiles stream in; first page visible in under 500
   ms. Risks: PDFKit raster cost on an A12X, tile seams (overlap + analytic edge).

Open for the owner: whether ravenink replaces ravenh's canvas at the end (stack ends with step 7; a
migration/import of ravenh notebooks is a later PR, not planned here).

## 7. How a reviewer measures

`npm run test:ravenink core` (InkCore on the Mac), `npm run test:ravenink` (adds build + UI gesture matrix).
Launch `-RAVENINK_UI_TEST 1` and read the `ink-readout` label: `zoom fit maxzoom centre viewport content
pages phase pull frames fps worstMs workMs dropped`; the frame figures cover the last gesture (reset when a
gesture starts from rest). `-RAVENINK_HUD 1` (or the Debug "hud" button) shows fps, worst frame, work, dropped,
zoom, centre live. Frame budgets in the UI tests: 50 ms gap / 25 ms work on the simulator (60 Hz, software
GPU path), `RAVENINK_FRAME_BUDGET_MS=12 RAVENINK_WORK_BUDGET_MS=5` on the iPad. Idle is checked by the
readout: `frames` does not change while the phase is idle.

## 8. Left out of step 1, and what is unverified

Left out: strokes and any input from Pencil, tools, undo, persistence (the notebook is five blank grid pages
in memory), page reordering, a scroll indicator, a page counter outside the HUD, accessibility, dark/light
(dark only), macOS/Catalyst. Unverified, because this PR was written without building or running anything:
compile errors, the Xcode project (hand-made from ravenh's: local package reference `relativePath = .`), the
MSL source (compiled at launch), the UI tests' use of the private `MultiTouch` synthesizer (copied from ravenh),
the feel of the physics constants, whether the XCUITest finds the 1x1 `ink-readout` label.
