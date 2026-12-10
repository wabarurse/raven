import Foundation
import simd

/// What a touch on a selection grabs.
public enum SelectionHandle: Equatable {
  /// A corner, 0 top-left, 1 top-right, 2 bottom-right, 3 bottom-left: drag to resize about the opposite corner.
  case corner(Int)
  /// The handle above the top edge: drag to turn about the middle.
  case rotate
  /// Anywhere inside the box: drag to move.
  case body
}

/// Where a selection's box and handles are on the glass, and what a view point grabs. Pure: a box (page units of the selection's
/// page), the transform it is being given, the page's origin in the notebook and a camera.
///
/// The handles are a constant size on the glass (they are drawn in view points) and sit at the corners of the box, which is anchored
/// to the page: the box is computed from page data and the camera of the frame, so it is one with the page in every pan and zoom.
public struct SelectionGeometry: Equatable {
  /// A touch this close (view points) to a handle grabs it: finger-sized, over the 6-point disc that is drawn.
  public static let handleReach = 24.0
  /// The rotate handle's distance above the top edge (view points).
  public static let rotateOffset = 36.0
  /// A touch this far outside the box still moves it (the box is a thin target when a few strokes are selected).
  public static let bodySlop = 8.0

  public var base: Rect
  public var transform: Similarity2D
  public var pageOrigin: Vec2
  /// The top strip of the screen (view points) that the app's toolbar covers: a handle that would land in it goes under the box instead.
  public var topClearance: Double

  public init(base: Rect, transform: Similarity2D = .identity, pageOrigin: Vec2, topClearance: Double = 0) {
    self.base = base
    self.transform = transform
    self.pageOrigin = pageOrigin
    self.topClearance = topClearance
  }

  /// The box's corners in the notebook (top-left, top-right, bottom-right, bottom-left of the box as it was before the transform).
  public var notebookCorners: [Vec2] { transform.corners(of: base).map { $0 + pageOrigin } }

  public func viewCorners(_ camera: Camera) -> [Vec2] { notebookCorners.map { camera.viewPoint(fromNotebook: $0) } }

  /// The rotate handle and the point of the box's edge its stem starts at: out from the middle of the top edge, away from the box's
  /// middle. When that lands in the top strip the toolbar covers (the iPhone's, under the Dynamic Island: a selection near the top of the
  /// screen had a handle nobody could touch), the handle goes out from the middle of the bottom edge instead.
  public func rotateStem(_ camera: Camera) -> (from: Vec2, to: Vec2) {
    let c = viewCorners(camera)
    let topMid = (c[0] + c[1]) / 2, bottomMid = (c[3] + c[2]) / 2
    let mid = (c[0] + c[2]) / 2
    var away = topMid - mid
    let length = simd_length(away)
    away = length > 1e-6 ? away / length : Vec2(0, -1)
    let above = topMid + away * Self.rotateOffset
    if topClearance > 0, above.y < topClearance {
      let below = bottomMid - away * Self.rotateOffset
      // Only when the other side is any better (a box that fills the screen has no good side: keep the usual one).
      if below.y > above.y { return (bottomMid, below) }
    }
    return (topMid, above)
  }

  public func rotateHandle(_ camera: Camera) -> Vec2 { rotateStem(camera).to }

  public func hit(_ view: Vec2, camera: Camera) -> SelectionHandle? {
    let c = viewCorners(camera)
    var best: (SelectionHandle, Double)?
    func consider(_ handle: SelectionHandle, _ p: Vec2, reach: Double = Self.handleReach) {
      let d = simd_length(view - p)
      if d <= reach, best == nil || d < best!.1 { best = (handle, d) }
    }
    // Inside the box a corner only reaches a quarter of the shorter side: on a small selection (a word at the fit is about 40 x 14
    // points) the full reach of every corner covers the whole box, and a touch in its middle would resize it instead of moving it.
    // Outside the box the corners keep their full reach.
    let inside = contains(view, camera: camera)
    let side = min(simd_length(c[1] - c[0]), simd_length(c[3] - c[0]))
    let cornerReach = inside ? min(Self.handleReach, side / 4) : Self.handleReach
    for i in 0..<4 { consider(.corner(i), c[i], reach: cornerReach) }
    consider(.rotate, rotateHandle(camera))
    if let best { return best.0 }
    return contains(view, camera: camera, slop: Self.bodySlop) ? .body : nil
  }

  /// Inside the box (the oriented one), or within `slop` view points of it.
  public func contains(_ view: Vec2, camera: Camera, slop: Double = 0) -> Bool {
    let c = viewCorners(camera)
    // The box is a rectangle: in its own axes the point is inside when its distances along both edges are within the edge lengths.
    let u = c[1] - c[0], v = c[3] - c[0]
    let lu = simd_length(u), lv = simd_length(v)
    guard lu > 1e-9, lv > 1e-9 else { return simd_length(view - c[0]) <= slop }
    let d = view - c[0]
    let x = simd_dot(d, u) / lu, y = simd_dot(d, v) / lv
    return x >= -slop && x <= lu + slop && y >= -slop && y <= lv + slop
  }
}

/// A drag of one handle, as the transform it makes: pure maths over page points of the selection's page.
public struct SelectionGesture: Equatable {
  public enum Kind: Equatable {
    case move
    case resize(corner: Int)
    case rotate
  }

  /// The least a resize ever scales by in one drag (an absolute floor; a selection's own floor, `smallestScale`, is usually higher).
  public static let minimumScale = 0.05
  public static let maximumScale = 40.0
  /// What a selection may shrink to: its longer side stays at least this many page units, and its thinnest stroke at least this radius
  /// (below that Float loses the shape: a 50-times shrunk selection came back 0.7 units off when grown again).
  public static let minimumBoxSide = 2.0
  public static let minimumRadius = 0.05

  public let kind: Kind
  public let base: Rect
  /// Where the touch began, page units.
  public let start: Vec2
  /// The smallest factor a resize may reach (the selection's `smallestScale`).
  public let smallestScale: Double

  public init(kind: Kind, base: Rect, start: Vec2, smallestScale: Double = SelectionGesture.minimumScale) {
    self.kind = kind
    self.base = base
    self.start = start
    self.smallestScale = max(smallestScale, Self.minimumScale)
  }

  public init?(handle: SelectionHandle, base: Rect, start: Vec2, smallestScale: Double = SelectionGesture.minimumScale) {
    switch handle {
    case .body: self.init(kind: .move, base: base, start: start, smallestScale: smallestScale)
    case .corner(let i): self.init(kind: .resize(corner: i), base: base, start: start, smallestScale: smallestScale)
    case .rotate: self.init(kind: .rotate, base: base, start: start, smallestScale: smallestScale)
    }
  }

  /// The transform when the touch is at `point`. Resize is uniform: the scale is how far the (grab-corrected) point is along the
  /// diagonal from the opposite corner, in units of the diagonal, so the opposite corner never moves and the box keeps its shape.
  public func transform(at point: Vec2) -> Similarity2D {
    switch kind {
    case .move:
      return .translation(point - start)
    case .resize(let corner):
      let corners = Similarity2D.identity.corners(of: base)
      let grabbed = corners[corner], anchor = corners[(corner + 2) % 4]
      let diagonal = grabbed - anchor
      let length2 = simd_dot(diagonal, diagonal)
      guard length2 > 1e-12 else { return .identity }
      let p = point - (start - grabbed)
      let s = min(max(simd_dot(p - anchor, diagonal) / length2, smallestScale), Self.maximumScale)
      return .scale(s, about: anchor)
    case .rotate:
      let mid = base.mid
      let a0 = atan2(start.y - mid.y, start.x - mid.x), a1 = atan2(point.y - mid.y, point.x - mid.x)
      return .rotation(a1 - a0, about: mid)
    }
  }

  /// The undo step's name.
  public var commandName: String {
    switch kind {
    case .move: return "move"
    case .resize: return "resize"
    case .rotate: return "rotate"
    }
  }
}
