import Foundation

/// The camera: the only place zoom and pan exist. Model data never sees them.
///
///   view point = (notebook point - centre) * zoom + viewport / 2
///
/// `centre` is the notebook-space point under the middle of the screen, `zoom` is screen points
/// per page unit, `viewport` is the view's size in points. Storing the centre (not an offset)
/// is what makes rotation and resize keep the point under the screen centre for free.
public struct Camera: Equatable {
  public var centre: Vec2
  public var zoom: Double
  public var viewport: Vec2

  public init(centre: Vec2, zoom: Double, viewport: Vec2) {
    self.centre = centre
    self.zoom = zoom
    self.viewport = viewport
  }

  public func viewPoint(fromNotebook p: Vec2) -> Vec2 {
    (p - centre) * zoom + viewport / 2
  }

  public func notebookPoint(fromView p: Vec2) -> Vec2 {
    (p - viewport / 2) / zoom + centre
  }

  /// The notebook-space rectangle the viewport shows.
  public var visibleRect: Rect {
    let half = viewport / (2 * zoom)
    return Rect(origin: centre - half, size: half * 2)
  }

  /// Zooms to `newZoom` keeping the notebook point under view point `anchor` where it is.
  public func zoomed(to newZoom: Double, about anchor: Vec2) -> Camera {
    let fixed = notebookPoint(fromView: anchor)
    var c = self
    c.zoom = newZoom
    c.centre = fixed - (anchor - viewport / 2) / newZoom
    return c
  }

  /// The centre that puts notebook point `p` under view point `anchor` at this camera's zoom.
  public func centre(placing p: Vec2, under anchor: Vec2) -> Vec2 {
    p - (anchor - viewport / 2) / zoom
  }
}

/// Observer protocol for camera changes. The renderer wakes up, the HUD refreshes, the pull-to-add
/// affordance moves.
public protocol CameraObserver: AnyObject {
  func cameraDidChange(_ source: CameraSource)
}

/// Anything that produces cameras: the movement controller today, a UIScrollView-backed driver or
/// a scripted replay in tests tomorrow. The renderer and the HUD depend on this, not on the
/// physics.
public protocol CameraSource: AnyObject {
  var camera: Camera { get }
  var cameraObservers: ObserverList<CameraObserver> { get }
}
