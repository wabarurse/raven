import XCTest
@testable import InkImport
import InkCore
#if canImport(PencilKit)
import PencilKit
import CoreGraphics

/// The one number `ImportCalibration.penWidth` is checked against what PencilKit itself draws: a horizontal line of a given brush size is rendered by
/// `PKDrawing.image`, its thickness measured in pixels, and compared with the width of the ink the importer makes from the same drawing.
final class CalibrationTests: XCTestCase {
  func render(_ stroke: PKStroke, rect: CGRect, scale: CGFloat) -> (alpha: [UInt8], width: Int, height: Int)? {
    let drawing = PKDrawing(strokes: [stroke])
    #if canImport(UIKit)
    let image = drawing.image(from: rect, scale: scale)
    guard let cg = image.cgImage else { return nil }
    #else
    let image = drawing.image(from: rect, scale: scale)
    var proposed = CGRect(origin: .zero, size: image.size)
    guard let cg = image.cgImage(forProposedRect: &proposed, context: nil, hints: nil) else { return nil }
    #endif
    let w = cg.width, h = cg.height
    var data = [UInt8](repeating: 0, count: w * h * 4)
    guard let ctx = CGContext(data: &data, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
    ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
    return (stride(from: 3, to: data.count, by: 4).map { data[$0] }, w, h)
  }

  /// Thickness (points) of the line in the middle column of a rendering.
  func thickness(of stroke: PKStroke, scale: CGFloat = 8) -> Double? {
    guard let r = render(stroke, rect: CGRect(x: 0, y: 0, width: 340, height: 100), scale: scale) else { return nil }
    let column = r.width / 2
    var lo = r.height, hi = -1
    for y in 0..<r.height where r.alpha[y * r.width + column] > 128 { lo = min(lo, y); hi = max(hi, y) }
    return hi < lo ? 0 : Double(hi - lo + 1) / Double(scale)
  }

  func testOurInkIsAsThickAsPencilKitsForTheSameStroke() throws {
    for size: CGFloat in [3, 4, 5, 8, 12, 20] {
      let points = (0..<60).map { PKFixtures.P(x: 20 + CGFloat($0) * 5, y: 50, size: size, force: 0.5) }
      let stroke = PKFixtures.stroke(points, color: PlatformColor.black)
      guard let pencilKit = thickness(of: stroke) else { throw XCTSkip("PencilKit cannot render here") }
      let decoded = try PencilKitDrawingDecoder().decode(PKDrawing(strokes: [stroke]).dataRepresentation())
      let nodes = StrokeConverter(scale: 1).nodes(of: decoded.strokes[0]).nodes
      let ours = Double(nodes[nodes.count / 2].r) * 2
      XCTAssertEqual(ours, pencilKit, accuracy: pencilKit * 0.15 + 0.2, "brush size \(size): PencilKit draws \(pencilKit) pt, the ink is \(ours)")
    }
  }

  func testTheMarkerAndPencilAreCalibratedToo() throws {
    for (type, sizes) in [(PKInk.InkType.marker, [6, 14, 30] as [CGFloat]), (.pencil, [4, 8, 14])] {
      for size in sizes {
        let points = (0..<60).map { PKFixtures.P(x: 20 + CGFloat($0) * 5, y: 50, size: size) }
        let stroke = PKFixtures.stroke(points, type: type, color: PlatformColor.black)
        guard let pencilKit = thickness(of: stroke) else { throw XCTSkip("PencilKit cannot render here") }
        let decoded = try PencilKitDrawingDecoder().decode(PKDrawing(strokes: [stroke]).dataRepresentation())
        let nodes = StrokeConverter(scale: 1).nodes(of: decoded.strokes[0]).nodes
        XCTAssertEqual(Double(nodes[nodes.count / 2].r) * 2, pencilKit, accuracy: pencilKit * 0.2 + 0.3, "\(type) size \(size)")
      }
    }
  }

  /// The marker is a chisel: its drawn width depends on the azimuth against the way the stroke moves. Horizontal, vertical and diagonal (which fixes the sign
  /// of the angle) strokes at several azimuths: the ink's width across the motion is PencilKit's (measured on a column through the middle of the band).
  func testTheMarkersWidthFollowsTheAzimuthAgainstTheMotion() throws {
    for direction in [0.0, .pi / 4, .pi / 2] {
      for k in 0..<8 {
        let azimuth = CGFloat(k) * .pi / 8
        let points = (0..<50).map { i -> PKStrokePoint in
          let t = CGFloat(i) * 6
          let p = direction == 0 ? CGPoint(x: 20 + t, y: 150) : direction == .pi / 2 ? CGPoint(x: 150, y: 20 + t) : CGPoint(x: 20 + t * 0.7071, y: 20 + t * 0.7071)
          return PKStrokePoint(location: p, timeOffset: TimeInterval(i) * 0.004, size: CGSize(width: 20, height: 20), opacity: 1, force: 1, azimuth: azimuth, altitude: .pi / 3)
        }
        let stroke = PKStroke(ink: PKInk(.marker, color: PlatformColor.black), path: PKStrokePath(controlPoints: points, creationDate: Date()))
        guard let r = render(stroke, rect: CGRect(x: 0, y: 0, width: 300, height: 300), scale: 4) else { throw XCTSkip("PencilKit cannot render here") }
        // A cut through the band at its middle: a row for a vertical stroke, a column otherwise (a 45° band is cut 1/cos 45° wide).
        var run = 0
        if direction == .pi / 2 { for x in 0..<r.width where r.alpha[(150 * 4) * r.width + x] > 128 { run += 1 } } else {
          let column = direction == 0 ? 150 * 4 : Int((20 + 147 * 0.7071) * 4)
          for y in 0..<r.height where r.alpha[y * r.width + column] > 128 { run += 1 }
        }
        let pencilKit = Double(run) / 4 * (direction == .pi / 4 ? 0.7071 : 1)
        let decoded = try PencilKitDrawingDecoder().decode(PKDrawing(strokes: [stroke]).dataRepresentation())
        let nodes = StrokeConverter(scale: 1).nodes(of: decoded.strokes[0]).nodes
        let ours = Double(nodes[nodes.count / 2].r) * 2
        XCTAssertEqual(ours, pencilKit, accuracy: pencilKit * 0.15 + 0.5, "direction \(direction) azimuth \(azimuth): PencilKit draws \(pencilKit) pt, the ink is \(ours)")
      }
    }
  }

  func testTheInkSpansTheSamePlaceAsPencilKitsOwnBounds() throws {
    let stroke = PKFixtures.stroke(PKFixtures.circle(cx: 100, cy: 100, r: 40, size: 4), color: PlatformColor.black)
    let drawing = PKDrawing(strokes: [stroke])
    let decoded = try PencilKitDrawingDecoder().decode(drawing.dataRepresentation())
    let nodes = StrokeConverter(scale: 1).nodes(of: decoded.strokes[0]).nodes
    let bounds = HnoteConverter.bounds(of: nodes)
    let pk = drawing.bounds
    XCTAssertEqual(bounds.minX, Double(pk.minX), accuracy: 1.5)
    XCTAssertEqual(bounds.maxX, Double(pk.maxX), accuracy: 1.5)
    XCTAssertEqual(bounds.minY, Double(pk.minY), accuracy: 1.5)
    XCTAssertEqual(bounds.maxY, Double(pk.maxY), accuracy: 1.5)
  }
}
#endif
