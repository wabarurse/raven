import Foundation
import InkCore

/// Why a stroke of a drawing is not in the notebook (it is reported, never dropped silently).
public enum DroppedStrokeReason: String, Equatable { case noPoints, notFinite }

/// One decoded stroke → ink strokes in page units. Pure.
///
/// The centre line is the exact quadratic B-spline through the control points: nodes alternate end, control, end, the ends are the midpoints of
/// neighbouring control points (the first and last end are the first and last point), so the curve is smooth where segments meet and follows PencilKit's
/// own spline without a fitting error. The radius runs the same way (end radius = mean of its two neighbours').
public struct StrokeConverter {
  /// Page units per natural point.
  public let scale: Double
  /// Subtracted from converted points (the page's origin in drawing space, already in page units).
  public let origin: Vec2

  public init(scale: Double, origin: Vec2 = .zero) {
    self.scale = scale
    self.origin = origin
  }

  /// The colour of the ink: the stroke's own, with the marker made translucent.
  public func color(of stroke: DecodedStroke) -> InkColor {
    var c = stroke.color
    if stroke.ink == .marker { c.a = min(c.a, 1) * ImportCalibration.markerAlpha }
    return InkColor(c)
  }

  /// The nodes of the stroke, or nil with the reason.
  public func nodes(of stroke: DecodedStroke) -> (nodes: [StrokeNode], dropped: DroppedStrokeReason?) {
    if stroke.points.isEmpty { return ([], .noPoints) }
    var kept: [StrokeNode] = []
    kept.reserveCapacity(stroke.points.count)
    var finite = 0
    for (i, p) in stroke.points.enumerated() {
      guard p.x.isFinite, p.y.isFinite, p.width.isFinite, p.height.isFinite else { continue }
      finite += 1
      let diameter = Self.diameter(at: i, of: stroke)
      let radius = max(diameter / 2 * scale, ImportCalibration.minimumRadius)
      let node = StrokeNode(x: Float(p.x * scale - origin.x), y: Float(p.y * scale - origin.y), r: Float(radius))
      if let last = kept.last {
        let dx = Double(node.x - last.x), dy = Double(node.y - last.y)
        if (dx * dx + dy * dy).squareRoot() < ImportCalibration.minimumNodeSpacing {
          // Too close: keep the earlier point's place, the larger radius (a stroke's end is never lost: the last point replaces a near one below).
          kept[kept.count - 1].r = max(last.r, node.r)
          continue
        }
      }
      kept.append(node)
    }
    if finite == 0 { return ([], .notFinite) }
    // The last point of the stroke is where the pen lifted: keep its place even if it was within the spacing of the one before.
    if let lastPoint = stroke.points.last(where: { $0.x.isFinite && $0.y.isFinite }), kept.count > 1 {
      let end = StrokeNode(x: Float(lastPoint.x * scale - origin.x), y: Float(lastPoint.y * scale - origin.y), r: kept[kept.count - 1].r)
      kept[kept.count - 1] = end
    }
    return (Self.chain(kept), nil)
  }

  /// How wide PencilKit drew point `i` (natural points): the pen and pencil are round; the marker's chisel depends on the way the stroke moves there.
  static func diameter(at i: Int, of stroke: DecodedStroke) -> Double {
    let p = stroke.points[i]
    guard stroke.ink == .marker else {
      return (ImportCalibration.drawnDiameter(ink: stroke.ink, size: p.width) + ImportCalibration.drawnDiameter(ink: stroke.ink, size: p.height)) / 2
    }
    let a = stroke.points[max(i - 1, 0)], b = stroke.points[min(i + 1, stroke.points.count - 1)]
    let dx = b.x - a.x, dy = b.y - a.y
    let motion: Double? = (dx * dx + dy * dy) > 1e-12 && dx.isFinite && dy.isFinite ? atan2(dy, dx) : nil
    return ImportCalibration.markerDiameter(width: p.width, height: p.height, azimuth: p.azimuth.isFinite ? p.azimuth : 0, motion: motion)
  }

  /// Control points → the B-spline's nodes (2n + 1 for n segments; one node for a dot).
  static func chain(_ points: [StrokeNode]) -> [StrokeNode] {
    let n = points.count
    if n <= 1 { return points }
    func mid(_ a: StrokeNode, _ b: StrokeNode) -> StrokeNode { StrokeNode(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2, r: (a.r + b.r) / 2) }
    if n == 2 { return [points[0], mid(points[0], points[1]), points[1]] }
    var out: [StrokeNode] = [points[0]]
    for i in 1...(n - 2) {
      out.append(points[i])
      out.append(i == n - 2 ? points[n - 1] : mid(points[i], points[i + 1]))
    }
    return out
  }
}
