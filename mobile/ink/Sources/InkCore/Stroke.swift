import Foundation
import simd

/// A stroke's identity, unique within a store. A plain integer so it is cheap to keep in sets,
/// to write to disk and to hand to a GPU buffer.
public struct StrokeID: Hashable, Comparable {
  public let raw: UInt64
  public init(_ raw: UInt64) { self.raw = raw }
  public static func < (a: StrokeID, b: StrokeID) -> Bool { a.raw < b.raw }
}

/// Ink colour as four bytes, straight (not premultiplied) sRGB: red in the lowest byte, so the
/// packed word is what the shader unpacks with `unpack_unorm4x8_to_float`.
public struct InkColor: Hashable {
  public var packed: UInt32

  public init(packed: UInt32) { self.packed = packed }

  public init(r: UInt8, g: UInt8, b: UInt8, a: UInt8 = 255) {
    packed = UInt32(r) | UInt32(g) << 8 | UInt32(b) << 16 | UInt32(a) << 24
  }

  /// `0xRRGGBB`, opaque.
  public init(hex: UInt32) {
    self.init(r: UInt8((hex >> 16) & 0xFF), g: UInt8((hex >> 8) & 0xFF), b: UInt8(hex & 0xFF))
  }

  /// From components that may lie outside 0...1 or be non-finite: a wide-gamut pick (Display P3's saturated green is -0.51, 1.02, -0.31 in extended
  /// sRGB, which is what the system colour picker hands over) is clamped to the sRGB range, never trapped on: `UInt8(-130)` is a fatal error.
  public init(extendedRed r: Double, green g: Double, blue b: Double) {
    func byte(_ v: Double) -> UInt8 { v.isFinite ? UInt8(min(max(v, 0), 1) * 255 + 0.5) : 0 }
    self.init(r: byte(r), g: byte(g), b: byte(b))
  }

  public init(_ c: RGBA) {
    func byte(_ v: Double) -> UInt8 { UInt8(min(max(v, 0), 1) * 255 + 0.5) }
    self.init(r: byte(c.r), g: byte(c.g), b: byte(c.b), a: byte(c.a))
  }

  public var red: UInt8 { UInt8(packed & 0xFF) }
  public var green: UInt8 { UInt8((packed >> 8) & 0xFF) }
  public var blue: UInt8 { UInt8((packed >> 16) & 0xFF) }
  public var alpha: UInt8 { UInt8((packed >> 24) & 0xFF) }
}

/// One node of a stroke: a point of the centre line and the ink's radius there, all in page units
/// (origin top-left of the page, y down). Zoom is nowhere in here: the same numbers draw a
/// stroke at every zoom, which is what keeps ink one with the page. Float is plenty for a page
/// (one ulp at 1000 units is 6e-5 of a unit) and keeps a node at 12 bytes.
public struct StrokeNode: Equatable {
  public var x: Float
  public var y: Float
  public var r: Float

  public init(x: Float, y: Float, r: Float) {
    self.x = x
    self.y = y
    self.r = r
  }

  public init(_ p: Vec2, radius: Double) {
    self.init(x: Float(p.x), y: Float(p.y), r: Float(radius))
  }

  public var point: Vec2 { Vec2(Double(x), Double(y)) }
}

/// A quadratic Bezier in (x, y, radius): the centre line is the curve through `a` and `c` bent
/// towards the control node `b`, and the radius varies along it the same way. The swept circle
/// of that curve is the ink; its two end circles are the round caps and joins.
public struct QuadraticSegment: Equatable {
  public var a: StrokeNode
  public var b: StrokeNode
  public var c: StrokeNode

  public init(a: StrokeNode, b: StrokeNode, c: StrokeNode) {
    self.a = a
    self.b = b
    self.c = c
  }

  /// A dot: all three nodes the same, so the segment is a single circle.
  public init(dot n: StrokeNode) { self.init(a: n, b: n, c: n) }

  public func point(at t: Double) -> Vec2 {
    let u = 1 - t
    return a.point * (u * u) + b.point * (2 * u * t) + c.point * (t * t)
  }

  public func radius(at t: Double) -> Double {
    let u = 1 - t
    return Double(a.r) * u * u + Double(b.r) * 2 * u * t + Double(c.r) * t * t
  }

  /// A box that contains every circle of the sweep. The curve lies in the hull of its three nodes
  /// and the radius never exceeds the largest node radius (both are convex combinations).
  public var bounds: Rect {
    let rmax = Double(max(a.r, max(b.r, c.r)))
    let lo = Vec2(Double(min(a.x, min(b.x, c.x))) - rmax, Double(min(a.y, min(b.y, c.y))) - rmax)
    let hi = Vec2(Double(max(a.x, max(b.x, c.x))) + rmax, Double(max(a.y, max(b.y, c.y))) + rmax)
    return Rect(origin: lo, size: hi - lo)
  }
}

/// A pen stroke: a chain of quadratic segments in page units. `nodes` alternate end, control, end,
/// control, ..., end: segment i is (nodes[2i], nodes[2i+1], nodes[2i+2]), so a chain of n segments has
/// 2n + 1 nodes and neighbouring segments share their end node. A single node is a dot.
/// A trailing node without its end (a stroke still being drawn) is kept but not yet a segment.
///
/// A value type, but never held inside `Page`: strokes live in the `StrokeStore`, keyed by page, so
/// appending to a stroke never copies a page.
public struct Stroke: Equatable {
  public let id: StrokeID
  public var color: InkColor
  public var nodes: [StrokeNode]
  /// The stroke this one was cut from (the eraser's pieces carry their original's), or its own id. Strokes of one group draw
  /// with one union token, so where two pieces of a loop overlap they are the union of their ink, as the original was,
  /// not two layers of it. Stored in the notebook file (an extension of the page payload that older readers skip).
  public let group: StrokeID

  public init(id: StrokeID, color: InkColor, nodes: [StrokeNode], group: StrokeID? = nil) {
    self.id = id
    self.color = color
    self.nodes = nodes
    self.group = group ?? id
  }

  /// A piece of this stroke: new id, the same group and colour.
  public func piece(id: StrokeID, nodes: [StrokeNode]) -> Stroke { Stroke(id: id, color: color, nodes: nodes, group: group) }

  public var isDot: Bool { nodes.count == 1 }

  /// How many segments are complete (a dot counts as one, drawn as a circle).
  public var segmentCount: Int {
    nodes.count == 1 ? 1 : max(nodes.count - 1, 0) / 2
  }

  public func segment(_ i: Int) -> QuadraticSegment {
    if nodes.count == 1 { return QuadraticSegment(dot: nodes[0]) }
    return QuadraticSegment(a: nodes[2 * i], b: nodes[2 * i + 1], c: nodes[2 * i + 2])
  }

  public var segments: [QuadraticSegment] { (0..<segmentCount).map { segment($0) } }

  /// Everything the stroke draws (nil for an empty stroke).
  public var bounds: Rect? {
    var box: Rect?
    for i in 0..<segmentCount {
      let b = segment(i).bounds
      box = box.map { $0.union(b) } ?? b
    }
    return box
  }
}

/// Builds the node chains. All of them produce chains whose neighbouring segments meet with the
/// same tangent (the join is smooth), which the renderer relies on to draw joins without seams.
public enum StrokeChain {
  /// Longest straight piece the helpers emit, page units: a segment's quad is its bounding box, so
  /// a long diagonal would cost a large quad of mostly empty pixels.
  public static let maximumSegmentLength = 24.0

  /// A smooth chain through the midpoints of `points` and bent towards each: the points become the
  /// control nodes, so the curve is C1 (a quadratic B-spline) and stays inside the points' hull.
  /// The first and last points are the end nodes. Fewer than 3 points give a dot or a straight line.
  public static func smooth(_ points: [StrokeNode]) -> [StrokeNode] {
    switch points.count {
    case 0: return []
    case 1: return points
    case 2: return [points[0], midpoint(points[0], points[1]), points[1]]
    default:
      var nodes = [points[0]]
      for i in 1..<(points.count - 1) {
        nodes.append(points[i])
        nodes.append(i == points.count - 2 ? points[points.count - 1] : midpoint(points[i], points[i + 1]))
      }
      return nodes
    }
  }

  /// A straight line from `from` to `to`, cut into pieces of at most `maximumSegmentLength`, the
  /// radius changing linearly.
  public static func line(from: StrokeNode, to: StrokeNode) -> [StrokeNode] {
    let length = Double(hypot(to.x - from.x, to.y - from.y))
    let pieces = max(1, Int((length / maximumSegmentLength).rounded(.up)))
    var nodes = [from]
    for i in 0..<pieces {
      let t0 = Float(i) / Float(pieces), t1 = Float(i + 1) / Float(pieces)
      nodes.append(lerp(from, to, (t0 + t1) / 2))
      nodes.append(lerp(from, to, t1))
    }
    return nodes
  }

  static func midpoint(_ p: StrokeNode, _ q: StrokeNode) -> StrokeNode { lerp(p, q, 0.5) }

  static func lerp(_ p: StrokeNode, _ q: StrokeNode, _ t: Float) -> StrokeNode {
    StrokeNode(x: p.x + (q.x - p.x) * t, y: p.y + (q.y - p.y) * t, r: p.r + (q.r - p.r) * t)
  }
}
