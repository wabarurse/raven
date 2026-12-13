---
id: ink-engine
date: 2026-12-09
status: PR 1 (page movement, with the owner's feedback of 2026-12-10: default size and page templates, section 9, then round 2, snappier movement, section 9a; both merged into every later PR), PR 2 (content on pages), PR 3 (the pen) and PR 4 (the eraser) reviewed on simulators (§11, §13, §15), not yet on the iPad; PR 5 (the lasso, with the step 4 follow-ups) written by its author without building (§16), reviewed on simulators (§17), not yet on the iPad; PR 6 (images, with the step 5 follow-ups) written without building, reviewed on simulators (§18, §19); the stack is seven engine PRs, one per owner step, plus PR 8 (the app around the engine: library, notebook chrome, page panel, settings, notebook store, sync client, the `inknotes` server resource; section 24); owner merges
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
           Camera, CameraLimits, the MovementDriver seam and its physics (MovementController), PullToAdd,
           strokes (Stroke, StrokeStore, SpatialGrid, StrokeGeometry), the notebook file (NotebookArchive),
           sample content (generator, calibration), frame statistics, diagnostics.
           `swift test` runs its XCTests on the Mac in seconds.
InkRender  Metal. Shaders (paper, ink), MetalContext, page-layer renderers behind one protocol (paper
           layers, the stroke layer), per-page GPU stroke buffers, NotebookRenderer.
           Knows InkCore. Knows no UIKit.
InkUI      UIKit (compiled only where UIKit exists). Metal-backed view, finger recognizer,
           RenderCoordinator (display link, needs-render flag, frame statistics),
           NotebookViewController (wiring only), pull-to-add hint, debug HUD, test readout. Knows InkCore + InkRender.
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
| `MovementDriver` (protocol) | Core | what turns fingers into camera motion: camera, phase, step, touches, bottom overshoot, viewport, layout, glide; `MovementController` is one implementation, a scripted driver in the tests another, a `UIScrollView`-backed one possible |
| `MovementController` | Core | fingers in, camera out: the physics driver (see 5) |
| `PullToAdd` | Core | pull past the last page and release: reads the driver's overshoot and touch callbacks, asks its delegate for a page |
| `NotebookSession` | Core | wires document, layout, driver and pull-to-add; the only object that knows all of them |
| `Stroke`, `StrokeNode`, `QuadraticSegment`, `InkColor`, `StrokeChain` | Core | ink in page units: a chain of quadratic segments whose nodes carry (x, y, radius) |
| `StrokeStore`, `PageStrokes`, `StrokeChange`, `StrokeStoreObserver` | Core | strokes by `PageID` (never inside `Page`), per-page change notification, incremental changes for the pen, bulk ones for the eraser and lasso |
| `SpatialGrid` | Core | per-page uniform grid over segments: culling now, hit-testing later |
| `StrokeGeometry` | Core | the distance and coverage maths of the shader, in Double: the shader's reference and the hit-test of steps 4-5 |
| `NotebookArchive`, `NotebookFile` | Core | the versioned page-unit file |
| `HandwritingGenerator`, `CalibrationContent`, `SampleContent` | Core | deterministic sample strokes and the calibration page |
| `FrameStatistics`, `DiagnosticsSnapshot` | Core | fps, worst frame, dropped; the flat `key=value` readout |
| `PageLayerRenderer` (protocol) | Render | one drawable aspect of a page: `encode(frame, into encoder)` |
| `PageLayerFactory` (protocol) | Render | `makeRenderer(for paper:)`: the layer stack of a page; `StrokeLayerFactory` decorates any factory with the stroke layer |
| `StrokeLayerDecorator`, `StrokeRenderResources`, `PageStrokeBuffers` | Render | the ink layer; the shared pipelines, per-page buffer cache and statistics; the GPU side of one page |
| `NotebookRenderer` | Render | visible pages x their layers over the ground colour, for one camera |
| `RenderCoordinator`, `RenderLoop` | UI | the sleeping display link, the needs-render flag, frame statistics; observes camera, document and stroke store |
| `NotebookViewController`, `MovementGestureRecognizer` | UI | wiring, touch input |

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
`MovementController`. The seam is real since PR 2 (review O3): the view controller, the session and
`PullToAdd` depend on `MovementDriver` (which refines `CameraSource`, what the renderer and HUD read), never
on the controller; `MovementDriverTests` runs a whole session on a scripted driver. A UIScrollView-backed
driver can replace `MovementController` if the owner's iPad says ours feels worse.

Behaviours (all in `MovementController` + `CameraLimits`): the fit at launch (page 0.65 of the screen's width,
ravenh's; it was edge to edge, see section 9); zoom range fit to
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

## 6. The PR stack (seven PRs, one per owner step: page movement, content on pages, pen, eraser, lasso, images, PDFs)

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
2. **Content on pages** (page movement containing content). Written; the numbers below are budgets and
   claims the reviewer measures.
   *Model.* A stroke is a chain of quadratic segments in page units; its nodes are (x, y, radius) as
   Float (12 bytes), end, control, end, control, ..., end, so neighbours share their end node; one node is a
   dot; colour is 4 bytes; the id is a UInt64. No zoom is anywhere in the data. Strokes live in
   `StrokeStore`, keyed by `PageID`, never in the `Page` value (review O6): `extend` appends to the live
   stroke in O(1), `remove`/`replace`/`transform` take a set of ids in one pass and one notification, and a
   per-page `revision` tells a buffer it is stale. Observers are told per page and per kind of change
   (`appended`, `extended` are incremental; the rest make the renderer rebuild that page). A per-page
   `SpatialGrid` (32-unit cells over segment numbers) serves culling now and hit-testing in steps 4-5.
   *Renderer* (the recommended design, kept): one instanced quad per segment (44-byte instance); the
   fragment shader finds the distance to the swept circles and covers one device pixel, so ink is exact at
   every zoom and needs no texture. Round caps and joins are the end circles. Departures and additions, with reasons:
   (a) *Joins are not drawn twice.* (Replaced in step 3 by the exact per-stroke union, §12: the compensation over-blended wherever more than two segments overlap.) Plain per-segment coverage blended with "over" double-draws the shared
   node circle, a bead along the edge at every node that changes with zoom (shimmer). Each segment instead
   draws its start circle A, its body S with 1-(1-A)(1-S)(1-B) = its own coverage, and the end circle B
   only if it is the stroke's last (a flag), so the shared circle is drawn once. `StrokeGeometry.segmentAlpha`
   is the CPU twin; a unit test checks that blending a chain equals the stroke's coverage. Limit: nodes
   closer than about twice the radius overlap three discs and still add up; strokes from the generator and
   the pen's fitter (step 3) keep nodes further apart than that.
   (b) *Distance without a cubic formula.* The nearest point is a root of a cubic; Cardano divides by the
   leading coefficient, which is zero for straight segments, the commonest case. The shader brackets the
   roots between the roots of the derivative (a quadratic) and bisects, then two Newton steps; no division
   that can vanish. `StrokeGeometry` is the Double version, checked against brute-force sampling.
   (c) *Ink is clipped to its page* by the page's antialiased edge (a stroke past the edge does not draw
   on the shadow or the next page).
   *One with the page, by construction.* The camera reaches a stroke only through the page uniforms, the
   same ones and the same pass as the paper under it. The GPU buffers do not contain the camera, so a
   zoom is one uniform change (no re-raster, no rebuild). The only camera-dependent thing is the culling
   index list at high zoom, which drops segments whose grid cells are outside the viewport: it cannot change
   a pixel. No texture cache exists, so nothing can pop in, blur then sharpen or lag a frame; the one
   place a frame could differ from the paper is a page that has no buffers yet, and then the buffers are
   built in that same frame (a slow frame, never a frame without ink). Buffers are made for a page when it
   is drawn, and before that for the pages within one screen of the view, one per frame while moving and one
   per main-queue hop when the display link goes to sleep, so a page is normally ready before it scrolls in.
   *GPU memory and updates.* One instance buffer per page, built once, then appended to at its tail
   (writes never touch instances a frame in flight reads; a rebuild or a new index list is a new buffer);
   at most 12 pages resident, least recently drawn out first; opening a 200-page notebook builds nothing.
   Stated memory: about 0.8 MB per 1 000 strokes of nine segments, 0.3 MB for the model, 0.4 MB of GPU buffer, 0.1 MB for
   the grid and indexes. The HUD and the readout show strokes, segments, instances drawn and GPU bytes.
   *Content for testing.* `HandwritingGenerator` (deterministic in the seed: lines of cursive-like loops, a
   pressure-like radius), the Debug "ink" menu (fill this page or every page with 300 / 3 000 / 10 000, the
   calibration pattern, clear, save, load) and launch flags (`-RAVENINK_STROKES n`, `-RAVENINK_CALIBRATION 1`,
   `-RAVENINK_SAVE name`, `-RAVENINK_LOAD name`, `-RAVENINK_SEED n`). The calibration page has bars 1, 2, 4
   and 8 units wide at known places and a ruler (ticks every 10, long ticks every 50) on blank paper.
   *Persistence format.* `NotebookArchive` (see the doc comment in `NotebookArchive.swift`): "RINK",
   version (2 since the page templates, section 9.2), per-page framed chunks, strokes as whole columns (ids as delta varints, colours, node counts,
   then x, y and radius as Float32 columns), CRC-32 trailer; exact round trip, a newer version is refused,
   damage is an error. Step 2 ships the format, its tests, and save/load of the sample notebook; wiring
   autosave to the pen is step 3.
   *Tests.* InkCore unit tests (store operations and notifications, spatial index, archive round trip and
   version handling, generator determinism, segment bounds, distance and join maths); InkRender tests
   (the shader compiles, every pipeline builds, a GPU render matches the CPU reference); UI tests
   (`ContentMatrixTests`): with 3 000 strokes on every page, after pan, pinch, pinch + pan, spring back and
   rotation, and at fit, 2x and max zoom, a pixel probe finds each calibration bar within 1 px of where the
   camera predicts and exactly page width x zoom wide; frame budgets with 3 000 strokes a page; 10 000 does not
   collapse; high zoom draws fewer instances than segments; nothing is drawn while idle; a saved notebook
   reloads with the same ink. Budget: 120 Hz on the A12X while moving with 3 000 strokes on each visible
   page, no collapse at 10 000 on a page, 0 frames idle. Risks: fragment cost of dense ink on the A12X
   (about 4 M covered pixels a page at 3 000 strokes at fit; the reviewer measures GPU time), the Debug
   build's slow Swift when a page's buffers are built (`-Onone`; a Release build is the fair figure),
   first-frame hitch for a page that was not prepared in time.
3. **Pen** (one PR: the owner's stack is seven, "i expect the 7 stack all done"; the pen is not split into
   input and configuration). Written; the numbers are budgets and claims the reviewer measures; §12 is what was built, why,
   and what is unverified. Adds: the step 2 follow-ups (F2 the live stroke from its own buffer, F1 the exact per-stroke
   union, F6 lazy per-page file with autosave off the main thread, F5, F4); Pencil input (coalesced and predicted
   touches, force with late updates, altitude, azimuth) on its own recognizer, palm rejection and the "draw with
   Pencil only" setting; the stroke builder (samples in page units, incremental fit to the quadratic chain with a radius
   per node); `PressureCurve` strategy with decorators, tip sharpness, thickness in page units, colour (all
   persisted); the live stroke in the same shader and data as committed ink; the `Tool` strategy (pen now), the
   command stack with undo and redo (an orchestrator addition for testability, shaped so erase and transform
   commands fit later); the toolbar in the app; autosave and open-on-launch. iPad test: write, a signature, a fast
   scribble, zoom in and write fine, change each setting and compare; latency against PencilKit; palm; tilt. Budget:
   touch-to-present no worse than one frame plus prediction, 120 Hz while writing, pen-path CPU under 1 ms per frame with
   3 000 and 10 000 strokes on the page, pen-up O(1). **The big risk was latency against PencilKit** (PencilKit has a private
   front-buffered fast path): the cheap wins are in (§12) behind `LatencyPolicy` for A/B on the iPad; the front-buffered
   separate layer and the live stroke on its own thread are NOT built, and are the next step if the iPad says the numbers
   are not enough.
4. **Eraser**. Adds: whole-stroke erase by hit test on the same geometry (spatial grid per page),
   partial erase by geometric split (circle against segment) as an option, thickness in page units,
   `EraseCommand`. iPad test: erase through thousands of strokes; the strokes vanish as the eraser passes
   (ravenh's bug was that they only vanished at lift). Budget: hit test under 1 ms per move on a page of
   5,000 strokes, 120 Hz while erasing, visual update the same frame. Risks: hit-test cost, split
   producing degenerate segments.
5. **Lasso** (one PR: select, move, resize, then clipboard: cut, copy, paste, delete, screenshot). Adds:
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
   *Memory budget (review gap; the iPad Pro 2018 has 4 GB and iOS kills an app near 2 GB of footprint on it):* images
   decode to at most a screen-resolution-times-two mip level (never the full camera original), the cache
   holds at most 192 MB of decoded images and evicts least recently drawn, ink buffers stay at their
   12-page cap, and the HUD shows the total. The reviewer drives memory pressure (many 12 MP photos on
   20 pages) and reads `phys_footprint`; the app must stay under 1.2 GB.
7. **PDFs as pages** (built: §20; the background is `PageBackground.pdf`). Adds: `PaperSpec.pdf(page)` as a paper, rasterised by tile at the zoom in view
   (the one place that re-rasterises, off-thread, with the previous resolution shown until the new tile
   is ready: no flash), import, export. iPad test: import a 50-page PDF, zoom hard, write on it, behaves
   exactly like a page. Budget: no frame over 12 ms while tiles stream in; first page visible in under 500
   ms. Risks: PDFKit raster cost on an A12X, tile seams (overlap + analytic edge).
   *Memory budget (review gap):* PDF tiles are 512 x 512 px at the zoom in view, at most 96 MB of tiles
   resident (about 90 tiles), with the previous resolution kept until the new tile is ready, page tiles outside the view
   and one screen around it evicted first; a 200-page PDF opens without rasterising anything but the
   first screen; the whole app, ink and images included, stays under the same 1.2 GB footprint.

**Persistence is an explicit item (P).** The owner's seven steps do not contain it; the PR 1 review found that
the notebook stays in memory through step 7, so anything written in step 3 would be lost on relaunch. It is the
orchestrator's addition, not the owner's: step 2 ships the versioned page-unit file and its tests (the format is
in `NotebookArchive.swift`), step 3 wires autosave and open-on-launch, steps 5-7 add their item kinds
(images and PDFs reference files next to the notebook, not bytes inside it) as new chunk fields or versions. The
owner decides whether a notebook library, naming and sync with the server (a later, separate question: the
server's schema is ravenh's) belong in the stack.

**Out of the owner's scope unless he asks:** deleting and reordering pages, and undo for page operations (adding a
page is the only page operation in the seven steps). The model keeps pages in an ordered list and strokes by
`PageID`, so both are small later (the store removes a page's strokes in one call).

Open for the owner: whether ravenink replaces ravenh's canvas at the end (stack ends with step 7; a
migration/import of ravenh notebooks is a later PR, not planned here).

## 7. How a reviewer measures

`npm run test:ravenink core` (InkCore on the Mac), `npm run test:ravenink` (adds build + UI gesture matrix).
Launch `-RAVENINK_UI_TEST 1` and read the `ink-readout` label: `zoom fit maxzoom centre viewport content
pages phase pull frames fps worstMs workMs dropped strokes segments drawn gpuBytes`; the frame figures cover the
last gesture (reset when a gesture starts from rest); the last four are the ink on the pages in view (strokes,
segments), what was sent to the GPU, and every resident page buffer. Other launch flags: `-RAVENINK_STROKES n`,
`-RAVENINK_CALIBRATION 1`, `-RAVENINK_SAVE name`, `-RAVENINK_LOAD name`, `-RAVENINK_SEED n`. `-RAVENINK_HUD 1` (or the Debug "hud" button) shows fps, worst frame, work, dropped,
zoom, centre live. Frame budgets in the UI tests: 50 ms gap / 25 ms work on the simulator (60 Hz, software
GPU path), `RAVENINK_FRAME_BUDGET_MS=12 RAVENINK_WORK_BUDGET_MS=5` on the iPad. Idle is checked by the
readout: `frames` does not change while the phase is idle.

## 8. Left out of step 1, and what is unverified (step 1; PR 2's own list is at the end)

Left out: strokes and any input from Pencil, tools, undo, persistence (the notebook is five grid pages
in memory; the last template picked is the one thing saved, section 9), page reordering, a scroll indicator, a page counter outside the HUD, accessibility, macOS/Catalyst. Unverified, because this PR was written without building or running anything:
compile errors, the Xcode project (hand-made from ravenh's: local package reference `relativePath = .`), the
MSL source (compiled at launch), the UI tests' use of the private `MultiTouch` synthesizer (copied from ravenh),
the feel of the physics constants, whether the XCUITest finds the 1x1 `ink-readout` label.

## 9. Step 1 owner feedback (2026-12-10): default size, and ravenh's page templates

Owner, after running PR #150 on his iPad Pro 11 (2018): "the movement feels good, but the default size
is smaller. can you also add the different page templates from the current app?" Written without
building or running anything (an opus reviewer builds, tests, measures); `swiftc -typecheck` on all four
modules and the test targets, and the shader source compiled with `MTLDevice.makeLibrary(source:)`.

### 9.1 Default size

What I read (ravenh `Canvas/Model/PageFit.swift`, `TwozeroHnoteGroundView.swift` `pageNaturalWidth` /
`fitZoom` / `prepareRefit`, `Store/Models.swift`; ravenink `CameraLimits.swift`, `NotebookLayout.swift`):

- ravenh opens a paged notebook at its fit: `PageFit.zoom = viewport.width * minimumPageWidthFraction /
  pageNaturalWidth` with `minimumPageWidthFraction = 0.65` (owner rounds 3-4: 1.0, then 0.82 was "still too
  big"), `pageNaturalWidth = min(screen) - 2 * 16`. So the page is **0.65 of the viewport's width**, centred
  with equal side margins (17.5 % each), top flush under the tool bar, whatever the device and orientation.
  Its page is Letter (aspect 8.5 : 11), its gap 24 natural points (3 % of the page width) scaled with the zoom.
- ravenink opened at `fit = viewport.x / content.width`: the page **edge to edge** (fraction 1.0), A4
  (595 x 842), gap 20 units.

So by the code the ravenink page was **larger** than ravenh's at open, not smaller. I cannot reproduce
"smaller" by reading: either the owner meant it should be smaller (he asked ravenh for exactly that twice),
or something I cannot see on the device differs; the reviewer should check the first launch on the iPad.
Either way the target is the same and it is what the brief says: open with the page the same on-screen
width and position as ravenh.

Numbers (iPad Pro 11, 834 x 1194 pt portrait, 1194 x 834 landscape), page width on screen in view points:

| | ravenh | ravenink before | ravenink after |
|---|---|---|---|
| portrait width | 542.1 | 834.0 | 542.1 |
| portrait side margin | 145.95 | 0 | 145.95 |
| landscape width | 776.1 | 1194.0 | 776.1 |
| landscape side margin | 208.95 | 0 | 208.95 |
| portrait page height at the fit | 701.5 | 1180.2 (A4) | 701.5 (Letter) |
| portrait gap between pages | 16.2 | 28.0 | 15.9 |
| landscape gap between pages | 23.2 | 40.1 | 22.8 |
| grid cell (37.4 across), portrait | 14.5 | 22.3 | 14.5 |
| zoom (pt per page unit), portrait | 0.676 (natural 802) | 1.402 | 0.886 (Letter 612) |

What changed (all additive; no file moved or renamed):
- `InkCore/PageFit.swift` (new): `PageFit.minimumPageWidthFraction = 0.65`, `PageFit.zoom(...)`.
- `LayoutMetrics.fitWidthFraction` (default 0.65) and `CameraLimits.fitWidthFraction`;
  `fitZoom = viewport.x * fraction / content.width`. `minZoom = fitZoom`, `maxZoom = 6 x fitZoom` unchanged,
  so **zoom limits stay relative to the fit**. Consequence: the maximum page width on screen is 6 x 542 =
  3253 pt portrait (was 5004; ravenh allows 5 x 802 = 4010). The owner said the movement feels good, so the
  factor 6 stays; raising it is one constant (`CameraLimits.maxZoomFactor`).
  **Reviewer change (2026-12-10):** that lowered the absolute maximum (5.3 pt per page unit in portrait, below
  step 1's 8.4 and ravenh's 6.6), so the maximum is absolute again, step 1's: the narrowest strip of page that
  fills the viewport's width is 595 / 6 = 99.2 units (`CameraLimits.narrowestVisibleWidth`; `maxZoomFactor` is
  gone). maxZoom = viewport.x / 99.2: 8.41 pt/unit portrait, 12.04 landscape, about 9.5 x the fit either way.
- Snap-back to the middle, the pull to add a page, rubber bands, rotation keeping the centre: no code change
  (they read `centreRange` / `fitZoom`; a page narrower than the screen is the "content smaller than the
  viewport: centre is a point" case they already handled). A page is narrower than the screen up to
  1/0.65 = 1.54 x the fit; beyond that it pans edge to edge as before.
- **Page size: Letter, 612 x 792** (`PageSize.letter`, `PageSize.standard`), because ravenh's page is Letter
  (8.5 : 11) and the page height at the fit should match. A constant change: `PageSize.a4` stays defined,
  `Page.size` defaults to `PageSize.standard`. Grid pitch and line width are fractions of the page width,
  so they follow.
- `LayoutMetrics.pageGap` 20 -> 18 (24/802 of ravenh's natural page width, on Letter). Top and bottom
  padding stay 20 units (ravenh has a tool bar above the first page; ravenink has none yet, 17.7 pt).
- Position: horizontally centred like ravenh. Vertically both open with the top of the page at the top; a
  notebook shorter than the screen is centred vertically in ravenink and hangs from the top in ravenh (a
  one-page notebook only; unchanged, it is the "snap back to the middle" the owner likes).
- Ground colour #222224 (ravenh's `Theme.Palette.ground`; was #1A1A1C). It does not change with the template:
  ravenh darkens nothing behind a dark page, so neither does ravenink.

### 9.2 Page templates

ravenh's set, as its stored strings: `blank`, `grid` (light), `dark` (= blank dark), `grid-dark`, and the legacy
`lined` / `lined-dark` (its picker lists the first four, and so does ravenink's after review: lined still draws, as in ravenh). Anything else, and the empty
string, is blank (the fill still follows a `-dark` suffix, as in `ravenh/Canvas/Model/PageBackground.swift`).

| template | fill | ruling colour | ruling |
|---|---|---|---|
| blank / dark | #ffffff / #2b2b2b | - | none |
| grid / grid-dark | #ffffff / #2b2b2b | black 16 % / white 17 % | squares |
| lined / lined-dark | #ffffff / #2b2b2b | black 16 % / white 17 % | horizontal rules |

Pitch = page width / 37.4 (`PageGrid.goodNotes`: 37.4 x 48.4 cells on Letter); line width = page width x
2/1688 (0.725 units on Letter). Both are page units, so the ruling zooms with the page; no screen-point
constants except the floor below. As in ravenh the lines sit at multiples of the pitch from the page's
top-left including the page's own edge (half a line shows).

Model (InkCore, `PageTemplate.swift`, new): `PageTemplate` (pattern blank/grid/lined x tone light/dark;
`init(string:)` is ravenh's parse, `string`/`label`/`all` its spelling and the picker list;
`paper(pageWidth:)` makes the `PaperSpec`), `PageGrid`, `PagePalette.ravenh`, and the small strategy/factory
`PageBackground` (`.template(PageTemplate)` | `.custom(PaperSpec)`; `init(templateString:)` is the factory;
step 7's imported PDF is one more case, drawn by its own layer, and `Page.paper` stays what the renderer
asks for). `Page.background` is stored per page; `Page.paper` is derived from it and the page's width
(`private(set)`; `Page.init(paper:)` still works and stores `.custom`). `Document.setTemplate(_:forPageAt:andNewPages:)`
notifies `DocumentChange.pageChanged(index:)` (the layout is unchanged; `NotebookSession` ignores it);
`Document.newPageTemplate` is what `addPage()` (pull to add) uses. `PaperTemplate.blank/.grid` stay, as the
dark pair.

Rendering (InkRender, the existing analytic page layer): `RulingDecorator` (was `GridRulingDecorator`, kept as a
typealias) draws grid or lined through `gridRulingFragment` / `linedRulingFragment`; `Ruling.lined` is new.
The rule for crisp, stable lines at every zoom:
1. coverage is the exact area of the line inside the pixel (box filter, in device pixels): edges are
   antialiased exactly and do not crawl as the page moves;
2. a line is never thinner than 0.5 pt on the screen (ravenh's `PageGrid.minimumLineWidth`); at and above the
   fit it is 1.28 px at 2x, so this only applies in the rubber band below the fit;
3. the whole ruling fades out between 9 and 3 device pixels per cell (smoothstep), so a zoomed-out page never
   shows moire; at the fit a cell is 29 px, so the fade never touches a usable zoom (it applies below ~0.3 of
   the fit, which only a pinch in the rubber band reaches).

UI: `TemplatePickerButton` (`InkUI`), a small round button at the top left (bottom left from step 3 on: the pen toolbar is top left) with a `UIMenu` of ravenh's four
templates (`PageTemplate.picker`; lined is drawn, not offered) (lowercase labels "blank light", ..., SF Symbols `square`, `square.grid.3x3`, `line.3.horizontal`,
the current page's marked). Choosing one sets the template of the page in the middle of the screen
(`NotebookSession.currentPageIndex`) **and** the template of pages added from now on (pull to add uses it).
ravenh's pull to add copies the active page's template; this is the brief's "template used for new pages",
which is the same thing until a page other than the last is switched.
Persistence: step 1 has no notebook storage, so the **app default** is saved: `TemplatePreferences`
(UserDefaults `ravenink.newPageTemplate`, default `grid-dark`, the step-1 look) is what a fresh launch gives
every page of a NEW notebook. Per-page templates are saved from step 2 on: `NotebookArchive` **version 2** adds the
ruling kind 2 (lined), per page a `hasTemplate` byte + the template string, and in the header the new-page template
string (`Document.newPageTemplate`, restored by `Contents.apply`). A version 1 file (written by step 2 before this
change) loads each page as a custom paper exactly as saved (what it looked like) and leaves the document's
new-page template as the app had it (`grid-dark` unless the last pick says otherwise); version 2 pages whose
template string is empty are custom too. A version 1 page whose paper is exactly a template's (blank dark, grid dark
at its own width: what step 2 wrote) comes back as that template (`PageTemplate.matching`: 8-bit colours, pitch and line
width within 2 %; steps 2-5 drew grid dark's lines in opaque #4A4A4F, accepted as grid dark's line too: without
it every grid page of an old notebook came back custom, measured on files written by the 3bdf317c, 5ec1de69 and
b0c9d664 builds). Step 3's notebook directory (`NotebookPackage`) goes to **version 3** the same way: manifest and
page files carry payload version 2 and the manifest the new-page template; a version 2 package reads as above, and its
new-page template is nil (the launch default, `TemplatePreferences`, seeds it). `DocumentChange.newPageTemplateChanged`
exists so that a pick that changes only the template of pages added next is saved too.

**Version mapping once the images (step 6, section 18) are merged in.** Both changes had been numbered 2 for the single file and 3 for
the notebook directory in their own PRs, so the merged build writes **single file 3** and **directory 4** and tells the two older
meanings of 2 and 3 apart by looking: a canonical template string after the page count (file) or after the next stroke id (manifest)
is the templates' layout, its absence the images' (a version 3 page file is tried as payload 2 strictly, every byte accounted for, then as 1).
| file | directory | what it has | read as |
|---|---|---|---|
| 1 | 2 | papers only (PRs 3-5 before the templates) | papers that are a template's become that template; no images; no new-page template |
| 2 (templates) | 3 (templates) | template strings, lined, the new-page template; no images | as stored |
| 2' (images) | 3' (images) | image counts / tag 2; no template strings | papers recognised as above; images; no new-page template |
| 3 | 4 | both | as stored |
The first save of an older notebook writes the pages it touches and the manifest in version 4; page files it did not touch stay in their own version. The launch default and `-RAVENINK_TEMPLATE` apply only to a notebook
that is generated, never to one that is loaded.
`-RAVENINK_TEMPLATE <string>` starts every page from a template (tests); a `-RAVENINK_UI_TEST` run never saves.
The readout gains `template=` (page in the middle) and `newtemplate=`.

### 9.3 Tests written (nothing run by the author)

- `InkCoreTests/TemplateTests` (factory: every string, empty, unknown, `-dark` on an unknown pattern; round
  trip and labels; colours; pitch/line width from page width at four widths; per-page and new-page template,
  observer events; the session switching the page in the middle), `OpenCameraTests` (the opening camera in
  portrait and landscape: width 542.1 / 776.1, margins, top, ravenh's width on four devices, gap, limits
  relative to the fit, the before/after numbers). `CameraTests`, `MovementTests`, `ModelTests` moved to
  the new numbers (Letter 612, centre x 306, fit = 0.65 x viewport / 612); the rotation test now jumps to
  3 x the fit so the page is wider than the screen in both orientations.
- `InkRenderTests/TemplateRenderTests` (new test target, needs a Metal device: skipped without one):
  every template at 7 zooms (fit, 1.3x, 2x, max, 0.5x, 0.25x, 0.12x of the fit) rendered offscreen
  (`NotebookRenderer.render(scene:camera:pixelsPerPoint:into:)`) and compared pixel by pixel with a CPU
  reference that supersamples (64 per axis) and applies the three rules above, tolerance 3 of 255; the
  ruling shows at the fit and has faded far out; the ground is the same for every template; line pitch
  scales with the zoom.
- `raveninkUITests/TemplateUITests`: switch blank -> grid light with the picker, read a screenshot and
  check horizontal line k and vertical line j sit at their page-unit position within 1 pt at the opening
  zoom and again zoomed in; lined dark has horizontal rules only on #2b2b2b; pull to add uses the template
  last picked, not the last page's. `GestureMatrixTests` pull-to-add numbers moved to Letter (792, gap 18)
  and the opening test checks the 65 % width.

### 9.4 Unsure

Whether "smaller" means smaller than ravenh's (see 9.1); the picker items found as `app.buttons["grid light"]`
inside a `UIMenu` in XCUITest; screenshot pixel scale on the iPad (the test derives it from the image width);
the supersampled reference tolerance (3 levels) against the GPU's 8-bit blending; `DocumentChange.pageChanged`
is a new case, so a later step with an exhaustive `switch` on it needs a case; the later PRs (#151-#154, step
6) hard-code A4 numbers (595, 842) and fit = 1 in places and will need the same number updates when this
merges forward; `-RAVENINK_TEMPLATE` is read at launch only.

## 9a. Step 1 owner feedback, round 2 (step 1's own PR numbers it 10; here it keeps the step 2 sections' numbers) (2026-12-10): "the pages feel too jiggly, make them more snappy and sharp"

Written without building or running anything; an opus reviewer measures. The owner's words are all there is;
the reading is the orchestrator's (and mine, the owner may correct it): everything that moves the page after, or
against, the fingers is too soft and too long. Candidates, from the measured figures in the review (rubber band
returns in 762 / 664 ms, below-fit snap 797 ms, off-centre pinch from the fit stays centred until 1.54x then
catches up by up to 32 pt): the rubber band (slope 0.55 and a travel of up to a whole viewport), the critically
damped spring (w = 14, 0.5 s to a pixel and a long tail), the zoom bounce (up to 3x past a limit), the glide
after a page is added, and the pinch catch-up. Momentum (the fling) is not wobble and is unchanged.

**Every constant is in one place**: `MovementTuning` (`Physics.swift`), with the old and new values and the
durations in its comment; `RubberBand.stiffness`, `Spring.omega`, `Decay`, `MovementController.pullThreshold`
and friends read from it, so the next round is a number.

| | step 1 | now |
|---|---|---|
| rubber band slope (shown / finger, near the edge) | 0.55 | 0.40 |
| rubber band travel, most it shows | up to the viewport (1194 pt) | 0.30 of the viewport, at least 240 pt (358 pt) |
| shown for 100 / 300 / 600 pt of finger | 53 / 145 / 259 pt | 36 / 90 / 144 pt |
| zoom band slope; farthest past a limit | 0.55; 3x | 0.40; 1.6x (a pinch to 3x past shows 1.25x, was 1.48x) |
| spring-back, snap to the middle, zoom bounce: w | 14 rad/s | 30 rad/s |
| ... to within 0.5 pt, from 100 / 300 pt | 0.53 s / 0.60 s (0.76-0.80 s measured with the tail) | 0.25 s / 0.29 s |
| ... to the 0.1 pt snap (was 0.05 pt) | | 0.31 s / 0.35 s |
| glide to a new page: w | 14 | 26: 0.39 s over 1000 pt |
| farthest a fling carries past an edge before the spring brings it back (3000 pt/s) | 79 pt | 37 pt |
| pull to add a page | 100 pt shown, held 120 ms: 198 pt of finger | **200 pt of finger**, held 120 ms (reviewer: the threshold is measured in finger travel, `MovementTuning.pullFingerDistance`; the firmer band shows it as 65 pt past the end on the iPad, 61 on an iPhone; a 100 pt shown threshold would have needed 347 pt) |

Springs stay critically damped (closed form, exact for any frame time): from rest they never cross the target,
and the controller lands on the target when it is 0.1 pt away and slower than 10 pt/s (the old test was
0.05 pt and 1 pt/s, which kept the camera moving for another 0.1 s that nobody could see). The zoom bounce ends at
3e-5 in log-zoom (was 1e-4: 0.5 pt on a maximum-zoom page).

**Pinch.** The old code put the finger-driven centre through the rubber band, so a page narrower than the screen
(up to 1.54x the fit) was *softly* held centred; when the zoom range opened the band stopped and the centre
jumped to the finger-exact value (the 32 pt catch-up), and on release the leftover offset sprang back.
Now `touchesChanged` splits the finger-driven centre in two: (1) the centre that keeps the first-touched page
point under the gesture's *first* centroid at the current zoom, clamped **hard** into the range for that zoom;
(2) the fingers' own movement since, 1:1 inside the range and through the band past it. (1) is a pure function of
zoom and the range's ends are continuous in zoom, so the centre is continuous: nothing is soft, nothing is
caught up, nothing is left to spring after the last finger lifts. Where the clamp is not active, the point under
the fingers is exact (y always, at a mid-notebook pinch; x from the zoom at which the page covers the screen
across and the finger-exact centre is inside the range). Where it is active - a page narrower than the screen,
or an off-centre pinch just above it - the page cannot follow the finger without showing ground on one side, so
it stays centred, then pinned to the screen edge: the page point drifts from the fingers (44 pt at most for an
83 pt off-centre pinch from the fit, 98 pt for 183 pt off; zero for a pinch about the middle), smoothly (at most
2.4 pt per 1/120 s step in the test pinch) and back to zero as the zoom rises. That is the one place "exactly
under the fingers" is not kept, and it is the cost of "the page stays centred as a pure function of zoom".
A gesture that starts on a band (a finger lands while the camera is past an edge) keeps that overshoot as an offset.
`ZoomBounce`, the edge springs and the glide are otherwise unchanged.

**Tests** (nothing run by the author): `FeelTests.swift`: every spring from rest never crosses its target and
settles within 0.27 / 0.31 s (100 / 300 pt, 0.5 pt) and 0.33 / 0.37 s (0.1 pt), glide under 0.42 s over 1000 pt,
a spring released moving away peaks at v / (w e); the rubber band's shown distance at 100 / 300 / 600 pt and
the 347 pt pull; the zoom band; at 120 Hz on the controller: the edge spring-back (under 0.35 s, monotone, lands
exactly), below-fit snap (under 0.45 s, zoom only rises), zoom bounce (under 0.45 s, only falls to the maximum),
the pull-to-add glide (under 0.5 s); a pinch from 0.7x the fit to 3x about an off-centre point: y exact at every
sample, x exact wherever the camera is free, the drift and the centre never step by more than 4, exact at the end,
reversible to the last digit; nothing moves after the last finger lifts (pinch in the narrow zone, pan when
zoomed in); lifting one finger of two does not move the page. Existing tests moved (the reviewer moved the pull drags back to step 1's 300-340 pt, UI 320 pt, once the pull was measured in finger travel), the zoom-bounce and below-fit assertions use the new band, the spring-back bound is 0.5 s.

**Unsure.** Whether 0.40 / 0.30 / w = 30 is "sharp" or now "dead" on the iPad (all constants above are one-line
changes); the pull (now 200 pt of finger) shows less of the gap past the end; the firmer band shows less feedback at an edge; a fling into an edge
now bounces 37 pt (was 79); the pinch drift in the clamped zone (above); whether the glide at w = 26 over a
whole page (about 11000 pt/s at its fastest) reads as a jump at 120 Hz; the first-frame behaviour when a finger
lands on a band is by construction, not measured; the later PRs (#151-#155) copy `MovementController` call sites
and pull-to-add tests with finger travel of 300-330 pt; with the pull measured in finger travel (200 pt) they still arm, but `PullToAdd.threshold` (step 2+) must become the viewport-dependent `MovementTuning.pullThreshold(viewportHeight:)`.

## 10. Left out of step 2, and what is unverified

Left out: drawing (no Pencil or finger input writes ink: step 3), autosave and any automatic save or load (only the
Debug menu and the launch flags save and load; step 3), tiled or cached ink (deliberately none), page delete and
reorder, strokes drawn live (the store and the buffers support appending a node at a time, the rendering of a live
tail with prediction is step 3), a transform matrix per selection (step 5), highlighter blending (transparent ink
needs the join handling to change), lazy per-page file loading (the format allows it; step 2 loads whole).
Unverified, because the author of this PR could not build or run anything: compilation of everything in PR 2, the
MSL (compiled at launch; `StrokeRenderTests` now compiles it on the Mac), the cubic root finding in float (the
Double version is tested), the join compensation on dense overlapping nodes, 120 Hz and the 12 ms budget on the A12X,
whether the Debug build's Swift is fast enough to build a page's instances without a visible frame (a Release build
is the fair figure), the pixel probes' tolerances against a real screenshot's colour handling, the XCUITest menu
(`ink-menu`; not driven by any test, the flags are), and the new velocity fit's feel against a real finger.

## 11. Step 2 review (simulators, 2026-12-09)

Measured on iPad Pro 11 and iPhone 17 Pro simulators; the iPad itself is still to come. What changed in review:
- *Debug is optimised.* The package targets build with `-O` in Debug as well (`Package.swift`), because the
  owner installs Debug builds. Unoptimised Swift took 2.5 ms to build a 3 000-stroke page's instances and
  18.6 ms for its grid, inside a frame (M-series Mac).
- *The grid is lazy.* A page drawn whole never builds its spatial grid. The culling list is used only
  when the view is narrower than half the page. It used to be rebuilt during flings at the fit for no gain.
- *The distance solves the edge envelope.* It solves G - r r'/2 (exact on the edge for a changing radius),
  and an exact root at a bisection midpoint is kept.
- *The movement fixes.*
  - Lifting one of two fingers at the fit no longer jumps the page sideways.
  - A rotation during a spring back to the fit lands on the new fit.
  - *Merge of the step 1 feedback (2026-12-10):* O2 is gone. It kept one finger from moving the page
    sideways where the page was exactly as wide as the screen, which was the fit before the 0.65 fit; now
    that zoom is about 1.54x the fit and pinning there was a dip nobody asked for. One finger bands sideways
    exactly as two at every zoom, as step 1 (d18a6ded) does, whose movement the owner judged good. (ravenh,
    a UIScrollView with `alwaysBounceHorizontal` off, does not move a narrower page sideways at all.)

Open for step 3:
- *Overlapping nodes over-blend.* The join compensation over-blends where more than two segments overlap.
  With nodes 0.2 r apart, edge pixels are up to 0.3-0.44 too bright and the area is up to 6 % too large at
  2 px/unit; hairpins and zero-length segments reach 0.24. Real Pencil input is that dense. Fix this
  before the pen ships: either an exact per-stroke union (framebuffer fetch on A11+), or resampling to
  nodes at least about 2 r apart.
- *A live stroke cannot use the tail append.* Its last instance keeps the "last segment" flag, so its end
  circle is drawn twice. Keep the live stroke in its own small buffer and fold it into the page at pen-up.
- *The store's API is short for steps 4 and 5.*
  - It cannot splice one stroke into fragments while keeping their place (partial erase).
  - It cannot insert at an index (undo).
  - A transform rebuilds the whole page each time. A lasso should draw the moving selection under its
    own transform, and commit once.
- *The file is whole.* Loading 200 x 3 000 strokes is 140 MB and takes about 1 s each way on a Mac. Load
  pages lazily, save per page, and do both off the main thread.

## 12. Step 3 as built (the pen), and what is unverified

Written without building or running anything (no `swift build`, no tests, no simulator: only `swiftc -parse`). Every
number below is a design value or a claim for the reviewer to measure.

### The step 2 follow-ups

- **F2, the live stroke.** `StrokeStore.live` holds the stroke being drawn outside the page's list and GPU buffers. It is drawn
  from `LiveStrokeBuffer`, a ring of 4 small buffers (more than the 3 frames a layer can have in flight; one is rewritten per
  frame), through the same pipeline and the same 44-byte instances as committed ink, after every committed stroke of the page
  (where pen-up puts it). `commitLive` clears the live stroke and appends the committed one before the next frame, so that frame draws
  the same instances in the same order: no pixel changes. Test: live == committed at every extension, and across the fold.
- **F1, the choice: the exact per-stroke union on the GPU, no spacing rule.** Reasons: a fitter that guarantees node spacing cannot fix
  a hairpin or a sharp corner (segments i and i+2 overlap whatever the spacing: 0.07 to 0.24 over-blend measured in step 2), and a
  join rule exact for one spacing is exact for nothing else. Coverage falls with distance, so the union of a stroke's segments covers
  max(coverage of each) at a pixel. A second colour attachment (R32Uint, read as framebuffer fetch: tile memory on Apple GPUs,
  memoryless on a device, never stored; every pass is built by `MetalContext.makePass`, every pipeline declares it, only ink writes it)
  holds per pixel the stroke's token (20 bits: the stroke's index on the page, the live stroke has its own) and the largest coverage
  written so far (12 bits, rounded up). A segment whose coverage `c` does not exceed the stored `m` writes nothing; otherwise it blends
  alpha `a = s (c - m) / (1 - s m)` over the pixel, where `s` is the ink's opacity times the page's edge coverage: over-blending `a`
  over a pixel covered by `m` leaves `1 - (1 - s m)(1 - a) = 1 - s c`. That holds for any `s`, so a translucent tool needs no change
  (tested at opacity 0.5). The fragment is cheaper than before (one distance solve, no start/end circle compensation); no draw order
  changed (raster order within a pixel is submission order). Different strokes still composite over each other. Test
  (`StrokeUnionTests`): slow dense writing (nodes 0.2 r apart), sharp corners, a hairpin and a 0.3-unit hairpin, dots, zero-length
  segments, a taper, a self-crossing stroke, at 2 and 6 px/unit: GPU against `StrokeGeometry.coverage(of:)` (the exact union in
  Double), no pixel more than **0.05** brighter or darker, covered area within **1 %**. The old `segmentAlpha` is deleted.
  Unverified: that framebuffer fetch behaves on the simulator's GPU and the A12X as designed.
- **F6, the file.** Generation 2 is a directory (`NotebookPackage`): a manifest (pages, paper, stroke counts) and one checksummed file
  per page, every write atomic, page files before the manifest. `NotebookStorage` is a `PageStrokeSource`; the store attaches to it, so
  opening reads no strokes. `ensureLoaded` (synchronous, called by the renderer, the pen and every writer before touching a page) and
  `prefetch` (background read, applied on the main queue, announced as `.loaded`, which is not an edit and does not redraw) read a
  page. `Autosaver` saves what changed: 1 s after the last change and at most 5 s after the first unsaved one, dirty pages only,
  snapshot on the main thread (arrays share storage), encode and write on its own queue; the app flushes it on resigning active. Version
  1 (one file) is still read (`NotebookFile.load` reads both) and still written by the debug save; a newer version is refused; damage
  is an error; an unreadable page shows empty and is listed. Pen-up costs a set insertion and a timer.
- **F5.** `PullToAdd` asks to be called at the end of the dwell (injectable clock and scheduler), so a resting finger arms the hint; the
  view controller observes it. **F4.** `StrokeGeometry`'s header documents the distance as exact on the edge and an upper bound far from
  it; `touches(_:disc:reach:)` inflates the radii by the tool radius and tests the sign (what steps 4 and 5 use).

### The builder pipeline (`StrokeBuilder`, pure and deterministic; constants are named in the file)

1. Samples in view points are mapped to page units through the camera in force at each sample's own time (`CameraHistory`, fed by the
   movement driver), onto the page under the first sample (within 6 units of its edge; a start in a gap draws nothing). The stroke may
   run off the page; the page's own antialiased edge clips it.
2. *Dead zone*: a sample nearer than half the tolerance to the last accepted one is dropped (a tap stays a dot, sized by its strongest
   force). A jump longer than 24 units is filled with interpolated samples. Tolerance = 0.2 view points / zoom, clamped to 0.02-0.12
   page units.
3. *Fit instead of a smoothing filter*: a chain of quadratics with end nodes on samples. The open span is refitted at every sample (least
   squares for the control node, parametrised by arc length) keeping the entering tangent (C1) while that fits within the tolerance, free
   otherwise; it closes at the previous sample when it no longer fits, or exactly at the sharpest corner (turn >= 0.9 rad over a window
   of max(0.5, 0.35 x thickness) units) with the tangent released, so corners stay sharp. Limits: 96 samples, 24 units of chord, 40 of
   arc. No filter means no lag and no rounding; jitter below the tolerance is absorbed. **Error bound: every input sample within 1.5 x
   tolerance of the centre line** (tested), far fewer nodes than samples (tested: under a quarter on a circle).
4. *Radius per node* = thickness / 2 x pressure curve x taper at both ends. Force is smoothed along the stroke (a running value pulled
   towards each sample by 1 - exp(-d / L), L = half a thickness). The control node's radius makes the radius along the segment pass
   through the radius at the middle sample.
5. *Stability*: positions of closed spans never change; radii change only within the taper length of the head and while a force estimate
   is outstanding (<= 0.5 s). A closed span is frozen when both are past. The line the live stroke shows is always the one pen-up would
   commit (the end taper is on the live tip), so lifting changes nothing; a repeated last sample is dropped. The tail the live stroke
   may still change: the open span (<= 24 units, 96 samples), the closed spans not yet frozen, and the taper length. Tested: frozen
   nodes bit for bit, positions before the open span.
6. *Predicted touches* are added to a copy of the builder's tail: a provisional tail that the next batch replaces and pen-up never commits.
7. *Late force*: `touchesEstimatedPropertiesUpdated` carries the estimation index; the builder replaces that sample's force and recomputes
   forward; the freeze waits for outstanding estimates (<= 0.5 s). Altitude and azimuth are recorded on every sample for later nibs.

### Pressure, sharpness, thickness (how each slider maps)

- **thickness** (0.1-5 page units, default 2.2; owner 2026-12-11, was 0.4-16; a saved value is clamped into the range, so 8 becomes 5): the line's diameter at neutral force. Page units, never times the zoom (tested at 3 zooms). The slider is linear and prints one decimal. A 0.1 line is radius 0.05 (0.026 at the lightest force): the shader's one-pixel ramp gives its centre line at least 0.5 coverage at any zoom, so it is faint but never gaps or vanishes (tested at 1 and 4 px/unit). The fit tolerance is also capped at half the thickness (0.05 at 0.1; no change from 0.24 up), so the fit error is never wider than the line.
- **pressure sensitivity** s (0-1, default 0.5): width factor = 2^(s x e(x)), x = (force / 0.55)^0.8 clamped to 0..1 (the force
  is a fraction of the Pencil's maximum; normal writing is 0.1-0.4, so the curve spends its range there). e is the smooth quadratic
  through e(0) = -0.96, e(0.4) = 0 and e(1) = log2 3.4, measured from neutral: e = 2.62 (x - 0.4) + 0.54 (x - 0.4)^2 (slope 2.2 at no
  force, 3.4 at firm force, never reverses). s = 0 is constant width; s = 1 is 0.51x at no force, 1 at x = 0.4 (neutral) and **3.4x** at
  x = 1 (owner 2026-12-11: "a bit higher"; it was 2.7x from a straight exponent 2^(2.4 s (x - 0.4)), light end unchanged); s = 0.5 is
  0.71-1.84x (was 1.65x). Decorators: `ClampedPressureCurve` (0.3-4, the top was 3) and, for
  input with no force (a finger), `SpeedThinningCurve`: 1 at rest down to 1 - 0.45 s at 900 units/s. A factory stacks them.
- **tip sharpness** k (0-1, default 0.35): both ends taper over 2.5 x thickness x k from 1 - 0.92 k of the full radius (smoothstep): 0 is a
  round blunt end, 1 a fine point.
- **colour**: eight swatches and the system picker. All four persist in UserDefaults (`ravenink.pen.v1`).

### Input, palm rejection, interruptions

`StylusGestureRecognizer` takes `.pencil` (and `.direct` for the finger-draw mode) and reports every coalesced sample, predicted samples, force with
the estimation index, altitude and azimuth. `MovementGestureRecognizer` takes `.direct` only. `TouchArbiter` (pure) decides roles: a contact radius
of 40 points or more on a lone finger is a palm (24 as written; changed in review, §13); fingers moving the page together (a pinch) and a finger landing beside one have a palm size of 70, and a lone finger held at 40-70 joins a pinch when a second finger lands (owner, iPad: step 3's zoom regressed because a pressing thumb, 41.6, dropped out of the pinch); while a Pencil is down and for 0.4 s after it, a finger that lands is ignored for its life, and
fingers already down stop moving the page (the movement is cancelled, no momentum); pencil-only (default on): fingers move the page; off: a lone
finger draws, a second finger turns both into moving fingers. **A stroke in progress is committed with what it has** when a second finger lands, the
Pencil comes down over a finger stroke, the app resigns active, the tool changes or the system cancels the touch; the one exception is a finger
stroke of under 0.15 s and 3 view points when the second finger lands (the first finger of a pinch), which is dropped.

### Latency (the plan's big risk) and what was done

Measured by the HUD and the readout: touch-to-present (from the newest sample a frame drew to the drawable's `presentedTime`, same clock as touch
timestamps), samples per frame, predicted count, pen-path CPU per frame (mean and worst). Cheap wins, each behind `LatencyPolicy` (debug menu "latency"):
predicted touches drawn as a provisional tail (default on); samples consumed at the start of the display link's tick, merged into one batch, so the
builder runs once per frame and the frame draws the newest sample (default on; off consumes on arrival); `maximumDrawableCount` 2 instead of 3 (written as
default 2; the review made 3 the default, §13); the display link asks 60-120 Hz with 120 preferred. No private API. Not built: a front-buffered live layer drawn on the touch callback, and
the live stroke on its own thread. The iPad decides.

### What the iPad must show

Latency against PencilKit (same iPad, same stroke, the HUD number against a screen recording at 240 fps if possible), the pressure feel (the constants are
mine: change them in `ForceResponseCurve`), palm rejection with a real hand (40-point palm radius alone, 70 in a pinch, 0.4 s grace; the HUD's "touches" line shows the largest radius read), tilt recorded (no nib uses it yet), 120 Hz
while writing, 2 drawables not stalling, writing at 3 000 and 10 000 strokes, the sharpness slider's look at the owner's writing size, autosave and
relaunch.

### Memory per 1 000 real strokes (estimate; the reviewer measures)

About 9 nodes a stroke at the default tolerance: 9 x 12 B + struct and array overhead is about 0.2 MB per 1 000 strokes in the store, 0.3 MB of GPU
(4 segments a stroke x 44 B, with growth room), plus the grid when zoomed in: about 0.5 MB per 1 000, as for generated strokes.

### Left out of step 3, and every unsure spot

Left out: a front-buffered live layer; the eraser and lasso (steps 4-5); `StrokeStore` splice/insert-at-index (F3, step 4); highlighter and other nibs;
stopping a coasting page when the Pencil lands (the camera history keeps the ink right instead); a notebook library and naming.

Unverified (nothing was built): every line of Swift and MSL compiles; framebuffer fetch of R32Uint beside fixed-function blending on attachment 0
and `.memoryless` on the device; the 12-bit/20-bit union state; the 0.05 and 1 % bounds against the float shader; that every pipeline needing the
union attachment declared (a validation error would name it); `touchesEstimatedPropertiesUpdated` delivery on a recognizer; the simulator's
synthesized touches reaching the stylus recognizer as `.direct`; the UI tests' pixel and timing assumptions (the screenshot during the hold, the
toolbar region excluded); the 1 ms pen CPU budget; the autosave debounce under a real hand; whether two drawables stall at 120 Hz; the feel of every
constant above; popover sliders found by `adjust(toNormalizedSliderPosition:)`; the debug "load from Documents" menu over a lazily loaded store.

## 13. Step 3 review (simulators, 2026-12-09)

Measured on iPad Pro 11 (M5) and iPhone 17 Pro simulators and with `swift test` on an M-series Mac; no iPad, no
Pencil. The XCUITest synthesizer cannot make `.pencil` touches, so the Pencil path (force, late force, prediction,
estimation indices) was driven at the `PenTool` / `StrokeBuilder` level with recorded-style sample streams, and the UI
tests draw with a finger ("pencil only" off). What changed in review:
- *The free fit never fitted.* The least-squares control node was used as an absolute point instead of an offset
  from the span's start, so every span after a corner stayed tied to the old direction: a straight line after a
  70 degree turn became 15 short wobbling spans. A corner whose span fails one sample past it is now still cut there.
- *Tapers.* The radius is a quadratic along a segment, so a taper inside a long span was stretched over half the span
  (start taper 12 units instead of 1.9 at sharpness 0.35, 5.5 at 1) with a 4-11 % bulge after it. Spans are now cut
  (de Casteljau, same curve) where a taper begins and ends. A press with a few hundredths of movement was a speck of
  40 % of a tap's dot; tapers fade in over the first thickness of length.
- *The simulator cannot read a render target.* The union shader made no pipeline there and nothing drew at all. The
  stroke shader is compiled without framebuffer fetch where the device refuses it (each segment composites on its own,
  the step 2 look); the HUD and readout say `union exact/off`. So the simulator UI tests do NOT exercise the union;
  `swift test` on the Mac GPU does.
- *Palm radius 40, not 24.* iPads report radii in steps of about 10.4 points: a thumb or a flat panning finger reads
  31, the simulator's finger 32.7. With 24 no finger moved the page (15 of 16 gesture tests failed).
- *Three drawables by default.* With two, the worst frame's CPU while writing over 3 000 / 10 000 strokes was 10-26 ms
  (waiting in `nextDrawable`), with three 3-4 ms. Two stay in the latency menu for the iPad to judge.
- *Stroke ids.* The manifest keeps the next free stroke id; a store attached to a lazily read notebook issued ids from 1
  and reused ids of pages not read yet.
- *Smaller:* the simulator SDK has no presented handler (touch-to-present there is GPU completion); a failure message
  shown at launch had a zero frame; on a phone the toolbar sits below the Dynamic Island and the debug row has its own
  line. Tests: pen UI tests pan with two fingers when one finger draws, count strokes over the calibration pattern,
  play paths the synthesizer plays in real time (dense paths arrive as one coalesced event).

Measured (head after review):
- Width on the page: the same stroke drawn at 0.9x, fit, 2x and max zoom has identical radii (1.1000 constant pen;
  0.8325-1.2278 default pen) and ink area within 0.3 %; the zoom changes only node density (35 -> 51 nodes) and the
  centre line within the tolerance (0.18 / 0.12 / 0.08 / 0.024 units). UI: 3-unit line 3.0 +- 0.2 units at fit, 2x, max,
  and a fit line seen zoomed in, iPad and iPhone.
- Pen-up: 0 changed pixels between the last live frame and the committed stroke (blunt, default, sharp); with a
  prediction only the predicted tail goes. The open span re-fits while writing: pixels up to 10-13 units behind the head
  move by up to 0.12 units (the tolerance; about 0.3 px at the fit on the iPad); frozen nodes never change.
- Union (Mac GPU) against the exact CPU union, nodes 0.2 r apart, corner chain, zero-length, hairpin, self-crossing,
  taper, builder output, at 1-16 px/unit: worst over/undershoot 0.0064, area within 0.04 %.
- PR 2's per-frame bar trace with 3 000 strokes: worst 0.086 px from the camera (0.08 before) over pan, fling, pinch,
  below-fit and max bounce, rotation, pull to add, slow pan; fling through 200 x 3 000: no frame without ink.
- Pen path CPU (Mac, -O): about 1 us per 2-sample batch at 300 / 3 000 / 10 000 strokes; pen-down 4-13 us, pen-up
  2-4 us (O(1)); undo 60 / 143 / 464 us (O(n), F3). Simulator while writing: 0.08-0.13 ms per frame, 3.5-4.5 samples.
- 200 x 3 000 notebook (140 MB package): first frame 0.51 s (empty 0.50 s), 23 MB at open; one dirty page + manifest
  saves in 5 ms off the main thread.

Open (for the author): stop a coasting page when the Pencil lands, and stamp recorded cameras with the frame's
presentation time (a sample is mapped with a camera about a frame newer than the one on the glass); fit the radius as
well as the position (pressure is quadratic over a span of up to 24 units on a straight line); a page going from 0 to N
strokes is lost if the app dies between its page file and the manifest; the thickness slider is linear 0.1-5; `ContentMatrixTests.testInkStaysOnThePageAfterEveryMovement` fails about half the runs after rotating, on the
step 2 head too (simulator screenshot timing).

## 14. Step 4 as built (the eraser), and what is unverified

Written without building or running anything (no `swift build`, no tests, no simulator). The author ran `swiftc -parse` and, because it builds
nothing, `swiftc -typecheck` on InkCore, InkCore + InkRender + their tests (as one module) and the whole app against the iOS simulator SDK: every file
type-checks. No test was run. Every number below is a design value or a claim for the reviewer to measure.

### The step 3 follow-ups (commits titled "ink step 3 follow-up")

- **A Pencil on a coasting page.** `MovementDriver.stopMomentum()` (a no-op by default; `MovementController` ends a fling's momentum and the free phase
  unless a spring, a bounce or a glide is on its way somewhere fixed). `StylusGestureRecognizer.onPencilDown` calls it at the touch's own time, not a frame
  later. `CameraRecorder` stamps cameras the movement step makes with the frame's `targetTimestamp` (`RenderCoordinator.cameraStamp` brackets the step);
  a camera a finger sets keeps the clock's time (no finger moves the page while the Pencil is down).
- **Radius bound in the fit.** A span grows only while the radius its quadratic draws at every interior sample is within `radiusTolerance` (6 % of the neutral
  radius, at least 0.01 units) of the radius the sample asks for (`StrokeBuilder.radiusError`, checked on the span as it will be emitted, cut at the tapers); a span
  that fails closes one sample earlier. Cost: a few more nodes where the pressure varies; the pen CPU budget (1 ms per batch) is for the reviewer to re-measure.
- **Storage.** `NotebookStorage` lists `pages/` when it opens: a page is read if the manifest count OR a file says it has strokes (a page that went from
  none to some and died before the manifest keeps its strokes); a file removed before the manifest reads as empty. `Autosaver` never writes a page the store
  could not read (`unreadablePages`): its edits stay in memory, `heldBackPages` and `held=` in the readout say so, the damaged file is left for the owner.
- **Thickness slider** goes through `SliderScale`: logarithmic on the old 0.4...16 (1-3 units took 30 % of the travel), linear since step 3 trimmed the range to 0.1...5 (1-3 units have 41 % of a linear slider, 28 % of a logarithmic one; the same slider the owner approved on step 3). The eraser's size (3...150) keeps the logarithmic scale. **Launch flags** (fill,
  calibration) apply only when the run created the notebook (`NotebookStorage.wasCreated`).
- **F3.** See "Edits" below.

### Edits (F3): store, grid, journal, GPU

- `StrokeEdit`: changes ascending and non-overlapping (touching ones merge), each "these strokes at this index of the list before the edit are replaced by
  those". A splice is `[original] -> pieces`; an insert is `[] -> strokes`; a removal `strokes -> []`; a replacement or transform `old -> new` with the same
  id. `inverse` swaps the sides and re-bases the indices; `fits` checks it against the list (an undo against a page that moved on applies nothing and says so).
- `PageStrokes`: no position table. Each stroke has a z key (Int64, strictly increasing, 2^24 apart when appended; strokes inserted between two others are
  spread in the gap; when a gap runs out, one pass renumbers). `index(of:)` is a binary search over the keys. The grid is keyed by stroke (the low 32 bits of
  the id) and an edit adds and removes the strokes it touched. An edit with up to 6 changes moves the list's tail once per change; more are one merging pass.
  The cost of an edit: the strokes touched, plus a memory move of the stroke and key arrays (about 0.3 MB at 10 000 strokes). It is not O(1), and the plan
  says so: it is the strokes touched times the move, never a rebuild of the indexes or the grid (`gridBuilds` stays 1; tested).
- A journal of the applied edits (kept: 512) with a sequence number and an epoch (a clear starts the epoch over). `StrokeChange.spliced` announces edits that
  are not removals, replacements or transforms; every change is in the journal.
- GPU (`PageStrokeBuffers`): the instance buffer is append-only; `runs` (start, count per stroke, parallel to the page's strokes) say where each stroke is.
  At the start of a frame that draws the page the mirror replays the journal: a stroke that comes in is written at the tail, one that goes out is dropped from
  `runs` (its instances are dead). The page draws every instance in order while only appends happened (`isPristine`), else through an index list in z-order
  (a ring of 4 buffers rewritten when the page changed; the same vertex code), so a piece lands exactly where the stroke it replaces was. At high zoom the window
  list is built from the grid's strokes in z-order. **No frame can show half an edit**: all pending edits are applied inside `update`, before the page's draw is
  encoded, on the one thread that encodes frames, and the eraser runs in `onFrameStart` (before the tick's draw), so the frame after a sample shows the strokes
  gone and their pieces there. **Dead instances** are freed by compaction (a rewrite into a new buffer, same strokes, same order, same pixels) only when the
  display is idle and no gesture is in progress, when at least 2048 are dead and a quarter of the live ones (or 65 536), one page per idle hop. The stroke token of
  the union shader now comes from the stroke's id, not its place, so pieces and undone strokes keep it.
- Counters in the HUD and readout: `rebuilds` (whole-page builds; an eraser gesture must not move it), `edits`, `dead`, `compactions`.

### The eraser

- **Tool.** `EraserTool` is a `Tool` made by `ToolFactory`; the input path is unchanged. Touch arbitration is unchanged: the Pencil erases, a finger erases only
  with "pencil only" off, two fingers move the page. A finger touch of under 0.15 s and 3 points that a second finger interrupts (the first finger of a pinch) is
  taken back, as the pen drops it. `UIPencilInteraction` (double tap; squeeze on iOS 17.5+) follows the system's preferred action: switch to the eraser (and back
  on the next), switch to the previous tool, anything else ignored (orchestrator's addition; `ToolController.perform(_:)` is the seam, tested without UIKit).
- **What it erases.** At touch-down the disc under the ring; then, for every real coalesced sample, the capsule between it and the one before (a fast move leaves no
  gap); predicted samples are never erased with and the ring stays on the newest real sample. All the samples of a frame are cut against each page their bounds reach
  in one `StrokeStore.splice`. Candidates come from the grid (cells touched by the capsules' bounds; strokes' grid bounds already include their radius).
- **Size** is a diameter in page units (3 to 150, default 18, logarithmic slider, persisted in `ravenink.eraser.v1`); it is never multiplied by the zoom, the camera
  of each sample's time only places the sample. **Precise** (default: the orchestrator's choice) and **stroke** modes are a segmented control in the popover.
- **Ring.** `ToolCursor` holds centre and radius in page units; `CursorRingRenderer` draws it in the same pass after the pages, through the same camera: a faint tint
  inside a light ring whose OUTER edge is the erased area's edge (half coverage at exactly radius x zoom device pixels), with a dark halo outside it. It appears with
  the first frame after touch-down and goes at lift or an interruption.
- **The cut (`EraserCutter`).** The circle of the ink at parameter t meets the capsule (radius R, axis a-b) exactly when f(t) = distance(c(t), axis) - R - r(t) < 0:
  the ink inflated by the eraser's radius, compared by sign near the edge (review F4). Per quadratic segment f is sampled (spacing from R, the radius and the graze
  depth so no dip deeper than the graze is missed) and each sign change bisected to 1e-9 in t; spans merge across segments. Stated bounds: **the pieces hold no ink
  inside the capsule** (each kept circle lies outside it, the cut end's cap tangent to its edge), and **ink is removed beyond the capsule only along one stroke radius of
  centre line at each cut** (plus a dropped sliver). A piece is the same quadratics over the kept parameters by de Casteljau on (x, y, radius) together: whole segments
  keep their original nodes bit for bit, the radius profile (pressure, taper) is exactly the original's. **A cut through a taper** leaves the radius the taper had there:
  a round end of that radius; the piece that holds an original tip keeps its taper. **Rules:** a stroke the eraser reaches by less than the graze (0.4 view points / zoom,
  clamped 0.02-0.3 units: at most 0.4 px of ink stays inside the ring) is left alone, not cut (no sliver, no hairline gap); a piece whose centre line is shorter than
  max(0.4 units, half its largest radius) is dropped; a dot is a circle; stroke mode removes a stroke the capsule reaches by more than the graze.
- **Undo.** One `EraseCommand` per gesture (touch-down to lift) holding the frame-sized edits in order; `perform` at lift does not re-apply. Undo applies the inverses in
  reverse (exact original strokes, ids, z-order), redo applies them again. Cost: one `StrokeStore.apply` per frame's edit (a few hundred for a long gesture; the unit test
  prints it). Autosave sees every edit (the autosaver's default branch).
- **Numbers on screen.** `eraserCpuMs` (mean per batch since touch-down), `eraserWorstCpuMs`, `eraserCandidates` (the last batch), `eraserCut`, `eraserRemoved`,
  `eraserFragments`, `tool`, `eraser=size/mode`, `ring`.

### What the iPad must show

The ring's look and lag on the glass at 120 Hz with a real Pencil (it follows the newest real sample, so it sits one frame behind the tip at most); whether erasing
across 10 000 strokes on the A12X keeps the pen path budget (the Mac figure is in the unit test's output; the A12X is about three times slower); the memory move per edit
on 10 000 strokes; the double tap and squeeze actions; palm rules with the eraser; the look of cut ends (round caps tangent to the ring) and of the graze rule; fill cost
of the index-list path against the plain path at 10 000 strokes.

### Left out of step 4, and every unsure spot

Left out: lasso (step 5); a "pixel" eraser that shrinks ink instead of cutting its centre line; erasing images; a gesture-level composed undo record (undo applies each
frame's edit); eraser size shown as a number on the ring.

Unverified (nothing was built or run): that every line of Swift and MSL behaves (type-checked only); `UIPencilInteraction`'s delegate calls and the two preferred-action
properties on the installed SDK (they type-check); the shape of `UIPencilInteraction.Squeeze`; the ring's pixel diameter on the simulator within 3.5 px; that the 6 % radius bound
keeps the pen path under 1 ms; that `swift test`'s 10 000-stroke eraser cost is under 1 ms (the test asserts it); the UI tests' pixel and timing assumptions (the
screenshot taken during a hold, the inner 60 % band, the popover's segmented control found by `segmentedControls["eraser-mode"]`, closing a popover by a tap at the
screen's corner); the sample interval the synthesizer plays; the guess that the rotation flake in `ContentMatrixTests` comes from no frame being drawn after a layout
that changes only the drawable size (`viewportChanged` now asks for one: speculative, nothing in the code proves it); `StrokeBuilder.radiusError` on corners with a taper cut.

## 15. Step 4 review (simulators, 2026-12-09)

Reviewed on iPad Pro 11 (M5) and iPhone 17 Pro simulators (iOS 26.5) and the Mac GPU; no iPad, no Pencil. §14 stands as written except
where this section corrects it (undo, the rotation flake).

- **Builds.** Package, app, tests built as written (no compile error). One step-3 test still expected only the pen from the factory.
- **Undo is now one folded edit per page** (`StrokeEditComposer`): the gesture's frame edits are folded at lift (originals keep their z keys,
  pieces get keys inside their stroke's gap, so originals and survivors fall into runs between untouched strokes; binary search over the
  keys places each run; the result is checked with `fits`, and a page whose keys were renumbered during the gesture keeps its edits one by
  one). 10 000 strokes, a 459-frame gesture: undo 14 ms plus a page rebuild (the 480 edits overflowed the 512-entry journal) became
  0.7 ms (store) + 0.6 ms (mirror), no rebuild; lift pays 0.7 ms (Mac, -O). Tested over 12 random gestures that cross a page edge and scrub.
- **The rotation flake** (ContentMatrix, since PR 2) was the test: the readout reports landscape when the app lays out, and the system then
  animates the window for about half a second; a screenshot in that time shows the app's (correct) last frame rotated by the compositor.
  Evidence: 0.48 s after the readout said landscape, frame count 62, bars missing; 0.55 s later, still frame 62, every bar 0.0 px from the
  camera (6 runs). The test now waits for a still screen. The speculative `viewportChanged` frame request was reverted.
- **The grid** of the pages in view is built at the idle moment (it was built by the first eraser touch: 1.4 ms Mac, about 10 ms on an A12X).
- **Measured.** Same-frame removal (engine level, 3 000 and 10 000 strokes, every frame rendered and read back): no ink deeper than graze +
  1.5 px inside the swept area in any frame, the mirror equal to a fresh build byte for byte in every frame, nothing reappears; outside
  the swept area plus two stroke radii at most 2/255 differs (pieces get their own union tokens). In the app (finger, 3 000 and 10 000
  strokes, whole drawable read back each frame): the same, plus the ring is drawn in every frame from touch-down and gone in the frame after
  lift, and the first frame after a still touch-down already shows the disc erased. Band width on the page 22.000 units (size 20 + 2 r) at
  zoom 0.9, fit, 2x, 8.4, 11.8. Eraser CPU per batch at 300 / 3 000 / 10 000 strokes (Mac -O): mean 0.008 / 0.030 / 0.077 ms, worst 0.07 /
  0.39 / 1.0 ms; mirror and draw plan 0.005 / 0.043 / 0.141 ms per frame (the z-order list is rebuilt from the runs, O(live instances), in each
  edited frame). Compaction runs at idle: 0.3-0.8 ms per page. Pen per batch 2.4 us (1.5 us at step 3) with the 6 % radius bound; pressure
  detail on a 60-unit straight line: 7 nodes before, 15-83 now, and the width range follows the force.
- **Open for the author / the iPad.** See the review notebook page; the A12X figures are estimates (about three times the Mac).

## 16. Step 5 as built (the lasso), and what is unverified

> **Owner feedback of 2026-12-12 changed the lasso's behaviour (§16a):** the selection is an area (the loop closed by a straight line), shown as its dashed outline; no
> automatic menu (a tap inside the area brings it); a tap never picks a stroke; no rotate handle. Where this section says box, tap-to-pick, rotate handle or automatic menu, §16a wins.

Written without building or running anything: the author ran `swiftc -emit-module` / `-typecheck` on InkCore, InkRender, the three test targets (InkCore, InkRender, the
UI tests) and InkUI and the app against the iOS simulator SDK, and every file type-checks. No test was run; no shader was compiled (the MSL is compiled at launch and by
`swift test`); every number below is a design value or a claim for the reviewer to measure.

### The step 4 follow-ups (commits titled "ink step 4 follow-up")

- **The draw list of an edited page is persistent** (`PageStrokeBuffers`). Built from the runs once (the first edit that is not an append), then every edit patches it in place
  exactly as it patches `runs` (`orderStart` = where each run's first index is in the list): in place per change for up to 6 changes (last change first), one merging pass
  (chunk copies, no per-element loop over untouched runs) for more. List elements written or removed are the instances of the strokes touched (`orderElementsPatched`, tested
  exactly against the edit). What is still O(live instances) is two memory moves of 4 bytes an instance: the tail of the list inside a patch, and the copy of the list into the
  next buffer of the ring (a frame in flight never reads bytes being written): about 18 us at 90 000 instances on a Mac, estimated 60 us on an A12X, against 0.14 ms (0.4 ms) for
  the element-by-element rebuild before. The window list (zoomed in) is unchanged: it is rebuilt per edited frame from the grid's cells in view.
- **Pieces share their original's union token.** `Stroke.group` (the id of the stroke it was cut from, or its own id; `Stroke.piece(id:nodes:)`); the instance token comes from
  the group, so overlapping pieces of a loop are the union of their ink, as the original was (translucent ink shows it in the render test). The group is in the notebook file as an
  extension of the page payload (tag 1; older readers skip the bytes), so it survives a relaunch.
- **A finger's first erase is held** until the touch is more than the first finger of a pinch: 3 points of travel or 0.15 s (`PenTool.accidentalTravel` / `accidentalDuration`),
  then everything kept is erased at once. The rule and its delays: a tap erases at lift (its own length, 60-120 ms); a finger that rests erases at 0.15 s (the tool asks its environment
  for a callback, `ToolEnvironment.schedule`: no event or frame is needed); a finger that moves erases in the first or second frame after 3 points. A second finger before that
  discards what was kept: nothing was ever cut, nothing is restored (the old 0.15 s flash is gone). The ring shows from touch-down. The Pencil never holds back.
- **`NotebookViewController` is wiring again**: `IdleWork` (one piece per main-queue turn, in priority order, over small `IdleTask`s: selection layer, neighbour pages, compaction, grids),
  `PencilInteractionAdapter` (the UIKit delegate, mapping to `PencilShortcut`), and tools are named by `ToolID` (a typed identifier; string literals still convert;
  `ToolController.perform(_:eraser:fallback:)` takes `ToolID`s).

### Rules fixed in this step

- **Selection (at lift of the loop).** The loop is on the page under its first sample (page units, drawn dashed and closed through the camera, `ToolCursor.loop`, `OverlayRenderer`); it is
  filled by the NON-ZERO winding rule into a bitmap (`LassoMask`: about 256 cells across, never finer than a page unit), so a self-crossing loop holds both lobes and a loop drawn twice
  round still holds its inside. A stroke is selected when **at least half of its centre-line length lies inside** (`StrokeSelector.selectedShare`); each segment counts whole, judged by its
  middle (long ones by up to four points of it); a dot by its centre. Candidates: the grid's cells under the loop's box, or the whole list when the loop covers a quarter of the page's
  cells or more (no sort of a huge candidate list). A touch of under 8 points and 0.6 s is a tap: it selects the topmost stroke within 10 view points, else clears the selection and, if the
  clipboard holds ink, offers "paste" where it landed. Budget 4 ms for 10 000 strokes on a Mac (a unit test asserts it).
- **Moving.** A touch that starts on the box or a handle (24-point reach, 8 points of slop round the body) grabs it, with the Pencil or one finger, also in pencil-only mode (`Tool.claimsTouch`
  to the arbiter; a lone finger on the selection is the tool's, a second finger turns both into movement). Nothing happens for the first 3 points (a pinch's first finger lets go having done
  nothing). Body: translate. Corner: **uniform** scale about the opposite corner, by the finger's position along the diagonal (0.05 to 40). The handle above the top edge: rotate about the middle. All
  three are one `Similarity2D` (a, b, tx, ty): every node moves by it and **every radius is multiplied by its scale**, so stroke widths scale with the ink and ink stays a similarity transform of
  itself (exact in the unit tests, incl. radius); rotation falls out of the same four numbers at no extra cost in the store, the shader or the commands. After a drop the box is the axis-aligned
  box of the result again (a rotated selection's box turns upright). Tapping outside, switching tool, or any undo drops the selection.
- **z-order.** A moved, resized or rotated selection comes to the FRONT of its page at the drop (what the drag showed); undo puts every stroke back at its old place; a paste and a duplicate are on top.
  The drop is ONE edit through the store (the selected strokes out in place, their moved versions in at the end, same ids) and one `TransformCommand`; the key of each stroke is renumbered
  inside the page's gaps as for any insert.
- **Across pages.** The selection is on one page (the loop's). While dragged, the layer draws it on the page under the selection's middle (`targetPage`; over a gap, the nearest page by y), clipped by
  that page's edge as all ink is; the box and handles are drawn unclipped, wherever the selection is. At the drop the strokes go to that page in its units (the transform, then the shift between
  the pages' origins), on top; ink that stuck out of the page is clipped there as everywhere else, so a selection that straddled two pages shows only its part on the target page after the drop
  (the one visible change a drop can make, and it is what the drag already showed). Undo restores both pages.
- **Paste.** Centred on the tap point that offered it (or the middle of the view, `pasteAtViewCentre`), on the page under it (nearest page if in a gap), moved the least that keeps the box inside the
  page when it fits (a box larger than the page is centred on it), as the new selection, new ids, groups kept among the pasted strokes. Duplicate pastes the selection 24 units down and right of itself
  (clamped the same way) and does not touch the system pasteboard. Cut = copy + delete as one step ("cut"). Each of move, resize, rotate, delete, cut, paste, duplicate is one undo step that restores ids and
  z-order exactly; the autosaver sees them as any edit.

### The scheme that carries thousands of strokes (nothing is committed per frame)

1. **Hidden set.** `SelectionState` (an observable value, like `ToolCursor`) holds the selection, whether it is lifted, the transform and the target page. While lifted, the selected stroke ids are
   `hidden(on: page)`; `StrokeRenderResources` gives them to the page's `PageStrokeBuffers.setHidden` (a revision number, no set comparison per frame) and the page's draw list is built from the runs with
   those positions skipped. Nothing is written in the instance buffer; the page's runs keep the hidden strokes (a lift is a list build once, O(live instances), not per frame). An edit while strokes are hidden
   (the drop) rebuilds the list once instead of patching.
2. **Selection layer** (`SelectionLayer`). Its own instance buffer, the same 44-byte records and union tokens as the page's, built once per selection at the idle moment (`SelectionLayerTask`; a lift that comes
   first builds them in its own frame, never draws without them). It is drawn through the same stroke pipeline after the page's own ink (and under the live stroke) with `PageUniforms.transform` = (a, b, tx, ty):
   the stroke vertex stage maps every node and scales every radius (a uniform-control branch; the identity every other draw has takes the old path bit for bit). A frame of dragging is one draw call and four
   floats whatever the number of strokes. The layer is clipped by the target page's edge through the same `edgeCoverage`.
3. **The drop** is one command; `SelectionController.endDrag` only records it, and `flush` (the next main-queue turn, after the frame that shows the last position, and at the start of every entry point that reads
   strokes: a touch, undo, copy, the app resigning, claim of a touch) applies it. **No frame can show strokes missing or twice**: the page's draw list and the layer are chosen from one `SelectionState` read inside
   one `encode`, on the one thread that encodes frames; "lifted" turns the hidden set and the layer on in the same state change, and the drop turns both off in the same state change as the store edit (one main-queue
   block, no frame between), the mirror replays the edit inside the next frame's `update` before its page is encoded; until the commit runs the layer keeps drawing the selection at its final place, never a blank
   frame. Lifting with the identity is the page's own picture bit for bit (render test, tolerance 0); a transformed layer equals the strokes transformed on the CPU (tolerance 2/255: float32 on the GPU against
   Double then Float); the frame after the drop equals the frame before it within the same 2/255 and builds nothing: the layer's instances are kept and the move is carried (`SelectionState.layerBase`), so a lift
   right after a drop does not rebuild either. Widths and antialiasing cannot change: it is the same shader on the same instances.
4. **Cost of the drop** (the transform edit through the store, one command, the mirror's replay in the next frame): measured by `dropMs` (HUD, readout) and printed by the 5 000-stroke unit test. A bulk edit (over 1 024
   strokes) throws the page's grid away instead of removing and inserting each stroke in its cells (a scan of 100 entries a stroke on a dense page, more than a frame), and the idle moment rebuilds it (`GridBuildTask`).
   Whether the drop plus the mirror's write of 45 000 instances (5 000 strokes) fits a frame on an A12X is for the iPad to say; the commit is already outside the frame that shows the last position.

### The page-item abstraction (how an image joins in step 6)

`PageItemSet` (items of one kind on one page: kind, page, count, bounds, `relocated(by:onto:)` -> a command and the set afterwards, `removal`, `clipItem`), `ClipItem` (a copy off the page: bytes, `pasted(onto:offset:)`),
`PageItemHandler` (what a loop or a tap selects of its kind; reads a clip item) and the `PageItemRegistry` that the controller asks. `StrokeSet` / `StrokeClip` / `StrokeItemHandler` are the stroke kind. The selection, the
box and handles, the tool, the commands (`StrokeEditCommand` and `CompositeCommand` as the composite when a selection holds more than one kind), the clipboard archive (items of a kind this build does not know are skipped) and
the screenshot (a region of the page through the renderer, whatever is in it) never name a stroke. An image adds: an `ImageItemSet` (bounds from its frame, transform changing the frame), its handler in the registry (a
tap hits the image where its alpha is), an `ImageClipItem`, an image layer drawn under the strokes (hidden from the page while lifted, drawn by the selection layer with the same transform), and nothing else.

### Clipboard and screenshot

- Copy and cut put the strokes on `UIPasteboard` in the engine's archive ("RCLP", version 1, CRC-32, one entry per kind; type `com.twozero.ravenink.ink`; a newer version is refused, never half read) at once, then a PNG
  next to it for other apps when it has been rendered and encoded (the GPU part runs at the action, the encoding on a utility queue; the PNG is attached only if nothing was copied meanwhile).
  `hasInk` uses `contains(pasteboardTypes:)`, which never reads the content, so iOS never asks to allow a paste for it.
- Screenshot: the selection's box plus 6 units, clipped to the page, rendered offscreen by `NotebookRenderer.renderRegion` (paper, ruling, every stroke, no tool marks, a lifted selection ignored) at **3 device pixels
  to a page unit** (the iPad's fit zoom is 2.8 px a unit), never over 4096 px on a side, to a PNG and the system share sheet (`UIActivityViewController` on a temp file: save to Photos, copy, AirDrop). The app adds no Photos
  permission and asks for none.

### HUD and readout

`lasso: N selected (lifted), layer M instances; select x ms, lift y, drag mean (worst), drop z ms (drops)`; readout keys `selected`, `selLifted`, `selLayer`, `selBox` (notebook units), `selectMs`, `liftMs`, `dragMs`,
`dragWorstMs`, `dropMs`, `drops`, `loop`, `clip`, `pasteOffer`, `menu`, `shot`.

### Tests written (none run)

InkCore: `LassoTests` (mask winding, self-crossing, twice round, the half-length rule at 45 % and 55 %, dots, grid against full scan, tap, similarity maths and exact stroke transform incl. radius, 10 000 strokes within 4 ms),
`SelectionTests` (select, drag commits nothing then one edit, z-order, ids and undo/redo exactness, resize widths, cross-page and gap, delete, cut, copy, paste position and clamp, duplicate, hidden-set invariants,
the layer carry, the drop of 5 000 of 10 000 strokes), `ClipboardTests`, `LassoToolTests` (loops, taps, grabbing with a finger, slop, second finger, resize and rotate by handles, tool switch, arbiter claim),
`StrokeGroupTests`, `ToolIDTests`, the eraser tests for the held finger. InkRender: `DrawOrderTests` (the list patched in place equals a fresh list, built once, patches cost the touched instances, hidden strokes),
`SelectionRenderTests` (identity layer = page, transformed layer = CPU transform, hidden strokes draw nothing, the drop changes no pixel and builds nothing, undo exact, the picture of a region = the reference, the
overlay's primitives), `PieceUnionTests`. UI (finger, "pencil only" off): `LassoTests` (the loop on a 3 000-stroke page; the drag held at three places: box, ink under the offset, nothing else changed; frame after drop =
frame before; a handle's resize scales widths; a drop on another page; delete, duplicate, copy, cut, paste with undo and redo of each; the share sheet; pan and zoom with a selection up; pencil-only mode with the finger on and off
the selection; relaunch; frame budget dragging 3 000 and 10 000 selected strokes).

### What only the iPad can show

Dragging 5 000 to 10 000 strokes at 120 Hz on an A12X (the draw is one call over 45 000 to 90 000 instances: fill cost, not CPU); the drop and the next frame's mirror write on a 5 000-stroke selection; the handles' size and
reach under a real finger and a real Pencil; the dashed loop's look; whether the menu's place beside the box is where a hand expects it; whether dropping at the 0.15-second hold feels right for the eraser's finger; the
share sheet and paste between apps (the custom pasteboard type is not declared in Info.plist: it should still travel inside the app, other apps take the PNG).

### Left out of step 5, and every unsure spot

Left out: multi-page selections, snapping, flipping, non-uniform scale, autoscroll while dragging at an edge, select-all, a lasso that selects by touching (a tap picks one stroke), a paste of an image from another app, a colour
change of the selection, a per-frame readback of the lifted selection (the render tests do it at the engine level; the UI tests look while the finger rests).
Unverified: that anything builds or runs beyond type-checking; the MSL of the transform branch and of the overlay (compiled at launch); the overlay's look (line widths, dash lengths, halo); `UIButton.Configuration` text attributes
in the menu; the share sheet's accessibility ids in the UI test (`ActivityListView`); the screenshot helpers' colour matches (the accent outline is found by colour); the claim that the commit after the frame never lands inside
a frame; that `frame(nearest:)` by y alone picks the right page for a selection dragged sideways beyond the page (pages are stacked vertically and centred, so it does); the cost of the first selection's grid on a page whose
grid is not built (the idle task builds it); the two-finger behaviour when the second finger lands exactly as a lift begins; `Rect`/`Similarity2D` precision at 10 000 strokes carried through many drops (the layer's carried base is composed in Double
and rounded to Float once per frame).

## 16a. Step 5 owner feedback (2026-12-12): "the lasso not highlight text, it selects an area (what the hnotes app does), and tapping on the selected area pops up the options"

The owner tested #154 on the iPad (box + handles + rotate handle, the menu up as soon as something was selected, a tap picking one stroke) and asked for ravenh's PencilKit
lasso / Goodnotes: "if the lasso is not complete attach the two endpoints via a straight line". Built on `ink-engine-5-lasso`:

1. **The selection is an AREA.** The loop the user draws, closed by a straight line from its last point back to its first (`LassoMask` always closed it; it is now also drawn
   so). The renderer shows the closing segment live (dashed, same halo look as the rest of the loop: `OverlayRenderer.closedDashed`), and at lift exactly that closed shape
   selects: strokes by the existing **half-length rule** (a stroke is in when at least half of its centre line is inside the area). Kept on purpose: with a hand-drawn loop
   a stroke that is more than half inside looks inside, and one that is less is cut by the line; the half rule only misses a long stroke that crosses the whole area edge to edge,
   which is what Goodnotes also leaves out. (Items of other kinds, images in step 6, join through `PageItemHandler.items(inside:)`: nothing changes there.)
2. **The selection is its outline.** `Selection.outline` is the closed polygon (`LassoOutline.simplified`: the drawn points thinned to 0.5 page units, so a few hundred segments at
   most) in the page's units; `Selection.area` is its bounding box. A selection that was not drawn (paste, duplicate) has the rectangle round its items. After the lift the
   outline is drawn dashed (halo + white dashes, the loop's look) and nothing else: no box, the ink is not tinted or highlighted. The outline moves with a lifted selection (the
   renderer applies the drag's transform to the outline's points), and at the drop the controller transforms the outline with the strokes (`SelectionController.flush`), so the area
   still holds what it held after a move or a resize; it stays one with the page at every zoom because it is page data through the frame's camera, like the box was.
3. **No automatic menu; a tap inside the area brings it, as Apple's native edit menu** (owner 2026-12-12: "the action buttons dont work, they should be apple native buttons, look at how
   the hnotes does it"). `SelectionEditMenu` wraps a `UIEditMenuInteraction` on the canvas, as ravenh's `HnotePageView` does: `presentEditMenu` at the top centre of the area's bounds,
   `editMenuInteraction(_:menuFor:)` returns one `UIMenu(options: .displayInline)` of `UIAction`s (the horizontal black bar with the automatic "›" overflow): Cut, Copy, Delete
   (destructive), Duplicate, Take Screenshot, Deselect; on empty paper with ink on the clipboard a separate Paste menu. The entries and the rules are the pure `SelectionMenuItem`
   (`items(for:)`, `wanted(_:clipboardHasInk:)`, `SelectionController.perform(_:)`: each entry one undo step where it changes the notebook), tested without UIKit. `SelectionState.menuVisible`
   (off for every new selection, a drop, a clear) is what the tool's tap toggles (a tap that began inside the area flips what it found; under 8 points and 0.6 s, a finger's jitter past the
   drag slop included); `NotebookViewController.updateMenu` presents the menu when it is wanted and everything is still, and takes it down, and forgets it, when the page moves (pan, pinch,
   fling), the selection is lifted, a touch is on the tool, or the system dismissed it (a tap elsewhere, after a 0.25 s grace so the tool's own read of that tap is not raced): it comes back
   only with the next tap. The canvas answers `canPerformAction` false (no stock text action), and the menu's touches are the system's: no recognizer of the canvas sees them.
   **Why the first build's buttons were dead on the iPad (found by reading, not reproduced: the simulator has no palm):** `SelectionMenuView` ignored a button's tap when
   `event.allTouches` held more than one touch (a guard added so a pinch finger landing on the menu was not an action). `allTouches` counts every touch on the glass, resting palms and the
   thumb that holds the iPad included, so with a Pencil in hand or a hand on the screen almost every tap was thrown away; the simulator UI tests have one synthetic finger and passed.
   The native menu has no such guard to get wrong.
3a. **Paste is a hold, not a tap** (owner 2026-12-12: "the paste comes from long holding on the page, did you change that too"; ravenh's `handlePasteLongPress`). A
   `UILongPressGestureRecognizer` on the canvas (finger touches only, 0.5 s, 10 points of travel, `cancelsTouchesInView` off, simultaneous with the page's pan and pinch, so it never
   blocks them) offers "paste" at the held point when `PasteHold.allows` (pure, tested): ink on the clipboard (`contains(pasteboardTypes:)`, which never triggers the iOS paste
   prompt), exactly one finger the `TouchArbiter` lets act (a palm, a finger held by the Pencil or its grace, and a pinch's fingers are not it), no selection up
   (review: see below), and in every tool that is not busy drawing or erasing (the lasso's busy touch is only a loop that has not gone anywhere:
   `SelectionController.heldOffer` tells it that the lift of the holding finger must not clear what the hold offered; the next touch resets that). The offer takes a selection
   that was up down (the paste makes its own). The native Paste menu (`SelectionEditMenu`, paste mode) comes up under the finger, goes away when the finger travels more than 10
   points, when the page moves from where it was (the camera is compared, not the touching phase: a resting finger is "touching" and must not dismiss it), or when anything else is
   tapped. Paste lands at the held point (`paste(at:)`, `placement`). A tap on empty paper only clears the selection now; `offerPasteIfPossible` is gone.
4. **Tap-to-pick-one-stroke is gone** (`SelectionController.select(tapAt:)` and the tool's `tapReach` removed; `PageItemHandler.item(at:)` stays, unused by the lasso, for step 6).
5. **Dragging inside the area moves it** with the Pencil or one finger as before (`claimsTouch`, the palm rules and the "pencil only" claim are unchanged; the body is now the
   outline, so the empty corner of a round selection's box is not the selection's and a touch there starts a new loop). **Resize** is kept: four small quiet corner handles (4 pt
   discs, a white fill and a thin accent ring) on the area's bounds, uniform about the opposite corner, one undo step "resize". **Rotate handle removed** from the default look and from
   the hit test (an invisible handle above the area would eat the touches that start a loop there): `SelectionGesture.rotate` and the transform maths stay and are tested at the
   controller (`SelectionTests`), no touch asks for it yet. The old tool-level "rotate by the handle" test is gone with the handle. **Screenshot** captures the area's bounding box
   (`selection.area`, clipped to its page as before); copy's PNG uses the same box.
5a. **Take Screenshot is Goodnotes' native form sheet: Cancel, "Screenshot", Share** (owner 2026-12-12: "i popped up but i need a preview + share. the share was super super slow", then, with a
   Goodnotes screenshot as the reference, "the copy share ui is not right"; ravenh's dim-and-card was tried first and replaced). `ScreenshotViewController` in a `UINavigationController`
   presented `.formSheet` (the system makes it a page sheet on an iPhone and dims and rounds it): a navigation bar with a plain **Cancel** on the left, the bold title **Screenshot**, a
   share bar button (`square.and.arrow.up`) on the right (an opaque dark grey bar with a white title and the system blue tint, so the title reads on newer systems whose bar is clear over
   the body), and a light grey body (#EFEFEF) with the picture aspect-fit and centred, 20 pt margins, no border. **No Copy button**: the share sheet has Copy, Save Image, AirDrop... itself.
   Cancel (or a swipe down) takes the sheet down and keeps the lasso selection. Share opens the system `UIActivityViewController` anchored to the bar button (a popover on an iPad) with the
   PNG's file; a share that completes takes the screenshot sheet down, one that is cancelled leaves it (a new activity controller is made for the next tap). **Where the time went**
   (simulator, 3 000 strokes, an area of 590 x 700 units; the first build drew 3 px a unit, 1 807 x 2 135 px): render 12 ms (GPU, main thread), PNG encode 93 ms, file write 1 ms, then
   `UIActivityViewController` make + present 860 ms, all before anything was shown: 970 ms from the tap to a sheet that was the only feedback. **Now:** the area is drawn at the pixels the
   screen shows it with (`ScreenshotPlan`: zoom x display scale, at most 3 px a unit and 2 560 px a side: 1 320 x 1 560 px here), the sheet holds the rendered `CGImage` (no encoder in front
   of it: render 13 ms, `present` called 17 ms after the tap, the system's slide-in done at about 570 ms), the PNG is encoded and written by `ScreenshotJob` on a utility queue meanwhile
   (55 ms + 1), the share sheet is made while the screenshot sheet loads (1-2 ms: creating it is cheap, presenting is the cost) with a `UIActivityItemProvider`
   (`ScreenshotShareItem`): a placeholder picture at once and the file when an activity asks, on the system's thread, so nothing waits on the main thread at the tap; it is presented without
   the slide animation (317 ms from the tap to the share sheet, against 919 ms animated; the system's own sheet load is most of it). Paper, ruling, images and ink come from the same renderer
   as the screen. The readout carries `shotMs=render:..,present:..,shown:..,encode:..,write:..,share:..` and `shotPreview=`.
5b. **Two fingers tapping twice = undo** (owner 2026-12-12, "like Goodnotes"), in every tool, no redo gesture. `TwoFingerDoubleTapRecognizer` (a listener beside the pen and movement
   recognizers: `.direct` touches, never fails, delays or cancels a touch, touches no arbiter state) feeds `TwoFingerDoubleTap` (pure, tested): a TAP is two fingers that land within
   0.15 s of each other, never more than two, neither palm-sized (the arbiter's palm radius) nor landing while the Pencil is down or in its grace, that move under 12 points and are both
   up within 0.3 s; the DOUBLE tap is a second tap landing within 0.5 s of the first's end and 120 points of its place. A pinch or pan (it moves), a rest (it stays), a palm, a third
   finger or the Pencil's hand never complete one, so none can fire on a pinch's start. It leaves no mark and no lasso tap: with "pencil only" off the first finger of the pair starts a
   stroke or a loop and the second finger's landing drops it as accidental (the existing second-finger rule), so nothing reaches the undo stack before the undo runs; with it on the
   fingers only move the page. The undo is `NotebookViewController.undo()` (not while a stroke is in progress). No toast: the engine has none.
5b'. **The double tap is lenient, immediate, leaves no zoom, and the page answers fingers as fast as before** (owner 2026-12-12: "the undo sometime zooms, can you make it more lenient", then on a1b19bf7:
   "still slow and not responsive"). The first fix held two-finger samples back for up to 0.35 s or 20 points a finger: every pinch and two-finger pan began late and jumped at release. Measured by
   replay at 120 Hz through the real filter, arbiter and movement controller (`TwoFingerResponseTests`; first frame the camera changed after the fingers began to move): ee87bfb9 8.3 ms (one frame)
   for pinch, two-finger pan and one-finger pan at every speed; a1b19bf7 308 ms at 60 pt/s, 108 at 200, 42 at 600 (reviewer), 175 / 83 / 42 ms for a pinch at 120 / 250 / 500 pt/s a finger (this
   author), and an 18-25 point jump at release. **Now no sample is held back at all** (`MovementTouchFilter` is ee87bfb9's plus one method): 8.3 ms at 30-600 pt/s, the camera follows the fingers 1:1 in
   every frame (largest camera step / finger step 1.00). What the tap's jitter does to the page is put back, not prevented: `GestureCameraMemory` keeps the camera at the start of each movement
   gesture and when the double tap is recognised `NotebookViewController.undoByDoubleTap` restores the camera of the FIRST tap (if under 2 s old), so no zoom or pan is left behind; and
   `MovementTouchFilter.suppressUntilIdle` makes the fingers still down move nothing until they are up. **The undo is immediate:** the detector reports the double tap at the FIRST finger's lift of
   the second tap (both landed, nothing moved far, the touch young), not the second finger's; no recognizer waits for another, nothing delays a touch. Measured on the simulator with 3 000 strokes a page (readout
   `undoMs`): event to callback 13.8 ms, the undo call 1.9 ms, the next drawn frame starts 2.3 ms after: one stroke's undo is one incremental edit, nothing is re-tessellated. The detector stays lenient (fingers
   landing up to 150 ms apart, 22 pt drift, 0.35 s a tap, 0.6 s between taps). `TwoFingerTapReplayTests` replay loose double taps (0-110 ms landing skew, 0-19 pt drift) through the filter, the arbiter, the
   controller, the detector and the camera memory: recognised on the first try, the camera exactly where it was; a pinch still zooms; a rest is no tap; a lone finger pans at once. (While the two taps are
   going, a jittering pair can flinch the page for a moment; it is put back when the undo fires.)
5b''. **The double tap right after writing, with a palm on the glass** (owner 2026-12-12, real Pencil, on 6d7f3048: "right after I write it doesn't undo instantly, maybe because of my palm"). Two causes in
   the detector, both found by replaying the write and the tap (`TwoFingerTapReplayTests`): (a) it took `arbiter.isPencilActive`, which includes the arbiter's 0.4 s GRACE after the Pencil lifts (that
   grace protects a pinch from the writing hand, and is right for the arbiter), as "the Pencil is down" and threw away every tap within 0.4 s of writing; (b) it counted every touch, so the palm that wrote
   (a 40-70 point contact, resting from before the fingers land, often still down) was a third finger and broke the pair. Now `TwoFingerDoubleTap` ignores any touch that is palm-sized (at landing or
   later: a finger whose contact grows to a palm leaves the count and breaks that pair), that landed while the Pencil was DOWN (`TouchArbiter.isPencilDown`), or that has rested longer than a tap
   (a knuckle or thumb of the hand that holds the iPad); an ignored touch can be down when the fingers tap and can lift in between. The Pencil's grace is no wait: 0 ms after the lift a tap counts. The
   pinch protection is unchanged (fingers landing within the grace still move nothing: tested). The camera snapshot for the restore is now taken at the first finger of each possible tap (the detector's
   `onGroupBegan`), not at the movement gesture's start (a palm beside the fingers is a pinch partner to the arbiter, so the movement gesture can span both taps). Replayed: a double tap 0 / 50 / 150 / 300 / 450 / 800 ms after the
   Pencil lifts, with no palm and with a palm of radius 40, 55 and 70 resting since the stroke, a palm lifting between the taps, a palm landing with the fingers and a resting knuckle: all recognised on
   the first try, camera exactly where it was.
5c. **Paste after the share sheet's Copy.** The share sheet's Copy puts an image on the pasteboard (the item is the picture for Copy and Save Image, the written file for the rest;
   checked in a UI test: `boardImage=1`, `boardURL=0`), but on step 5 there is no image item to paste: the paste hold offers "paste" only for ravenink ink (`ClipboardArchive.typeIdentifier`),
   so a screenshot copied from the share sheet offered nothing. Step 6 adds the image items and the paste of an image.
6. **Unchanged:** thousands of strokes carried by one uniform, one undo step per move/resize/cut/paste/delete/duplicate, the clipboard, pinch and pan with a selection up, the
   save.

Tests. InkCore: `LassoTests` (an open loop closes in mask and outline alike, a figure of eight's outline holds both lobes and thinning keeps the shape, the body is the outline and the
handles are on its bounds, through a transform), `LassoToolTests` (an open loop selects its closed shape, a tap on a stroke picks nothing, a tap inside shows and hides the menu and
a tap outside clears, a drag moves the outline with the strokes and hides the menu, a point in the area beside the ink grabs, resize about the opposite corner of the area's bounds,
no rotate handle), `SelectionTests` (the outline is the closed loop, a paste's is its bounds, the menu belongs to the selection, a rotated and scaled selection carries its outline),
`SelectionRenderTests` (the loop's closing line, the outline's dashed sides and 4 handles, constant handle size at every zoom, the lifted outline follows its transform). UI:
`LassoTests` (no menu after the lift, tap in / tap again / tap out, a tap on ink selects nothing, an open loop selects, the menu actions each by tapping the native menu's entries by title after a tap inside, resize by a
corner, the screenshot's form sheet (Cancel / Screenshot / share on its bar, no Copy button, Cancel keeps the selection, Share opens the activity sheet, the timings on 3 000 strokes), the menu gone after a pinch and a pan and back with the next tap, pencil-only, relaunch); `SelectionMenuTests` (entries, when a menu is wanted, each
entry's undo), `TwoFingerDoubleTapTests` (what a tap is, the pair, palm / third finger / Pencil / pinch), `ScreenshotPlanTests` (the screen's scale, capped), `PasteHoldTests` (one finger in any tool that is not drawing, never a palm, a second finger or the Pencil, 10 points), `LassoToolTests` (a tap offers no paste, a hold's lift
keeps its offer, the next tap clears it) and the UI `LassoTests` hold test (a tap offers nothing, a hold on empty paper offers Paste, travel takes it away, a hold on the selection does not,
Paste lands the ink and undoes).

Review of §16a (opus, 2026-12-12): one change. A corner handle reached 24 view points for the Pencil as for a finger, so a new loop the Pencil started just beside a
corner (a ring of empty paper round each, most of it outside a round area) resized the old selection instead. The Pencil's reach is now 12 points
(`SelectionGeometry.pencilHandleReach`, three times the 4-point disc; the tip lands within a point or two), a finger keeps 24 (`claimsTouch` and finger loops);
the drawing is unchanged. `LassoToolTests.testAPencilLoopStartedBesideACornerHandleDrawsALoopWhileAFingerThereStillGrabsTheHandle` pins it.
Review of 3a and the native menu (opus, 2026-12-12). A native entry fires while another finger rests on the page (UI `testAMenuEntryWorksWhileAnotherFingerRestsOnThePage`;
`MultiTouch.Finger.down` lets a finger land later). Two changes to the hold: (1) **no paste hold while a selection is up** (`PasteHold.allows(selectionUp:)`, replacing "not on
the selected area"): a thumb resting half a second anywhere on the page took the selection and its open menu away (ravenh keeps the selection there; this engine's model
gives the selection's menu precedence, so the hold is refused instead); a tap outside clears the selection, then a hold offers paste. (2) A finger loop that paused half a
second (offering paste) and then went on was thrown away at its lift (`heldOffer` stayed set): travel past 10 points now ends the held offer (`endHeldOffer`), so the loop
selects (`LassoToolTests.testALoopThatPausedLongEnoughToOfferPasteAndThenWentOnStillSelects`). The 3 000-stroke drag failure (worst frame 65 ms, select 28.7 ms instead of
0.6) came with a load average of 17 from parallel simulator runs: every figure was slow at once; 10 repeat runs on a quieter machine had a worst drag step of 0.6 ms.
The two iPhone LassoTests failures. (a) A real bug in the menu's placement: with only a source point (top centre of the area) the system flipped the bar
BELOW that point when the area's top was near the top of the screen (iPhone, under the tool row): the bar covered the area, and a second tap meant for the area hit an
entry (the selection went). `SelectionEditMenu` now answers `editMenuInteraction(_:targetRectFor:)` with the area on the glass, so the bar sits above or below the
area, never over it (the UI test asserts it). (b) Test geometry: the hold test's "empty paper" was 12 points from the area's box, inside a finger's 24-point corner
reach, so the touch grabbed a handle; `emptyPaper` keeps 28 points clear. With "pencil only" off a resting finger beside the selection is a lasso touch whose lift
clears (as a tap does); while it rests nothing is offered and the selection stays.

## 17. Step 5 review (simulators, 2026-12-10)

Reviewed on iPad Pro 11 (M5) and iPhone 17 Pro simulators (iOS 26.5), the Mac GPU (M5 Pro) and a Release-simulator trace build; no iPad, no Pencil.
§16 stands as written except where this section corrects it.

- **Builds.** Package, shaders (the transform branch and the overlay compile at first use: every pipeline builds), app and tests built as written.
  Two unit tests were wrong (the factory list, a loop point compared without rounding); the lasso UI tests had bugs of their own (colour match, look
  timing, sub-pixel offsets, the overlay over a thin line, loops through the toolbar, empty-paper taps, generated pages never saved).
- **Fixed in the review.** (1) `StrokeEdit` merged touching changes by copying the run at every append: a drop, delete or cut of a whole page was
  O(n²) (10 060 strokes: 348 ms, now 3.2 ms on a Mac). (2) A tap on the selection's menu was also a lasso tap on the page under it (delete then
  selected the stroke under the button); a pinch with one finger on the menu could fire a button. (3) The picture of a region (screenshot, the
  copy's PNG) used a shared render target, which the simulator's device refuses (nothing happened); it now renders privately and reads back by a
  blit, and it no longer counts as a screen frame (it overwrote the HUD and could evict pages in view). (4) A touch in the middle of a small
  selection (a word at the fit) resized it: inside the box a corner reaches a quarter of the shorter side. (5) A resize or a turn could move the
  selection to the next page (only a move changes the page now). (6) The picture's scale is chosen for the part on the page. (7) A menu button acts only for a lone finger. (8) On an iPhone the menu shows symbols
  alone when its row is wider than the screen.
- **Correction to §16, z-order.** Lifting is the page's own picture bit for bit only when nothing unselected lies over the selection: at the lift
  (after 3 points of travel) the selection is drawn on top, so where a selected stroke was under an unselected one of another colour the picture
  changes then (10 000 strokes, half selected: 13 161 px at 2 px a unit), not at the drop. The lifted frame equals, bit for bit, the page with the
  selected strokes moved to the top; the drop then changes nothing (at most 1/255 in about 100 px).
- **Measured** (numbers in the review notebook page): every frame of the app read back while selecting, lifting, dragging, dropping, dragging
  again at once, pinching and panning with a selection up (3 000 and 10 000 strokes, whole and part selections): at most 2/255 from a reference
  rendered from the strokes moved on the CPU, in every frame. Drag CPU per frame does not depend on the count (0.002 ms controller, 0.005 ms
  encode on a Mac; 0.011-0.017 ms encode, Release simulator); the GPU cost of a lifted selection is that of the same strokes at rest.
  Lift 1.1 ms (10 000, Mac, the hidden list), layer 0.5 ms / 4 MB; drop 3.2 ms + 1.0 ms mirror replay (10 000, Mac); selection of 10 000 in
  0.5-0.9 ms. GPU layer vs CPU transform: at most 1/255 for scale and rotation. Undo/redo of every action exact (pixels, ids, order); a property
  test of 300 random pen, erase, select, move, resize, cut, paste, delete, duplicate, undo and redo steps held every invariant.
- **The eraser after the follow-ups.** The Pencil erases in its touch-down batch (still tap, resting press, drag; nothing is scheduled for it,
  tested). A finger with "pencil only" off: a tap erases at lift, a resting finger at 0.16 s, a moving finger after 3 points; a pinch's first finger
  never cuts. Band 22.000 units at every zoom, same-frame removal at 3 000 and 10 000 strokes and undo identity as in §15; mirror and draw plan per
  edited frame 0.033 ms mean at 10 000 strokes (0.141 ms before the persistent list). Files of PR 3 and PR 4 builds open identical and re-save
  byte for byte.
- **Open for the author / the iPad.** See the review notebook page (step 6 seams, minimum size, the box of a thin line, copy of 10 000 strokes on
  the main thread, the deferred commit landing in a frame).

## 18. Step 6 as built (images), and what is unverified

Owner: "6. images on pages. same behavior as a stroke on a paper, is a property of the page, strokes can exist on top of it. resizing and moving should feel seamless".
Written without building, running a test or starting a simulator. What was run: `swiftc -emit-module` on InkCore and InkRender (macOS SDK, `-enable-testing`), InkUI, the app and the UI tests (iOS simulator SDK), `-typecheck` of the two
unit-test targets; the three Metal sources of the page layers, the ink and the images were compiled with the system's runtime compiler (`MTLDevice.makeLibrary(source:)`, both `INK_UNION_FETCH` values; `xcrun metal` is not installed here:
"missing Metal Toolchain") and the two image pipelines were made on the Mac's device with the app's attachment setup. Nothing was drawn, and no test was run.

### The step 5 follow-ups (commits titled "ink step 5 follow-up")

1. **Page items take a `PageContent`** (`Items/PageContent.swift`): `relocated`, `removal`, `pasted`, the handlers' `items(inside:)` / `item(at:)`, `CommandContext` and `SelectionController` read the notebook through a protocol (`strokes`; images join
   it in the same PR). `NotebookContent` is the app's; `CommandStack(store:)` / `SelectionController(store:)` remain as conveniences for stroke-only tests.
2. **The lifted layer is a per-kind protocol** (`LiftedLayer`: `prepare` / `encode` / counts; `SelectionParticipant` = a kind's resources: selection, `drawsSelection`, the layer) registered with `NotebookRenderer.register`; the renderer prepares and
   counts every registered layer, hands the selection to every kind and turns the lift off for a picture. `SelectionState` hides per kind (`hiddenItems[kind]`, raw ids; `PageItemSet.rawIDs`); `PageUniforms.applyLift` is the one place the
   transform uniform is made, for every kind. `CompositePageContent` fans the frame bracket, the preparation and the statistics out. The stroke layer is `StrokeLiftedLayer` (was `SelectionLayer`), unchanged.
3. **`ZRank`** (`images` 100, `strokes` 200) on every `PageItemHandler`; the registry sorts by it (registration order breaks only ties): a tap asks the top kind first, a loop lists the bottom kind first.
4. **`SelectionMenuController`** (InkUI) owns the menu view, its placement, the actions, the share sheet and the picture's render behind a small `Host` protocol; `NotebookViewController` only wires it (570 -> about 510 lines with the image wiring added).
5. Small items: a selection cannot be shrunk below a 2-unit box or a 0.05 radius (`PageItemSet.smallestScale`, `SelectionGesture(smallestScale:)`; an image set's floor is 12 units); a finger that lands on the menu is `TouchRole.menu` and a second
   finger turns both into a pinch (the recognizer now sees menu touches; the stylus recognizer does not); the rotate handle goes under the box when it would land in the toolbar's strip (`SelectionGeometry.topClearance`: 96 points on a phone,
   56 on an iPad; `NotebookRenderer.topClearance`, `ToolEnvironment.topClearance`); the archive of a copy is encoded on `copyQueue` (a paste before it lands uses the copy from memory; the newest copy wins) and the picture's GPU work is
   *submitted* on the main thread and waited for on the encode queue (`NotebookRenderer.submitRegion` / `PendingImage.finish`).
   Not done: the deferred commit "after the frame" (finding in §17) and the z-order at the lift (owner's call, §17).

### The model

`ImageItem` (InkCore/Images): `ImageID` (random 64-bit, so pages that are not read yet can never collide), `AssetID` (SHA-256 of the file), the picture's shown pixel size (aspect never changes), `center`, `width`, `angle` in page units: a similarity,
so move, resize about a corner and rotate are `Similarity2D`s (`transformed(by:)`), exactly as ink. `ImageStore` is per page, z = list order (newest on top), lazily read from the page files (`PageImageSource`), observed per page and globally.
Every change is an `ImageEdit` (the image counterpart of `StrokeEdit`: `inverse`, `fits`, merged touching changes) in an `ImageEditCommand`; `CompositeCommand` is the one undo step of a mixed selection. **z:** images are always under a page's
ink (the layer order of the page pass, not a number in a list); among images the newest is on top; a moved, resized or turned image comes to the front of the images at the drop (strokes' rule, one level down), undo restores the exact list.

### Rules chosen

- **Selection by a loop:** an image is selected when at least **half its area** is inside the loop (24 x 24 samples over the picture's own axes, so a turned image is judged by its picture, not its box); a loop picks images and strokes together
  (one selection of two sets). **By a tap:** the topmost *stroke* within reach first (strokes win), else the topmost image whose rectangle holds the point (slack = the tap reach). The plan said "where its alpha is": a transparent corner of a PNG
  is hit like the rest (reading alpha needs the pixels on the CPU; left out).
- **Eraser:** never erases images (Goodnotes does the same); strokes over an image erase as usual (tested at tool level). **Pen:** writes on top, unchanged.
- **Moving a picture under ink moves the picture alone** unless the ink is selected with it; ink stays where it was, over it (UI test). A mixed selection moves, resizes and turns as one (one transform, one undo step).
- **Size on insert:** the pixels at one unit each, at most 60 % of the page's width and of its height, at least 96 units on the longer side; centred at the middle of the view on the page under it, kept on the page, selected, and **the lasso becomes the
  tool in hand** (a finger on a selection moves it only when the lasso is in hand; with the pen in hand it would pan the page).
- **Resize** floor: the longer side of an image set stays at least 12 units.

### Storage and the file

Page file: payload **tag 2** after the strokes' columns and groups (ids, asset, pixel size, centre, width, angle), package version **3** (page files and manifest; the manifest entry gets an image count so a page without images is not read for them).
Version 2 files (PR 3-5 builds) read unchanged (tested with a v2 page file made byte-compatible by patching the header, with a hand-written v2 manifest, and by saving over them); a PR 5 build opening a version 3 notebook refuses it ("newer than this app reads") rather than dropping images;
the generation-1 single file (`NotebookArchive`, version 2) carries images too. The strokes' reader skips the images and the images' reader skips the strokes' columns (`NotebookArchive.decodePageContent`). **Image bytes** are in the notebook's directory:
`assets/<sha-256>.img`, the bytes as imported (HEIC/JPEG/PNG kept as they came), written atomically, once per distinct picture (the same photo twice is one file; a duplicate shares it), verified against its name when read (damage is an error, not a wrong
picture); no garbage collection of files nothing refers to any more (deleting an image keeps its file for undo; left out). A page file holds strokes and images together, so the autosave saves both whichever was edited and reads the other kind first if it is not
in memory (never saves a page as empty because its ink was not read yet; tested).
**Import (off the main thread):** the file is measured with ImageIO (orientation applied); if its longer side is at most **4096 px** it is kept as it is, otherwise it is decoded once at 4096 and kept as that (JPEG 0.9, PNG when it has alpha) and **the original is
not kept** (4096 is the largest texture there is; a 100-megapixel panorama would cost tens of megabytes on disk and a full-size pass at every decode). Sources: `PHPickerViewController` (no Photos permission, the file as the library has it), the system
pasteboard (the selection menu's "paste" when the pasteboard holds a picture and no engine clip; `hasImages` never prompts, the read may), a generated picture in a test run (`-RAVENINK_TEST_IMAGE`).

### Rendering and memory

The page pass is now paper (+ ruling, shadow), `ImageLayerDecorator`, `StrokeLayerDecorator`: images are drawn after the paper and before the ink through the same page uniforms, one 4-vertex draw per image (its 32 bytes of numbers as vertex bytes; no buffer),
clipped to the page and edge-antialiased in device pixels in the shader (`ShaderSource+Images.swift`: `imageQuadVertex`, `imageFragment`, `imagePlaceholderFragment`), under the lifted selection's transform when lifted (the same `transform` uniform the ink reads).
Dragging an image changes four floats. The lifted images are drawn by `ImageLiftedLayer` above the page's other images and under the ink (so a lifted image is never over unselected ink; the lifted *ink* is over unselected ink, as in §17).
**Textures** (`ImageTextureCache`): decoded by ImageIO on two background threads, premultiplied BGRA sRGB, uploaded and mipmapped (`generateMipmaps`) on the decode thread, so the main thread swaps a pointer. Tiers 512 / 1024 / 2048 / 4096 px on the longer
side, never above the picture's own size: the first decode is at most 1024 (review, §19: 63-73 ms for a 12-megapixel JPEG or HEIC on an M5 Pro Mac, so an estimated 0.2-0.4 s of placeholder on an A12X, not "a frame or two"); when the picture is shown larger than its texture the next tier is decoded and replaces it when ready (the old one is drawn until then);
a texture is never swapped for a smaller one (zooming out keeps the sharp texture; trilinear + anisotropic filtering over the mips does not shimmer). Pages just outside the view get their images' first textures at the idle moment (`prepare`).
**Budget: 192 MB of textures** (mips included; a 4096 x 3072 picture is 67 MB, 2048 x 1536 17 MB, 1024 x 768 4 MB) of the plan's 1.2 GB footprint ceiling on an iPad that iOS kills near 2 GB; least recently drawn evicted at the end of a frame, never what the frame drew;
an upgrade that cannot fit even with every older texture gone asks for the next tier down; a memory warning purges every texture (they are decoded again on demand). The HUD and the readout show the images on view, placeholders, textures, bytes, decodes pending, the
last decode's milliseconds, files and bytes on disk, the app's `phys_footprint`. **"Evicted with the page LRU"** was read as least-recently-drawn across all textures (not tied to the 12-page cap of the ink buffers): simpler, and the same effect.
A **placeholder** (a flat colour with the picture's own outline) stands in until a texture exists; ink drawn on top is drawn at once, so nothing pops in over blank paper.

### Tests written (none run)

InkCore: `PageContentTests`, `ItemZRankTests`, `HiddenPerKindTests`, `ShrinkFloorTests`, `MenuFingerTests`, `RotateHandleClearanceTests`, `CopyOffMainTests`, `ImageModelTests` (frame, similarity, edits, store, lazy load, placement), `ImageSelectionTests` (insert, taps and
loops, area rule incl. a turned image, moves with z-order and exact undo, resize and rotate, a mixed selection as one command, cross-page, hidden while lifted, the actions, the clip archive and the old-build skip, the eraser), `ImageFileTests` (payload round trip,
version 2 files and manifests, damage, newer versions, autosave, image-only pages, never saving a page without its unread ink, assets by hash). InkRender: `ImageRenderTests` (the picture against a CPU reference at 0.5, 1 and 4 px a unit, turned, area and antialiasing,
ink over an image in both insertion orders and translucent ink, the lifted image against the CPU-moved one, hidden once and drawn once, a mixed lift, the clip to the page, the placeholder and its replacement, a failed decode, the screenshot, the copy's submitted picture),
`ImageCacheTests` (tiers, upgrade without downgrade, the budget, eviction, an unaffordable tier, ImageIO decode sizes and orientation, import's 4096 rule). UI (`ImageTests`, a finger and `-RAVENINK_TEST_IMAGE`): insert, two inserts, a drag looked at while it rests, ink over a moved
picture, pen and eraser on a picture, corner resize, rotate with undo, undo and redo of insert/move/resize, the actions, the screenshot, a pinch, a relaunch, twenty 3000 x 2000 pictures (footprint under 1.2 GB, textures within the budget).
Changed existing tests: `PackageTests` (the "newer version" is now `currentVersion + 1`), `ClipboardTests` (the fake item and the pastes take a `PageContent`).

### What only the iPad can show

Dragging and pinching with a 12-megapixel photo and with 20 of them on a page at 120 Hz on an A12X (the draw is a handful of calls; the GPU cost of a textured quad with trilinear/anisotropic sampling over a screen-sized picture is the number to read); the decode time of a
4096-pixel tier on the A12X and whether the 1024-pixel placeholder-to-texture swap or the 2048/4096 upgrade is visible when zooming; HEIC from the real library (orientation, wide colour: the decode converts to sRGB, so Display P3 photos lose gamut); the photo picker's
look and the paste prompt for another app's picture; memory under real pressure (the footprint at 20 large pictures; the memory-warning purge); sharpness at 6x zoom against the 4096 cap; the 60 % size and the middle-of-view placement by feel; the rotate handle's new place near the toolbar.

### Left out of step 6, and every unsure spot

Left out: PDFs (step 7; `PaperSpec` is still fill + ruling, the page background is the seam), cropping, flipping, opacity, z-order commands (bring to front / send back), a tap that respects alpha, garbage collection of unreferenced asset files, a picture in the clipboard
archive that outlives its notebook, multi-selection of pictures on two pages, drag and drop of a picture from another app, a Live Photo's motion, GIF animation (the first frame is shown), exporting a page with its images as PDF.
Unverified (the author ran nothing): that anything builds beyond type-checking and runs; the shader's output (it compiles and its pipelines are made; its maths was checked by reading: the lifted branch, the AA ramp, the clip, the mip sampling); that the `PatternPixelSource` tests'
tolerances (7 units from an edge or a quadrant boundary, 3/255) hold on the GPU's trilinear/anisotropic filter at 0.5 px a unit; bilinear sampling of the texture in non-linear (gamma) space (mips are averaged in sRGB values, slightly dark for fine detail: an sRGB texture format would
average in linear light and need the output converted); that `texture.replace` on a `.shared` texture and `generateMipmaps` on a decode thread are as fast as assumed and safe while the render thread draws other textures (they are different objects; the queue is shared); that
`UIPasteboard.hasImages` never prompts; `PHPickerResult` + `loadDataRepresentation(forTypeIdentifier: public.image)` gives the original HEIC/JPEG bytes (with `preferredAssetRepresentationMode = .current`); the toolbar's width on an iPhone with one more button (spacing
was tightened to 5 points, the row is within a few points of the screen); that a finger on the selection's menu followed by a second finger on the page begins a pinch with no flicker of the selection (the arbiter test proves the roles, not the recognizers); `ImageSelectionTests`' numbers
(sampling positions of the half-area rule were worked out by hand); the UI tests' pixel probes (palette colours within 45/255 of the screenshot's, the dot, fractions of the box), their timing (looks 0.1 s into rests), `rigidShare` thresholds (0.93 / 0.95), the memory test's duration (20 generated
3000 x 2000 pictures), and that every `-RAVENINK_TEST_IMAGE` insert has a different seed (the file is stored once per distinct picture: two equal inserts would show `assetFiles` 1).

## 19. Step 6 review (simulators, 2026-12-10)

Reviewed on iPad Pro 11 (M5) and iPhone 17 Pro simulators (iOS 26.5), the Mac GPU (M5 Pro) and a Release-simulator trace build; no iPad, no Pencil.
§18 stands as written except where this section corrects it.

- **Builds.** Package, shaders, app, UI tests and the Debug device build compiled as written. Four unit tests were wrong (three lifted-image render
  tests rendered through `renderRegion`, which leaves the selection out by design; the archive's "newer version" was the new current one).
- **Fixed in the review.** (1) A picture added to a page with ink, then a crash or a jetsam kill between the page file and the manifest: the manifest
  said "no images", so the page showed none and its next save dropped the picture; a page file at least as new as the manifest is now read for
  images. (2) The texture budget: upgrades under way and the textures the rest of the frame draws now count (four pictures in one frame started four
  4096 tiers; the twenty-picture UI test ended at 294 MB on the 192 MB budget; both within it now). (3) A HEIC-only picture on the pasteboard was
  never offered for pasting. (4) Test support and tests: generated pictures repeated every four inserts (twenty inserts were four files); the lasso
  tests counted the new image button's glyph as ink; a picture dragged down crossed an iPhone's page edge; the pasteboard leaked between tests.
  New UI tests: a pinch whose first finger lands on the menu zooms through the real recognizers (delete not fired, nothing moved); a PNG, a JPEG and a
  HEIC pasted from the pasteboard where the tap was.
- **Correction to §18, the placeholder.** The first decode of a 12-megapixel JPEG or HEIC at the 1024 tier takes 63-73 ms on an M5 Pro Mac (a 4096
  tier 76-100 ms): an estimated 0.2-0.4 s of flat placeholder on an A12X after an insert, a relaunch or an eviction, not "a frame or two".
- **Measured** (numbers in the review notebook page): every frame of the app read back against an offscreen reference built from the items moved on
  the CPU, while inserting, drawing over, lassoing a picture with ink, dragging, dropping and dragging again at once, resizing, turning, pinching with
  the selection up, undoing, moving a picture alone from under ink, dragging it to the next page, zooming to the maximum (tiers 1024 -> 2048 -> 4096
  swapped during the pinch) and relaunching (placeholders under ink in the first frame): 0 pixels over 8/255 in 698 frames, worst 1/255. The quad
  against a CPU reference from the picture's own pixels: photo-like content within 4-12/255 (mean under 1) up to the decoded resolution; a 1-pixel
  black and white checker shows 128 where linear light gives 188 (mips averaged in sRGB values); no shimmer below the fit, mild (mean 6/255 per
  quarter-pixel step) on that worst case at the fit. Copy of 10 000 strokes: 0.02-0.12 ms on the main thread. PR 2-5 probes unchanged; files of PR 3, 4
  and 5 builds open identical and re-save; the PR 5 code refuses a version 3 notebook and leaves it untouched.
- **Open for the author / the iPad / step 7.** See the review notebook page (a quick first tier, gamma-space mips, re-hashing a file on every decode,
  asset garbage collection, the memory-warning purge of textures in view, and the seams a PDF background needs: a background in `PaperSpec` and the
  page header with a version bump, a texture key per PDF page and tiles past 4096 pixels).

## 20. Step 7 as built (PDFs as pages), and what is unverified

Owner: "7. pdfs as pages. pdfs behave exactly like pages". Written without building or running a test or starting a simulator (an opus reviewer builds,
tests and measures). What was run: `swiftc -emit-module` on InkCore and InkRender (macOS SDK, `-enable-testing`), InkUI, the app and the UI tests (iOS
simulator SDK), `-typecheck` of both unit-test targets; every Metal source (the new PDF one included) compiled with `MTLDevice.makeLibrary(source:)`
and the PDF pipeline made on the Mac's device. Every number below is a design value or a claim for the reviewer to measure.

### What a PDF page is

A page whose `Page.background` is `PageBackground.pdf(PDFPageRef(asset, index))` (the step 1 feedback made `Page.background` the seam; the review's
"background in `PaperSpec`" is this). Its `PaperSpec` is a white sheet (the same for every PDF page, so the renderer's stack cache, keyed by paper, has
one more entry at most). It is NOT an item: nothing about it is selectable, erasable or movable, so the lasso, the eraser, undo, the pen, the layout and
the fit needed no change for it; the tests prove each (`PDFToolTests`, `PDFPageModelTests`). Size = the crop box with the page's rotation applied, in
points (1 unit = 1 pt: Letter is 612 x 792, an A4 PDF 595 x 842), scaled UNIFORMLY into a longer side of 200...3200 (`PDFPageSizing`) so the pen,
the ruling-less page and the greatest zoom stay usable on a postage stamp or a plotter sheet. Mixed sizes are centred on the widest page (the layout
already did); the fit is by that width, like any notebook.

### Import

- Toolbar `pdf` (SF Symbol `doc.richtext`) -> `UIDocumentPickerViewController(forOpeningContentTypes: [.pdf], asCopy: true)`; Files / the share sheet /
  "open in" -> `onOpenURL` (the app is a `Viewer` of `com.adobe.pdf` at `Alternate` rank, `LSSupportsOpeningDocumentsInPlace` false, so the system copies the file
  into the app's Inbox; a cold launch keeps the URL until the notebook exists). In a test run `-RAVENINK_TEST_PDF n|encrypted|broken` replaces the picker.
- Off the main thread: read the file (mapped), `PDFImporter.prepare` opens it once with `CGPDFDocument`, reads the box and rotation of each page (nothing is drawn:
  200 pages = 200 box lookups), refuses a file that needs a password (an owner-password-only PDF opens with an empty password and is accepted) with
  the message "this PDF is password protected, and ravenink cannot open it" in an alert and a counter, and a file that is no PDF ("not a PDF that can be read");
  `AssetStore.put` stores the file by SHA-256 ONCE per notebook (the same file imported twice is one file) in the directory the pictures use.
- On main: the pages go in after the page in the middle of the view, as one `InsertPagesCommand` (one undo step named "pdf": undo takes all of them out, redo puts
  the same pages with the same ids back; the file stays in the assets until a garbage collection exists), and the camera glides to the first new page. Document got
  `insertPages(_:at:)` / `removePages(ids:)` with their own `DocumentChange`s (the layout, the renderer and the autosaver follow them).
- Behaviour fixed for PDF pages: the template picker leaves a PDF page alone (it still sets the template of pages added next); a page pulled in after a PDF page is
  a Letter page of the new-page template (never another page of the PDF's size).
- Export is NOT in this step (a PDF page exports through the page screenshot like any other page; exporting the whole notebook as PDF is not built).

### Storage

Single file version **4** (was 3), notebook directory version **5** (was 4), page payload version **3** (was 2): the byte that said "has a template" is now the
background kind (0 = the paper as stored, 1 = a template string, 2 = a PDF page: 32 bytes of asset and a varint page index). Everything else is laid out as before.
Every older version reads as it did (the existing `StorageVersionTests` run unchanged except for the numbers; a v3 single file and a v4 package come back with
payload 2; a version 1/2/3' file by the same rules); a build from before this step refuses a version 4/5 file ("newer than this app reads"), never half reads it;
the review's warning about skipping an unknown tag is why the version moved and the byte was not a new tag. The manifest is authoritative for a page's background
(as for its template), and a PDF page with nothing on it has no page file: its entry says everything. Mapping, with `versionTemplatesAndImages` kept as the 3 / 4 the
step 1 merge defined:

| | single file | directory (manifest and page files) | page payload |
|---|---|---|---|
| papers only | 1 | 2 | 1 |
| templates (step 1 feedback) | 2 | 3 | 2 |
| images (step 6, before the merge) | 2' | 3' | 1 + tag 2 |
| templates + images (the merge) | 3 | 4 | 2 + tags 1, 2 |
| **PDF pages (this step)** | **4** | **5** | **3** + tags 1, 2 |

### How a PDF is drawn

Layers (decorators, in the factory): shadow, paper, **PDF** (`PDFLayerDecorator`, in every stack, a no-op for other pages), images, ink. The PDF is the first thing
under the ink in the same pass with the same uniforms, so ink is over it from the first frame whatever has been rasterised; a page whose raster has not landed is its white paper.

- **The whole page, always.** The first thing asked for when a page is in view (priority 0) and for the pages just outside it (priority 1000+): one raster of the whole page
  (`PDFTileScheme`: longer side 2048 px, 2.59 px a unit for Letter, never denser than 8; 1583 x 2048 = 17 MB with its mips). It serves any zoom up to 1.15 x its density
  (2.97 px a unit on a Letter page: the iPad Pro 11 at the fit is 2.8, so a notebook at rest on its first screen rasterises no tile at all). It is also what shows anywhere a
  tile is not ready.
- **Tiles above that.** Square tiles of 512 px at power-of-two levels: level k = 2^k pixels a unit (k 0...5: 512 units a tile at level 0, 16 at level 5; level 5 = 32 px a unit,
  past the greatest zoom of any viewport: 16.8 on an iPad Pro 11, 27.5 on a 12.9). The level in use is the smallest whose density covers the pixels the glass shows
  per unit (zoom x screen scale), so a tile is never magnified and at most 2x minified (mipmapped, trilinear, anisotropy 4). A Letter page at 4 px a unit is 35 tiles at most; a
  view at the greatest zoom needs about 30. The visible part plus the renderer's 40-point overscan is requested; the plan is pure (`PDFTilePlanner`, unit tests).
- **No seam.** A tile's texture is 520 px: 4 px of its neighbours' content on every side (the raster region is the core grown by the gutter, so the pixels are exact, not
  resampled), and the quad shows only the middle 512 (UV inset); adjacent quads abut exactly (their edges are multiples of a power-of-two span) and have no edge
  antialiasing of their own; the only analytic edge is the page's. A mip chain is good for two levels of that gutter.
- **Never blank, never a pop.** For a needed tile that is not ready the plan draws, coarsest first: the nearest coarser tile that is ready (zooming in: the blurrier picture
  stays until the sharp one lands), else the finer tiles that make it up (zooming out, up to two levels down, only if they cover it entirely), else nothing and the whole-page
  raster shows. Every arrival wakes one frame (`onReady`) and the next raster starts at once.
- **Off the main thread, in order.** `PDFTextureCache` runs at most TWO rasters at once on a concurrent queue; each frame says what it wants with a priority (the whole page in
  view, then the tiles nearest the middle of the screen, then neighbours' whole pages) and at the frame's end whatever it did not ask for and has not started is dropped
  (a fling that passed a page leaves nothing queued). A raster that fails is counted and not retried (the page stays on its paper).
- **The document stays open, the file is hashed once.** `CGPDFPageRasterizer` keeps one `PDFDocumentPool` per asset (the bytes are read, and hashed, once per session:
  `DirectoryAssetStore.data(for:)` now verifies a file's SHA-256 the first time only, and maps it), with up to two `CGPDFDocument`s (a document is drawn from one thread at
  a time), so a tile never pays for parsing. A raster is a bitmap of just the region (white, clipped to the page, the crop box and the page's rotation through
  `getDrawingTransform`): the cost of a tile is the page's content stream, once per tile.
- **Memory.** Its own budget, **160 MB** (beside the images' 192 MB): a tile is 1.44 MB (520 x 520 with mips), a Letter whole page 17 MB; the budget is about 116 tiles, a view
  at the greatest zoom needs about 30, a zoom between two levels briefly holds both (60) beside three whole pages (51 MB). What the frame being drawn uses is never evicted
  (even over the budget); the rest goes least recently drawn first, of equal age the finer tile first, whole pages last. A memory warning drops every tile and every whole page
  the last two frames did not draw (the pages in view keep theirs: never blank), where the images drop everything. A 200-page PDF opens by measuring boxes and rasterises only
  the pages in view and the two neighbours' whole pages. Textures plus the images' 192 MB plus the ink's buffers is still well under the plan's 1.2 GB.

### Tests written (none run)

InkCore: `PDFPageModelTests` (sizes with rotation and the scale into range, the white paper, insert/remove and their notifications, the page after a PDF page, the template picker
on a PDF page, layout of mixed sizes, fit by the widest, the session re-laying out, undo and redo of an import, ink undone before it), `PDFTileTests` (levels per zoom, the
whole raster's size, no tiles at the iPad's fit, a tile's geometry and gutter, edge tiles, parents and children, tiles a view covers, the plan: the level, the order of wanted tiles,
coarser then finer stand-ins, partial cover is no cover, coarse-first draw list, nothing outside the view), `PDFStorageTests` (versions, a single file and a package with PDF pages,
ink and pictures on them, indexes of any size, damage, the older layouts and refusal of newer, the autosaver saving an import and its undo, file == package), `PDFToolTests` (the
eraser cuts the ink and leaves the PDF page as it was and makes no step over bare PDF; the lasso selects only ink, nothing on a bare PDF, moves ink between PDF pages), and the
existing storage tests follow the new numbers. InkRender: `PDFRenderTests` (tiles in place to the pixel at levels 2, 3, 4 and 5 against a formula, no gap or seam at six fractional
zooms (the whole page under the tiles in a different colour so a gap shows), the whole page only at the fit, the page edge, a coarser level while the finer is held and then the finer,
white paper before any raster lands, ink over the PDF from the first frame, pictures and ink over the PDF, a failed raster), `PDFCacheTests` (bytes, the budget, what the frame keeps,
finer first / whole last, the memory warning, priority and dropping, two at a time, failures, wake), `PDFImportTests` (a PDF generated in code, with a crop box, a /Rotate and an A4
landscape page: sizes, the colours where they belong including the turned page, the gutter holding the neighbour's pixels, a tile equals the page at its place, 32 concurrent rasters
of one open document, a missing page or file, the refusal of an encrypted PDF and of bytes that are no PDF, the whole stack at the fit and zoomed). The fixtures are made in code
(`GeneratedPDF`: a small writer with a correct cross-reference table, and `CGContext`'s PDF output with a password for the encrypted one): no binary file. UI (`PDFTests`):
import after the page in view (counts, sizes, the content's width and height, the glide, one undo step), the colours on the glass (a Letter page, the A4 landscape page, the turned page),
undo and redo, an encrypted PDF and broken bytes refused with an alert, ink / lasso / eraser on a PDF page with the PDF read back under the erased ink, the pull after a PDF page
(the new page is Letter: the content's height says so), a pinch to 3x+ with the tiles landed and the red/blue boundary a few device pixels wide, a 50-page PDF (first page time,
the cache within 160 MB, a fling), a relaunch (pages, ink, the raster again from the stored file).

### Choices made without the owner

1. Where the pages go: after the page in the middle of the view (one notebook only exists in ravenink, so "as a new notebook" is not offered).
2. A page keeps the PDF's own size (points), only clamped into 200...3200 on its longer side; a PDF of a different width from the notebook's shifts the fit (it is by the widest page).
3. A PDF page is white paper under the PDF (a transparent PDF is shown on white, like a viewer), whatever the dark templates are; the picker never retemplates it.
4. A page added after a PDF page is Letter with the new-page template.
5. An owner-password-only PDF opens; a password-protected one is refused (no password prompt).
6. The PDF file stays in the notebook after its pages are removed (undo, or later deletion): no garbage collection, as for pictures.
7. Export is not built.
8. "open in" is on (Alternate rank, copy into the Inbox): cheap, and a PDF shared to ravenink lands in the notebook.
9. The cache is its own 160 MB, not the images' budget.

### What only the iPad can show

Raster time of a tile and of a whole page on an A12X (the cost is the page's content stream per tile: a scanned PDF's page is one large JPEG that CoreGraphics may decode again
for every tile it draws, which would make the first sharp screen at 3x slow; the reviewer measures a text PDF and a scan); the time to the first visible page of a 50-page PDF
(the plan's budget is 500 ms); 120 Hz with tiles streaming in (budget 12 ms a frame); the look of the swap from the whole-page raster to the level-2 tiles and between levels while
pinching (trilinear mips blend neighbouring levels only inside one texture: the swap itself is a pop of sharpness, not of position); a memory warning with a big PDF open; real
documents (fonts, transparency, huge images, PDFs with annotations, which `drawPDFPage` does not draw), and a file from Files / the share sheet.

### Left out of step 7, and every unsure spot

Export (as a PDF), annotations and form fields (not drawn), a password prompt, text search or selection in the PDF, a thumbnail strip, a PDF as a movable/resizable image (it is a background),
page deletion or reordering, garbage collection of assets, hysteresis between two tile levels (a pinch hovering near a power of two asks for both: both stay in the cache, the fallback hides
it), prefetching tiles ahead of a fling (the whole-page raster shows until the tile lands), colour management beyond the sRGB bitmap (a PDF in CMYK is converted by CoreGraphics), a
copy or screenshot of a PDF page (it draws whatever is resident: a page whose raster has not landed copies as white paper), rendering a PDF's pages for `renderRegion` on first draw
synchronously, and the mip chain's gamma-space averaging (the step 6 note: a 1-pixel hairline in a minified PDF is slightly dark).

## 21. Step 7 review (simulators, 2026-12-10)

Opus review on iPad Pro 11 and iPhone 17 Pro simulators and the Mac (no iPad, no Pencil), on top of step 6 at 38b8121a. Fixed: `swift test` did not compile
(an extension outside `#if canImport(UIKit)`); a PDF page under 200 points was drawn at its own size in the middle of its page (`getDrawingTransform` never
scales up); at the greatest zoom the neighbours' whole pages were rastered and evicted every frame, so the screen never came to rest (they are now asked for only
into free room); "open in" left every PDF in Documents/Inbox; test bugs (two ImageFileTests, the pull and iPhone geometry of the PDF UI tests, the pdf button in the
picture comparisons).

Corrections to section 20: at the greatest zoom of an iPad Pro 11 (16.8 px a unit) the view draws **88** level-5 tiles with the overscan (127 MB), not about 30;
with the page's whole raster that is 144 of the 160 MB, so no neighbour's whole page fits and a pan or fling onto the next page shows it white for a few frames.
CoreGraphics does NOT decode a scanned page's JPEG again for every tile: the first tile of a page costs the decode (20-25 ms on an M5), the next ones 0.1-0.4 ms.
Measured, settled frames of the per-frame trace equal a synchronous reference everywhere (no seam, no wrong tile); a page whose whole raster has not landed is
white for 1 frame (text) to 6 frames (scan) after an import and 2-4 frames when a fling outruns the scan's 40-60 ms raster. Notebook page: see the review report.

Follow-up fixes (same review): a tile may be magnified up to 1.1x (`PDFTileScheme.maximumMagnification`), so the greatest zoom of an iPad Pro 11 takes
level 4: 30 tiles on the glass instead of 88 (43 MB instead of 127), a text edge still one device pixel wide (gradient energy 0.995 of CoreGraphics at the
glass's density). The whole pages in view and their neighbours are pinned (tiles are evicted first, a neighbour takes the room of pages left behind);
the PDF's whole pages are asked for two screens ahead in the direction the view moves; a memory warning drops everything the last frame did not draw
(137 -> 58 MB at the greatest zoom) and pauses the neighbours for 10 s; a PDF file is opened outside the rasteriser's lock. White frames in the trace
(text / scan / mixed): 5 / 30 / 4 before, 2 / 2 / 2 after, all right after an import (the first page's whole raster), none in flings or pans.

## 22. Step 6 owner feedback (2026-12-12, on e9a207dc): layering, the photo strip, the lasso on pictures, paste of a picture

Owner on the iPad: "inserted images go above strokes, then you can draw over them again"; "you should preload the first 5 images and theres an option to pick from your gallery"; "you can move the images
around by hand (select the image) if you are on the lasso". His step-6 spec: "images on pages. same behavior as a stroke on a paper, is a property of the page, strokes can exist on top of it".

1. **Layering: a picture is under ALL ink of its page, always.** The page pass is paper, ruling, shadow, THEN the page's pictures (`ImageLayerDecorator`), THEN the ink (`StrokeLayerDecorator` wraps the picture layer: committed
   ink, the lifted ink, the stroke being drawn): not a number in a list, the order of the layers. I could not reproduce "pictures go above ink" on the simulator in any path: a new picture over existing writing leaves the writing
   on top (UI test `testExistingInkStaysOverANewlyInsertedPictureAndAfterItMovesAndAnUndo`: ink pixels over the picture's colours after the insert, after a move by hand and after the undo), the render tests already
   compose ink over a picture whichever was added first, a lifted picture stays under the ink, and the screenshot uses the same pass. (The generated test picture has a WHITE frame and the test ink is white: ink over the frame
   is faint by construction; a photo does not have that.) The orchestrator's suspect was the exact-union ink shader (framebuffer fetch: it reads `[[color(1)]]`, the union attachment, a separate R32Uint
   target the pictures never write, so it cannot read a picture's colour or alpha) which a device runs and the simulator does not. Tested on this Mac, whose Apple GPU runs the same fetch variant
   (`MetalContext(unionFetch:)` now builds either on purpose; `InkOverPictureVariantsTests`, both variants): opaque ink inserted before or after a picture is the ink's colour over it exactly as over paper; translucent ink over a picture
   is the ink over the picture by its own opacity, once, even where the stroke overlaps itself (fetch); a stroke that starts on a picture and leaves it is as visible on it as off it. All pass, so the union logic is not the
   cause. The one thing a device does that no test here can: the union attachment is MEMORYLESS (tile memory, cleared at the pass start, never stored) on an iOS device and a private texture elsewhere. To tell on the glass,
   `-RAVENINK_UNION_FETCH 0` makes the shaders without fetch on a device (the simulator's rendering); if the iPad shows the picture above the ink with fetch and not with `0`, the memoryless union is the place to look.
2. **The image tool is ravenh's.** `RecentPhotosProvider` (InkCore, pure, tested with a fake library: `RecentPhotosTests`) over a `PhotoLibrarySource`: PhotoKit's newest five images (thumbnails 72 pt, JPEG bytes decoded once by the
   SwiftUI model) PREFETCHED when the notebook opens if access was granted already, NEVER prompting then; the first open of the tool asks (`NSPhotoLibraryUsageDescription` is in the Info.plist); denied leaves the
   gallery entry and a line saying why; limited adds "choose photos" (the system's limited-library sheet); a change of the library reloads the strip; a stale load never overwrites a newer one. The toolbar's image button opens a
   popover with the strip and a "gallery" entry (the system's `PHPickerViewController`, any photo, no access needed; the existing import path). Tapping a thumbnail inserts that photo as today (import off the main thread, one undo
   step "image"). `-RAVENINK_FAKE_PHOTOS 1|limited|denied|ask` stands in for the library in UI tests (`-RAVENINK_TEST_IMAGE` still makes the button insert a generated picture at once).
3. **The lasso on pictures** (`LassoTool`, `SelectionController.selectImage`): a touch that lands on a picture that is not under the current selection is the picture's: finger or Pencil, also one finger in pencil-only mode
   (`claimsTouch`); a drag selects and moves it in ONE gesture (the pick happens at the first movement past the slop, so a pinch whose first finger lands on a picture selects nothing), one undo step per move or resize; a tap
   only selects it (outline = the picture's own, handles on its bounds; no menu; the next tap inside brings the native menu). **Choice:** a touch-down on a picture is the picture's even where ink is written over it (Goodnotes'
   tap on an image selects the image); to pick ink over a picture draw a loop that starts on empty paper or off the pictures. A loop round a picture takes the picture and the ink (unchanged).
4. **Paste of a picture** is the paste hold of step 5 over the pasteboard's picture (PNG, JPEG, HEIC: `contains(pasteboardTypes:)`/`hasImages`, no prompt until the paste): it lands at the held point as a page picture sized as an
   imported one, selected, one undo step, and ink on the clipboard pastes ink first. A screenshot copied from the share sheet is a picture on the pasteboard, so it pastes here (UI test `testAScreenshotCopiedFromTheShareSheetIsPastedAsAPageImage`).

## 23. Step 7 after the merge of step 6's owner feedback (2026-12-12): the PDF cache's budget

Step 6's photo strip, the lasso touch on a picture, paste of a picture, the native menu and the union flag were merged into step 7 (conflicts only in the launch-option doc,
the view controller's wiring, the app's toolbar and this plan: both sides kept; the toolbar's image popover comes before the pdf button). On a PDF page the new things
need nothing of their own (a PDF is a background, not an item); `PDFTests` now proves two-finger undo on a PDF page (the stroke, then the import), a picture over a PDF page
and one lasso touch selecting and moving it, a PNG pasted onto a PDF page, and ink over the PDF (already there).

**The budget bug.** The cache evicted only at the end of a frame, and a PDF's whole-page raster was 2048 px on its longer side whatever the glass showed: an iPhone shows a Letter
page at the fit with 740 px, so each page held 17 MB where 4 would do, and the ten pages of look-ahead filled and passed the 160 MB (201 MB in the 50-page UI test, a peak of 224-235 MB
in the scroll test, nothing evictable because everything was pinned or drawn).
1. **Room first.** A raster that lands evicts before it goes in (least recently drawn first, finer first, whole pages last; never what the last frame drew, a pinned whole page or what
   the last frame asked for). If that leaves no room, a raster the last frame did not ask for is dropped (counted as an eviction); a wanted one is kept (the visible set may exceed the budget,
   and a visible tile is never given up); an upgrade of a whole page replaces what is on the glass and is kept. The end-of-frame eviction stays. A memory warning is as before (all the last frame did not draw goes).
2. **The whole page at the size the glass can use.** `PDFTileScheme.wholePageLongSides = [1024, 2048]`: 1024 while the glass shows at most 1.15x that (an iPhone at the fit: 0.93 px a unit), else 2048
   (the iPad Pro 11's fit is 2.8: unchanged). A raster of a different size for the same page replaces the smaller one when it lands, the smaller drawn until then; nothing smaller is made over a larger.
   Tiles still start where the 2048 raster ends.
3. Counters in the readout and the cache: `pdfWhite` (frames that drew a PDF page with no raster at all), `pdfRasters`, `pdfEvictions`, `pdfPeakBytes` (the most the cache held at any moment).

**Measured** (iPhone 17 Pro simulator, the 50-page PDF, 12 steady drags = 27 pages, `testASteadyScrollThroughAPDF...`): before: peak 223.8 MB (a second run 234.6), white frames 5, rasters 31, evictions 31, the 50-page test 201.5 MB at rest
against 167.8 MB allowed; after: peak 156.4 MB, white frames 0, rasters 31, evictions 4, 39 textures resident, the 50-page test passes. Rasters per page that comes in are unchanged (31 for 27 pages and the look-ahead).

## 24. PR 8: the app around the engine (library, notebook chrome, page panel, settings, store, sync)

Owner, 2026-12-11: "can you you build pr 8 with all the ui and backend around the engine", the UI being the owner-approved mockup, design G ("Mono"): black, white and neutral
greys only, selected = white; 120-180 ms transform/opacity, no bounce; and "remove the border from the notebook previews, ... the page colors arent black, they are like dark
gray or white". Written by the author (sonnet) on top of step 7 (`0086bc75`) without an iPad; the opus reviewer builds, tests and measures next.

### Layers (one way: a layer knows only the ones above it)

```
InkCore     + Pages/PageCommands.swift (AddPageCommand, DeletePagesCommand, MovePageCommand), Document.makeNewPage / movePage, the autosave and the package
            learn deleted and reordered pages
InkRender   + PagePreviewRenderer: a page of a SAVED notebook (read from its package, no live session) through the engine's own renderer into a PNG
InkLibrary  NEW, pure Swift (Foundation + CryptoKit + Security), `swift test` on the Mac. NotebookLibrary (index + one package per notebook), LegacyMigration,
            OpenTabs (+ TabPersistence), SyncSettings (+ TokenStore: Keychain / memory), InkApi (+ ApiTransport: URLSession / a fake), SyncEngine, SyncCoordinator
InkUI       NotebookViewController learns `embedded` (the app's rows sit ABOVE its view, not over it), the page calls (add/delete/move/scroll), `prepareToClose`,
            `onSaved`; InkNotebookContext.open(notebookURL:) opens a library notebook
ravenink    SwiftUI only: App/ (AppEnvironment, AppModel = observer of the library, the tabs and the sync; NotebookScreenModel = observer of one open notebook;
            PreviewService = covers and thumbnails: background queue, PNG cache, memory cache), Screens/ (Library, Notebook, Settings, RootView), Theme/ (Mono, Icons)
```
Patterns: observer (`NotebookLibraryObserver`, `OpenTabsObserver`, `SyncStatusObserver`, `SyncSettingsObserver`; the screens never poll), factory (the engine's `PageLayerFactory`
draws the covers too; `AppEnvironment.make` builds everything from the launch flags), strategy/seam (`ApiTransport`: the real URLSession, or the tests' fake server; `TokenStore`;
`TabPersistence`; `PagePreviewing` is the renderer behind a protocol-shaped function), command (add / delete / move page are undo steps), decorator (`FlatButtonStyle`,
the engine's paper decorators under the covers). UI code never calls HTTP: it writes the library (a record + the package, autosaved as before); the sync engine reads the library.

### The notebook store

`Documents/ink-library/index.json` (one record per notebook: id, title, created/edited, bookmark, page count, paper tone, "has a PDF", opened-at, deleted-at, the sync mark) and
`Documents/ink-library/notebooks/<uuid>.inkbook` (the existing `NotebookPackage`, unchanged format, version 5). The index is rewritten atomically after each change and is never
replaced when it cannot be read (the app shows the error). Covers: the first page drawn by `PagePreviewRenderer` on its real paper colour into `Caches/ink-previews/`, keyed by the
notebook's last edit (so a stale one is never shown and an unchanged one never redrawn), with the paper colour as the placeholder; no border, no shadow (a test reads the edge pixels).
Migration: on the first launch `Documents/notebook.inkbook` (the test notebook of the engine's PRs) is MOVED into the library as "Notebook"; once (the index remembers it ran); a notebook that does not read stays where it is and is tried again next launch). A package in `notebooks/` that the index does not list
(a crash between the move and the index write, or a failed index write) is listed again at launch as "Recovered notebook" (review fix.

### Deleting and reordering pages (storage)

`DeletePagesCommand` keeps the pages and reads their ink into memory first (a page the notebook never opened has its strokes only in its file); undo inserts the same pages at their
indices. The save drops the files of pages the manifest no longer lists (after writing the manifest, so a crash leaves a stray file the next save removes) and writes the files of
pages that come back by undo again (`.pagesInserted` marks them dirty). Reorder is the manifest's order only. `Document.removePages` tells one run of neighbours at a time (last first).

### Sync: the protocol and the server

New server resource `backend/internal/inknotes` (migration `0020_ink_notebooks`, table `ink_notebooks`; the hnotes tables are NOT touched, ravenh cannot see an ink notebook).
Every route is under `/api`, so `RequireAPIToken` guards all of them, the blob reads too. `updated_at` and `sync_revision` are stamped by triggers; `edited_at` is the DEVICE's clock
(what last-writer-wins compares). Every list query filters `deleted_at IS NULL`; the one deliberate exception is the pull's tombstone query, which reads only id, revision and
edited_at of deleted rows, so an offline device learns a notebook is gone. The pull waits for pushes in flight (`LOCK TABLE … IN SHARE MODE`, as the notes sync) and reads up to the revision it hands out, in one
transaction: a sequence is not commit order, and a cursor past an uncommitted write would skip it for good (review fix).

| route | |
|---|---|
| `POST /api/inknotes/sync/push` | metadata of changed notebooks (title, bookmark, page count, paper tone, SHA-256 of the manifest, of every page file, names of the assets, `baseRevision`, `editedAt`, `deleted`); answers per notebook `applied` or `rejected` (+ the server's row) |
| `GET /api/inknotes/sync/pull?since=<revision>` / `.../snapshot` | live notebooks with revision > since, tombstones, the new cursor / every live notebook |
| `PUT` / `GET /api/inknotes/{id}/blobs/manifest/{sha256}` `page/{uuid}/{sha256}` `asset/{sha256}` `cover` | the bytes, by canonical key `inknotes/<id>/…`; every blob but the cover is named by its content and the PUT checks the SHA-256 (review fix: a losing or interrupted push never replaces a file the row lists); PUT touches no row (blobs first, then the push) |

Last-writer-wins per notebook (`inknotes.Decide`): no row, create; the device's `baseRevision` equals the stored revision, it wins; otherwise the later `editedAt` wins (a tie goes to
the server), either way a conflict. The loser is never thrown away: the device keeps its version as "<title> (conflict copy)" (a new notebook that goes up in the same run), and says
so (a banner, and the settings). Review fix: that holds both ways. When THIS device's later edit wins over a version it never saw, that version is
kept too: the pull's copy of it, or, when the push itself wins the conflict, the row the server hands back in `server` (the replaced row; its blobs
stay, named by content); either becomes "<title> (conflict copy)" and goes up in the same run. Edit vs delete follows the same clocks. A notebook open for editing is never replaced under the pen: it is taken after it is closed (the cursor stays
behind it). Upload sends only the files whose hash changed since the last upload (assets once, named by content); a download goes into a staging directory, every file checked
against its hash, and replaces the package only when complete (pages and assets this device already has are linked, not fetched again). Triggers: the library changing (4 s quiet), the
app coming to the front, "sync now", 30 s after something is still unsent. Nothing is deployed or migrated: the app's status says "this server has no ink notebooks yet" (a 404 on the
routes) until the owner deploys, and "api token rejected" on a 401. The default address is production (`AppConfig.defaultServerUrl` as ravenh); a test run has NO server unless
`RAVEN_TEST_API_URL` (a loopback URL) is given, and uses a throwaway library, a memory token and a suite of its own.

### The screens (design G)

Library: header (title, search, settings, round +), sections all / bookmarked / recent / PDFs with counts, the sync chip, a grid of covers (title, "n pages · date", sync icon),
long-press menu (rename, bookmark, delete: asks first). Notebook: navigation row (back, pages | title ⌄ = rename | undo, redo, bookmark, add page, more), tab row (equal widths,
x closes, white underline on the front one, persisted between launches; opening a notebook adds or focuses its tab), tool row centred (pen, eraser, lasso, image, pdf, page template with
a white underline on the selected tool; three widths and the ink colours with a white ring for the pen, three sizes for the eraser, nothing for the lasso; "+" adds a colour, long press
removes one; the finger/Pencil switch at the end), the pen's popover on the second tap (colours, widths, thickness, pressure, sharpness, a preview), the eraser's, the "n of m" pill, the
page panel (thumbnails drawn by the engine, tap to jump, select + delete, drag to reorder, "+"). "More" holds settings, sync now, and in Debug builds the ink / latency / HUD menus.
Settings: server address, API token (Keychain), sync now, the status and the unread conflicts.

### Choices made without the owner

1. The server resource is NEW (`inknotes`), not hnotes: ravenh reads hnotes, a ravenink notebook there would break it. Page-level blobs, notebook-level last-writer-wins.
2. The loser of a conflict is kept as a copy, not dropped (raven's own rule for notes).
3. Covers and thumbnails are drawn by the engine from the saved package (the same renderer as the screen), not a separate cheap picture.
4. One notebook open at a time (the front tab); the others are saved and rebuilt when their tab is tapped (their camera position is not kept).
5. A finger/Pencil switch stays in the tool row (it is a setting the owner and the UI tests flip often), as a hand icon.
6. The default server is production (like ravenh); a device build before the owner deploys shows the "no ink notebooks yet" status and keeps working locally.
7. "open in" for a PDF with no notebook open makes a new notebook named after the file.
8. Colours: white, orange, red, blue, pink, green (red kept for the UI tests' swatch id); widths 1.0 / 2.2 / 4.5 page units; eraser 8 / 18 / 40.

### Left out (tools the engine lacks, and cheap things not done)

Highlighter, shapes, text, laser, elements/stickers, the zoom window: no engine behind them. Search in the notebook and share/export are hidden (search needs text; export of a
notebook as a PDF is not built). No per-page sync (the whole notebook is one last-writer-wins unit; only the transfer is per file), no end-to-end encryption (plan 2026-11-15), no
rename of pages, no folders, no page overview as a full-screen grid (the panel is the overview), no camera position kept per notebook, no cover upload (a device draws its own),
no iCloud. The conflict banner shows one notice at a time.

### Tests

`swift test`: InkCoreTests (+ PageCommandTests: add/delete/move, undo, the file after a saved deletion, a page never opened), InkLibraryTests (library, sections and search, migration, tabs,
settings, wire format as the Go server writes it, two devices through a fake of the server: create, receive, only changed files go up, rename/bookmark/delete travel, the later edit wins,
conflict copies, edit vs delete both ways, an open notebook deferred, wrong token, no routes, offline, an interrupted download changes nothing), InkRenderTests (+ PagePreviewTests: the
cover is the page to the edge with no border). `npm run test:ravenink:sync`: the same client against the REAL Go API on a throwaway Postgres + MinIO (needs Docker). Go: `inknotes` (decision
table, validation, blob keys, two devices over HTTP behind the token on every route, a real PostgreSQL when TEST_DATABASE_URL is set) and the migration 0020 test. UI tests:
AppUITests (library, tabs, rename, bookmark, delete, search, relaunch, pages add/delete/reorder with undo, the tool row, settings); the engine's own UI tests now run in the app's chrome
(the readout carries the view's `origin`).

### What only the iPad can show

The feel of the chrome with the Pencil (nothing of the notebook sits under a toolbar now, so a stroke can start anywhere in the view), the cover wall's load with 30 notebooks, the
time to switch tabs with a big notebook (a save and a rebuild), the drag-to-reorder of the page panel with a finger, the colour picker's "+" over the system well, memory with the
previews cached, and a sync against the owner's server after he deploys it.

### Review after the merges of steps 5-7 into PR 8 (2026-12-12, round 2)

- The app's shell replaced step 7's floating toolbar; nothing of it is lost: pen (colour, widths, thickness, pressure, sharpness), eraser
  (size, mode), lasso, image (photo strip popover on the tool row's image button), pdf, undo/redo (navigation row), finger/Pencil switch,
  Debug menus (sample content, paste, latency, HUD). The union-fetch A/B stays a launch flag (`-RAVENINK_UNION_FETCH 0`).
- A paste of a picture, its lasso move and a two-finger undo all go through the CommandStack; the autosave writes them and `onSaved`
  marks the notebook for the sync. `RealServerTests` has a test of exactly that against the real Go API (bar: 4 passed).
- Fixed: on a phone with four tabs (100 points each) a tap on a tab's title closed it (the touch went to the x beside it); the title is
  its own tap target now (`TabCostTests.testATapOnATabBringsItsNotebookToTheFront`).
- Tab switch, measured (`TabCostTests`: 3 notebooks of 5 pages x 3000 strokes + one of a 50-page PDF, a line drawn before each switch):
  iPhone 17 Pro simulator 29-64 ms from the tap's reconcile to the new notebook's first frame (the save of the one left 1-9 ms of it),
  footprint 52-76 MB. Only the front notebook is built; SwiftUI keeps the previous notebook's screen until the next switch (always 2
  alive, never more), so a switch now lets go of its PDF rasters and picture textures at once (`releaseForClose`). The PDF cache's
  160 MB budget is per notebook screen, i.e. app-wide in practice (one alive; the stale one holds none).
- The native edit menu at the top of the view goes below the area (it never covers the area nor leaves the screen); the photo strip
  opens under its button and fits an iPhone (`PlacementTests`). Covers draw pictures under ink and PDF pages (`PagePreviewTests`).

## 25. PR 8: page scanning (owner 2026-12-12: "yes add it to pr8")

Ported from ravenh's scanning (branch `ravenh-pen-zoom-eraser-touch`, `Scans/`: `ScanSource`, `DocumentCameraSource`, `ScanStore`, the "+ scan" button; its decision: "is there a way to
scan handwritten pages ... add a scanned pages section", "a button on the tool bar to import a scanned page"). Written by the author without a device; no real camera was used.

**Layers.** InkCore (pure): `ScanSource` (protocol), `ScannedPage` (JPEG bytes + pixel size), `ScanError` (no camera, camera refused, busy), `ScanLimits` (2200 px, 0.85). InkLibrary (pure):
`ScanStore` + `ScanItem` (the pool: `<library>/scans/<uuid>.jpg` + `index.json`, observer, an unreadable index rebuilt from the images, never read as "no scans"). InkRender:
`ScanImageEncoder` (CGImage to the capped JPEG), `ScanPDFBuilder` (scans to a PDF). InkUI: `DocumentCameraSource` (VisionKit `VNDocumentCameraViewController`, camera access checked first),
`GeneratedScanSource` (UI tests), `ScanSources.makeDefault` (the factory), `NotebookViewController.importScannedPages`. App: `ScansModel` (observer of the store, thumbnails), the tool-row
button, the library section and sheet.

**Choices.**
1. *A scan page is a PDF page.* The scans of one session are built into ONE PDF (the JPEG embedded as it is, CoreGraphics passes its DCT bytes through; the page's shorter side 612 pt, the
   other in the scan's proportion) and imported through the existing PDF path: the file kept once by its hash in the notebook's assets, pages = `.pdf(PDFPageRef)`, rasterised by tile at the
   zoom in view, the same cache and memory budget, ink / eraser / lasso / pictures on top, one undo step (`InsertPagesCommand`). So there is no new page-background kind and NO FORMAT
   VERSION: a notebook with scans reads in every build that reads step 7. (Reusing the PDF raster path was chosen over a JPEG page kind: no new renderer, no new storage.)
2. *Stored scans* are JPEG 0.85 with the long side capped at 2200 px (ravenh's numbers), kept on this device only (`ScanStore`); every scan the camera returns is kept, whether it went into a
   notebook or not.
3. *Sync*: a scan that became a page syncs with its notebook as the PDF asset, a content-named blob through the existing inknotes push/pull. NO backend change, no migration. The scanned-pages
   pool itself is not synced (orchestrator default; the owner was not asked).
4. *Library*: a fifth section "Scanned pages" (covers, newest session first, no border; a "Scan" button where there is a camera). A tap opens a sheet: "Add to notebook" (the open notebooks, or a
   new one) and "Delete" (asks first; pages made from it keep their own copy). A new notebook keeps its blank first page (the scans come after it).
5. *Camera*: `NSCameraUsageDescription` in Info.plist; refused or restricted access shows "Camera access is off. Allow it for ravenink in Settings > Privacy & Security > Camera"; a device
   without a camera (the simulator) has no scan button at all, and the section says scanning needs a camera. `-RAVENINK_FAKE_SCANS 1|unsupported|denied` gives a test run a generated scanner (two
   pages a scan, one portrait, one landscape), a camera-less device, or a refused camera.
6. A notebook with scans counts as one with a PDF page (the "PDFs" section lists it).

**Tests.** `swift test`: ScanPagesTests (the encoder's cap and JPEG, the PDF's page sizes by proportion, the JPEG not recompressed, import as pages with one undo, the page drawn in the scan's colours),
ScanStoreTests (order, persistence, delete, orphans, a damaged index, observers, a scanned page syncing through the fake server). `npm run test:ravenink:sync`: a scanned page's notebook through the REAL
Go API (5 tests now). UI (`ScanUITests`, iPad and iPhone): the scan button makes two pages after the current one, one undo and redo; every scan is in the section; add to a new notebook; add to an open
one; delete asks; no camera = no button; a refused camera says how to allow it.

**Only a device can show:** the real document camera, the permission prompt and the refusal, a 20-page session's memory and speed, the sharpness of a scan at full zoom (a 2200 px side on a 612 pt page is
3.6 px a point: sharp to about 3.6x the fit), a scan of a photographed page's colours.

## 26. Step 6 owner feedback (2026-12-12, on #155): an X to remove, a hold for the menu, crop

Owner: "when an image is selected, there should be an x button to remove it from the page. also if i long hold an image, it has the same options as long holding a selected lasso area + a crop feature." Then: the picture's menu is Cut, Copy, Delete, Duplicate, **Share**, Deselect, **Crop** (no Take Screenshot); Share opens the system share sheet directly with the picture itself, anchored to it, no preview.

1. **The X** (`PictureChromeView`, UI): a 30 pt disc (44 pt target) 30 pt up and left of the top-left resize handle of a selected SINGLE picture (review: centred on the corner it took the handle's touches; touches within the handle's 24 pt reach fall through to the page) (`SelectionController.singlePicture`), following the camera each frame; hidden while it is lifted (dragged) or cropped. Tap = `removeSelectedPicture`: one undo step "delete image". A picture selected together with ink or other pictures has no X (its menu's Delete is the way).
2. **The hold** (`PasteHold.allowsPictureHold`, `LassoTool.holdPicture`, `SelectionController.holdPicture`): the same 0.5 s / 10 pt finger hold that offers paste. With the lasso in hand, one finger, no Pencil at work, a hold on a picture selects it and brings the native menu up (a hold inside a selection of several things only opens that selection's menu). The lift of that finger does not toggle the menu (`heldPicture`, as `heldOffer` for paste). A short tap still only selects (menu on the next tap).
3. **The menu** (`SelectionMenuItem.items(for:singlePicture:)`): a single picture gets Cut, Copy, Delete, Duplicate, Share, Deselect, Crop; every other selection keeps Take Screenshot and has no Share or Crop. **Share** (`PictureShare.swift`): a `UIActivityViewController` presented at once (a thumbnail placeholder), anchored to the picture on the glass; the item is made off the main thread when an activity asks: the original file's bytes (its own extension) when the picture is whole, else the cropped pixels as a PNG (orientation applied; nothing of the page, no ink).
4. **Crop is non-destructive**: `ImageItem.crop` (`CropRect`, fractions of the whole picture, whole by default). `width`, `height`, `corners`, `bounds`, hit tests and every transform are those of the SHOWN part, so a cropped picture is selected, moved and resized as the rectangle it looks like; `cropped(to:)` keeps the part that shows exactly where it is on the page (cropping in cuts the edges off, widening again brings them back where they were). The renderer maps the quad's uv onto the crop (`ImageParams.uvRect`, 48 bytes; the texture is always the whole picture). Archive: item tag 3 (with crop; tag 2 stays what it was), `ImageClip` version 2 (version 1 loads whole), so a crop persists, is copied, cut and pasted with the picture. Min side of a crop: 8 % of the picture.
5. **Crop mode** (`CropSession`, `CropGeometry`, `CropDrag`, `LassoTool` crop mode, `PictureChromeView`): "Crop" in the menu shows the WHOLE picture dimmed (35 %) with the window bright over it, a dashed frame with eight handles (corners, edge middles; the inside pans the window) and Cancel / Done at the bottom. A finger on a handle (or inside the window) is the crop's; anywhere else it still moves the page (pinch to zoom in on a corner works). **Done** = one undo step "crop image" (nothing when unchanged); **Cancel** drops the session; a tool change cancels. **Undo** (the toolbar's or two fingers tapping twice) while cropping cancels the crop and nothing else (the step before it stays); redo is ignored then. The selection menu is not offered while cropping.
6. **Tests**: swift `CropTests` (crop math, item geometry, archive round trip, version 1 files, the controller's remove / crop / cancel / undo, the menu lists); UI `CropTests` (iPad and iPhone: X, hold + menu entries, Share sheet without preview, the area menu keeps Take Screenshot, drag-a-corner crop with pixel checks and undo, Cancel, two-finger undo cancels, crop survives a relaunch). The old picture-screenshot UI test went (a picture is shared, not screenshotted).
7. **Unverified**: the hold and the X with a real finger and Pencil on the iPad; Share's sheet targets (AirDrop, Save Image) with a real library.

## 27. Owner bug (2026-12-12, #155): "switching pen colors turns the app completely unresponsive"

**Root cause (measured):** the pen popover's system `ColorPicker` binding converted the picked `Color` with `UInt8((r * 255).rounded())` (`Color.inkColor`, `RavenInkApp.swift`, since step 3, 6cfa42c9). The picker hands over **extended sRGB** (`kCGColorSpaceExtendedSRGB`, logged from the binding on the simulator), and a saturated pick on a wide-gamut screen has components outside 0...1: Display P3 green is (-0.512, 1.018, -0.311), red (1.093, -0.227, -0.150), measured with `UIColor(Color(.displayP3, ...)).getRed`. `UInt8(-130)` is a fatal error ("Double value cannot be converted to UInt8 because the result would be less than UInt8.min", reproduced: exit 133, SIGTRAP), so the app stops dead, and under Xcode it stays frozen on that line: "unresponsive". Swatches (hex, in range) never hit it; the simulator's sRGB screen gave only in-range values, so the picker alone never reproduced it there. Every build since step 3 has it (#152 on); it is not a regression of the lasso, images or crop work. No deadlock, loop or stuck arbiter was found: 8 swatches x 4 rounds, the picker's spectrum and sliders, and tool changes and drawing after it all stayed responsive (UI `PenColorTests`).

**Fix:** `InkColor(extendedRed:green:blue:)` (InkCore) clamps to 0...1 and maps non-finite to 0; the binding uses it. **Tests:** swift `InkColorTests` (the measured P3 values); UI `PenColorTests.testAWideGamutPickDoesNotCrashTheApp` (launch flag `-RAVENINK_TEST_P3_PICK 1` runs the same conversion on Display P3 green; before the fix the app crashed at launch there), plus the swatch hammer, the picker, and "toolbar and page answer after switching colours".

### Review round 3 (2026-12-12): step 7's picture work merged into PR 8, and the scanning reviewed

- Merged 7 (e22517e5): the picture's X, the 0.5 s hold menu (Cut/Copy/Delete/Duplicate/Share/Deselect/Crop), the non-destructive crop
  (page files: item tag 3; files without it load with whole pictures; an older reader stops at the tag) and the wide-gamut colour fix. The
  app's own colour conversion (the pen popover's well and the tool row's "+", `Color.inkColor` in NotebookScreenModel.swift) still had the
  trapping `UInt8(_:)`; it goes through `InkColor(extendedRed:)` now. No other Double→UInt8 colour conversion in the app, the library or the sync.
- Real-server test carries a crop to the second device; `ScanPictureTests`: a picture on a scanned page held, cropped, shared, and after a
  round trip through another tab still cropped and removed by its X.
- Scanning: the document camera's delegate encoded every page on the main thread (VisionKit calls it there): now a queue of its own, one
  page at a time. Pool deletion never touches notebooks (a page holds its own PDF asset in the notebook's package). The generated PDF syncs as
  a content-named asset like any PDF; conflicts are the notebook's (last writer wins + conflict copy). An undone scan import leaves its PDF
  asset in the package (synced once; no GC, as for PDFs and pictures).

## 26. PR 8: the owner's feedback after the first iPad run (2026-12-13, on 766086a8)

Owner's words, in short: sizes configurable and only two; a better page overview with export; no "..." button; tools that do not move and no hand icon; the photo strip must not cover the page; scanning
in the library with a choice of notebook; template, scan and PDF move to the new-page button (tool row: pen, eraser, lasso, image); library tabs Notebooks and Bookmarked only; a filled bookmark; a larger
bolder title, lower; a cleaned-up HUD with a header toggle. Done as follows (every item has a UI test on iPad and iPhone, `FeedbackUITests` and the updated `AppUITests` / `ScanUITests`).

1. **Sizes.** Two presets each for the pen (1.0, 2.2) and the eraser (8, 18). A tap on an unselected one selects it; a tap on the selected one opens a popover with a slider that edits THAT preset
   (pen 0.1-5 page units, linear, as the pen popover's thickness; eraser 3-150, logarithmic) and the tool follows it; saved per tool (`ToolPresets`, `ravenink.sizes.v1`). `SizePresets` (InkLibrary, tested) turns
   an earlier build's three stored sizes into two: the one in hand and the nearest other. The colours keep the swatch pattern (up to 8).
2. **Page overview** (header grid button, a full-screen cover): Close / Pages / Select; 4 columns (2 on a phone) of thumbnails drawn by the engine, the page number under each, the current page ringed in white
   (design G: white, not Goodnotes' blue), a chevron menu per page (Copy, Duplicate, Export PDF/Images, Delete), a dashed "+" tile (tap = quick new page, long press = the new-page choices), drag to reorder, tap a
   thumbnail to go to it. Select mode: Select All / "n selected" / Done, check badges, an action bar: Copy (the pages as pictures on the pasteboard), Duplicate (a copy right after each, ink and pictures
   included, new ids), Export (PDF or images), Move (to ANOTHER notebook since §27; drag in the grid reorders within the notebook), Trash (asks first). Rotate is not built (a page's size would change under its ink). Favourites,
   Outlines and Mark as Seen are skipped. Every change is one undo step (`DuplicatePagesCommand`, `MovePagesToNotebookCommand` (§27), `DeletePagesCommand`, `MovePageCommand`).
   **Export** (`PageExporter`, InkRender): each page drawn by the engine's renderer from the saved package at 2.5 px a page unit, as one PNG per page or all pages in one PDF, through the system share sheet, for the
   chosen pages or (header share button, shown when the notebook is in the library) the whole notebook. The ink is raster in the PDF, not vector (vector ink would need the stroke outlines as paths: not built);
   PDF and scanned pages are drawn into the picture with their ink, so they are raster too.
3. **"..." removed.** What it held moved to the notebook's menu: the title in the header (on a phone, the front tab's title) opens Rename, "Draw with finger" (the finger/Pencil switch, which also left the tool
   row, with the hand icon), Settings, Sync now and (Debug builds only) the engine's Debug menus. The library keeps Settings in its header.
4. **Tool row.** Pen, eraser, lasso, image in four fixed slots; the sizes and the colours live in areas of fixed width that fade in and out, so nothing shifts (a test compares the frames).
5. **Photo strip.** (Replaced in §27: no row of its own.) The image button opened a row of the chrome under the tool row.
6. **Scanning.** The tool-row scan button is gone (the new-page menu has Scan). The library header has a scan button: the scanner, then a sheet asks which notebook (an open or any notebook, or a new one) the pages
   are added to. The "Scanned pages" library section is gone. **The pool survives as an inbox**: every scan is kept in the scan inbox (the same `ScanStore`, JPEG 0.85, 2200 px) until it is added to a notebook (then its file
   goes: the notebook holds its own copy) or discarded (asks first), so nothing scanned is lost on the way. The library's scan button shows a dot and a "Scans waiting" entry while there are any.
7. **New page.** The header's new-page button: a tap = a page after the one in view with that page's paper (a PDF or scanned page gives the notebook's default template); a long press = Blank page like this one /
   Template (the four) / Image (a page, then the photo picker, the picture on it) / PDF / Scan, each making page(s) after the current one, one undo step. A chosen template also becomes the default for pages added
   next (pull to add keeps using the notebook's default, not a copy of the last page).
8. **Library tabs:** Notebooks and Bookmarked. **9. Bookmark:** `bookmark` outline, filled when set (header). **10. Title:** 17 pt bold, in a 64 pt row that starts 10 pt down. **11. HUD:** fps and the worst frame, the
   pen's touch-to-glass latency while there is any, memory; 11 pt, 45 % black, bottom right, never touchable; the header's gauge button shows and hides it, remembered, off at first.

**Tests.** `swift test` 552 (new: duplicate/move-together/new-page-paper commands, `PageExporter` PNG and PDF, `SizePresets`), UI on iPad and iPhone (see the PR).

## 27. PR 8: owner feedback round 2 (2026-12-13, on 2ac0e129): the photos in the tool row, Move to another notebook

Owner's words: "images load on the side not under"; "the move in the page selection page is to another notebook, not within the notebook".

1. **Photos in the tool row.** The image button no longer opens a row of its own: the 5 recent photos and the Gallery button take the place of the sizes and colours in the SAME row (the area of fixed width the sizes
   and colours fade in and out of). Square 44 pt thumbnails with rounded corners, the height of the row's buttons; the page is not moved or covered (a test compares the page pill's frame) and the four tools keep
   their slots. On a phone the area scrolls sideways like the sizes and colours. A tap on a thumbnail inserts it (as before) and the photos go; there is no close button: any other tool in hand (a tap on pen,
   eraser or lasso, or the tool changing by itself) closes them. **One underline:** the image button is a tool of the row, not of the engine, so while its photos are shown the underline is the image button's
   alone and the engine's tool (lasso, in the owner's screenshot) shows none; `selected` is `tool == active && !photosShown`.
2. **Move = to another notebook.** The overview's action bar "Move" opens a picker of the OTHER notebooks of the library (the open one is not offered) and "New notebook". The selected pages go to the end of the
   chosen notebook, in their order: `MovePagesToNotebookCommand` (InkCore, one undo step; the "move to the start / end" command and `Document.applyOrder` are gone, reordering is the drag in the grid). The other notebook
   is reached through `PageTransferDestination` (InkCore protocol; InkLibrary's `NotebookPageDestination` writes the pages straight into the target's package with the engine's own `NotebookStorage`):
   strokes (new stroke ids of the target, groups kept), pictures with their crop, PDF and scanned backgrounds, and the assets they name (copied by hash from this notebook's `assets/` unless the target has them),
   then `library.noteSaved`, which makes the target a local change (dirty, edit clock) for the sync, and updates its page count, cover and PDFs flag. This notebook's own autosave marks it dirty as for any change.
   The part that can fail runs first (`transfer()`): a refused move changes nothing here and says so. **Undo** puts the pages back here in their places and takes them out of the target (its pages and files);
   redo moves them again. A move to "New notebook" makes the notebook with exactly the moved pages (title "Moved pages", no blank page) and its undo deletes it again (redo makes a new one).
   **Guard (my choice):** moving every page leaves this notebook one blank page of its paper rules (a notebook always has one; asking was the alternative); undo takes that page out again.
   The target is never open (one notebook is, the one the pages leave). A notice "Moved 2 pages to Maths" shows for 4 s in the overview. Not built: moving to a notebook on another device (the sync does it), a per-page sync.

**Tests.** `PageCommandTests` (move with ink, picture crop, undo/redo, all pages, a refused move), `NotebookPageDestinationTests` (pages land at the end with ink, picture, crop, PDF page and the bytes of both assets;
dirty for the sync; twice does not double; discard; a new notebook holds exactly the pages and undo deletes it; a vanished target refuses), UI on iPad and iPhone: `FeedbackUITests` (photos in the row: page and tools
unmoved, square thumbnails at the row's height, one underline, another tool closes them; a thumbnail inserts; Gallery opens the system picker), `PlacementTests` (every thumbnail and Gallery reachable),
`AppUITests` (Move to another notebook with counts in both, undo and redo; to a new notebook; undoing that one removes it. A notebook's undo stack ends when another notebook comes to the front, so redo after a visit to the library is not a UI test: the unit tests cover it).

## 28. PR 8: owner feedback round 3 (2026-12-13, on 3aec8c87): "+page image means the image is the page"

Owner's words: "+page image, means the image is the page not an image on top of a page".

The new-page menu's **Image** now makes a page whose BACKGROUND is the picked picture; the old "blank page, then a movable picture on it" is gone (the image TOOL still puts a picture object on a page).
- **Road:** the PDF/scan page path, no format change (package version 5 stays). `ImagePagePDF` (InkRender): the picture is decoded straight to the scans' cap (ImageIO thumbnail, 2200 px long side, orientation applied, never the full
  bitmap), JPEG 0.85 opaque (`ScanImageEncoder`), and made the one page of a PDF WRITTEN BY HAND (catalog, pages, page, DCT image stream), not by CoreGraphics: CoreGraphics stamps a date and a random id, so the same
  picture would be a new asset every time; by hand the bytes depend on the picture alone, so the asset (named by the SHA-256 of the PDF, like every PDF and scan) is stored and synced once however many pages show it. Imported by
  `PDFImportController.importData`: a `.pdf` background page after the page in view, one undo step (`InsertPagesCommand`), the camera glides to it. All off the main thread.
- **Page size:** as wide as a notebook page (612) and as tall as the picture's proportion (a landscape picture is 612 x 408, not wider); the height is capped at 3200 and floored at 100 (a taller or flatter picture keeps its
  proportion at another width instead of being cut or stretched). The picture fills the page edge to edge.
- **Behaviour:** like a PDF or scanned page, the picture is nothing the tools can reach (no selection, move, crop; the lasso and the eraser never touch it); ink goes over it; the overview thumbnail, the library cover and
  the PNG/PDF export draw it (`PagePreviewRenderer`, `PageExporter` already draw PDF backgrounds). Old notebooks are unaffected (no page kind was added).
- **Sources:** the menu's Image opens the tool row's photo strip in a "page mode" (a word "New page from" at its start; the same 5 recent photos and Gallery, `NotebookScreenModel.photoStrip = .page`); a thumbnail or the
  Gallery (the system picker) then makes the page instead of putting the photo on the page. Without a strip (a test run with `-RAVENINK_TEST_IMAGE`) the generated picture is made a page at once.
- **Not done:** a picture is stored as a JPEG (a PNG with transparency is flattened on white, as scans are); no per-page "replace the picture".

**Tests.** `ImagePageTests` (InkRender: page 612 wide, proportions, tall/flat caps, a 4400 px picture shrunk and a JPEG stream, the same picture = the same asset and two pages share one file, background page with no picture
object and one undo, drawn in the picture's colours to the corner), `ImagePageSyncTests` (InkLibrary: the asset is one content-named file the sync lists), `PagePreviewTests` (thumbnail and PNG export show it),
UI on iPad and iPhone `ImagePageUITests` (a recent photo through the strip's page mode: a page, no picture object, no selection, one undo; the generated-picture path and the page's size; the image tool still puts an object).
