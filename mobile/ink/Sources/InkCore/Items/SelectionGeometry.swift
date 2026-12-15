import Foundation
import simd

/// What a touch on a selection grabs.
public enum SelectionHandle: Equatable {
  /// A corner of the area's bounds, 0 top-left, 1 top-right, 2 bottom-right, 3 bottom-left: drag to resize about the opposite corner.
  case corner(Int)
  /// Anywhere inside the selected area: drag to move, tap for the menu.
  case body
}

/// Where a selection's outline and corner handles are on the glass, and what a view point grabs. Pure: the area's bounds and outline
/// (page units of the selection's page), the transform it is being given, the page's origin in the notebook and a camera.
///
/// The outline is the selection; the handles are small discs (a constant size on the glass, drawn in view points) at the corners of its
/// bounds. Everything is computed from page data and the camera of the frame, so it is one with the page in every pan and zoom.
public struct SelectionGeometry: Equatable {
  /// A touch this close (view points) to a handle grabs it: finger-sized, over the small disc that is drawn.
  public static let handleReach = 24.0
  /// The Pencil's reach (view points): its tip lands within a point or two of the 4-point disc, and a new loop started just beside a
  /// handle must still draw a loop (the finger's 24 would take a ring of empty paper round every corner from the Pencil).
  public static let pencilHandleReach = 12.0
  /// A touch this far outside the outline still moves the selection (a thin area is a thin target).
  public static let bodySlop = 8.0

  public var base: Rect
  public var transform: Similarity2D
  public var pageOrigin: Vec2
  /// The area's closed polygon (page units, before the transform); nil: the rectangle `base`.
  public var outline: [Vec2]?

  public init(base: Rect, transform: Similarity2D = .identity, pageOrigin: Vec2, outline: [Vec2]? = nil) {
    self.base = base
    self.transform = transform
    self.pageOrigin = pageOrigin
    self.outline = outline
  }

  /// The geometry of `selection`, as it is now (`transform`: what a lifted one is drawn with).
  public init(selection: Selection, transform: Similarity2D = .identity, pageOrigin: Vec2) {
    self.init(base: selection.area, transform: transform, pageOrigin: pageOrigin, outline: selection.outline)
  }

  /// The bounds' corners in the notebook (top-left, top-right, bottom-right, bottom-left of the box as it was before the transform).
  public var notebookCorners: [Vec2] { transform.corners(of: base).map { $0 + pageOrigin } }

  public func viewCorners(_ camera: Camera) -> [Vec2] { notebookCorners.map { camera.viewPoint(fromNotebook: $0) } }

  /// The outline's points on the glass (the bounds' corners when there is no outline).
  public func viewOutline(_ camera: Camera) -> [Vec2] {
    (outline ?? LassoOutline.rectangle(base)).map { camera.viewPoint(fromNotebook: transform.apply($0) + pageOrigin) }
  }

  /// What `view` grabs. `reach`: how close to a corner handle grabs it (`handleReach` for a finger, `pencilHandleReach` for the Pencil).
  public func hit(_ view: Vec2, camera: Camera, reach: Double = Self.handleReach) -> SelectionHandle? {
    let c = viewCorners(camera)
    var best: (SelectionHandle, Double)?
    // Inside the bounds a corner only reaches a quarter of the shorter side: on a small selection (a word at the fit is about 40 x 14
    // points) the full reach of every corner covers the whole area, and a touch in its middle would resize it instead of moving it.
    // Outside the bounds the corners keep their full reach.
    let inside = containsBounds(view, camera: camera)
    let side = min(simd_length(c[1] - c[0]), simd_length(c[3] - c[0]))
    let cornerReach = inside ? min(reach, side / 4) : reach
    for i in 0..<4 {
      let d = simd_length(view - c[i])
      if d <= cornerReach, best == nil || d < best!.1 { best = (.corner(i), d) }
    }
    if let best { return best.0 }
    return contains(view, camera: camera, slop: Self.bodySlop) ? .body : nil
  }

  /// Inside the selected area (the outline, by the winding rule), or within `slop` view points of its edge.
  public func contains(_ view: Vec2, camera: Camera, slop: Double = 0) -> Bool {
    guard let outline else { return containsBounds(view, camera: camera, slop: slop) }
    // In the outline's own units: the touch brought back through the camera, the page's origin and the transform.
    let notebook = camera.notebookPoint(fromView: view)
    guard let inverse = transform.inverse else { return false }
    let local = inverse.apply(notebook - pageOrigin)
    if LassoOutline.contains(local, in: outline) { return true }
    guard slop > 0 else { return false }
    return LassoOutline.distance(from: local, to: outline) * transform.scale * camera.zoom <= slop
  }

  /// Inside the bounds (the oriented box), or within `slop` view points of it.
  public func containsBounds(_ view: Vec2, camera: Camera, slop: Double = 0) -> Bool {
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
