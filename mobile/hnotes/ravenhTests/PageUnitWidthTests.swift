import PencilKit
import XCTest
@testable import ravenh

/// Owner, 2026-11-18: "pen thickness should not depend on page zoom". A stroke
/// drawn at 0.6×, 1× or 3× (or at the extremes, 0.5× and 5×) has the same width
/// on the page. The canvas is the page × the baked zoom, so a stroke drawn with
/// the factory's tool, corrected if PencilKit capped it, then brought back to
/// page coordinates (what export does) must be as wide as the pen's page width.
final class PageUnitWidthTests: XCTestCase {
  /// A horizontal stroke as PencilKit would commit it on a canvas at `scale`,
  /// resized when the live width was capped (`HnotePageView.correctPenWidthIfCapped`).
  private func pageWidth(of pen: Pen, drawnAt scale: CGFloat) -> CGFloat {
    let tool = PenFactory.tool(for: pen, displayScale: scale)
    let points = (0..<20).map { i in
      PKStrokePoint(location: CGPoint(x: CGFloat(i) * 10 * scale, y: 100 * scale), timeOffset: Double(i) * 0.01,
                    size: CGSize(width: tool.width, height: tool.width), opacity: 1, force: 1, azimuth: 0, altitude: .pi / 2)
    }
    var stroke = PKStroke(ink: tool.ink, path: PKStrokePath(controlPoints: points, creationDate: Date()))
    let factor = PenFactory.widthCorrection(for: pen, displayScale: scale)
    if abs(factor - 1) > 0.02 { stroke = PenFactory.resized(stroke, by: factor) }
    let page = PKDrawing(strokes: [stroke]).transformed(using: CGAffineTransform(scaleX: 1 / scale, y: 1 / scale))
    let s = try! XCTUnwrap(page.strokes.first)
    let t = s.transform
    return s.path[0].size.width * sqrt(abs(t.a * t.d - t.b * t.c))
  }

  func testTheSameWidthOnThePageAtEveryZoom() {
    for width in [1.0, 2, 5, 10, 20] {
      let pen = Pen(nib: .fountain, colorHex: "#000000", width: CGFloat(width))
      let expected = PenNib.fountain.pencilKitWidth(nominal: CGFloat(width))
      for scale in [0.5, 0.6, 1, 3, 5] as [CGFloat] {
        XCTAssertEqual(pageWidth(of: pen, drawnAt: scale), expected, accuracy: expected * 0.03,
                       "\(width) pt pen drawn at \(scale)× is \(expected) pt on the page")
      }
    }
  }

  func testOnlyACappedLiveWidthNeedsACorrection() {
    let medium = Pen(nib: .fountain, colorHex: "#000000", width: 5)
    for scale in [0.6, 1, 3] as [CGFloat] {
      XCTAssertEqual(PenFactory.widthCorrection(for: medium, displayScale: scale), 1, accuracy: 0.001, "the 5 pt pen at \(scale)× is drawn live at its page width")
    }
    let thick = Pen(nib: .fountain, colorHex: "#000000", width: 20)
    XCTAssertGreaterThan(PenFactory.widthCorrection(for: thick, displayScale: 5), 1, "PencilKit caps 17 × 5 pt; the stroke is resized at lift")
  }

  func testResizingKeepsTheStroke() {
    let tool = PenFactory.tool(for: .default, displayScale: 1)
    let points = [CGPoint(x: 0, y: 0), CGPoint(x: 50, y: 10)].enumerated().map { i, p in
      PKStrokePoint(location: p, timeOffset: Double(i), size: CGSize(width: 2, height: 2), opacity: 1, force: 0.5, azimuth: 0.3, altitude: 1)
    }
    let stroke = PKStroke(ink: tool.ink, path: PKStrokePath(controlPoints: points, creationDate: Date()), transform: CGAffineTransform(translationX: 5, y: 6))
    let resized = PenFactory.resized(stroke, by: 2)
    XCTAssertEqual(resized.path.map(\.size.width), [4, 4])
    XCTAssertEqual(resized.path.map(\.location), stroke.path.map(\.location))
    XCTAssertEqual(resized.transform, stroke.transform)
    XCTAssertEqual(resized.ink.inkType, stroke.ink.inkType)
  }
}
