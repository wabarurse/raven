import Foundation
import simd

/// A point or a size. The model is Double throughout: page units stay exact
/// however far a notebook runs, and only the renderer narrows to Float, after
/// subtracting the camera.
public typealias Vec2 = SIMD2<Double>

/// Axis-aligned rectangle, y down (the page's top is minY).
public struct Rect: Equatable {
  public var origin: Vec2
  public var size: Vec2

  public init(origin: Vec2, size: Vec2) {
    self.origin = origin
    self.size = size
  }

  public init(x: Double, y: Double, width: Double, height: Double) {
    self.init(origin: Vec2(x, y), size: Vec2(width, height))
  }

  public var minX: Double { origin.x }
  public var minY: Double { origin.y }
  public var maxX: Double { origin.x + size.x }
  public var maxY: Double { origin.y + size.y }
  public var width: Double { size.x }
  public var height: Double { size.y }
  public var mid: Vec2 { origin + size / 2 }

  public func intersects(_ other: Rect) -> Bool {
    minX < other.maxX && other.minX < maxX && minY < other.maxY && other.minY < maxY
  }

  public func contains(_ p: Vec2) -> Bool {
    p.x >= minX && p.x <= maxX && p.y >= minY && p.y <= maxY
  }

  public func union(_ other: Rect) -> Rect {
    let lo = Vec2(min(minX, other.minX), min(minY, other.minY))
    let hi = Vec2(max(maxX, other.maxX), max(maxY, other.maxY))
    return Rect(origin: lo, size: hi - lo)
  }

  public func insetBy(dx: Double, dy: Double) -> Rect {
    Rect(origin: Vec2(minX + dx, minY + dy), size: Vec2(width - 2 * dx, height - 2 * dy))
  }
}

/// An inclusive interval; `clamp` keeps a value inside it.
public struct Interval: Equatable {
  public var lower: Double
  public var upper: Double

  public init(_ lower: Double, _ upper: Double) {
    self.lower = lower
    self.upper = upper
  }

  /// A single point (what an axis collapses to when the content is smaller than the viewport).
  public init(point: Double) { self.init(point, point) }

  public var isPoint: Bool { lower == upper }

  public func clamp(_ v: Double) -> Double { min(max(v, lower), upper) }
  public func contains(_ v: Double) -> Bool { v >= lower && v <= upper }
  /// Signed distance outside: negative below `lower`, positive above `upper`, zero inside.
  public func overshoot(_ v: Double) -> Double {
    if v < lower { return v - lower }
    if v > upper { return v - upper }
    return 0
  }
}
