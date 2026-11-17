import PencilKit
import UIKit
import XCTest
@testable import ravenh

// Unit tests for the GoodNotes-feel build (plan
// `.claude/plans/2026-11-17-ravenh-goodnotes-feel.md`): preferences and their
// defaults (D2–D4), the network guard, scribble detection (E8), the filtered
// eraser (E2/E4), quick tools (E5/E6) and an existing (old-format) notebook.

private func makeStroke(_ points: [CGPoint], ink: PKInk.InkType = .pen, width: CGFloat = 3, transform: CGAffineTransform = .identity) -> PKStroke {
  let controls = points.enumerated().map { i, p in
    PKStrokePoint(location: p, timeOffset: Double(i) / 120, size: CGSize(width: width, height: width), opacity: 1, force: 1, azimuth: 0, altitude: .pi / 2)
  }
  return PKStroke(ink: PKInk(ink, color: .white), path: PKStrokePath(controlPoints: controls, creationDate: Date()), transform: transform, mask: nil)
}

private func hline(y: CGFloat, from x0: CGFloat = 20, to x1: CGFloat = 220, step: CGFloat = 4) -> [CGPoint] {
  stride(from: x0, through: x1, by: step).map { CGPoint(x: $0, y: y) }
}

@MainActor
final class InkPreferencesTests: XCTestCase {
  private var defaults: UserDefaults!
  private let suite = "ravenh.inkprefs.tests"
  override func setUp() { defaults = UserDefaults(suiteName: suite); defaults.removePersistentDomain(forName: suite) }
  override func tearDown() { defaults.removePersistentDomain(forName: suite) }

  func testDefaultsAreThePlanDefaults() {
    let prefs = InkPreferences(defaults: defaults)
    XCTAssertEqual(prefs.eraserMode, .stroke, "D2: the stroke eraser by default")
    XCTAssertEqual(prefs.eraserFilter, .everything)
    XCTAssertFalse(prefs.autoReturn, "D2: auto-return off by default")
    XCTAssertFalse(prefs.scribbleToErase, "D3: scribble-to-erase off by default")
    XCTAssertTrue(prefs.pencilFollowsSystem, "D4: double-tap follows the system preference")
    XCTAssertTrue(prefs.eraser.usesPencilKit)
    XCTAssertEqual(prefs.eraser.pencilKitTool().eraserType, .vector)
  }

  func testChoicesPersist() {
    let prefs = InkPreferences(defaults: defaults)
    prefs.eraserMode = .partial; prefs.eraserSize = .large; prefs.eraserFilter = .highlighterOnly
    prefs.autoReturn = true; prefs.scribbleToErase = true; prefs.pencilFollowsSystem = false
    let again = InkPreferences(defaults: defaults)
    XCTAssertEqual(again.eraser, EraserConfig(mode: .partial, size: .large, filter: .highlighterOnly))
    XCTAssertTrue(again.autoReturn && again.scribbleToErase && !again.pencilFollowsSystem)
    XCTAssertFalse(again.eraser.usesPencilKit, "a filter needs ravenh's eraser")
    XCTAssertEqual(EraserConfig(mode: .partial).pencilKitTool().eraserType, .fixedWidthBitmap)
    let range = PKEraserTool.EraserType.fixedWidthBitmap.validWidthRange
    XCTAssertEqual(EraserConfig(mode: .partial, size: .large).pencilKitTool().width, min(max(36, range.lowerBound), range.upperBound), accuracy: 0.01)
    XCTAssertLessThan(EraserConfig(mode: .partial, size: .small).pencilKitTool().width, EraserConfig(mode: .partial, size: .large).pencilKitTool().width)
  }

  func testPencilShortcutsFollowTheSystemPreference() {
    let prefs = InkPreferences(defaults: defaults)
    XCTAssertEqual(prefs.shortcut(for: .switchEraser), .toggleEraser)
    XCTAssertEqual(prefs.shortcut(for: .switchPrevious), .previousTool)
    XCTAssertEqual(prefs.shortcut(for: .showColorPalette), .showColors)
    XCTAssertEqual(prefs.shortcut(for: .showInkAttributes), .showInkAttributes)
    XCTAssertEqual(prefs.shortcut(for: .ignore), .ignore)
    prefs.pencilFollowsSystem = false
    XCTAssertEqual(prefs.shortcut(for: .ignore), .toggleEraser, "off: double-tap always toggles the eraser")
  }

  func testFilters() {
    XCTAssertTrue(EraserFilter.highlighterOnly.erases(.marker))
    XCTAssertFalse(EraserFilter.highlighterOnly.erases(.pen))
    XCTAssertTrue(EraserFilter.penOnly.erases(.fountainPen))
    XCTAssertFalse(EraserFilter.penOnly.erases(.marker))
  }
}

final class NetworkGuardTests: XCTestCase {
  func testOnlyLoopbackAndTheMockHostAreAllowedInTests() {
    XCTAssertTrue(NetworkGuard.active, "the unit-test host is guarded")
    for ok in ["http://127.0.0.1:1/api", "http://localhost:8080/x", "http://[::1]:9/x", "http://api.test/api/hnotes", "http://s.test/blob", "file:///tmp/x"] {
      XCTAssertTrue(NetworkGuard.isAllowedInTests(URL(string: ok)), ok)
    }
    for bad in [AppConfig.defaultServerUrl, "https://example.com", "http://api.test.evil/x", "http://10.0.0.2/x"] {
      XCTAssertFalse(NetworkGuard.isAllowedInTests(URL(string: bad)), bad)
    }
  }
}

final class ScribbleDetectorTests: XCTestCase {
  /// A fast zig-zag: `passes` horizontal sweeps `width` wide, drifting down.
  static func zigzag(at origin: CGPoint, width: CGFloat = 120, passes: Int = 8, perPass: Int = 6) -> [CGPoint] {
    var out: [CGPoint] = []
    for pass in 0..<passes {
      for i in 0...perPass {
        let f = CGFloat(i) / CGFloat(perPass)
        let x = pass % 2 == 0 ? origin.x + f * width : origin.x + width - f * width
        out.append(CGPoint(x: x, y: origin.y + CGFloat(pass) * 3 + f * 3))
      }
    }
    return out
  }

  func testAScribbleOverAWordErasesIt() {
    let word = (0...40).map { CGPoint(x: 100 + CGFloat($0) * 2.5, y: 200 + sin(CGFloat($0) / 3) * 8) }
    let elsewhere = hline(y: 400, from: 100, to: 200)
    let scribble = Self.zigzag(at: CGPoint(x: 95, y: 190))
    XCTAssertTrue(ScribbleDetector.isScribbleShape(scribble, duration: 0.4))
    XCTAssertEqual(ScribbleDetector.targets(scribble: scribble, duration: 0.4, strokes: [word, elsewhere]), [0])
  }

  func testAScribbleOverNothingErasesNothing() {
    let scribble = Self.zigzag(at: CGPoint(x: 95, y: 190))
    XCTAssertEqual(ScribbleDetector.targets(scribble: scribble, duration: 0.4, strokes: [hline(y: 500)]), [])
  }

  func testSlowBackAndForthIsNotAScribble() {
    XCTAssertFalse(ScribbleDetector.isScribbleShape(Self.zigzag(at: .zero), duration: 30), "too slow to be a scribble")
  }

  /// The false-positive suite: 50 handwriting-like strokes, none a scribble.
  func testHandwritingIsNeverAScribble() {
    var suite: [(String, [CGPoint])] = []
    for i in 0..<10 { // cursive m/n/w: humps across the writing direction
      let humps = 3 + i % 4, w = 18 + CGFloat(i)
      suite.append(("cursive \(i)", (0...(humps * 12)).map { j in
        let t = CGFloat(j) / 12
        return CGPoint(x: t * w, y: -abs(sin(t * .pi)) * (14 + CGFloat(i)))
      }))
    }
    for i in 0..<10 { // looped e/l: small back-loops along a rising baseline
      let loops = 3 + i % 5
      suite.append(("loops \(i)", (0...(loops * 16)).map { j in
        let t = CGFloat(j) / 16 * 2 * .pi
        return CGPoint(x: t * (6 + CGFloat(i) / 2) + cos(t) * 5, y: sin(t) * (8 + CGFloat(i)))
      }))
    }
    for i in 0..<10 { // circles and ovals (o, 0, a)
      let r = 8 + CGFloat(i) * 3
      suite.append(("circle \(i)", (0...30).map { j in
        let t = CGFloat(j) / 30 * 2.1 * .pi
        return CGPoint(x: cos(t) * r, y: sin(t) * r * 0.8)
      }))
    }
    for i in 0..<10 { // hatching: single straight shading lines and long underlines
      let len = 40 + CGFloat(i) * 25, angle = CGFloat(i) * 0.3
      suite.append(("line \(i)", (0...30).map { j in
        CGPoint(x: cos(angle) * len * CGFloat(j) / 30, y: sin(angle) * len * CGFloat(j) / 30)
      }))
    }
    for i in 0..<10 { // letters with one turn back: z, s, 2, 7, check marks
      let w = 20 + CGFloat(i) * 4
      suite.append(("z \(i)", [CGPoint(x: 0, y: 0), CGPoint(x: w, y: 0), CGPoint(x: 0, y: w), CGPoint(x: w, y: w)].flatMap { p in
        (0..<6).map { CGPoint(x: p.x + CGFloat($0) * 0.1, y: p.y) }
      }))
    }
    XCTAssertEqual(suite.count, 50)
    for (name, points) in suite {
      XCTAssertFalse(ScribbleDetector.isScribbleShape(points, duration: 0.3), "\(name) read as a scribble")
    }
  }
}

final class StrokeEraserTests: XCTestCase {
  func testWholeStrokeModeRemovesWhatTheTipCrosses() {
    let strokes = [makeStroke(hline(y: 50)), makeStroke(hline(y: 100)), makeStroke(hline(y: 300))]
    let eraser = StrokeEraser(strokes: strokes, mode: .stroke, filter: .everything, radius: 4)
    XCTAssertTrue(eraser.erase(from: CGPoint(x: 120, y: 20), to: CGPoint(x: 120, y: 130)))
    XCTAssertEqual(eraser.strokes.count, 1, "both lines between the two samples are erased (segment, not point, hit-test)")
  }

  func testAFastSweepCannotJumpOverAThinStroke() {
    // Two samples 300pt apart, a hairline between them.
    let eraser = StrokeEraser(strokes: [makeStroke(hline(y: 150), width: 0.5)], mode: .stroke, filter: .everything, radius: 2)
    eraser.erase(from: CGPoint(x: 100, y: 0), to: CGPoint(x: 101, y: 300))
    XCTAssertTrue(eraser.strokes.isEmpty)
  }

  func testHighlighterOnlyLeavesPenInk() {
    let pen = makeStroke(hline(y: 100)), marker = makeStroke(hline(y: 104), ink: .marker, width: 14)
    let eraser = StrokeEraser(strokes: [pen, marker], mode: .stroke, filter: .highlighterOnly, radius: 6)
    eraser.erase(from: CGPoint(x: 120, y: 60), to: CGPoint(x: 120, y: 140))
    XCTAssertEqual(eraser.strokes.map(\.ink.inkType), [.pen])
    let penOnly = StrokeEraser(strokes: [pen, marker], mode: .stroke, filter: .penOnly, radius: 6)
    penOnly.erase(from: CGPoint(x: 120, y: 60), to: CGPoint(x: 120, y: 140))
    XCTAssertEqual(penOnly.strokes.map(\.ink.inkType), [.marker])
  }

  func testPartialModeCutsAStrokeInTwo() {
    let eraser = StrokeEraser(strokes: [makeStroke(hline(y: 100))], mode: .partial, filter: .penOnly, radius: 6)
    eraser.erase(from: CGPoint(x: 120, y: 60), to: CGPoint(x: 120, y: 140))
    let pieces = eraser.strokes
    XCTAssertEqual(pieces.count, 2)
    XCTAssertLessThan(pieces[0].renderBounds.maxX, 120)
    XCTAssertGreaterThan(pieces[1].renderBounds.minX, 120)
  }

  func testTransformedStrokesHitTestWhereTheyAreDrawn() {
    // A zoom bake stores the scale in the stroke's transform.
    let stroke = makeStroke(hline(y: 50, from: 10, to: 110), transform: CGAffineTransform(scaleX: 2, y: 2))
    let eraser = StrokeEraser(strokes: [stroke], mode: .stroke, filter: .everything, radius: 4)
    XCTAssertFalse(eraser.erase(from: CGPoint(x: 120, y: 30), to: CGPoint(x: 120, y: 70)), "not at the untransformed y")
    XCTAssertTrue(eraser.erase(from: CGPoint(x: 120, y: 80), to: CGPoint(x: 120, y: 120)), "at the drawn (×2) y")
  }

  /// A sweep over a dense page costs per stroke touched: 30 sweep segments
  /// across 3000 strokes stay far inside one 120 Hz frame each.
  func testSweepCostDoesNotScaleWithThePage() {
    var strokes: [PKStroke] = []
    for i in 0..<3000 { strokes.append(makeStroke(hline(y: CGFloat(20 + (i / 6) * 12), from: CGFloat(i % 6) * 60, to: CGFloat(i % 6) * 60 + 48, step: 1.2))) }
    let eraser = StrokeEraser(strokes: strokes, mode: .stroke, filter: .penOnly, radius: 6)
    let t0 = CACurrentMediaTime()
    for i in 0..<30 { eraser.erase(from: CGPoint(x: 10 + CGFloat(i) * 10, y: 100), to: CGPoint(x: 20 + CGFloat(i) * 10, y: 140)) }
    let perSegment = (CACurrentMediaTime() - t0) / 30 * 1000
    XCTAssertGreaterThan(eraser.erasedCount, 0)
    XCTAssertLessThan(perSegment, 4, "a sweep segment took \(perSegment) ms")
  }
}

@MainActor
final class QuickToolsTests: XCTestCase {
  private var defaults: UserDefaults!
  private let suite = "ravenh.quicktools.tests"
  private var app: AppModel!
  private var model: NotebookModel!

  override func setUp() async throws {
    defaults = UserDefaults(suiteName: suite)
    defaults.removePersistentDomain(forName: suite)
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("ravenh-quick-\(UUID().uuidString)")
    addTeardownBlock { try? FileManager.default.removeItem(at: root) }
    app = try AppModel(root: root, session: MockServer.session)
    let hnote = try app.repo.createHnote(layout: .pages)
    model = NotebookModel(hnoteId: hnote.id, app: app, colors: ColorPresetStore(defaults: defaults),
                          penWidths: WidthPresetStore(kind: .pen, defaults: defaults), highlighterWidths: WidthPresetStore(kind: .highlighter, defaults: defaults),
                          highlighterColors: ColorPresetStore.highlighter(defaults: defaults), prefs: InkPreferences(defaults: defaults))
  }

  override func tearDown() async throws {
    model.leave()
    defaults.removePersistentDomain(forName: suite)
  }

  private var page: HnotePageView? { model.pages.first.flatMap { model.canvas.ground.pageViews[$0.id] } }

  func testAutoReturnIsOffByDefaultAndReturnsToThePreviousToolWhenOn() {
    model.tool = .highlighter
    model.tool = .eraser
    model.toolUseFinished()
    XCTAssertEqual(model.tool, .eraser, "E5: off by default — the eraser stays in hand")
    model.prefs.autoReturn = true
    model.toolUseFinished()
    XCTAssertEqual(model.tool, .highlighter, "E5: on — back to the previous tool")
    model.tool = .lasso
    model.toolUseFinished()
    XCTAssertEqual(model.tool, .highlighter, "the lasso returns too")
    model.toolUseFinished()
    XCTAssertEqual(model.tool, .highlighter, "an ink tool is never auto-returned")
  }

  func testPencilDoubleTapFollowsTheSystemPreference() {
    model.tool = .pen
    model.pencilShortcut(.switchEraser)
    XCTAssertEqual(model.tool, .eraser, "E6: switch eraser")
    model.pencilShortcut(.switchEraser)
    XCTAssertEqual(model.tool, .pen, "E6: and back")
    model.tool = .highlighter
    model.pencilShortcut(.switchEraser)
    model.pencilShortcut(.switchEraser)
    XCTAssertEqual(model.tool, .highlighter, "toggles back to the highlighter it came from")
    model.tool = .lasso
    model.pencilShortcut(.switchPrevious)
    XCTAssertEqual(model.tool, .highlighter, "switch previous")
    model.pencilShortcut(.ignore)
    XCTAssertEqual(model.tool, .highlighter, "ignore does nothing")
    model.pencilShortcut(.showColorPalette)
    XCTAssertEqual(model.requestedPopover, .colors)
    model.prefs.pencilFollowsSystem = false
    model.pencilShortcut(.ignore)
    XCTAssertEqual(model.tool, .eraser, "with 'follows system' off a double-tap always toggles the eraser")
  }

  func testPreferencesReachTheCanvas() async throws {
    let page = try XCTUnwrap(page)
    model.tool = .eraser
    XCTAssertEqual(page.toolReadout, "vector")
    model.prefs.eraserMode = .partial
    try await Task.sleep(nanoseconds: 50_000_000)
    XCTAssertEqual(page.toolReadout, "bitmap")
    model.prefs.eraserFilter = .highlighterOnly
    try await Task.sleep(nanoseconds: 50_000_000)
    XCTAssertEqual(page.toolReadout, "filtered-highlighterOnly")
    XCTAssertEqual(page.eraserConfig.mode, .partial)
    model.prefs.scribbleToErase = true
    try await Task.sleep(nanoseconds: 50_000_000)
    XCTAssertTrue(page.scribbleToErase)
    model.tool = .highlighter
    XCTAssertEqual(page.toolReadout, "marker", "the highlighter is PencilKit's marker on the pen tool")
    model.tool = .pen
    XCTAssertEqual(page.toolReadout, "pen")
  }
}

/// "Existing notebooks load and sync unchanged": a page whose drawing was
/// written by the pre-build app (`old-fixture`: two test-hook pen strokes plus
/// a marker, a pen and a fountain-pen stroke, base 1× coordinates) opens with
/// every stroke, re-exports the same strokes at the same place, and opening
/// and leaving it without an edit writes and pushes nothing.
@MainActor
final class OldNotebookTests: XCTestCase {
  static let fixture = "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"

  private var host: UIView {
    UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first ?? UIWindow(frame: CGRect(x: 0, y: 0, width: 834, height: 1194))
  }

  func testAnOldNotebookOpensExportsAndSyncsUnchanged() async throws {
    let old = try PKDrawing(data: XCTUnwrap(Data(base64Encoded: Self.fixture)))
    XCTAssertEqual(old.strokes.count, 5)
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("ravenh-old-\(UUID().uuidString)")
    addTeardownBlock { try? FileManager.default.removeItem(at: root) }
    let app = try AppModel(root: root, session: MockServer.session)
    let hnote = try app.repo.createHnote(title: "old", layout: .pages)
    let page = try app.repo.createPage(hnote.id, template: "grid-dark")
    let tmp = root.appendingPathComponent("fixture")
    try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
    let drawingFile = tmp.appendingPathComponent("d"), previewFile = tmp.appendingPathComponent("p")
    try Data(base64Encoded: Self.fixture)!.write(to: drawingFile)
    try UIGraphicsImageRenderer(size: CGSize(width: 4, height: 4)).pngData { _ in }.write(to: previewFile)
    try app.repo.savePageDrawing(page.id, drawingTmp: drawingFile, previewTmp: previewFile)
    // As if it had synced: nothing pending.
    try app.db.run("UPDATE hnote_pages SET dirty = 0, drawing_dirty = 0, background_dirty = 0")
    try app.db.run("UPDATE hnotes SET dirty = 0")
    app.refreshStatus()
    let pendingBefore = app.status.pendingChanges
    let stored = try XCTUnwrap(app.repo.listPages(hnote.id).first?.drawingUrl)
    let storedBytes = try Data(contentsOf: BlobLoader.fileURL(fromPathOrUri: stored))

    let model = NotebookModel(hnoteId: hnote.id, app: app, prefs: InkPreferences(defaults: UserDefaults(suiteName: "ravenh.old.tests")!))
    model.canvas.ground.frame = CGRect(x: 0, y: 0, width: 390, height: 700)
    host.addSubview(model.canvas.ground)
    defer { model.canvas.ground.removeFromSuperview() }
    model.canvas.ground.layoutIfNeeded()
    let deadline = Date().addingTimeInterval(5)
    while !model.isReady, Date() < deadline { try await Task.sleep(nanoseconds: 20_000_000) }
    XCTAssertTrue(model.isReady)
    let pageView = try XCTUnwrap(model.canvas.ground.pageViews[page.id])
    XCTAssertEqual(pageView.strokeCount, 5, "every old stroke is on the canvas")
    XCTAssertEqual(pageView.markerCount, 1, "the old highlighter stroke is still a highlighter stroke")

    // Re-export (what a save writes): same strokes, same base coordinates.
    let exported = tmp.appendingPathComponent("exported")
    try await model.canvas.exportDrawingToFile(pageId: page.id, url: exported)
    let again = try PKDrawing(data: Data(contentsOf: exported))
    XCTAssertEqual(again.strokes.count, old.strokes.count)
    XCTAssertEqual(again.bounds.minX, old.bounds.minX, accuracy: 0.5)
    XCTAssertEqual(again.bounds.minY, old.bounds.minY, accuracy: 0.5)
    XCTAssertEqual(again.bounds.width, old.bounds.width, accuracy: 0.5)
    XCTAssertEqual(again.strokes.map(\.ink.inkType), old.strokes.map(\.ink.inkType))

    // Open + leave without an edit: no save, nothing to push, file untouched.
    model.leave()
    try await Task.sleep(nanoseconds: 1_600_000_000)
    app.refreshStatus()
    XCTAssertEqual(app.status.pendingChanges, pendingBefore, "opening an old notebook queues nothing for sync")
    let after = try XCTUnwrap(app.repo.listPages(hnote.id).first?.drawingUrl)
    XCTAssertEqual(try Data(contentsOf: BlobLoader.fileURL(fromPathOrUri: after)), storedBytes, "the stored drawing is byte-for-byte unchanged")
  }
}
