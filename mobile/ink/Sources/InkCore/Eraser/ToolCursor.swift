import Foundation

public protocol ToolCursorObserver: AnyObject {
  func toolCursorDidChange(_ cursor: ToolCursor)
}

/// What a tool shows on the page while it is in use: today the eraser's ring, a circle of `radius` page units centred on a point
/// of the notebook. It is data in the notebook's own space (page units), not a view: the renderer draws it through the camera
/// that draws the page, so it is one with the page at every zoom and its size on the glass is `radius x zoom`. The tool sets it
/// when the eraser goes down and clears it at lift; the render coordinator observes it (a change draws a frame), the renderer reads it.
public final class ToolCursor {
  public struct Ring: Equatable {
    /// Centre, notebook space (page units).
    public var centre: Vec2
    /// Radius, page units: the erased area's edge.
    public var radius: Double

    public init(centre: Vec2, radius: Double) {
      self.centre = centre
      self.radius = radius
    }
  }

  /// The lasso's loop while it is being drawn: points of the notebook (page units). Drawn dashed and closed (the last point joins the
  /// first), through the camera, so it is one with the page.
  public struct Loop: Equatable {
    public var points: [Vec2]

    public init(points: [Vec2]) { self.points = points }
  }

  public private(set) var ring: Ring?
  public private(set) var loop: Loop?
  public let observers = ObserverList<ToolCursorObserver>()

  public init() {}

  public func showLoop(_ points: [Vec2]) {
    loop = Loop(points: points)
    observers.notify { $0.toolCursorDidChange(self) }
  }

  public func hideLoop() {
    guard loop != nil else { return }
    loop = nil
    observers.notify { $0.toolCursorDidChange(self) }
  }

  public func show(centre: Vec2, radius: Double) { set(Ring(centre: centre, radius: radius)) }

  public func hide() { set(nil) }

  private func set(_ new: Ring?) {
    guard new != ring else { return }
    ring = new
    observers.notify { $0.toolCursorDidChange(self) }
  }
}
