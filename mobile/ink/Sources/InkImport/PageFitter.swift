import Foundation
import InkCore

/// One page of an imported notebook, in the drawing's coordinates (page units, the drawing's origin at the Letter page's top-left).
public struct PageTile: Equatable {
  public var origin: Vec2
  public var size: Vec2
  /// The ordinary Letter page at the drawing's origin: it keeps its template as a template (a grown or tiled page has a custom paper at Letter pitch instead).
  public var isLetter: Bool
  public var rect: Rect { Rect(origin: origin, size: size) }
}

/// Decides the page(s) a drawing needs, so no ink or picture is ever outside its page (the renderer clips ink at the page edge). Pure.
public enum PageFitter {
  public static var letter: Rect { Rect(origin: .zero, size: ImportCalibration.pageSize) }

  /// The grid's pitch on a Letter page: a grown page keeps the cells the owner wrote on.
  public static func pitch(grid: PageGrid = .goodNotes) -> Double { grid.pitch(pageWidth: ImportCalibration.pageWidth) }

  /// - paged: the Letter page, grown (never shrunk) to hold the content when it overshoots by more than a unit.
  /// - infinite: the content plus a margin, at least a Letter page, tiled when a side passes the cap.
  public static func tiles(content: Rect?, infinite: Bool, cap: Double = ImportCalibration.maximumPageSide, pitch: Double = pitch()) -> [PageTile] {
    let base = letter
    guard let content, content.width.isFinite, content.height.isFinite else { return [PageTile(origin: .zero, size: base.size, isLetter: true)] }
    var target: Rect
    if infinite {
      let margin = ImportCalibration.infiniteMargin * ImportCalibration.pageWidth
      target = content.insetBy(dx: -margin, dy: -margin)
      // At least a Letter page, the content centred in it.
      if target.width < base.width { target = target.insetBy(dx: -(base.width - target.width) / 2, dy: 0) }
      if target.height < base.height { target = target.insetBy(dx: 0, dy: -(base.height - target.height) / 2) }
    } else {
      let tolerance = ImportCalibration.overshootTolerance
      if content.minX >= -tolerance, content.minY >= -tolerance, content.maxX <= base.maxX + tolerance, content.maxY <= base.maxY + tolerance {
        return [PageTile(origin: .zero, size: base.size, isLetter: true)]
      }
      target = base.union(content)
    }
    let lo = Vec2((target.minX / pitch).rounded(.down) * pitch, (target.minY / pitch).rounded(.down) * pitch)
    let hi = Vec2((target.maxX / pitch).rounded(.up) * pitch, (target.maxY / pitch).rounded(.up) * pitch)
    let size = hi - lo
    if size.x <= cap, size.y <= cap { return [PageTile(origin: lo, size: size, isLetter: false)] }
    // Tiles of at most the cap (a multiple of the pitch, so the ruling stays aligned), row by row.
    let side = (cap / pitch).rounded(.down) * pitch
    var tiles: [PageTile] = []
    var y = lo.y
    while y < hi.y {
      let h = min(side, hi.y - y)
      var x = lo.x
      while x < hi.x {
        tiles.append(PageTile(origin: Vec2(x, y), size: Vec2(min(side, hi.x - x), h), isLetter: false))
        x += side
      }
      y += side
    }
    return tiles
  }
}
