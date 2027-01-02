import Foundation
import InkCore

/// The grid of an overview: ONE picture of up to 12 pages, each page a numbered tile. Pure arithmetic, so the memory a 300-page notebook's
/// overview may take is a number a test can check: at most `maximumPages` tiles exist at once, each decoded at tile size only, and the sheet
/// is at most `width` pixels wide (and `maximumSide` tall).
public struct ContactSheetLayout: Equatable {
  public struct Tile: Equatable {
    public let page: Int
    /// Where the tile (page picture and its number band) goes in the sheet, pixels from the top left.
    public let frame: Rect
    /// The part of the tile the page picture takes (above the number band).
    public let picture: Rect
  }

  public static let maximumPages = 12
  public static let maximumSide = 2000
  public let width: Int
  public let height: Int
  public let columns: Int
  public let tiles: [Tile]

  /// `pages` are the page numbers asked for (more than `maximumPages` are cut); `aspect` is height over width of one page (Letter: 1.294).
  public init(pages: [Int], aspect: Double, width requested: Int) {
    let shown = Array(pages.prefix(Self.maximumPages))
    let gap = 8.0
    let count = max(shown.count, 1)
    let columns = count <= 3 ? count : (count <= 8 ? 4 : 4)
    let rows = (count + columns - 1) / columns
    let sheetWidth = Double(min(max(requested, 200), Self.maximumSide))
    let tileWidth = ((sheetWidth - gap * Double(columns + 1)) / Double(columns)).rounded(.down)
    let aspect = min(max(aspect.isFinite ? aspect : 1.294, 0.3), 3.5)
    let band = max((tileWidth * 0.12).rounded(), 18)
    var tileHeight = (tileWidth * aspect).rounded() + band
    var tileW = tileWidth
    // A tall sheet is cut down so the long side stays within the limit: the tiles get smaller (same shape), the sheet does not get taller.
    let room = (Double(Self.maximumSide) - gap * Double(rows + 1)) / Double(rows)
    if tileHeight > room {
      let pictureHeight = max((room - band).rounded(.down), 8)
      tileHeight = pictureHeight + band
      tileW = min(tileWidth, (pictureHeight / aspect).rounded(.down))
    }
    var out: [Tile] = []
    for (index, page) in shown.enumerated() {
      let column = index % columns, row = index / columns
      let x = gap + Double(column) * (tileW + gap) + (tileWidth - tileW) / 2, y = gap + Double(row) * (tileHeight + gap)
      out.append(Tile(page: page, frame: Rect(x: x, y: y, width: tileW, height: tileHeight), picture: Rect(x: x, y: y, width: tileW, height: tileHeight - band)))
    }
    self.columns = columns
    self.tiles = out
    width = Int(sheetWidth)
    height = Int((gap * Double(rows + 1) + tileHeight * Double(rows)).rounded(.up))
  }

  /// The most pixels one decoded tile holds: what the provider keeps alive per page while it composes (never a whole page picture).
  public var largestTilePixels: Int { tiles.map { Int($0.picture.width * $0.picture.height) }.max() ?? 0 }
}
