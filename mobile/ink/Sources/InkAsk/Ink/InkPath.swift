import Foundation
import InkCore

/// A point of a path to be inked: where, and the radius of the ink there. Page units.
struct PathPoint: Equatable {
  var p: Vec2
  var r: Double

  init(_ p: Vec2, r: Double) {
    self.p = p
    self.r = r
  }

  init(_ x: Double, _ y: Double, r: Double) { self.init(Vec2(x, y), r: r) }
}

/// One stroke-to-be: a polyline that is drawn as it is (corners stay corners: letters, arrows, rectangles), or a smooth chain through
/// its points (freehand, curves).
struct InkPath: Equatable {
  var points: [PathPoint]
  var smooth: Bool
  /// Two points drawn as exactly ONE quadratic segment (one instance on the GPU) however far apart: a see-through band must not be made of pieces whose round ends
  /// overlap and add up where a renderer cannot union them.
  var single: Bool

  init(_ points: [PathPoint], smooth: Bool = false, single: Bool = false) {
    self.points = points
    self.smooth = smooth
    self.single = single
  }
}

/// What an op draws: paths in one colour. `unionized` paths draw as one shape (a translucent highlight made of overlapping bars must
/// not be darker where they overlap).
struct InkOutput: Equatable {
  var paths: [InkPath]
  var color: InkColor
  var unionized = false

  var bounds: Rect? {
    var box: Rect?
    for path in paths {
      for point in path.points {
        let b = Rect(x: point.p.x - point.r, y: point.p.y - point.r, width: 2 * point.r, height: 2 * point.r)
        box = box.map { $0.union(b) } ?? b
      }
    }
    return box
  }
}

/// Cuts paths to a rectangle: what lies inside stays, each piece a path of its own, with the radius interpolated at the cuts.
enum PathClipper {
  static func clip(_ path: InkPath, to box: Rect) -> [InkPath] {
    let pts = path.points
    guard !pts.isEmpty else { return [] }
    if pts.count == 1 { return box.contains(pts[0].p) ? [path] : [] }
    var pieces: [[PathPoint]] = []
    var current: [PathPoint] = []
    for i in 1..<pts.count {
      guard let (t0, t1) = visibleRange(pts[i - 1].p, pts[i].p, box) else {
        if current.count > 0 { pieces.append(current) }
        current = []
        continue
      }
      let a = lerp(pts[i - 1], pts[i], t0), b = lerp(pts[i - 1], pts[i], t1)
      if t0 > 0 || current.isEmpty {
        if current.count > 0 { pieces.append(current) }
        current = [a]
      }
      current.append(b)
      if t1 < 1 {
        pieces.append(current)
        current = []
      }
    }
    if current.count > 0 { pieces.append(current) }
    return pieces.map { InkPath($0, smooth: path.smooth, single: path.single) }
  }

  private static func lerp(_ a: PathPoint, _ b: PathPoint, _ t: Double) -> PathPoint {
    PathPoint(a.p + (b.p - a.p) * t, r: a.r + (b.r - a.r) * t)
  }

  /// Liang-Barsky: the part of the segment inside the box, as two parameters, or nil.
  private static func visibleRange(_ a: Vec2, _ b: Vec2, _ box: Rect) -> (Double, Double)? {
    var t0 = 0.0, t1 = 1.0
    let d = b - a
    let edges: [(Double, Double)] = [(-d.x, a.x - box.minX), (d.x, box.maxX - a.x), (-d.y, a.y - box.minY), (d.y, box.maxY - a.y)]
    for (p, q) in edges {
      if p == 0 {
        if q < 0 { return nil }
      } else {
        let t = q / p
        if p < 0 {
          if t > t1 { return nil }
          t0 = max(t0, t)
        } else {
          if t < t0 { return nil }
          t1 = min(t1, t)
        }
      }
    }
    return t0 <= t1 ? (t0, t1) : nil
  }
}

/// Turns a path into the engine's stroke nodes (`StrokeNode`: the chain of end, control, end, ... that the renderer draws), so ink that
/// comes from the answer is the same kind of stroke as one drawn with the pen.
enum StrokeNodeBuilder {
  /// Points closer than this are one point.
  static let minimumGap = 0.05
  /// A smooth chain's spans are cut to at most this long (a span's quad is its bounding box).
  static let maximumSpan = 20.0
  static let minimumRadius: Float = 0.15

  static func nodes(for path: InkPath) -> [StrokeNode] {
    var points: [StrokeNode] = []
    for point in path.points {
      let node = StrokeNode(point.p, radius: max(point.r, Double(minimumRadius)))
      if let last = points.last, hypot(last.x - node.x, last.y - node.y) < Float(minimumGap) { continue }
      points.append(node)
    }
    if points.count <= 1 { return points }
    if path.single, points.count == 2 { return [points[0], StrokeNode.mix(points[0], points[1], 0.5), points[1]] }
    if path.smooth { return StrokeChain.smooth(densified(points)) }
    var nodes = [points[0]]
    for i in 1..<points.count {
      nodes.append(contentsOf: StrokeChain.line(from: points[i - 1], to: points[i]).dropFirst())
    }
    return nodes
  }

  private static func densified(_ points: [StrokeNode]) -> [StrokeNode] {
    var out = [points[0]]
    for i in 1..<points.count {
      let a = points[i - 1], b = points[i]
      let pieces = Int((Double(hypot(b.x - a.x, b.y - a.y)) / maximumSpan).rounded(.up))
      if pieces > 1 {
        for k in 1..<pieces { out.append(StrokeNode.mix(a, b, Float(k) / Float(pieces))) }
      }
      out.append(b)
    }
    return out
  }
}

extension SIMD2 where Scalar == Double {
  var length: Double { (x * x + y * y).squareRoot() }
}

extension StrokeNode {
  /// The node a fraction `t` of the way from `p` to `q` (centre and radius).
  static func mix(_ p: StrokeNode, _ q: StrokeNode, _ t: Float) -> StrokeNode {
    StrokeNode(x: p.x + (q.x - p.x) * t, y: p.y + (q.y - p.y) * t, r: p.r + (q.r - p.r) * t)
  }
}
