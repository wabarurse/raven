import Foundation

/// How sharp a screenshot of a selected area is: the pixels the screen shows it with (zoom x display scale), never finer than
/// `maximumPixelsPerUnit` and never wider or taller than `maximumSide` pixels. The picture is for a preview card and a share, not for a
/// print: the screen's own scale is as sharp as anything on the page was ever seen, and a 4 000 px picture of a big area is seconds of
/// encoding and a heavy share for nothing a person can tell.
public enum ScreenshotPlan {
  public static let maximumPixelsPerUnit = 3.0
  public static let maximumSide = 2560.0

  /// Device pixels per page unit for an area of `size` (page units) seen at `zoom` (view points per unit) on a screen of `screenScale`.
  public static func pixelsPerUnit(areaSize size: Vec2, zoom: Double, screenScale: Double) -> Double {
    let seen = max(zoom * screenScale, 0.25)
    return min(seen, maximumPixelsPerUnit, maximumSide / max(size.x, size.y, 1))
  }
}
