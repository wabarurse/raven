import Foundation
import InkCore

/// Where the answer is being drawn, for the person who is looking somewhere else: the small hint that takes him there when tapped. The view
/// is never moved by itself (he may be reading, writing or zoomed in on something else); this only says whether a hint is due and which way it points.
public struct OffViewHint: Equatable {
  public enum Direction: Equatable { case above, below, left, right }

  /// The page (1-based) the drawing is on, for the words ("page 3").
  public let pageNumber: Int
  public let direction: Direction
  /// The notebook point the hint's tap brings to the middle of the view (the middle of the newest drawing).
  public let target: Vec2

  /// A hint for `drawing` (notebook space, the newest strokes) when none of it is in the view, else nil. `margin` (points) is how much of it
  /// must be inside the view to count as seen.
  public static func evaluate(drawing: Rect?, pageNumber: Int, camera: Camera, margin: Double = 24) -> OffViewHint? {
    guard let drawing, camera.viewport.x > 0, camera.viewport.y > 0, camera.zoom > 0 else { return nil }
    let view = camera.visibleRect.insetBy(dx: margin / camera.zoom, dy: margin / camera.zoom)
    guard view.width > 0, view.height > 0 else { return nil }
    if drawing.intersects(view) { return nil }
    let centre = camera.centre
    let mid = drawing.mid
    let dx = mid.x - centre.x, dy = mid.y - centre.y
    let direction: Direction
    // The larger offset, in view points, names the way (a page above or below is the usual case).
    if abs(dy) * camera.zoom >= abs(dx) * camera.zoom { direction = dy < 0 ? .above : .below } else { direction = dx < 0 ? .left : .right }
    return OffViewHint(pageNumber: pageNumber, direction: direction, target: mid)
  }

  /// The camera centre for a tap: the drawing's middle, and the view kept at its zoom (the tap is a glide, not a zoom change).
  public func camera(from camera: Camera) -> Camera {
    var moved = camera
    moved.centre = target
    return moved
  }
}

/// The lassoed area as the glass shows it: the outline's points in the view for a camera (a page's origin in the notebook plus the outline in
/// page units, through the camera), so the mark follows pan, zoom and a turned screen without knowing about any of them.
public enum AreaMark {
  public static func viewPolygon(outline: [Vec2], pageOrigin: Vec2, camera: Camera) -> [Vec2] {
    outline.map { camera.viewPoint(fromNotebook: $0 + pageOrigin) }
  }
}
