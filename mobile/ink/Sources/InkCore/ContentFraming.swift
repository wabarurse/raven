import Foundation

/// "Go to content": the camera that shows everything written on a page (ravenh's jump to content, which framed the drawing's bounding box with a margin). Pure.
public enum ContentFraming {
  /// Screen points of air round the content.
  public static let margin = 32.0

  /// The box of every stroke (radii included) and picture of a page, in the page's own units; nil for an empty page.
  public static func contentBounds(strokes: [Stroke], images: [ImageItem]) -> Rect? {
    var box: Rect?
    func add(_ r: Rect) { box = box.map { $0.union(r) } ?? r }
    for stroke in strokes {
      for node in stroke.nodes {
        let r = Double(node.r)
        add(Rect(x: Double(node.x) - r, y: Double(node.y) - r, width: 2 * r, height: 2 * r))
      }
    }
    for image in images { add(image.bounds) }
    return box
  }

  /// The camera that holds `rect` (notebook units) in the viewport with `margin` screen points round it: as large as fits, but never past the camera's zoom
  /// limits and never zoomed in past life size (1 point a unit) or past the zoom it has now when the content is small (a few strokes do not fill the screen: they are centred).
  public static func camera(framing rect: Rect, current: Camera, limits: CameraLimits, margin: Double = margin) -> Camera {
    let room = Vec2(max(current.viewport.x - 2 * margin, 1), max(current.viewport.y - 2 * margin, 1))
    let fit = min(room.x / max(rect.width, 1e-6), room.y / max(rect.height, 1e-6))
    let zoom = limits.clampZoom(min(fit, max(current.zoom, 1)))
    return limits.clamp(Camera(centre: rect.mid, zoom: zoom, viewport: current.viewport))
  }
}
