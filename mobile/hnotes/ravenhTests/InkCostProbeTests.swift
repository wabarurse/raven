import PencilKit
import QuartzCore
import UIKit
import XCTest
@testable import ravenh

/// Opt-in measurement, not a regression test (plan
/// `.claude/plans/2026-11-17-ravenh-goodnotes-feel.md`, step 2). It drives the
/// REAL notebook stack (`NotebookModel` → `HnoteCanvasController` →
/// `TwozeroHnoteGroundView` → `HnotePageView`) on handwriting-sized drawings and
/// records, for each interaction, the main-thread wall time of the synchronous
/// work and the frames a `CADisplayLink` saw hitch while it ran. The simulator
/// has no Pencil and renders PencilKit's Metal on the Mac GPU, so these are
/// relative costs of OUR code around PencilKit, never ink latency — that needs
/// the owner's iPad (`-RAVENH_FRAME_HUD` overlay + the slow-motion video in the plan).
///
///   TEST_RUNNER_RAVENH_PROBE=1 xcodebuild test-without-building … \
///     -only-testing:ravenhTests/InkCostProbeTests
///
/// Each figure is printed as an `INK_PROBE {json}` line.
@MainActor
final class InkCostProbeTests: XCTestCase {
  private var host: UIView {
    let window = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first
    return window ?? UIWindow(frame: CGRect(x: 0, y: 0, width: 1032, height: 1376))
  }

  override func setUp() async throws {
    guard ProcessInfo.processInfo.environment["RAVENH_PROBE"] == "1" else {
      throw XCTSkip("opt-in measurement: set TEST_RUNNER_RAVENH_PROBE=1")
    }
  }

  // MARK: Fixtures

  /// One handwritten "word": a 40-point wiggle ~48pt wide, the size and point
  /// density of a Pencil stroke written at normal speed.
  private static func word(at origin: CGPoint, seed: Int) -> PKStroke {
    let points = (0..<40).map { i -> PKStrokePoint in
      let t = CGFloat(i) / 39
      let x = origin.x + t * 48
      let y = origin.y + sin(t * .pi * 4 + CGFloat(seed)) * 7
      return PKStrokePoint(location: CGPoint(x: x, y: y), timeOffset: Double(i) / 120, size: CGSize(width: 3, height: 3),
                           opacity: 1, force: 1, azimuth: 0, altitude: .pi / 2)
    }
    return PKStroke(ink: PKInk(.pen, color: .white), path: PKStrokePath(controlPoints: points, creationDate: Date()))
  }

  /// `count` words in lines across a page `width` wide (from y = 80, so the
  /// eraser probe point (40, 40) is clear of them).
  private static func page(strokes count: Int, width: CGFloat) -> PKDrawing {
    var strokes: [PKStroke] = []
    let perLine = max(1, Int((width - 40) / 60))
    for i in 0..<count {
      let line = i / perLine, column = i % perLine
      strokes.append(word(at: CGPoint(x: 20 + CGFloat(column) * 60, y: 80 + CGFloat(line % 60) * 20), seed: i))
    }
    return PKDrawing(strokes: strokes)
  }

  private func makeNotebook(pages: Int, strokesPerPage: Int) throws -> (AppModel, NotebookModel) {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("ravenh-probe-\(UUID().uuidString)")
    addTeardownBlock { try? FileManager.default.removeItem(at: root) }
    let app = try AppModel(root: root, session: MockServer.session)
    let hnote = try app.repo.createHnote(layout: .pages)
    let tmp = root.appendingPathComponent("fixtures")
    try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
    let drawing = Self.page(strokes: strokesPerPage, width: 360).dataRepresentation()
    let png = UIGraphicsImageRenderer(size: CGSize(width: 4, height: 4)).pngData { _ in }
    for _ in 0..<pages {
      let page = try app.repo.createPage(hnote.id, template: "grid-dark")
      let d = tmp.appendingPathComponent(UUID().uuidString), p = tmp.appendingPathComponent(UUID().uuidString)
      try drawing.write(to: d)
      try png.write(to: p)
      try app.repo.savePageDrawing(page.id, drawingTmp: d, previewTmp: p)
    }
    let suite = "ravenh.probe.\(UUID().uuidString)"
    addTeardownBlock { UserDefaults.standard.removePersistentDomain(forName: suite) }
    return (app, NotebookModel(hnoteId: hnote.id, app: app, prefs: InkPreferences(defaults: UserDefaults(suiteName: suite)!)))
  }

  private func waitUntil(_ timeout: TimeInterval = 30, _ condition: @MainActor () -> Bool) async {
    let deadline = Date().addingTimeInterval(timeout)
    while !condition(), Date() < deadline { try? await Task.sleep(nanoseconds: 5_000_000) }
  }

  // MARK: Frame monitor

  /// Frame deltas seen by a display link while `body` (and `settle` seconds
  /// after it) ran. A hitch is a frame later than 1.5 × the link's own interval.
  final class FrameMonitor: NSObject {
    private var link: CADisplayLink?
    private var last: CFTimeInterval = 0
    private(set) var deltas: [Double] = []
    private(set) var interval: Double = 1.0 / 60
    func start() {
      let link = CADisplayLink(target: self, selector: #selector(tick(_:)))
      link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 120, preferred: 120)
      link.add(to: .main, forMode: .common)
      self.link = link
    }
    @objc private func tick(_ link: CADisplayLink) {
      interval = link.targetTimestamp - link.timestamp
      if last > 0 { deltas.append((link.timestamp - last) * 1000) }
      last = link.timestamp
    }
    func stop() { link?.invalidate(); link = nil }
    var hitches: [Double] { deltas.filter { $0 > interval * 1000 * 1.5 } }
  }

  private func report(_ name: String, _ fields: [String: Any]) {
    var all = fields
    all["probe"] = name
    let data = (try? JSONSerialization.data(withJSONObject: all, options: [.sortedKeys])) ?? Data()
    print("INK_PROBE \(String(decoding: data, as: UTF8.self))")
  }

  private func ms(_ seconds: CFTimeInterval) -> Double { (seconds * 10_000).rounded() / 10 }

  /// Wall time of `body` (plus a CA flush), median and max over `runs`.
  private func time(runs: Int, before: () -> Void = {}, _ body: () -> Void) -> (median: Double, max: Double) {
    var samples: [Double] = []
    for _ in 0..<runs {
      before()
      let t0 = CACurrentMediaTime()
      body()
      CATransaction.flush()
      samples.append(ms(CACurrentMediaTime() - t0))
    }
    samples.sort()
    return (samples[samples.count / 2], samples.last ?? 0)
  }

  private func monitored(_ settle: TimeInterval, _ body: () async -> Void) async -> FrameMonitor {
    let monitor = FrameMonitor()
    monitor.start()
    try? await Task.sleep(nanoseconds: 150_000_000)
    await body()
    try? await Task.sleep(nanoseconds: UInt64(settle * 1_000_000_000))
    monitor.stop()
    return monitor
  }

  private func frames(_ m: FrameMonitor) -> [String: Any] {
    ["frames": m.deltas.count, "hitches": m.hitches.count, "worstFrameMs": ms((m.deltas.max() ?? 0) / 1000),
     "hitchMs": ms(m.hitches.reduce(0, +) / 1000), "frameIntervalMs": ms(m.interval)]
  }

  // MARK: The probe

  func testMeasureInteractionCosts() async throws {
    for (pages, strokes) in [(20, 300), (10, 1200), (3, 3000)] {
      try await probe(pages: pages, strokesPerPage: strokes)
    }
  }

  private func probe(pages: Int, strokesPerPage: Int) async throws {
    let tag: [String: Any] = ["pages": pages, "strokesPerPage": strokesPerPage]
    func with(_ fields: [String: Any]) -> [String: Any] { fields.merging(tag) { a, _ in a } }

    // Open: mount → every page decoded, applied and laid out (the load gate).
    let (_, model) = try makeNotebook(pages: pages, strokesPerPage: strokesPerPage)
    let ground = model.canvas.ground
    ground.frame = host.bounds
    let opened = CACurrentMediaTime()
    host.addSubview(ground)
    defer { model.leave(); ground.removeFromSuperview() }
    ground.layoutIfNeeded()
    await waitUntil { model.canvas.isReady }
    report("open", with(["readyMs": ms(CACurrentMediaTime() - opened), "ready": model.canvas.isReady]))
    try await Task.sleep(nanoseconds: 300_000_000)

    guard let firstId = model.pages.first?.id, let page = ground.pageViews[firstId],
          let scroll = ground.subviews.compactMap({ $0 as? HnoteCanvasScrollView }).first else {
      return XCTFail("no page / scroll view")
    }

    // Pen down / pen up bookkeeping (what `canvasViewDidBegin/EndUsingTool`
    // runs on the main thread around every stroke), at rest zoom.
    let down = time(runs: 15) { page.beginTestStroke() }
    page.endTestStroke()
    // Pen-up after a stroke that changed the drawing (PencilKit reports the change while the tool is down).
    let up = time(runs: 15, before: { page.beginTestStroke(); page.markTestDrawingChanged() }) { page.endTestStroke() }
    report("strokeBookkeeping", with(["zoom": 1, "penDownMs": down.median, "penDownMaxMs": down.max, "penUpMs": up.median, "penUpMaxMs": up.max]))
    // Which part of pen-up it is: the same call with the page's host callbacks
    // detached one at a time (autosave schedule, extent sync, stroke-state).
    let hooks = (page.onDrawingChanged, page.onContentExtentChanged, page.onInkingStateChanged)
    page.onDrawingChanged = nil
    let upNoSave = time(runs: 10, before: { page.beginTestStroke(); page.markTestDrawingChanged() }) { page.endTestStroke() }
    page.onContentExtentChanged = nil
    let upNoExtent = time(runs: 10, before: { page.beginTestStroke(); page.markTestDrawingChanged() }) { page.endTestStroke() }
    page.onInkingStateChanged = nil
    let upBare = time(runs: 10, before: { page.beginTestStroke(); page.markTestDrawingChanged() }) { page.endTestStroke() }
    (page.onDrawingChanged, page.onContentExtentChanged, page.onInkingStateChanged) = hooks
    report("penUpBreakdown", with(["withoutAutosaveScheduleMs": upNoSave.median, "alsoWithoutExtentSyncMs": upNoExtent.median, "bareMs": upBare.median]))

    // Tool switch: pen → eraser → pen across every page.
    let toEraser = time(runs: 10, before: { model.tool = .pen }) { model.tool = .eraser }
    let toPen = time(runs: 10, before: { model.tool = .eraser }) { model.tool = .pen }
    report("toolSwitch", with(["toEraserMs": toEraser.median, "toPenMs": toPen.median]))

    // Eraser. The default eraser is PencilKit's own PKEraserTool (no main-thread
    // work of ours per touch; it cannot be driven without a Pencil here). The
    // whole-stroke eraser (sized) is ravenh's: 30 short vertical
    // strokes stand in a row at y 30…60; a sweep along y = 45 crosses one per
    // frame, as when scrubbing out a line of writing.
    model.prefs.eraserMode = .stroke
    try await Task.sleep(nanoseconds: 30_000_000)
    model.tool = .eraser
    let row = (0..<30).map { CGFloat(30 + $0 * 10) }
    for x in row {
      let top = page.naturalRect(fromPage: CGRect(x: x, y: 30, width: 0, height: 0)).origin
      let bottom = page.naturalRect(fromPage: CGRect(x: x, y: 60, width: 0, height: 0)).origin
      page.appendTestStroke(points: [top, bottom])
    }
    let strokesBefore = page.strokeCount
    var beginMs = 0.0
    var moveMs: [Double] = []
    // Strokes the tip has passed that are still on the canvas, a frame or so
    // after each move (the owner's "strokes stay until the pen lifts").
    var stale: [Int] = []
    let sweep = await monitored(0.4) {
      let t0 = CACurrentMediaTime()
      page.simulateGesture(.eraser, state: .began, at: CGPoint(x: 20, y: 45))
      beginMs = ms(CACurrentMediaTime() - t0)
      for (i, x) in row.enumerated() {
        let t = CACurrentMediaTime()
        page.simulateGesture(.eraser, state: .changed, at: CGPoint(x: x + 3, y: 45))
        CATransaction.flush()
        moveMs.append(ms(CACurrentMediaTime() - t))
        try? await Task.sleep(nanoseconds: 8_000_000)
        stale.append(max(0, page.strokeCount - (strokesBefore - (i + 1))))
      }
      let t1 = CACurrentMediaTime()
      page.simulateGesture(.eraser, state: .ended, at: CGPoint(x: 330, y: 45))
      CATransaction.flush()
      moveMs.append(ms(CACurrentMediaTime() - t1))
    }
    moveMs.sort()
    report("eraser", with(["erased": strokesBefore - page.strokeCount, "sweepBeginMs": beginMs,
                           "staleMax": stale.max() ?? 0, "staleBeforeLift": stale.last ?? 0,
                           "hitFrameMs": moveMs[moveMs.count / 2], "hitFrameMaxMs": moveMs.last ?? 0].merging(frames(sweep)) { a, _ in a }))
    model.tool = .pen

    // Zoom: a pinch released at 1.6× and back (the bake re-sets every page's drawing).
    var bakeMs: [Double] = []
    // Frame capture after each release: per frame, is PencilKit still
    // re-rendering a visible page, and how opaque is the frozen cover? A frame
    // is "exposed" when the re-render is unfinished and the cover lets it show.
    // `oldTimerExposed` counts the frames the previous fixed fade (0.03 s delay
    // + 0.15 s) would have exposed: still rendering after 30 ms.
    var exposed = 0, oldTimerExposed = 0, renderFrames = 0, sampled = 0
    var sharpenMs: [Double] = []
    let bakes = await monitored(0.5) {
      for scale in [1.6, 1 / 1.6] {
        scroll.zoomScale = scale
        let t0 = CACurrentMediaTime()
        ground.scrollViewDidEndZooming(scroll, with: nil, atScale: scale)
        CATransaction.flush()
        bakeMs.append(ms(CACurrentMediaTime() - t0))
        while CACurrentMediaTime() - t0 < 1.0 {
          try? await Task.sleep(nanoseconds: 8_000_000)
          sampled += 1
          let pending = ground.pagesAwaitingRescaleRender > 0
          if pending { renderFrames += 1 }
          if pending && ground.zoomCoverOpacity < 0.99 { exposed += 1 }
          if pending && CACurrentMediaTime() - t0 > 0.03 { oldTimerExposed += 1 }
        }
        sharpenMs.append(ground.lastSharpenWaitMs)
      }
    }
    report("zoomBake", with(["bakeInMs": bakeMs.first ?? 0, "bakeOutMs": bakeMs.last ?? 0].merging(frames(bakes)) { a, _ in a }))
    report("zoomSharpen", with(["samples": sampled, "renderPendingSamples": renderFrames, "exposedSamples": exposed,
                                "oldTimerExposedSamples": oldTimerExposed, "sharpenWaitMs": sharpenMs.max() ?? 0,
                                "timeouts": ground.sharpenTimeoutCount]))

    // Pen down / up again while zoomed (the drawing is now in scaled display
    // coordinates, so `baseFromDisplay` transforms it).
    scroll.zoomScale = 2
    ground.scrollViewDidEndZooming(scroll, with: nil, atScale: 2)
    try await Task.sleep(nanoseconds: 400_000_000)
    let downZ = time(runs: 15) { page.beginTestStroke() }
    page.endTestStroke()
    let upZ = time(runs: 15, before: { page.beginTestStroke(); page.markTestDrawingChanged() }) { page.endTestStroke() }
    report("strokeBookkeeping", with(["zoom": 2, "penDownMs": downZ.median, "penDownMaxMs": downZ.max, "penUpMs": upZ.median, "penUpMaxMs": upZ.max]))
    scroll.zoomScale = 0.5
    ground.scrollViewDidEndZooming(scroll, with: nil, atScale: 0.5)
    try await Task.sleep(nanoseconds: 400_000_000)

    // Scroll: a steady 1600 pt/s one-finger fling-speed pan down the notebook for 2 s.
    let awaitingBeforeScroll = ground.pagesAwaitingDisplayScaleCount
    let reframesBefore = ground.pageViews.values.map(\.canvasReframeCount).reduce(0, +)
    let start = scroll.contentOffset
    let scrolled = await monitored(0.2) {
      let t0 = CACurrentMediaTime()
      while CACurrentMediaTime() - t0 < 2 {
        let y = start.y + CGFloat(CACurrentMediaTime() - t0) * 1600
        scroll.contentOffset = CGPoint(x: start.x, y: min(y, max(0, scroll.contentSize.height - scroll.bounds.height)))
        try? await Task.sleep(nanoseconds: 4_000_000)
      }
    }
    let reframes = ground.pageViews.values.map(\.canvasReframeCount).reduce(0, +) - reframesBefore
    report("scroll", with(["canvasReframes": reframes, "awaitingRescale": awaitingBeforeScroll].merging(frames(scrolled)) { a, _ in a }))
    scroll.contentOffset = start

    // Save: a stroke ends → 1 s debounce → export drawing + preview + repo write.
    page.appendTestStroke(points: [CGPoint(x: 100, y: 40), CGPoint(x: 140, y: 44)])
    // The test hook re-sets the whole drawing (a real stroke does not), and
    // PencilKit re-renders the page for it: let that finish before measuring
    // the save, which starts 1 s after the edit.
    try await Task.sleep(nanoseconds: 600_000_000)
    let saved = await monitored(0.3) {
      await waitUntil(5) { model.saving }
      await waitUntil(10) { !model.saving }
    }
    report("autosave", with(frames(saved)))

    // Page load into PencilKit: set the drawing on a fresh page-sized canvas
    // and wait for PencilKit to say it finished rendering (stroke pop-in).
    final class RenderWatch: NSObject, PKCanvasViewDelegate {
      var finished: CFTimeInterval?
      func canvasViewDidFinishRendering(_ canvasView: PKCanvasView) { finished = CACurrentMediaTime() }
    }
    let canvas = PKCanvasView(frame: CGRect(x: 0, y: 0, width: 760, height: 984))
    canvas.backgroundColor = .clear
    let watch = RenderWatch()
    canvas.delegate = watch
    host.addSubview(canvas)
    defer { canvas.removeFromSuperview() }
    let fixture = Self.page(strokes: strokesPerPage, width: 360)
    let data = fixture.dataRepresentation()
    let t0 = CACurrentMediaTime()
    let decoded = try PKDrawing(data: data)
    let decodeMs = ms(CACurrentMediaTime() - t0)
    let t1 = CACurrentMediaTime()
    canvas.drawing = decoded
    let assignMs = ms(CACurrentMediaTime() - t1)
    await waitUntil(5) { watch.finished != nil }
    let renderMs = watch.finished.map { ms($0 - t1) } ?? -1
    // A stroke-eraser hit, as PencilKit sees it: the whole drawing minus one stroke.
    watch.finished = nil
    var minusOne = decoded
    minusOne.strokes.removeLast()
    let t2 = CACurrentMediaTime()
    canvas.drawing = minusOne
    await waitUntil(5) { watch.finished != nil }
    let rerenderMs = watch.finished.map { ms($0 - t2) } ?? -1
    let serialize = time(runs: 5) { _ = decoded.dataRepresentation() }
    // What `canvasViewDidEndUsingTool` does at a baked zoom: display → base
    // (`baseFromDisplay`) for before and after, then serialise both to compare.
    let pageScale = 1 / max(0.0001, page.naturalRect(fromPage: CGRect(x: 0, y: 0, width: 1, height: 1)).width)
    let displayed = decoded.transformed(using: CGAffineTransform(scaleX: pageScale, y: pageScale))
    var base = displayed
    let transform = time(runs: 5) { base = displayed.transformed(using: CGAffineTransform(scaleX: 1 / pageScale, y: 1 / pageScale)) }
    let serializeBase = time(runs: 5) { _ = base.dataRepresentation() }
    let compare = time(runs: 5) { _ = base.dataRepresentation() != displayed.dataRepresentation() }
    report("pencilKit", with(["decodeMs": decodeMs, "assignMs": assignMs, "firstRenderMs": renderMs,
                              "rerenderAfterEraseMs": rerenderMs, "serializeMs": serialize.median, "bytes": data.count,
                              "pageDisplayScale": (Double(pageScale) * 1000).rounded() / 1000, "transformMs": transform.median,
                              "serializeTransformedMs": serializeBase.median, "penUpCompareMs": compare.median]))
  }
}
