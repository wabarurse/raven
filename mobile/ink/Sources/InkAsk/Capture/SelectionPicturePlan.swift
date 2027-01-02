import Foundation
import InkCore

/// Which part of which page is pictured for a question, and how big the first attempt is: the lassoed area's box clipped to the page (so a page
/// that is smaller than the lasso, or an area that hangs over the edge, gives only paper that exists). The picture's pixel size follows the box,
/// never the zoom or the device: the same area is asked about the same way on an iPad, an iPhone and a turned screen.
///
/// `AskPicture.fit` (PR 1) renders at `firstLongSide` and scales down until the picture fits the limits.
public struct SelectionPicturePlan: Equatable {
  /// The part to draw, page units, inside the page.
  public let rect: Rect
  /// Pixels per page unit the first render uses.
  public static let preferredPixelsPerUnit = 3.0
  /// A picture never gets smaller than this on its long side (a tiny lasso still shows something legible).
  public static let minimumLongSide = 96
  public static let maximumLongSide = 2000

  public init?(area: Rect, pageSize: Vec2) {
    guard pageSize.x > 0, pageSize.y > 0, pageSize.x.isFinite, pageSize.y.isFinite else { return nil }
    let lo = Vec2(max(area.minX, 0), max(area.minY, 0)), hi = Vec2(min(area.maxX, pageSize.x), min(area.maxY, pageSize.y))
    guard hi.x > lo.x, hi.y > lo.y, lo.x.isFinite, lo.y.isFinite, hi.x.isFinite, hi.y.isFinite else { return nil }
    rect = Rect(x: lo.x, y: lo.y, width: hi.x - lo.x, height: hi.y - lo.y)
  }

  /// The long side, in pixels, of the first attempt.
  public var firstLongSide: Int {
    let wanted = max(rect.width, rect.height) * Self.preferredPixelsPerUnit
    return min(max(Int(wanted.rounded(.up)), Self.minimumLongSide), Self.maximumLongSide)
  }

  /// Device pixels to a page unit for a picture whose long side is `longSide` pixels.
  public func pixelsPerUnit(longSide: Int) -> Double { Double(longSide) / max(rect.width, rect.height) }

  /// What the wire says about the picture that was made: its box and its real pixels per unit (from the picture's own width).
  public func wireSelection(png: Data, pixelWidth: Int) -> AskRequest.Selection {
    AskRequest.Selection(x: rect.minX, y: rect.minY, w: rect.width, h: rect.height, png: png, pixelsPerUnit: Double(pixelWidth) / rect.width)
  }
}
