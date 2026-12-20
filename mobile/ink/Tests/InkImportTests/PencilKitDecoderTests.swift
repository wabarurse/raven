import XCTest
@testable import InkImport
import InkCore
#if canImport(PencilKit)
import PencilKit

final class PencilKitDecoderTests: XCTestCase {
  let decoder = PencilKitDrawingDecoder()

  func testRoundTripKeepsStrokeCountOrderColourAndPoints() throws {
    let a = PKFixtures.stroke(PKFixtures.line(from: 10, to: 200, y: 50), color: PlatformColor(red: 1, green: 0, blue: 0, alpha: 1))
    let b = PKFixtures.stroke(PKFixtures.circle(cx: 100, cy: 200, r: 30), color: PlatformColor(red: 0, green: 0, blue: 1, alpha: 1))
    let drawing = try decoder.decode(PKFixtures.data([a, b]))
    XCTAssertEqual(drawing.strokes.count, 2)
    XCTAssertEqual(drawing.strokes[0].color.r, 1, accuracy: 0.01)
    XCTAssertEqual(drawing.strokes[1].color.b, 1, accuracy: 0.01)
    XCTAssertEqual(drawing.strokes[0].points.count, 40)
    XCTAssertEqual(drawing.strokes[0].points.first!.x, 10, accuracy: 0.01)
    XCTAssertEqual(drawing.strokes[0].points.last!.x, 200, accuracy: 0.01)
    XCTAssertEqual(drawing.strokes[0].points[0].width, 4, accuracy: 0.01)
    XCTAssertEqual(drawing.strokes[0].ink, .pen)
  }

  func testTheStrokeTransformIsApplied() throws {
    let t = CGAffineTransform(scaleX: 2, y: 2).translatedBy(x: 5, y: 7)
    let drawing = try decoder.decode(PKFixtures.data([PKFixtures.stroke(PKFixtures.line(from: 0, to: 10, y: 0, count: 5, size: 3), transform: t)]))
    let first = drawing.strokes[0].points[0], last = drawing.strokes[0].points[4]
    XCTAssertEqual(first.x, 10, accuracy: 0.01)   // (0 + 5) * 2
    XCTAssertEqual(first.y, 14, accuracy: 0.01)   // (0 + 7) * 2
    XCTAssertEqual(last.x, 30, accuracy: 0.01)
    XCTAssertEqual(first.width, 6, accuracy: 0.01) // the brush scales with the stroke
  }

  func testTheMarkerIsRecognised() throws {
    let drawing = try decoder.decode(PKFixtures.data([PKFixtures.stroke(PKFixtures.line(from: 0, to: 100, y: 20, size: 14), type: .marker)]))
    XCTAssertEqual(drawing.strokes[0].ink, .marker)
  }

  func testThePencilIsRecognised() throws {
    let drawing = try decoder.decode(PKFixtures.data([PKFixtures.stroke(PKFixtures.line(from: 0, to: 100, y: 20), type: .pencil)]))
    XCTAssertEqual(drawing.strokes[0].ink, .pencil)
  }

  func testAnUnmaskedStrokeIsOneRun() throws {
    let stroke = PKFixtures.stroke(PKFixtures.line(from: 0, to: 390, y: 10, count: 40))
    XCTAssertEqual(stroke.maskedPathRanges.count, 1)
    XCTAssertEqual(PencilKitDrawingDecoder.runs(of: stroke).count, 1)
  }

  #if os(iOS)
  /// A stroke the bitmap eraser cut (a mask on the stroke; PencilKit on the Mac cannot build one, so this runs on the simulator).
  func testAMaskedStrokeBecomesTwoVisibleRuns() throws {
    let mask = UIBezierPath(rect: CGRect(x: -10, y: -50, width: 120, height: 100))
    mask.append(UIBezierPath(rect: CGRect(x: 250, y: -50, width: 200, height: 100)))
    let base = PKFixtures.stroke(PKFixtures.line(from: 0, to: 390, y: 10, count: 40))
    let stroke = PKStroke(ink: base.ink, path: base.path, transform: .identity, mask: mask)
    let drawing = try decoder.decode(PKDrawing(strokes: [stroke]).dataRepresentation())
    XCTAssertEqual(drawing.strokes.count, 2)
  }
  #endif

  func testGarbageThrows() {
    XCTAssertThrowsError(try decoder.decode(Data([1, 2, 3, 4])))
  }

  func testAnEmptyDrawingIsNoStrokes() throws {
    XCTAssertEqual(try decoder.decode(PKDrawing().dataRepresentation()).strokes.count, 0)
  }

  func testADenseDrawingDecodesFast() throws {
    let data = PKFixtures.data(PKFixtures.dense(count: 3000))
    let start = Date()
    let drawing = try decoder.decode(data)
    XCTAssertEqual(drawing.strokes.count, 3000)
    XCTAssertLessThan(Date().timeIntervalSince(start), 1.5)
  }
}
#endif
