---
id: plan-ravenh-goodnotes-feel
date: 2026-11-17
status: built on PR #144 (owner 2026-11-17 17:13: "build it all out in one branch. i want to test it exp locally on my ipad before merge"); defaults D1–D5 in force; not merged — owner device test first
builds_on: [feat-ravenh-app, fix-hnote-gestures-pencilkit-coordination]  # plus PRs #108/#110 (viewport-sized canvas), which have no plan file
---

# ravenh: GoodNotes-smooth writing and erasing

Owner (2026-11-17, verbatim):

> ux in goodnotes is just so smooth and i really want to replicate that in ravenh … can we aim to
> achieve the same experience

The owner pasted research on how GoodNotes does it: Metal at 120 Hz plus a "reduce latency" setting,
vector strokes, three eraser modes plus selective erase, ML scribble-to-erase, and quick tools with
Pencil double-tap and auto-return. **This plan treats that research as unverified claims.** Each
claim is checked below against a primary source, or marked as not confirmed.

This file is the audit, the measurements and the plan. The PR that carries it adds only:
- an opt-in measurement test, `ravenhTests/InkCostProbeTests.swift`, which is skipped unless
  `TEST_RUNNER_RAVENH_PROBE=1` is set;
- a Debug-only frame-time overlay, `ravenh/App/FrameHUD.swift`, which only runs with the launch
  argument `-RAVENH_FRAME_HUD 1`. It is wired up by three lines in `RavenhApp.init`.

Without the flag or argument, the app does exactly what it does today.

## Build (2026-11-17, every phase on this branch)

Owner (17:13): "build it all out in one branch. i want to test it exp locally on my ipad before
merge". The five decisions were unanswered, so the plan defaults are built and each is one constant
(`Canvas/Model/InkPreferences.swift` → `Defaults`) and a row in Settings → "pencil".

**Shipped, per phase**
- **Phase 0, gate.** `GestureMatrixTests:213` was a test bug. XCTest's synthesized pinch gives
  about 0.37× scale for a 0.33× finger ratio, so from the ≈2.1× the earlier steps leave, one pinch
  ended above the fit, where the page legitimately rests. The test now pinches until a pinch crosses
  the fit, then asserts the rubber band. Two other pre-existing test bugs were also fixed; both
  failed identically on `origin/main`:
  - `WriteStabilityTests`, paged max-zoom: the pinch at the canvas centre put a finger off the
    page on a phone, and under `.anyInput` that finger inked. The test now pinches over the page.
  - The paged matrix's post-pinch drag: once really at the fit, a 160 pt drag up was a pull-to-add.
    It is now kept short of the threshold, and pull-to-add is asserted relative to the page count.
- **Phase 1.**
  - Pen-up is O(1) (`DrawingSnapshot`: undo keeps display snapshots and converts them on undo; no
    serialisation).
  - The eraser is PencilKit's `PKEraserTool`: `.vector` whole stroke by default, `.fixedWidthBitmap`
    for partial, 3 sizes. There is an eraser popover (tap the eraser again).
  - Auto-return is a setting, off by default; lasso dismissal also returns when it is on.
  - The highlighter is its own toolbar tool, with its own colours (`ravenh.highlighterColorPresets.v1`)
    and widths. An old `ravenh.nib = highlighter` maps to it.
  - `UIPencilInteraction`: tap and squeeze follow `preferredTapAction` / `preferredSqueezeAction`
    (or always toggle, if the setting is off). "Show colours" / "ink attributes" open the popovers.
  - Autosave serialises and rasterises off the main thread (`UnderInk` value snapshot) and never
    starts under the Pencil.
  - `CADisableMinimumFrameDurationOnPhone`, and the settle display link asks for 80–120 Hz.
  - The old "Apple's eraser only trims" comment is corrected.
- **Phase 2.**
  - A pinch release re-scales only pages within one viewport (`pagesAwaitingDisplayScale`). The rest
    are re-scaled as they come near, or one per idle frame (`displayScaleDrain`).
  - A load-gate wait for PencilKit's first render was built, measured and switched OFF
    (`HnotePageView.gatesOnFirstRender`): `canvasViewDidFinishRendering` often missed the 0.3 s
    bound, adding ~260 ms to every open (65–109 → 326–375 ms). Re-try after the device HUD.
  - Pencil hover shows the eraser ring.
- **Phase 3.** Selective erase: highlighter only / pen only, through ravenh's incremental
  `StrokeEraser`:
  - grid-bucketed;
  - segment hit-test, so no gaps on fast sweeps;
  - whole or partial;
  - applied to PencilKit at most once per display-link frame. (It used to also wait for
    `canvasViewDidFinishRendering`, which during a sweep often never came, so hits stayed on the
    page until the lift — owner, 2026-12-09; the gate was dropped: no hitch at 3000 strokes.)
  It works with a finger too where a finger inks.
- **Phase 4.** Scribble-to-erase by rules (`ScribbleDetector`: back-and-forth reversals along its
  own axis, length/diagonal, speed, and it must cover ink). It is off by default. It is one undo
  step, and a scribble over nothing stays ink. Pencil Pro squeeze is covered by the
  `UIPencilInteraction` handler.
- **Tests and safety.**
  - `App/NetworkGuard.swift`: any non-loopback / non-`*.test` request under XCTest or
    `-RAVENH_UI_TEST` crashes the run (`RAVENH_NETWORK_VIOLATION`).
  - `OldNotebookTests`: a drawing written by the pre-build app opens with every stroke, re-exports
    identically (count, bounds, ink types), and open-and-leave writes and queues nothing.
  - New unit tests: `InkPreferencesTests`, `NetworkGuardTests`, `ScribbleDetectorTests` (with a
    50-stroke handwriting false-positive suite), `StrokeEraserTests`, `QuickToolsTests` (E5, E6).
  - `ravenhUITests/EraserMatrixTests` covers E1, E3, E4, E5, E7, E8 and the highlighter tool, with a
    finger driving the real erasers under `.anyInput`.

**Not done (deliberately)**
- Canvas re-frame hysteresis during scroll: the simulator shows no cost, and it needs the
  on-device HUD first.
- Virtualising far pages: opening is already 0.4–0.5 s for 20 × 300 strokes, and it would change
  the load-before-present invariant.
- A fade animation on scribble-erase: it removes instantly.

**Before → after, simulator probe** (iPad Pro 13" M5, iOS 26.5; `InkCostProbeTests`):

| | 300 strokes/page × 20 | 1200 × 10 | 3000 × 3 |
|---|---|---|---|
| pen lift (main thread) | 7 ms → **0–0.1 ms** | 27–40 ms → **0.1–0.3 ms** | 69–75 ms → **0.3–0.5 ms** |
| erase sweep, 30 hits: hitches | 0 → **0** | 14–23 → **0** | 30–31 → **0** |
| erase, per hit frame (median / max) | 4 / 4.3 ms → 0.1 / 1 ms | 15–21 / 21 ms → 0.1 / 2.4 ms | 36–37 / 41 ms → 0.1 / 5 ms |
| pinch release: bake ms, hitches | 23–28 ms, 3 → **7–24 ms, 0–2** | 29–36 ms, 2 → **12–15 ms, 0–2** | 20 ms, 4 → **19–25 ms, 1** |
| autosave worst frame | 16.7 → 16.7 ms (one run 37 ms) | 33 → **16.7 ms** | 70 → **16.7 ms** |
| open → load gate | 74 → 63 ms | 146 → 122 ms | 81 → 79 ms |

Notes on the table:
- **Erasing.** Whole-stroke and filtered erasers use the incremental `StrokeEraser` overlay. It
  hit-tests the tip at touch-down (including a zero-length segment), applies that first hit
  immediately, then follows the sweep; lift/cancel/fail commits one snapshot undo entry. The partial
  PencilKit bitmap eraser remains native for moving sweeps; ravenh draws its tip ring from the
  canvas touch-down hook and applies a no-movement tap through `StrokeEraser` in `.partial` mode as
  one undo entry. Its moving sweep is not intercepted.
- **Pinch release.** It varies between runs (4 runs after the change). On a dense page one hitch
  remains: re-scaling the visible pages (about 3 ms each) plus PencilKit's re-tile, which on the
  simulator lands partly on the main thread.
- **Device.** Real ink latency and ProMotion still need the owner's iPad (HUD + slow-motion
  video, §2).

## Summary (plain English)

ravenh already draws with PencilKit. PencilKit is the same ink engine Apple Notes uses, and its
low-latency drawing path is Apple's. The ink itself is not what feels worse than GoodNotes. **Our
code around the ink is**:

1. **Every time the Pencil lifts, the app freezes for a moment.** On a full page, the freeze is
   longer than a frame. It checks whether the page changed by converting the whole page to bytes
   twice. If you write fast, your next stroke starts during that freeze.
2. **The eraser rebuilds and redraws the whole page for every stroke it touches.** On a dense page,
   that drops about every second frame while you erase. The erased ink takes 60–200 ms to vanish.
3. **Letting go of a pinch redraws every page in the notebook**, including pages you can't see.
4. **Autosave does page-sized work on the main thread** one second after you stop writing.
5. **Missing quick tools.** Pencil double-tap does nothing. The eraser always snaps back to the
   pen after one use. The highlighter is buried in the pen's menu. There is no partial eraser.

**Recommendation: (A) stay on PencilKit and remove these hitches.** Then use PencilKit's own
erasers and Apple Pencil APIs for the GoodNotes features. A custom Metal engine (B) is months of
work. It would re-solve problems PencilKit already solves (latency, prediction, palm handling),
and it puts every gesture fix since #97 at risk. Revisit it only if the owner's iPad still shows
hitches after phases 1–2 (see "When to reconsider Metal").

## 1. Audit of the current pipeline

All paths are under `mobile/hnotes/ravenh/`. Line numbers are at `7a70cde`.

### Rendering
- **One `PKCanvasView` per page, every page alive.**
  - `TwozeroHnoteGroundView.setPages` (`Canvas/TwozeroHnoteGroundView.swift:2128-2208`) creates an
    `HnotePageView` with its own `MenulessCanvasView` (`Canvas/HnotePageView.swift:102,148`) for
    every page in the notebook, stacked in one `UIScrollView`. Nothing is virtualised.
  - The load gate waits for **all** pages before it shows the notebook
    (`notebookLoadProgress`, `TwozeroHnoteGroundView.swift:2262`).
- **Viewport-sized canvas (#108/#110).**
  - Each canvas is only as large as the visible rect plus a 25 % margin, and it scrolls its own
    content (`HnotePageView.swift:369-487`).
  - `syncCanvasViewports` runs on every scroll frame (`TwozeroHnoteGroundView.swift:2370-2375`).
    The probe counted **71 canvas re-frames in 2 s** of scrolling (about 35 per second).
  - Each re-frame changes the canvas `frame`, `contentSize` and `contentOffset`, so PencilKit has
    to render tiles for the newly exposed area. The simulator showed no main-thread cost. On a
    device this is a candidate for scroll-time flicker of edge tiles, and needs checking with the
    overlay.
- **Zoom is a bitmap stretch, then a full re-render on release.**
  - `scrollViewDidEndZooming` → `bakeZoomIntoLayout` (`TwozeroHnoteGroundView.swift:1792-1930`)
    takes a snapshot cover (`:1847`), rebuilds constraints, then `pushDisplayScaleToPages`
    (`:1316-1321`).
  - That push re-sets **every page's** `PKDrawing` through `drawing.transformed(using:)` in
    `HnotePageView.setViewport` (`HnotePageView.swift:1287-1311`). PencilKit then re-tiles every
    page, visible or not.
  - The cover cross-fades over the re-tile in 0.15 s. During the live pinch the ink is blurry by
    design (`:1786-1787`).
- **No reloads on tool switch.** `setTool` → `applyTool` only swaps `canvasView.tool` and overlay
  visibility (`HnotePageView.swift:1045-1069, 1237-1244`). Measured at under 1 ms across 20 pages.
  The writing path never re-sets a drawing or re-parents a canvas (guarded by `WriteStabilityTests`).
- **Main-thread work around a stroke** (`HnotePageView.swift:2243-2261`):
  - Pen-down runs `penBefore = baseFromDisplay(canvasView.drawing)`.
  - Pen-up runs `baseFromDisplay(canvasView.drawing)`, then
    **`before.dataRepresentation() != after.dataRepresentation()`**, which serialises the whole
    page twice to decide whether to register an undo. After that come `onDrawingChanged` (the
    autosave schedule) and `onContentExtentChanged`.
- **The load gate opens before PencilKit has drawn the page.**
  - `loadState == "ready"` (`HnotePageView.swift:2701`) means the drawing has been assigned and
    the page laid out. It does not mean PencilKit has rendered it.
  - PencilKit renders asynchronously: `canvasViewDidFinishRendering` fired 17–160 ms after
    assignment in the probe. A first frame can therefore still show tiles filling in (pop-in).

### Stroke storage and sync
- **Format.** One `PKDrawing.dataRepresentation()` file per page, stored at base (1×) coordinates.
  Display zoom is baked into the live drawing and divided back out on save
  (`HnotePageView.swift:243-253, 1313-1328`).
- **Autosave.**
  - `PageSaveQueue` uses a 1 s debounce per page (`Store/Models.swift:102`, `App/PageSaveQueue.swift`).
  - `NotebookModel.savePage` (`Screens/NotebookModel.swift:237-256`) calls
    `exportDrawingToFile`, which serialises the base drawing **on the main thread**
    (`HnotePageView.swift:2657-2675`).
  - It then calls `exportPreviewToFile`. That draws the page fill, ruling, PDF backdrop and image
    layers **on the main thread** at preview scale (`renderExportOffMain` → `drawUnderInk`,
    `:2336-2392`). Only the ink is drawn off the main thread.
  - Finally it does a synchronous repo write and re-publishes `pages` / `hnote`.
- **Sync** (`Sync/SyncClient.swift`) is an actor, off the main thread. It uploads the whole drawing
  blob and preview per dirty page. Sync is not a smoothness factor. The whole-page blob is a
  bandwidth matter only.

### Erasing today
- **Our own object eraser, not PencilKit's.**
  - The eraser tool turns PencilKit off for the page (`canvasView.isUserInteractionEnabled = false`)
    and puts an overlay over it, with a `PencilOnlyPanGestureRecognizer` plus a tap
    (`HnotePageView.swift:782-810, 1052-1056`).
  - The comment at `:1041-1044` gives the reason: "Apple's eraser only trims/masks". **That is
    wrong.** `PKEraserTool(.vector)` removes whole strokes. `.bitmap` and `.fixedWidthBitmap` are
    the partial erasers (SDK header `PKEraserTool.h`, iOS 13 / 16.4).
- **Per pan event** (`eraseStrokes`, `:1396-1414`): scan every stroke. On a hit, build a new
  `PKDrawing(strokes: remaining)` and **assign it to `canvasView.drawing`**, which re-renders the
  whole page. That assignment is not suppressed, so `canvasViewDrawingDidChange` also fires,
  which triggers the autosave schedule and the extent sync.
- **Gaps on fast sweeps.**
  - Only the gesture's current location is tested. Coalesced touches and the segment between two
    samples are not, so a fast sweep can jump over a thin stroke: at 120 Hz, 2000 pt/s is about
    16 pt between samples, against an 11 pt radius.
  - The first ~10 pt of a sweep pass while the pan recognizer is still deciding.
- **Always auto-reverts to the pen.** Every erase, tap or sweep calls `onEraserStrokeEnded` →
  `tool = .pen` (`HnotePageView.swift:1358,1376-1379`, `Screens/NotebookModel.swift:203`). Erasing
  three spots takes three trips to the toolbar.
- Undo works: a sweep is one entry on our own base-coordinate `UndoManager`.

### Tools and the toolbar
- **Tools:** `CanvasTool` = pen / eraser / lasso (`Canvas/CanvasHost.swift:237`).
- **Highlighter is a nib of the pen.** `PenNib.highlighter` → `.marker`
  (`Canvas/Model/Pen.swift:62`). Switching pen ↔ highlighter takes three taps: tap the pen again,
  pick "marker" in the popover, then dismiss (`Screens/NotebookScreen.swift:172-179`).
- **Toolbar** also has colour swatches, width presets, undo and redo. Undo is also a two-finger
  double-tap.
- **Lasso is custom**, because the old PencilKit API had no selection read-back. iOS 27 adds
  `PKCanvasView.selectedStrokeIDs` (SDK header). That is a later cleanup, not a smoothness item.

### 120 Hz, prediction, Pencil interaction
- **No `CADisableMinimumFrameDurationOnPhone`** in `Info.plist`.
  - On iPad Pro this key is not needed: "The iPad Pro doesn't require this special configuration."
  - On iPhone without it, "Core Animation won't access higher frame rates (above 60Hz)" for custom
    display links and animations (Apple, *Optimizing iPhone and iPad apps to support ProMotion
    displays*).
  - ravenh ships on iPhone (`TARGETED_DEVICE_FAMILY = 1,2`). Our settle `CADisplayLink`
    (`TwozeroHnoteGroundView.swift:1725`) sets no `preferredFrameRateRange`.
- **Predicted touches.** PencilKit handles prediction for ink internally; the app has no setting
  for it. Our eraser and lasso overlays use plain pan recognizers: no coalesced or predicted
  touches, so the eraser ring trails the tip.
- **`UIPencilInteraction` is never installed.** We only read the class property
  `prefersPencilOnlyDrawing` (`HnotePageView.swift:32`). Pencil double-tap and Pencil Pro squeeze
  do nothing in ravenh.
- **Hover** is used only to detect that a Pencil exists (`UIHoverGestureRecognizer`,
  `TwozeroHnoteGroundView.swift:1075`). There is no hover preview of the eraser or ink.

### Gestures and palm
Palm rejection and pan/pinch now follow PencilKit's own model (#99): pan and pinch require the
drawing recognizer to fail, and are refused mid-stroke. This plan does not change it. Every phase
re-runs the gesture matrix.

## 2. Measurements (simulator)

`InkCostProbeTests` drives the **real** stack (`NotebookModel` → controller → ground view → pages)
on an iPad Pro 13" (M5) simulator, iOS 26.5, Xcode 27.2.
- Pages are paged Letter pages of "words": 40-point strokes about 48 pt wide.
- The page display scale at fit is 0.671.
- Times are main-thread wall time including a CA flush. "Hitch" = a display-link frame later than
  1.5 × the interval (the simulator display runs at 60 Hz).

Run it with:

```bash
cd mobile/hnotes && node scripts/test.mjs build
TEST_RUNNER_RAVENH_PROBE=1 xcodebuild -project ravenh.xcodeproj -scheme ravenh -derivedDataPath DerivedData \
  -destination "platform=iOS Simulator,name=iPad Pro 13-inch (M5)" \
  -only-testing:ravenhTests/InkCostProbeTests test-without-building | grep INK_PROBE
```

| interaction (main thread) | 300 strokes/page (20 pages) | 1200 strokes/page (10 pages) | 3000 strokes/page (3 pages) |
|---|---|---|---|
| pen-down bookkeeping | 0.4–0.9 ms | 1.4 ms | 3.6 ms |
| **pen-up bookkeeping** | **7 ms** | **27–30 ms** | **69–75 ms** |
| pen-up with every host callback detached ("bare") | 7.3 ms | 29.3 ms | 74.8 ms |
| same two serialisations on a freshly decoded drawing | 0.8 ms | 3 ms | 9 ms |
| tool switch pen ↔ eraser (all pages) | 0.2–0.7 ms | 0.1–0.3 ms | 0–0.1 ms |
| eraser frame, miss (scan only) | 0.1 ms | 0.2 ms | 0.6 ms |
| **eraser frame, hit** | **4 ms** | **15–21 ms** | **36–37 ms** |
| **30-frame erase sweep: hitches / hitch time** | 0 / 0 | **14–23 / 467–784 ms** | **30–31 / 1.7–1.8 s** |
| PencilKit re-render after a one-stroke erase (until `didFinishRendering`) | 15–18 ms | 55–62 ms | 126–212 ms |
| **zoom bake (pinch release)** | **23–28 ms, 3 hitches** | **29–36 ms, 2 hitches** | **20 ms, 4 hitches** (worst frame 44–52 ms) |
| 2 s scroll at 1600 pt/s: hitches / canvas re-frames | 0 / 71 | 0 / 71 | 0 / 21 |
| autosave after a stroke: worst frame | 16.7 ms (0 hitches) | 33 ms (1) | 70 ms (1) |
| open → load gate ready | 74 ms | 146 ms | 81 ms |
| PencilKit first render after assigning the drawing | 17–24 ms | 49–64 ms | 128–161 ms |

What the numbers say:
- **Pen-up is the dominant per-stroke cost, and it is ours.** With every host callback detached
  it is unchanged, so the time sits in `canvasViewDidEndUsingTool` itself: `baseFromDisplay` and
  two `dataRepresentation()` calls on drawings read back from the live canvas. Serialising a
  freshly decoded drawing of the same size costs about 10 % as much.
  - For scale: a full handwritten page is several hundred to ~2000 strokes, and real Pencil
    strokes carry more points than the fixture (240 Hz samples). So 30–75 ms per lift is
    realistic.
  - At 120 Hz a frame is 8.3 ms. That is 3–9 dropped frames per lift.
  - Fast handwriting lifts and lands within about 100 ms, so the next stroke's first samples
    reach PencilKit late. **That is "ink delay" that no renderer change would fix.**
- **The eraser is the next biggest.** On a dense page, each hit costs a frame or more, and the
  whole page re-renders before the stroke disappears.
- **The zoom bake costs 20–36 ms plus a re-tile of every page.** It scales with page count × strokes.
- **Tool switching is not slow.** The friction there is the number of taps (see §4).
- **Scroll is clean on the simulator.** It needs the device overlay, because tile re-rendering
  after re-frames happens on the GPU and render server, which the simulator does not model.

Evidence: `.evidence/probe-run{1,2,3}.log` in the worktree; the raw `INK_PROBE` lines are quoted in
the PR description.

**What the simulator cannot measure.** Glass-to-ink latency, ProMotion behaviour, real Pencil
sampling (240 Hz, coalesced and predicted), palm contacts, and PencilKit's Metal timing on the
iPad GPU. **Real ink latency needs the owner's iPad.**

### On-device measurement script (owner, about 10 minutes)

1. **Frame overlay.**
   - In Xcode, choose Product → Scheme → Edit Scheme → Run → Arguments, and add
     `-RAVENH_FRAME_HUD 1`. Run on the iPad.
   - A box in the bottom-right corner shows: max Hz, fps, hitches, frame p95 and worst time,
     Pencil event age p50/p95, and how many predicted touches UIKit offered.
   - The Xcode console prints one `RAVENH_FRAMES …` line every 2 s.
   - Do each of these for about 10 s, then copy the console lines:
     1. write a line of fast handwriting on a page that is already full;
     2. erase across a dense line with the eraser;
     3. switch tools 10 times;
     4. pinch in and release, then pinch out and release, on a 10+ page notebook;
     5. scroll the notebook top to bottom.
   - Optionally, record an Instruments "Animation Hitches" trace from Xcode (Product → Profile)
     while doing the same. The overlay emits `ravenh / frames` signposts at each hitch.
2. **Ink latency video.**
   - Record the screen with an iPhone in slow-motion (240 fps) while drawing quick 5 cm zig-zags,
     first in ravenh and then in GoodNotes, on the same iPad, page and pen width.
   - Count the frames between the Pencil tip and the end of the ink. Each 240 fps frame is
     4.17 ms. Take the median of 10 zig-zags.
   - Repeat on a nearly full page. If ravenh's gap grows there and GoodNotes' doesn't, that is
     the pen-up stall.
3. Send the `RAVENH_FRAMES` lines and the two frame counts back. Phase acceptance on the device
   (below) is judged on these.

## 3. Options

Sources:
- [S1] Apple, *Optimizing iPhone and iPad apps to support ProMotion displays*.
- [S2] Xcode 27.2 SDK headers: `PencilKit/PKEraserTool.h`, `PKCanvasView.h`, `PKToolPicker.h`,
  `PKToolPickerScribbleItem.h`, `UIKit/UIPencilInteraction.h`.
- [S3] WWDC19 "Introducing PencilKit" (session 221): lower latency, Pencil sampled at 240 Hz.
- [S4] WWDC20 "What's new in PencilKit": drawing policy, PencilKit's gesture model.
- [S5] WWDC24 "Squeeze the most out of Apple Pencil" (10214): `UIPencilInteraction` tap and
  squeeze, `preferredTapAction` / `preferredSqueezeAction`, hover pose, `PKToolPicker` items.
- [S6] WWDC15 "Advanced Touch Input on iOS" and the sample *Leveraging touch input for drawing
  apps*: coalesced and predicted touches, which a custom engine must implement itself.
- [S7] WWDC21 "Optimize for variable refresh rate displays".
- [S8] ONNX Runtime blog, *Scribble to Erase on Goodnotes for Windows, Web, and Android*
  (2024-11-18): an in-house LSTM, run on-device, after a point-count threshold. "If the stroke is
  considered a scribble, all the notes below that one will be deleted."
- [S9] GoodNotes support, *Erase content with the Eraser tool* (search excerpts; the page itself
  was bot-blocked): per-type toggles for Pen, Pencil, Highlighter and Tape, and "Auto-Deselect …
  return to your last-used tool when you lift your stylus".

How the research claims check out:

| research claim | status |
|---|---|
| eraser types and settings | confirmed by [S9] |
| scribble-to-erase uses an ML model | confirmed by [S8], **but only for GoodNotes on Windows, Web and Android**. How GoodNotes does it on iPad is not stated. |
| "Metal with direct hardware polling" | not confirmed by any primary source I could reach |
| "reduce latency" setting | not confirmed by any primary source I could reach |

**(A) Stay on PencilKit and remove the hitches around it.**
- PencilKit already renders ink through its own Metal path with Apple's latency work and
  prediction [S3]. It already gives us vector strokes, three eraser types (with width since iOS
  16.4 [S2]) and the palm model we now rely on [S4].
- Everything measured above is in our code. Phase 1 is about 2–4 days of work.
- Risk: low to medium. Pen-up, eraser and bake touch the same files as the gesture fixes, so every
  phase runs the full matrix.
- Limits:
  - selective erase still needs our own eraser;
  - the live pinch stays a bitmap stretch with a sharpen on release (GoodNotes appears to do the
    same, unverified);
  - we can't change PencilKit's stroke smoothing or its internal latency.

**(B) A custom Metal ink engine.**
- We would write stroke capture (coalesced and predicted touches, estimated-property updates
  [S6]), tessellation, incremental Metal rendering, tiling and zoom, hit-testing, undo, a new file
  format with a migration from `PKDrawing` (desktop preview and the TUI read PNG previews, but the
  server and other clients store `PKDrawing` blobs), and palm handling without PencilKit's drawing
  recognizer.
- Effort: realistically 6–10 weeks to reach parity, then a long tail.
- Risk: high. It would undo #97–#112's gesture work, and Apple Pencil Pro features (barrel roll,
  squeeze tool previews) would need re-implementing.
- Gain: control over rendering of every frame. That only matters if PencilKit's own latency turns
  out to be the bottleneck, and nothing measured so far points there.

**(C) Hybrid.** Keep PencilKit for ink capture and rendering, and use our own vector-level
operations (selective erase, scribble detection, selection) on `PKDrawing`. This is effectively
(A) plus phases 3–4. A Metal overlay for the live pinch is possible, but not worth it until the
device data says otherwise.

**Recommendation: (A), growing into (C).** Default decision D1 below.

When to reconsider Metal: after phase 2, if the owner's video shows ravenh's median tip-to-ink gap
more than 1 frame (4 ms at 240 fps) behind GoodNotes on an **empty** page. That would be PencilKit
itself, not our hitches.

## 4. GoodNotes features mapped to ravenh

Effort: S ≈ ½ day, M ≈ 1–2 days, L ≈ 3–5 days.

| GoodNotes feature | ravenh now | plan | effort |
|---|---|---|---|
| Stroke eraser (tap or sweep deletes whole strokes) | custom, laggy on dense pages, misses on fast sweeps | **quick win**: `PKEraserTool(.vector)` drawn by PencilKit, or the custom eraser made incremental (D2) | S–M |
| Precision / partial eraser | none | **quick win**: `PKEraserTool(.bitmap)`, or `.fixedWidthBitmap` with width (iOS 16.4+; ravenh targets 17) | S |
| "Standard" eraser | — | GoodNotes' third mode is unverified. `.bitmap` (pressure width) vs `.fixedWidthBitmap` covers it. | — |
| Eraser size | fixed 11 pt | quick win: 3 sizes, like the width presets | S |
| Selective erase: highlighter only | none | later (phase 3): custom eraser filtered on `stroke.ink.inkType == .marker`; pen-only is the inverse | M |
| Selective erase: tape only | no tape tool | not applicable; revisit if a tape tool is ever wanted | — |
| Auto-return after erasing | **always on**, cannot be turned off | quick win: a setting, default **off**. Also auto-return after lasso when the setting is on. | S |
| Pencil double-tap toggles the eraser | nothing | **quick win**: `UIPencilInteraction` honouring `preferredTapAction` (switch eraser / switch previous / show colour palette / ignore) [S2, S5] | S |
| Pencil Pro squeeze | system default | later: `didReceiveSqueeze` → a tool palette at the hover pose [S5] | M |
| Hover preview (eraser ring, ink preview) | none | later: `UIHoverGestureRecognizer` ring for the eraser; `prefersHoverToolPreview` [S2] | S–M |
| Scribble-to-erase | none | later (phase 4): heuristic first, ML only if needed (D3) | M (heuristic) / L+ (ML) |
| Highlighter as its own tool | a pen nib, 3 taps away | quick win: highlighter button in the tool row, with its own colour and width memory (already separate width set) | S |
| Low latency at 120 Hz | PencilKit; pen-up and erase stalls | **phase 1**: remove the stalls; plist key for iPhone; display-link rate range | M |
| Vector strokes that scale cleanly | yes (PencilKit); sharpened on pinch release | phase 2: bake only visible pages, the rest lazily | M |
| No pop-in on load | gate opens before PencilKit renders | phase 2: gate on `canvasViewDidFinishRendering` for visible pages; virtualise far pages | M |

**Scribble-to-erase: PencilKit-native vs ML.** PencilKit has no scribble-to-erase for ink.
`PKToolPickerScribbleItem` [S2] is the handwriting-to-text tool, not an eraser. So there are two
routes:
- **Heuristic.** On pen-up, flag a stroke as a scribble if:
  - it has at least 3 direction reversals within a small box;
  - its path length is more than 4 × the box diagonal;
  - it was drawn quickly.

  Then remove the strokes whose paths it crosses, plus the scribble itself, as one undoable step
  with a short fade. Cheap, no model, tunable. The risk is false positives on cursive "m/w" and
  shading, so it should be a setting.
- **ML** (what GoodNotes does on non-iOS platforms [S8]). Train a small sequence classifier,
  convert it with Core ML Tools, run it on-device. Better precision, but it needs training data we
  don't have. Not worth it before the heuristic has been tried.

## 5. Phases

Every phase is its own PR. **The regression matrix must be green for every phase** (project rule):
- `npm run test:ravenh` on an iPad simulator (`RAVEN_SIMULATOR="iPad Pro 13-inch (M5)"`) and on the
  default iPhone;
- the XCUITest gesture matrix (`GestureMatrixTests`): one-finger pan, two-finger pan, pinch in,
  pinch out, pinch→pan and pan→pinch, pull-to-add-page, #95 centring, and nothing moving under a
  held stroke;
- `WriteStabilityTests`: writing never reloads or remounts a canvas, and no ink moves at 5×;
- the simulated pencil draw (`test ink`);
- an independent review before the owner merges.

The Capacitor app's matrix applies only if a phase ports a fix to `mobile/raven` (none planned).

**Pre-existing matrix failure (found while preparing this plan; not caused by it).**
`GestureMatrixTests.testPagedNotebookGestureMatrix` fails at `GestureMatrixTests.swift:213`
("pinch in zooms out to the fit, the page centred at the fit width"). After the pinch-in, the zoom
settles at 0.74–0.87 against a fit of 0.65. It fails:
- on the iPhone 17 Pro and iPad Pro 13" (M5) simulators (iOS 26.5, Xcode 27.2);
- **identically on an unmodified `7a70cde`** with this PR's app files removed
  (`.evidence/test-ravenh-matrix-baseline.log`).

The other four matrix tests pass. Phase 1 starts by finding out whether this is a real regression
or a harness change in Xcode 27.2, and fixing it, so the gate is green before any canvas change
lands.

**New matrix cases**, added in the phase that introduces each behaviour, in
`ravenhUITests/EraserMatrixTests` plus unit tests:
- E1 object eraser: a tap deletes exactly one stroke; a sweep across 5 strokes deletes 5 as **one**
  undo step; redo restores the erase.
- E2 a fast sweep (simulated 2000 pt/s) across thin strokes misses none, using
  segment-vs-segment hit testing.
- E3 partial eraser: a stroke crossed in the middle splits into two; one undo restores it.
- E4 highlighter-only: a sweep over pen plus highlighter removes only the highlighter (phase 3).
- E5 auto-return off: the eraser stays after lifting. Auto-return on: the previous tool comes back
  after lifting. The lasso follows the same setting.
- E6 Pencil double-tap (`pencilInteraction(_:didReceiveTap:)` called directly) toggles pen ↔ eraser
  and honours `preferredTapAction == .ignore` / `.switchPrevious`.
- E7 erasing never moves the document, and a finger pan or pinch during an erase is refused, as
  during a stroke.
- E8 scribble-to-erase: a scribble over a word removes it; cursive "mmm" and hatching do not
  trigger it (phase 4).

### Phase 1: the felt quick wins (first PR)

Biggest felt improvement for the least risk.

1. **Pen-up without serialisation.**
   - Track "this stroke changed the drawing" from `canvasViewDrawingDidChange` between begin and
     end, plus a stroke-count check. Drop the two `dataRepresentation()` calls.
   - Keep `penBefore` as the display drawing (a value copy, copy-on-write) and convert it to base
     coordinates only when registering the undo. Undo still stores base drawings.
   - Target: pen-up under 1 ms at 3000 strokes.
2. **Eraser in PencilKit.**
   - Eraser modes: `PKEraserTool(.vector, width:)` for the stroke eraser and
     `PKEraserTool(.bitmap/.fixedWidthBitmap, width:)` for the partial eraser.
   - The canvas stays interactive. Undo goes through the same begin/end path as the pen.
   - The custom overlay eraser is kept only for selective erase (phase 3).
   - This removes the per-hit `canvasView.drawing` re-set, gives PencilKit's own coalesced touches,
     incremental erase rendering and immediate start, and fixes the sweep gaps.
   - Width presets: small / medium / large, from `PKEraserTool.defaultWidth(for:)`, `minimumWidth`
     and `maximumWidth`.
3. **Auto-return becomes a setting**, default off (D2). Add a highlighter button in the tool row
   (pen and highlighter keep separate colour and width memory).
4. **Pencil double-tap.** Add a `UIPencilInteraction` on the notebook screen:
   - on iOS 17.5+, `didReceiveTap`; before that, `pencilInteractionDidTap`;
   - honour `UIPencilInteraction.preferredTapAction` (D4): switch eraser = toggle pen ↔ eraser;
     switch previous = the previous tool; show colour palette = open the colour popover;
     ignore = nothing.
5. **Autosave off the main thread.**
   - Serialise the base drawing off the main thread (`PKDrawing` is a value type).
   - Render the "under ink" layers off the main thread from a snapshot (`UIImage` copies of the
     backdrop and images, ruling parameters).
   - Defer the save while a stroke is in progress and for 300 ms after a pen-up.
6. **120 Hz housekeeping.**
   - `CADisableMinimumFrameDurationOnPhone = true` (iPhone Pro).
   - `preferredFrameRateRange(80…120, preferred 120)` on the settle display link only while it runs.
   - Nothing else asks for 120 Hz; PencilKit manages its own [S1, S7].
7. **Fix the eraser comment** (`HnotePageView.swift:1041`) and the memory-bank entry.

Acceptance:
- **Probe, iPad 13" simulator:**
  - pen-up ≤ 2 ms at 3000 strokes;
  - eraser sweep at 1200 strokes with 0 hitches (via the PencilKit eraser, measured with a
    synthetic `PKEraserTool` stroke where possible, otherwise the device overlay);
  - autosave worst frame ≤ 1 interval at 3000 strokes;
  - tool switch ≤ 1 ms.
- **Matrix and new cases E1, E2, E3, E5, E6, E7 green.** E2 for the vector eraser is PencilKit's
  behaviour; the test asserts the result.
- **Device** (owner, overlay): during fast writing on a full page, `hitches=0` in most 2 s windows,
  with worst frame ≤ 2 × the interval. Erasing a dense line shows `hitches ≤ 1`.
- **Video:** the gap between ravenh and GoodNotes on a full page is ≤ 1 frame (240 fps).

### Phase 2: zoom, scroll and load polish
- **Bake only what you can see.** Re-scale the drawings of visible pages (plus one neighbour)
  during the bake. Re-scale the others lazily when they come within one viewport of the screen, so
  the bake cost is per visible page.
- **Stop re-framing so often.** Grow `canvasViewportMargin` and add hysteresis so a steady scroll
  re-frames once per screen, not every quarter screen. Measure tile flicker with the overlay first.
- **Gate on rendering.** The load gate waits for `canvasViewDidFinishRendering` on the visible
  pages, so there is no pop-in.
- **Virtualise far pages.** Pages more than 2 screens away drop their `PKCanvasView` drawing and
  keep a preview image, so opening a long notebook stays fast. The gate then waits for nearby pages
  only, plus previews.
- **Eraser hover ring** on Pencil hover.

Acceptance:
- pinch release ≤ 1 hitch for 20 × 300 and 10 × 1200 notebooks;
- re-frames ≤ 1 per screen of scroll;
- opening a 50-page notebook ≤ 300 ms to the gate on the simulator;
- matrix green, plus a new "zoom bake then scroll to a far page: ink crisp, no flash" UI case.

### Phase 3: selective erase
- **Eraser options:** what it erases (pen / highlighter / both) and whether it erases whole
  strokes or part of a stroke.
- **When a filter is on, our own eraser is used, made incremental:**
  - spatial bucketing of stroke bounds;
  - segment-vs-segment hits over coalesced touches;
  - erased strokes hidden by a per-stroke rebuild at most once per frame, coalesced on the display
    link, never per touch event.
- **Partial erase with a filter** splits strokes with `PKStroke.maskedPathRanges`, or by building
  sub-paths from the `PKStrokePath` points.

Acceptance: E4 green; a filtered sweep at 1200 strokes has ≤ 1 hitch per 30 frames; matrix green.

### Phase 4: scribble-to-erase and Pencil Pro (if wanted, D3)
- **Scribble-to-erase:** the heuristic detector on pen-up, as a setting. The erase is one undo
  step, shown as a brief fade-out.
- **Pencil Pro:** squeeze opens the tool palette at the hover pose [S5]. Hover tool preview.

Acceptance: E8 green, with a false-positive suite of 50 recorded cursive and hatching strokes
(fixtures); matrix green.

## 6. Decisions for the owner (each has a default)

| # | decision | recommended default |
|---|---|---|
| D1 | PencilKit or custom Metal | **PencilKit**: do phases 1–2, then judge Metal on the device video |
| D2 | which eraser modes | **stroke eraser** (default) **+ partial eraser**, 3 sizes; auto-return **off** by default, with a setting; highlighter-only in phase 3 |
| D3 | do you want scribble-to-erase? | **yes, phase 4, heuristic, off by default** until you've tried it; no ML model unless the heuristic misfires |
| D4 | does Pencil double-tap follow the system setting? | **yes**: honour Settings → Apple Pencil (`preferredTapAction`); when the system says "switch eraser", toggle pen ↔ eraser |
| D5 | is the highlighter its own toolbar tool? | **yes**: its own button, keeping its own colour and width |

## Not changing

- The palm and gesture model (#99), the viewport-sized canvas (#108/#110), the load-before-present
  rule, the data format (`PKDrawing` blobs, base 1× coordinates) and sync.
- The Capacitor app's canvas: it diverged on 2026-11-08, and nothing here is ported unless a bug
  exists there.

## 7. Ink model: how ink lies on a page (owner feedback 2026-11-18)

Owner: "page zoom in and out the text gliches as well, can you think more deeply on how ink lies on
a page and how the underlying code should work."

### Coordinate spaces
| space | unit | who uses it |
|---|---|---|
| page (base, 1×) | page points; an A4-ish page is ~8.5 × 11 units × the page's unit width | the stored PKDrawing (`.drawing` files, sync), pen widths (§D), export/PDF |
| layout (committed zoom) | page × `committedZoom` | the ground view's content (pages are laid out at the baked zoom) |
| canvas (display) | page × `displayScale` − window origin | each page's viewport-sized `PKCanvasView`: its strokes are the page strokes transformed by `setViewport` (one `PKDrawing.transformed` per bake / window slide) |
| screen | layout × live pinch `zoomScale` | only during a pinch: the scroll view scales the content view; at rest `zoomScale == 1` |

Selected pen and eraser widths are page-point widths. `PenFactory` scales the selected pen width by
`displayScale` for PencilKit, so new strokes have the same size in page coordinates at every zoom;
existing strokes keep their sizes through a bake because `setViewport` transforms their coordinates
and point sizes together. The eraser radius and PencilKit partial-eraser width likewise scale with the
baked display scale. PencilKit's width cap remains applied to the live tools.

### Where PencilKit rasterises
- PencilKit draws committed strokes into its own tiles (Metal-backed) at the canvas's scale × the
  screen scale, only for the canvas's bounds (viewport-sized, see PRs #108/#110).
- During a pinch nothing is re-rasterised: the content view gets a transform, so the existing tiles are
  scaled (blurry when zooming in, and zooming out shows the area around the viewport-sized canvas
  where no tiles exist).
- On release the bake (`bakeZoomIntoLayout`) resets `zoomScale` to 1, re-lays out the pages and
  re-sets every near page's drawing at the new `displayScale`. PencilKit then re-tiles the visible
  canvas asynchronously, over several frames on a dense page, and calls
  `canvasViewDidFinishRendering` when done.

### Why ink glitches
1. On release (the main one): the bake lays a frozen snapshot (`zoomCoverView`) over the page, but it
   used to fade out on a fixed timer (0.03 s delay + 0.15 s). On a dense page PencilKit's re-tile takes
   longer, so the fade let blank / half-tiled frames show — a flash of missing ink, then a pop.
2. During a pinch out: the canvas is only viewport-sized, so ink outside the old viewport is not drawn
   until release (empty margins that fill in on release).
3. During a pinch in: the scaled tiles are soft until release (the blur → crisp change is expected; it
   must not flash).

### The fix (within PencilKit)
- Keep the existing raster scaled during the gesture (no change: no work during a pinch).
- On release, keep the frozen cover fully opaque until every visible page reports that its rescaled
  drawing finished rendering (`HnotePageView.isRescaleRenderPending` → `onRescaleRendered`), then
  cross-fade (0.1 s) to the crisp render. A 1.5 s cap stops a stuck render freezing the view. No blank
  frame can show, because the cover only goes once crisp ink is underneath.
- Pinch-out margins (2) are not fixed here: it needs either a bigger-than-viewport canvas (more tile
  memory and slower re-tiles on every bake) or a pre-rendered whole-page ink image kept under the
  canvas. Both are possible with PencilKit (`PKDrawing.image(from:scale:)` off the main thread); left as
  the next step.

### Tip sensitivity and tip sharpness (item F)
PencilKit has no pressure-curve or taper setting on `PKInkingTool`: the live stroke is rendered by
PencilKit from its own ink model (`.pen`'s pressure and speed response is fixed). The only ways to
change how pressure maps to width are (a) rewriting the stroke's point sizes after lift — the line
visibly changes shape the moment the Pencil lifts (a pop), which the brief rules out — or (b) drawing
the live and committed ink with our own renderer. (b) is the STOP rule's case, so F is not built; it
waits for the owner's call on the hybrid renderer (open question "ravenh ink engine choice").

### Measured (iPad Pro 13" sim, `InkCostProbeTests` "zoomSharpen", two releases per row, ~8 ms samples for 1 s after each)
| strokes / page | PencilKit re-render after release | samples still re-rendering after 30 ms (what the old fixed fade exposed) | exposed with the render-gated cover |
|---|---|---|---|
| 300 | 79 ms | 8 | **0** |
| 1200 | 235 ms | 41 | **0** |
| 3000 | 577 ms | 106 | **0** |

This confirms the release glitch: at 3000 strokes the old cover was gone ~0.4 s before PencilKit had
finished drawing the page. Trade-off: the frozen (slightly soft) snapshot now stays up for the whole
re-render, so the crisp ink arrives up to ~0.6 s after release on a 3000-stroke page — but never a
blank or half-drawn frame. Other figures in the same run: pen lift 0 / 0.1 / 0.2 ms, erase-sweep
hitches 0 / 0 / 0, pinch-release bake 10 / 13 / 21 ms with 0 / 0 / 2 hitches, autosave worst frame
16.7 ms at every size.
