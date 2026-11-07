import PDFKit
import UIKit
import XCTest
@testable import ravenh

/// The canvas is the Swift from the Capacitor app (`mobile/raven/ios/App/App/Hnote`)
/// dropped in unchanged apart from the two review follow-ups; its own
/// deterministic self-tests (real PKDrawing/UndoManager/UIScrollView) run here
/// in the hosted test bundle instead of behind `--raven-self-test`.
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

  /// "I can zoom in and pan but I can't zoom out and pan in the same way":
  /// both layouts at 0.6× must pan in all four directions by the expected amount.
  func testZoomedOutCanvasPansInAllFourDirections() async throws {
    // Caught here rather than rethrown: Xcode 26's XCTest reports an error thrown
    // out of an async test as an opaque "InvalidTransition", hiding the check name.
    let checks: [String]
    do { checks = try await TwozeroHnoteGroundView.zoomOutPanSelfTest(in: host) } catch { return XCTFail(error.localizedDescription) }
    for layout in ["pages", "infinite"] {
      for direction in ["right", "left", "down", "up"] {
        XCTAssertTrue(checks.contains { $0.hasPrefix(layout) && $0.contains("pan \(direction) stays") }, "\(layout) pans \(direction): \(checks)")
      }
    }
  }

  /// Review follow-up on #85: an eraser or lasso pan must defer the window
  /// slide the same way a PencilKit stroke does.
  func testEraserAndLassoPansDeferTheWindowSlide() throws {
    let page = HnotePageView(pageId: "gesture-flag")
    page.frame = CGRect(x: 0, y: 0, width: 320, height: 414)
    host.addSubview(page)
    defer { page.removeFromSuperview() }
    page.layoutIfNeeded()
    var extentChanges = 0
    page.onContentExtentChanged = { extentChanges += 1 }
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
