---
id: ink-engine
date: 2026-12-09
status: PR 1 (plan + step 1, page movement) reviewed and on the owner's iPad; owner feedback 2026-12-10 (default size, page templates; then round 2: snappier movement, section 10) written, not yet built or run; a reviewer builds and measures it; owner merges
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

UI: `TemplatePickerButton` (`InkUI`), a small round button at the top left with a `UIMenu` of ravenh's four
templates (`PageTemplate.picker`; lined is drawn, not offered) (lowercase labels "blank light", ..., SF Symbols `square`, `square.grid.3x3`, `line.3.horizontal`,
the current page's marked). Choosing one sets the template of the page in the middle of the screen
(`NotebookSession.currentPageIndex`) **and** the template of pages added from now on (pull to add uses it).
ravenh's pull to add copies the active page's template; this is the brief's "template used for new pages",
which is the same thing until a page other than the last is switched.
Persistence: step 1 has no notebook storage, so the **app default** is saved: `TemplatePreferences`
(UserDefaults `ravenink.newPageTemplate`, default `grid-dark`, the step-1 look) is what a fresh launch gives
every page of its notebook. Per-page templates are not saved until step 2 gives the notebook a file.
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

## 10. Step 1 owner feedback, round 2 (2026-12-10): "the pages feel too jiggly, make them more snappy and sharp"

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
