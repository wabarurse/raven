import Foundation

/// What a camera may do for a given layout and viewport: the zoom range and, per zoom level, the
/// range the centre may take on each axis. Pure functions of (layout, viewport): rotation or a
/// new page just builds a new one.
public struct CameraLimits: Equatable {
  public let content: Rect
  public let viewport: Vec2
  /// The fully zoomed-out page: `fitWidthFraction` of the viewport's width (ravenh's 0.65, see
  /// `PageFit`), centred, the rest side margins. Also the minimum zoom: below it the page is
  /// narrower still and springs back.
  public let fitZoom: Double
  public let fitWidthFraction: Double
  public let minZoom: Double
  public let maxZoom: Double

  /// The most the user may zoom in, as the narrowest strip of page that may fill the viewport's
  /// width: 99.2 page units (595 / 6), the step-1 maximum (6 x an edge-to-edge A4 page), kept in
  /// absolute terms when the fit dropped to 0.65 of the width (it would otherwise have fallen to
  /// 5.3 pt per unit on an iPad Pro 11, below step 1's 8.4 and ravenh's 6.6). 9.5 x the fit
  /// in either orientation: `maxZoom = viewport.x / this`.
  public static let narrowestVisibleWidth = PageSize.a4.x / 6

  public init(content: Rect, viewport: Vec2, fitWidthFraction: Double = PageFit.minimumPageWidthFraction) {
    self.content = content
    self.viewport = viewport
    self.fitWidthFraction = fitWidthFraction
    let fit = PageFit.zoom(viewportWidth: viewport.x, contentWidth: content.width, fraction: fitWidthFraction)
    fitZoom = fit
    minZoom = fit
    maxZoom = max(fit, viewport.x > 0 ? viewport.x / Self.narrowestVisibleWidth : fit)
  }

  public init(layout: NotebookLayout, viewport: Vec2) {
    self.init(content: layout.content, viewport: viewport, fitWidthFraction: layout.metrics.fitWidthFraction)
  }

  public func clampZoom(_ z: Double) -> Double { min(max(z, minZoom), maxZoom) }

  /// The allowed centre range on one axis at `zoom`. Content larger than the viewport: the edge
  /// of the content may reach the edge of the screen, no further. Smaller: a single point, the
  /// middle (the page "springs back to the middle and stays centred").
  public func centreRange(axis: Int, zoom: Double) -> Interval {
    let lo = axis == 0 ? content.minX : content.minY
    let hi = axis == 0 ? content.maxX : content.maxY
    let half = viewport[axis] / (2 * zoom)
    if hi - lo <= 2 * half + 1e-9 { return Interval(point: (lo + hi) / 2) }
    return Interval(lo + half, hi - half)
  }

  public func centreRanges(zoom: Double) -> (x: Interval, y: Interval) {
    (centreRange(axis: 0, zoom: zoom), centreRange(axis: 1, zoom: zoom))
  }

  /// How far past its edge a one-finger drag may pull the page sideways, as a share of the iOS
  /// rubber band: 0 when the content is exactly as wide as the screen (zoom at the fit, as a native
  /// scroll view whose content fits does not move sideways), growing to 1 as the overflow (above
  /// the fit) or the slack (below it) reaches `sidewaysBlend` screen points. Continuous in zoom, so
  /// crossing the fit has no step; below the fit the page is still dragged off-centre and springs back.
  public static let sidewaysBlend = 24.0

  public func sidewaysBandStrength(zoom: Double) -> Double {
    let slack = abs(content.width * zoom - viewport.x)
    let t = min(max(slack / Self.sidewaysBlend, 0), 1)
    return t * t * (3 - 2 * t)
  }

  /// Hard clamp (zoom and centre): where a resting camera must be.
  public func clamp(_ camera: Camera) -> Camera {
    var c = camera
    c.viewport = viewport
    c.zoom = clampZoom(camera.zoom)
    let r = centreRanges(zoom: c.zoom)
    c.centre = Vec2(r.x.clamp(camera.centre.x), r.y.clamp(camera.centre.y))
    return c
  }

  public func isAtRest(_ camera: Camera, tolerance: Double = 1e-6) -> Bool {
    let c = clamp(camera)
    return abs(c.zoom - camera.zoom) < tolerance * max(1, c.zoom) && abs(c.centre.x - camera.centre.x) < tolerance && abs(c.centre.y - camera.centre.y) < tolerance
  }

  /// The camera a notebook opens with: at the fit (page centred across), top of the first page at the top.
  public var openingCamera: Camera {
    clamp(Camera(centre: Vec2(content.mid.x, -.infinity), zoom: fitZoom, viewport: viewport))
  }

  /// A camera at the very bottom of the content (for tests and launch flags).
  public var bottomCamera: Camera {
    clamp(Camera(centre: Vec2(content.mid.x, .infinity), zoom: fitZoom, viewport: viewport))
  }
}
