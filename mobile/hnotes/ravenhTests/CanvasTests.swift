import PDFKit
import UIKit
import XCTest
@testable import ravenh

/// The canvas started as the Capacitor app's Swift (`ios/App/App/Hnote in the deleted Capacitor app`)
/// and has diverged since 2026-11-08 (approved): ravenh's copy is its own.
/// Its deterministic self-tests (real PKDrawing/UndoManager/UIScrollView) run
/// here in the hosted test bundle instead of behind `--raven-self-test`.
@MainActor
final class CanvasTests: XCTestCase {
  private var host: UIView {
    let window = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first
    return window ?? UIWindow(frame: CGRect(x: 0, y: 0, width: 834, height: 1194))
  }

  func testPageViewCoreSelfTest() throws {
    let checks = try HnotePageView.coreSelfTest(in: host)
    XCTAssertGreaterThan(checks.count, 10)
    XCTAssertTrue(checks.contains { $0.contains("window slide") }, "the Freeform canvas checks are the ones that ran: \(checks)")
  }

  func testGroundViewMotionSelfTest() async throws {
    let checks = try await TwozeroHnoteGroundView.motionSelfTest(in: host)
    XCTAssertGreaterThan(checks.count, 5)
  }

  /// Round 3, "the min size should be a bit bigger, with the top of the page
  /// aligning with the bottom of the bar": a paged notebook's floor is the fit
  /// (full width, top flush, slack below); a pinch past it is a rubber band —
  /// centred across, hanging from the top on every frame, with or without a
  /// pan inside the pinch — that releases back to the fit; a drag springs back;
  /// a rotation re-fits; above fit a pan stays where the finger left it. The
  /// infinite canvas (no fit) still pans 1:1 at 0.6× in all four directions.
  func testPagedFloorIsTheFitAndPinchingPastItRubberBandsBack() async throws {
    // Caught here rather than rethrown: Xcode 26's XCTest reports an error thrown
    // out of an async test as an opaque "InvalidTransition", hiding the check name.
    let checks: [String]
    do { checks = try await TwozeroHnoteGroundView.zoomOutPanSelfTest(in: host) } catch { return XCTFail(error.localizedDescription) }
    XCTAssertTrue(checks.contains { $0.hasPrefix("pages") && $0.contains("opens at the fit") }, "pages open at the fit: \(checks)")
    for scale in ["0.9", "0.75", "0.6", "0.5"] {
      XCTAssertTrue(checks.contains { $0.hasPrefix("pages") && $0.contains("mid-pinch at \(scale)× of the fit the page is centred across and hangs from the top") }, "pages hang mid-pinch at \(scale)×: \(checks)")
      XCTAssertTrue(checks.contains { $0.hasPrefix("pages") && $0.contains("pan inside the pinch at \(scale)× leaves it there") }, "pages hang through a pan inside the pinch at \(scale)×: \(checks)")
    }
    XCTAssertTrue(checks.contains { $0.hasPrefix("pages") && $0.contains("rubber-bands back to the fit") }, "a pinch past the fit rubber-bands back: \(checks)")
    for direction in ["right", "left", "down", "up", "diagonally"] {
      XCTAssertTrue(checks.contains { $0.hasPrefix("pages") && $0.contains("after a drag \(direction) the page springs back to the fit") }, "pages spring back after a drag \(direction): \(checks)")
    }
    XCTAssertTrue(checks.contains { $0.hasPrefix("pages") && $0.contains("rotating to landscape re-fits") }, "pages re-fit on rotation: \(checks)")
    XCTAssertTrue(checks.contains { $0.hasPrefix("pages") && $0.contains("keeps its zoom across a rotation") }, "zoomed-in pages keep their zoom on rotation: \(checks)")
    for direction in ["right", "left", "down", "up"] {
      XCTAssertTrue(checks.contains { $0.hasPrefix("pages") && $0.contains("pan \(direction) stays where the finger left it at 3× the fit") }, "pages pan freely above fit \(direction): \(checks)")
      XCTAssertTrue(checks.contains { $0.hasPrefix("infinite") && $0.contains("pan \(direction) stays where the finger left it at 0.6×") }, "infinite pans \(direction): \(checks)")
    }
  }

  /// "It glitches when I write, like it's moving somewhere else — it might be
  /// palm rejection", then "why can't I scroll the pages with one finger now?",
  /// then "now I can't zoom + pan" (the radius / timing heuristics of #97):
  /// one finger pans (with a Pencil around; two where a finger inks).
  /// The pencil guard is PencilKit's own arbitration: the document pan and
  /// pinch require every live page's drawing recognizer to fail and are refused
  /// while PencilKit reports a stroke in progress, so a resting palm (a direct
  /// touch) never pans, pinches, slides the window or bakes a zoom under the
  /// Pencil; the moment the stroke ends a one- or two-finger pan works again;
  /// the first Pencil seen makes the canvas pencil-only. No radius or timing
  /// heuristics anywhere.
  func testFingerAndPalmNeverMoveTheCanvasWhileThePencilDraws() async throws {
    let checks: [String]
    do { checks = try await TwozeroHnoteGroundView.pencilGuardSelfTest(in: host) } catch { return XCTFail(error.localizedDescription) }
    XCTAssertTrue(checks.contains("pencil-only: one finger pans; finger inks: two fingers pan"), "pan finger count per policy: \(checks)")
    for layout in ["pages", "infinite"] {
      XCTAssertTrue(checks.contains { $0.hasPrefix(layout) && $0.contains("require PencilKit's drawing recognizer to fail") }, "\(layout): coordinated with PencilKit: \(checks)")
      XCTAssertTrue(checks.contains { $0.hasPrefix(layout) && $0.contains("with a Pencil around one finger pans the document") }, "\(layout): one-finger pan: \(checks)")
      XCTAssertTrue(checks.contains { $0.hasPrefix(layout) && $0.contains("a one-finger pan with no stroke active moves the document") }, "\(layout): one-finger pan moves: \(checks)")
      XCTAssertTrue(checks.contains { $0.hasPrefix(layout) && $0.contains("a finger pan or pinch is refused while the stroke is in progress") }, "\(layout): pan/pinch mid-stroke refused: \(checks)")
      XCTAssertTrue(checks.contains { $0.hasPrefix(layout) && $0.contains("the moment the stroke ends a pan or pinch may begin again") }, "\(layout): motion back after the stroke: \(checks)")
      XCTAssertTrue(checks.contains { $0.hasPrefix(layout) && $0.contains("a two-finger pan still moves the document") }, "\(layout): two-finger pan: \(checks)")
      XCTAssertTrue(checks.contains { $0.hasPrefix(layout) && $0.contains("the deferred zoom bake runs once the Pencil lifts") }, "\(layout): deferred bake: \(checks)")
    }
    XCTAssertTrue(checks.contains { $0.hasPrefix("pages") && $0.contains("a page added later is coordinated with PencilKit") }, "later page wired: \(checks)")
    XCTAssertTrue(checks.contains { $0.hasPrefix("infinite") && $0.contains("the infinite window does not slide under a stroke in progress") }, "window slide deferred: \(checks)")
  }

  /// Review of #99: the failure requirement on a page's drawing recognizer is
  /// answered to UIKit per attempt from the live page set, never wired with
  /// `require(toFail:)` (permanent, and it retains the recognizer and so the
  /// page's PKCanvasView). Forty pages added and deleted: each deleted page and
  /// its drawing recognizer are released (weak references go nil), the deleted
  /// page's recognizer is no longer required to fail, the remaining page's is,
  /// and no other recognizer pair is given a requirement.
  func testDeletedPagesAreReleasedAndLeaveNoFailureRequirement() async throws {
    let checks: [String]
    do { checks = try await TwozeroHnoteGroundView.pencilGuardSelfTest(in: host) } catch { return XCTFail(error.localizedDescription) }
    XCTAssertTrue(checks.contains { $0.hasPrefix("pages") && $0.contains("a deleted page's drawing recognizer is no longer required to fail; the remaining page's still is") }, "requirement follows the page set: \(checks)")
    XCTAssertTrue(checks.contains { $0.hasPrefix("pages") && $0.contains("40 pages added and deleted: every deleted page and its drawing recognizer were released") }, "deleted pages released: \(checks)")
    XCTAssertTrue(checks.contains { $0.hasPrefix("pages") && $0.contains("after the churn the one remaining page is still coordinated with PencilKit") }, "remaining page still coordinated: \(checks)")
    for layout in ["pages", "infinite"] {
      XCTAssertTrue(checks.contains { $0.hasPrefix(layout) && $0.contains("no other pair is given a failure requirement") }, "\(layout): only pan/pinch vs drawing: \(checks)")
      XCTAssertTrue(checks.contains { $0.hasPrefix(layout) && $0.contains("UIScrollView has no implementation of shouldRequireFailureOf of its own to shadow") }, "\(layout): delegate path is ours: \(checks)")
    }
  }

  /// Review follow-up on #85 (restored after review of #99): an eraser or lasso
  /// pan must defer the window slide the same way a PencilKit stroke does, and
  /// it is the same `isInkingInProgress` that refuses the document pan / pinch.
  func testEraserAndLassoPansDeferTheWindowSlide() throws {
    let page = HnotePageView(pageId: "gesture-flag")
    page.frame = CGRect(x: 0, y: 0, width: 320, height: 414)
    host.addSubview(page)
    defer { page.removeFromSuperview() }
    page.layoutIfNeeded()
    var extentChanges = 0
    var inkingStates: [Bool] = []
    page.onContentExtentChanged = { extentChanges += 1 }
    page.onInkingStateChanged = { inkingStates.append($0) }
    XCTAssertFalse(page.isInkingInProgress)
    page.simulateGesture(.eraser, state: .began)
    XCTAssertTrue(page.isInkingInProgress)
    page.simulateGesture(.eraser, state: .ended)
    XCTAssertFalse(page.isInkingInProgress)
    XCTAssertEqual(extentChanges, 1, "lifting runs the deferred slide")
    page.simulateGesture(.lasso, state: .began)
    XCTAssertTrue(page.isInkingInProgress)
    page.simulateGesture(.lasso, state: .cancelled)
    XCTAssertFalse(page.isInkingInProgress)
    XCTAssertEqual(extentChanges, 2)
    XCTAssertEqual(inkingStates, [true, false, true, false], "the ground view hears each eraser / lasso pan begin and end (it refuses the document pan / pinch in between)")
  }

  /// Review follow-up on #85: the preview of a boundless canvas is its content
  /// bounding box, so the raster's longer side is clamped.
  func testInfinitePreviewClampsTheLongerSide() throws {
    let page = HnotePageView(pageId: "clamp")
    page.frame = CGRect(x: 0, y: 0, width: 320, height: 414)
    host.addSubview(page)
    defer { page.removeFromSuperview() }
    page.layoutIfNeeded()
    page.setLayoutMode("infinite")
    // Ink 20 000 natural points wide: at the app's 2× preview scale that would be
    // a 40 000 px bitmap without the clamp.
    page.appendTestStroke(points: [CGPoint(x: -10_000, y: 0), CGPoint(x: 10_000, y: 0)])
    let image = page.renderExportForTesting(scale: 2)
    let longer = max(image.size.width * image.scale, image.size.height * image.scale)
    XCTAssertLessThanOrEqual(longer, HnotePageView.maxExportSide + 1)
    XCTAssertGreaterThan(longer, HnotePageView.maxExportSide * 0.9)
  }

  /// A wide bounding-box preview is cut into Letter columns (and a tall one into
  /// rows), one PDF page per tile.
  func testTiledPdfExportCutsAGrid() throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("ravenh-pdf-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    func png(_ size: CGSize) throws -> URL {
      let url = dir.appendingPathComponent("\(Int(size.width))x\(Int(size.height)).png")
      let format = UIGraphicsImageRendererFormat(); format.scale = 1
      let data = UIGraphicsImageRenderer(size: size, format: format).pngData { ctx in
        UIColor.white.setFill(); ctx.fill(CGRect(origin: .zero, size: size))
      }
      try data.write(to: url)
      return url
    }
    // Wide: fits the Letter height; 1000:200 → scale 3.96 → 3960 wide → 7 columns.
    let wide = try png(CGSize(width: 1000, height: 200))
    // Tall: fits the Letter width; 400:2000 → 3060 tall → 4 rows.
    let tall = try png(CGSize(width: 400, height: 2000))
    let out = dir.appendingPathComponent("out.pdf")
    try HnotePdf.exportPages([
      .init(preview: wide, background: nil, tile: true),
      .init(preview: tall, background: nil, tile: true),
      .init(preview: tall, background: nil, tile: false),
    ], to: out)
    let doc = try XCTUnwrap(PDFDocument(url: out))
    XCTAssertEqual(doc.pageCount, 7 + 4 + 1)
    XCTAssertEqual(doc.page(at: 0)?.bounds(for: .mediaBox).size, CGSize(width: 612, height: 792))
  }
}
