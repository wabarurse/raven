import Foundation
import simd

/// A similarity of the page plane: a uniform scale, a rotation and a translation (no skew, no mirror), as the four numbers
///
///     x' = a x - b y + tx        a = s cos(angle), b = s sin(angle)
///     y' = b x + a y + ty
///
/// It is what the lasso applies to a selection: move, resize about a corner and rotate are all one of these, they compose
/// (`then`), and ink stays a similarity transform of itself: every node moves by it and every radius is multiplied by the scale
/// (`scale`), so a stroke keeps its look at its new size and no stroke is ever skewed. The GPU applies the same four numbers to
/// the instances of a lifted selection (the page uniforms carry them), and the store applies them to the strokes at the drop.
public struct Similarity2D: Equatable {
  public var a: Double
  public var b: Double
  public var tx: Double
  public var ty: Double

  public init(a: Double = 1, b: Double = 0, tx: Double = 0, ty: Double = 0) {
    self.a = a
    self.b = b
    self.tx = tx
    self.ty = ty
  }

  public static let identity = Similarity2D()

  public static func translation(_ d: Vec2) -> Similarity2D { Similarity2D(tx: d.x, ty: d.y) }

  /// Scale `s` and rotation `angle` (radians, y down: positive turns clockwise on the screen) about the fixed point `p`.
  public static func about(_ p: Vec2, scale s: Double = 1, angle: Double = 0) -> Similarity2D {
    let a = s * cos(angle), b = s * sin(angle)
    return Similarity2D(a: a, b: b, tx: p.x - (a * p.x - b * p.y), ty: p.y - (b * p.x + a * p.y))
  }

  public static func scale(_ s: Double, about p: Vec2) -> Similarity2D { about(p, scale: s) }
  public static func rotation(_ angle: Double, about p: Vec2) -> Similarity2D { about(p, angle: angle) }

  public func apply(_ p: Vec2) -> Vec2 { Vec2(a * p.x - b * p.y + tx, b * p.x + a * p.y + ty) }

  /// What every radius is multiplied by.
  public var scale: Double { (a * a + b * b).squareRoot() }
  public var angle: Double { atan2(b, a) }
  public var isIdentity: Bool { self == .identity }

  /// This transform first, then `next`.
  public func then(_ next: Similarity2D) -> Similarity2D {
    Similarity2D(
      a: next.a * a - next.b * b, b: next.b * a + next.a * b,
      tx: next.a * tx - next.b * ty + next.tx, ty: next.b * tx + next.a * ty + next.ty)
  }

  /// The transform that undoes this one (nil for a zero scale).
  public var inverse: Similarity2D? {
    let n = a * a + b * b
    guard n > 1e-300 else { return nil }
    let ia = a / n, ib = -b / n
    return Similarity2D(a: ia, b: ib, tx: -(ia * tx - ib * ty), ty: -(ib * tx + ia * ty))
  }

  /// The same four numbers, for the store's `Affine2D`.
  public var affine: Affine2D { Affine2D(a: a, b: b, c: -b, d: a, tx: tx, ty: ty) }

  /// The four corners of `rect` (top-left, top-right, bottom-right, bottom-left) after the transform.
  public func corners(of rect: Rect) -> [Vec2] {
    [Vec2(rect.minX, rect.minY), Vec2(rect.maxX, rect.minY), Vec2(rect.maxX, rect.maxY), Vec2(rect.minX, rect.maxY)].map(apply)
  }

  /// The smallest axis-aligned rectangle that holds the transformed `rect`.
  public func bounds(of rect: Rect) -> Rect {
    let c = corners(of: rect)
    let lo = Vec2(c.map { $0.x }.min()!, c.map { $0.y }.min()!)
    let hi = Vec2(c.map { $0.x }.max()!, c.map { $0.y }.max()!)
    return Rect(origin: lo, size: hi - lo)
  }
}

extension Stroke {
  /// This stroke moved by `t`: every node through it, every radius times its scale. Same id, colour and group.
  public func transformed(by t: Similarity2D) -> Stroke {
    let s = t.scale
    var out = self
    for i in out.nodes.indices {
      let n = out.nodes[i]
      let p = t.apply(Vec2(Double(n.x), Double(n.y)))
      out.nodes[i] = StrokeNode(x: Float(p.x), y: Float(p.y), r: Float(Double(n.r) * s))
    }
    return out
  }
}
