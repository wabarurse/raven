import Foundation
import simd

/// Which part of a picture shows: a rectangle of the whole picture in fractions of its width and height (0...1, from its top-left corner).
/// Cropping is non-destructive: the picture's bytes are never touched, an item only holds this rectangle, so a crop can be opened again and
/// widened up to the whole picture.
public struct CropRect: Equatable {
  public var x0: Double
  public var y0: Double
  public var x1: Double
  public var y1: Double

  /// The whole picture.
  public static let full = CropRect(x0: 0, y0: 0, x1: 1, y1: 1)
  /// A crop never leaves less than this share of a side (a sliver cannot be found or grabbed again).
  public static let minimumSide = 0.08

  public init(x0: Double, y0: Double, x1: Double, y1: Double) {
    self.x0 = x0
    self.y0 = y0
    self.x1 = x1
    self.y1 = y1
  }

  public var width: Double { x1 - x0 }
  public var height: Double { y1 - y0 }
  public var isFull: Bool { x0 <= 0 && y0 <= 0 && x1 >= 1 && y1 >= 1 }
  /// Whether it is a usable rectangle inside the picture (what a file or a clip is held to).
  public var isValid: Bool {
    [x0, y0, x1, y1].allSatisfy { $0.isFinite } && x0 >= 0 && y0 >= 0 && x1 <= 1 && y1 <= 1 && width >= Self.minimumSide - 1e-9 && height >= Self.minimumSide - 1e-9
  }

  /// This rectangle brought inside the picture and to at least the minimum side, whichever way it was dragged.
  public func clamped() -> CropRect {
    var r = self
    if r.x1 < r.x0 { swap(&r.x0, &r.x1) }
    if r.y1 < r.y0 { swap(&r.y0, &r.y1) }
    r.x0 = min(max(r.x0, 0), 1 - Self.minimumSide)
    r.y0 = min(max(r.y0, 0), 1 - Self.minimumSide)
    r.x1 = max(min(r.x1, 1), r.x0 + Self.minimumSide)
    r.y1 = max(min(r.y1, 1), r.y0 + Self.minimumSide)
    return r
  }

  /// The handles of a crop frame: the four corners (0 top-left, 1 top-right, 2 bottom-right, 3 bottom-left), the four edges (0 top, 1 right,
  /// 2 bottom, 3 left) and the inside.
  public enum Handle: Equatable {
    case corner(Int)
    case edge(Int)
    case body
  }

  /// The rectangle after dragging `handle` to the point (`u`, `v`) of the picture (fractions of it, from its top-left corner); the inside
  /// moves the whole window by (`u`, `v`) instead (the picture pans under the frame).
  public func dragging(_ handle: Handle, to u: Double, _ v: Double) -> CropRect {
    var r = self
    switch handle {
    case .corner(let i):
      if i == 0 || i == 3 { r.x0 = min(u, x1 - Self.minimumSide) } else { r.x1 = max(u, x0 + Self.minimumSide) }
      if i == 0 || i == 1 { r.y0 = min(v, y1 - Self.minimumSide) } else { r.y1 = max(v, y0 + Self.minimumSide) }
    case .edge(let i):
      switch i {
      case 0: r.y0 = min(v, y1 - Self.minimumSide)
      case 1: r.x1 = max(u, x0 + Self.minimumSide)
      case 2: r.y1 = max(v, y0 + Self.minimumSide)
      default: r.x0 = min(u, x1 - Self.minimumSide)
      }
    case .body:
      return moved(byU: u, v: v)
    }
    return r.clamped()
  }

  /// The window moved by (`du`, `dv`), kept inside the picture (its size unchanged).
  public func moved(byU du: Double, v dv: Double) -> CropRect {
    let dx = min(max(du, -x0), 1 - x1), dy = min(max(dv, -y0), 1 - y1)
    return CropRect(x0: x0 + dx, y0: y0 + dy, x1: x1 + dx, y1: y1 + dy)
  }
}
