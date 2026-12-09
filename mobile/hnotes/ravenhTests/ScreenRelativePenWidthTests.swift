import PencilKit
import XCTest
@testable import ravenh

/// The selected width is screen-relative: PencilKit receives nominal width at
/// every baked zoom, and page-coordinate width is nominal ÷ displayScale.
final class ScreenRelativePenWidthTests: XCTestCase {
  /// A horizontal stroke as PencilKit commits it on a canvas at `scale`.
  private func pageWidth(of pen: Pen, drawnAt scale: CGFloat) -> CGFloat {
    let tool = PenFactory.tool(for: pen, displayScale: scale)
    let points = (0..<20).map { i in
      PKStrokePoint(location: CGPoint(x: CGFloat(i) * 10 * scale, y: 100 * scale), timeOffset: Double(i) * 0.01,
                    size: CGSize(width: tool.width, height: tool.width), opacity: 1, force: 1, azimuth: 0, altitude: .pi / 2)
    }
    var stroke = PKStroke(ink: tool.ink, path: PKStrokePath(controlPoints: points, creationDate: Date()))
    let page = PKDrawing(strokes: [stroke]).transformed(using: CGAffineTransform(scaleX: 1 / scale, y: 1 / scale))
    let s = try! XCTUnwrap(page.strokes.first)
    let t = s.transform
    return s.path[0].size.width * sqrt(abs(t.a * t.d - t.b * t.c))
  }

  func testToolWidthIsScreenStableAndPageWidthFollowsZoom() {
    let pen = Pen(nib: .fountain, colorHex: "#000000", width: 5)
    for scale in [0.5, 1, 3] as [CGFloat] {
      let canvasWidth = PenFactory.tool(for: pen, displayScale: scale).width
      XCTAssertEqual(canvasWidth, PenNib.fountain.pencilKitWidth(nominal: pen.width), accuracy: 0.01)
      XCTAssertEqual(pageWidth(of: pen, drawnAt: scale), PenNib.fountain.pencilKitWidth(nominal: pen.width) / scale, accuracy: 0.03)
      XCTAssertEqual(pageWidth(of: pen, drawnAt: scale) * scale,
                     pageWidth(of: pen, drawnAt: 1), accuracy: 0.03)
    }
  }

  func testCanvasWidthDoesNotChangeWithBakedZoom() {
    let pen = Pen.default
    let widths = [0.5, 1, 3].map { PenFactory.tool(for: pen, displayScale: $0).width }
    XCTAssertEqual(widths[0], widths[1], accuracy: 0.001)
    XCTAssertEqual(widths[1], widths[2], accuracy: 0.001)
  }

  /// Mid-pinch, before the zoom is baked, a canvas point is `liveZoom` screen
  /// points: the nib divides by it to stay the same size on screen.
  func testLivePinchCounterScalesTheNib() {
    let pen = Pen(nib: .fountain, colorHex: "#000000", width: 5)
    let nominal = PenNib.fountain.pencilKitWidth(nominal: pen.width)
    for live in [0.8, 1, 2] as [CGFloat] {
      let width = PenFactory.tool(for: pen, displayScale: 2, liveZoom: live).width
      XCTAssertEqual(width * live, nominal, accuracy: 0.01, "on-screen nib at live zoom \(live)")
    }
    let range = PenNib.fountain.inkType.validWidthRange
    XCTAssertEqual(PenFactory.tool(for: pen, displayScale: 1, liveZoom: 1000).width, range.lowerBound, accuracy: 0.001, "clamped to PencilKit's range")
  }
}
