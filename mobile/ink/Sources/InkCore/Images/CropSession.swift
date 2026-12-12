import Foundation
import simd

/// A picture being cropped: the picture as it was (`original`) and the window the user is dragging (`working`). Nothing is committed until Done
/// (`SelectionController.commitCrop`: one undo step); Cancel throws it away. While it lasts the renderer shows the WHOLE picture dimmed with the
/// window bright, over the page exactly where the picture lies, and the frame with its handles.
public final class CropSession {
  public let page: PageID
  public let original: ImageItem
  public private(set) var working: CropRect

  public init(page: PageID, original: ImageItem) {
    self.page = page
    self.original = original
    working = original.crop
  }

  /// The part that shows with the working window, where it lies on the page.
  public var shown: ImageItem { original.cropped(to: working) }
  /// The whole picture where it lies on the page.
  public var whole: ImageItem { original.whole }
  public var changed: Bool { working != original.crop }

  func set(_ crop: CropRect) { working = crop.clamped() }
}

/// Where the crop frame and its handles are on the glass and what a touch on them is: pure, over the whole picture's placement and a camera.
public struct CropGeometry {
  /// A touch this close (view points) to a handle grabs it (finger-sized; a Pencil's reach is `pencilReach`).
  public static let handleReach = 24.0
  public static let pencilReach = 14.0

  public let whole: ImageItem
  public let working: CropRect
  public let pageOrigin: Vec2

  public init(session: CropSession, pageOrigin: Vec2) {
    whole = session.whole
    working = session.working
    self.pageOrigin = pageOrigin
  }

  /// A point of the whole picture, in fractions of it from its top-left corner, in page units.
  public func pagePoint(u: Double, v: Double) -> Vec2 {
    let (ax, ay) = whole.axes
    return whole.center + ax * ((u - 0.5) * whole.width) + ay * ((v - 0.5) * whole.height)
  }

  /// The fractions of the whole picture under a page point.
  public func fractions(ofPagePoint p: Vec2) -> (u: Double, v: Double) {
    let q = whole.local(p)
    return (q.x / whole.width + 0.5, q.y / whole.height + 0.5)
  }

  /// The window's corners on the glass (top-left, top-right, bottom-right, bottom-left).
  public func viewCorners(_ camera: Camera) -> [Vec2] {
    [(working.x0, working.y0), (working.x1, working.y0), (working.x1, working.y1), (working.x0, working.y1)]
      .map { camera.viewPoint(fromNotebook: pagePoint(u: $0.0, v: $0.1) + pageOrigin) }
  }

  /// The eight handles on the glass: four corners then four edge middles (top, right, bottom, left).
  public func viewHandles(_ camera: Camera) -> [Vec2] {
    let c = viewCorners(camera)
    return c + [(c[0] + c[1]) / 2, (c[1] + c[2]) / 2, (c[2] + c[3]) / 2, (c[3] + c[0]) / 2]
  }

  /// What a touch at `view` is: the nearest handle within `reach` (corners before edges), else the inside of the window (pans the picture
  /// under it), else nothing.
  public func hit(_ view: Vec2, camera: Camera, reach: Double = handleReach) -> CropRect.Handle? {
    let handles = viewHandles(camera)
    var best: (CropRect.Handle, Double)?
    for (i, p) in handles.enumerated() {
      let d = simd_length(view - p)
      let handle: CropRect.Handle = i < 4 ? .corner(i) : .edge(i - 4)
      if d <= reach, best == nil || d < best!.1 - (i < 4 ? 4 : 0) { best = (handle, d) }
    }
    if let best { return best.0 }
    let (u, v) = fractions(ofPagePoint: camera.notebookPoint(fromView: view) - pageOrigin)
    return u >= working.x0 && u <= working.x1 && v >= working.y0 && v <= working.y1 ? .body : nil
  }
}

/// One drag of a crop handle (or of the window's inside): the window follows the touch, in fractions of the whole picture.
public struct CropDrag {
  public let handle: CropRect.Handle
  private let start: CropRect
  private let startU: Double
  private let startV: Double
  private let geometry: CropGeometry

  public init(handle: CropRect.Handle, geometry: CropGeometry, startPagePoint: Vec2) {
    self.handle = handle
    self.geometry = geometry
    start = geometry.working
    (startU, startV) = geometry.fractions(ofPagePoint: startPagePoint)
  }

  /// The window with the touch at `pagePoint` now: the handle keeps the offset it was grabbed with.
  public func crop(at pagePoint: Vec2) -> CropRect {
    let (u, v) = geometry.fractions(ofPagePoint: pagePoint)
    let du = u - startU, dv = v - startV
    switch handle {
    case .body: return start.moved(byU: du, v: dv)
    case .corner(let i): return start.dragging(handle, to: (i == 0 || i == 3 ? start.x0 : start.x1) + du, (i == 0 || i == 1 ? start.y0 : start.y1) + dv)
    case .edge(let i):
      switch i {
      case 0: return start.dragging(handle, to: 0, start.y0 + dv)
      case 1: return start.dragging(handle, to: start.x1 + du, 0)
      case 2: return start.dragging(handle, to: 0, start.y1 + dv)
      default: return start.dragging(handle, to: start.x0 + du, 0)
      }
    }
  }
}
