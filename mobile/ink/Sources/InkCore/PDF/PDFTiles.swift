import Foundation

/// The numbers of the PDF raster scheme, in one place (pure: the renderer and the tests read the same ones).
///
/// **Two kinds of picture of a PDF page.** The whole page, rasterised once at `wholePageDensity` (its longer side at most
/// `wholePageLongSide` pixels): always the first thing asked for, drawn under everything else, so a page is never blank. And, when
/// the zoom needs more than that, square **tiles** of `tileSize` pixels at a power-of-two **level**: level `k` is `2^k` pixels to a
/// page unit (so 512 units a tile at level 0, 16 at level 5). The level in use is the smallest whose density covers the pixels
/// the glass shows per page unit (`level(forDensity:)`), allowing `maximumMagnification` (1.1x), so a tile is magnified at most 1.1x and
/// minified at most 1.8x (its mip chain makes that smooth). Level 5 (32 pixels a unit) is past the greatest zoom of any viewport (the camera's maximum is 99 units across).
///
/// **Gutters.** A tile's texture is `tileSize + 2 * gutter` pixels: it holds `gutter` pixels of its neighbours' content on every side,
/// and the quad shows only the middle `tileSize`, so a bilinear or trilinear tap at a tile's edge reads the neighbour's pixels, not a
/// clamped copy of its own edge: no seam at any zoom (a mip chain is good for 2 levels with 4 pixels of gutter: 4 -> 2 -> 1).
public enum PDFTileScheme {
  public static let tileSize = 512
  public static let gutter = 4
  public static var textureSize: Int { tileSize + 2 * gutter }
  public static let levels: ClosedRange<Int> = 0...5

  /// The longer side of the largest whole-page raster, in pixels.
  public static let wholePageLongSide = 2048
  /// The longer sides a whole-page raster is made at: the smallest that serves the glass (`wholePageLongSide(forDensity:pageSize:)`). A phone shows
  /// a Letter page at the fit with about 570 x 740 pixels, and 2048 pixels of it (17 MB with the mips) were 4x the memory the glass could use:
  /// ten pages of look-ahead filled the whole cache (201 MB against 160 on an iPhone). A zoom that needs more asks for the larger one, and the
  /// smaller one is drawn until it lands.
  public static let wholePageLongSides = [1024, 2048]
  /// A small page is not rasterised denser than this (pixels a unit): tiles do the rest.
  public static let wholePageDensityCap = 8.0
  /// The whole page serves until the glass wants this much more density than it has (15 %: a Letter page at the iPad Pro 11's fit,
  /// 2.8 pixels a unit, is served by its 2.59, so a notebook at rest on the first screen rasterises no tile at all).
  public static let wholePageSlack = 1.15

  /// Pixels a page unit in level `level`.
  public static func density(ofLevel level: Int) -> Double { Double(1 << min(max(level, 0), 30)) }

  /// How much a tile may be magnified on the glass. Without any (the level whose density is at least the glass's), the greatest zoom of an
  /// iPad Pro 11 (16.8 pixels a unit) took level 5 (32), minified 1.9x: 88 tiles and 127 MB for one screen, the cache's whole budget, so the
  /// neighbours' whole pages had no room and a pan onto the next page showed it white. With 1.1 it takes level 4, magnified 1.05x: about 30 tiles
  /// (43 MB); a text edge stays one device pixel wide (measured against CoreGraphics at the glass's density).
  public static let maximumMagnification = 1.1

  /// The least level whose density, magnified at most `maximumMagnification`, covers `density` (device pixels a page unit), within `levels`.
  public static func level(forDensity density: Double) -> Int {
    guard density.isFinite, density > 0 else { return levels.lowerBound }
    let level = Int((log2(density / maximumMagnification) - 1e-9).rounded(.up))
    return min(max(level, levels.lowerBound), levels.upperBound)
  }

  /// The longer side the whole-page raster is made at for a glass of `density` device pixels a page unit: the smallest of `wholePageLongSides`
  /// that serves it (within `wholePageSlack`), else the largest.
  public static func wholePageLongSide(forDensity density: Double, pageSize: Vec2) -> Int {
    let needed = density * max(pageSize.x, pageSize.y)
    return wholePageLongSides.first { needed <= Double($0) * wholePageSlack } ?? wholePageLongSides[wholePageLongSides.count - 1]
  }

  /// Pixels a page unit in a whole-page raster (the largest one by default).
  public static func wholePageDensity(pageSize: Vec2, longSide: Int = wholePageLongSide) -> Double {
    min(Double(longSide) / max(pageSize.x, pageSize.y, 1), wholePageDensityCap)
  }

  /// A whole-page raster's size in pixels (the largest one by default).
  public static func wholePagePixels(pageSize: Vec2, longSide: Int = wholePageLongSide) -> (width: Int, height: Int) {
    let d = wholePageDensity(pageSize: pageSize, longSide: longSide)
    // (A hair under before rounding up: 792 x (2048 / 792) must not become 2049.)
    return (max(Int((pageSize.x * d - 1e-6).rounded(.up)), 1), max(Int((pageSize.y * d - 1e-6).rounded(.up)), 1))
  }

  /// Whether the glass (`density` device pixels a page unit) wants more than the whole-page raster has.
  public static func needsTiles(pageSize: Vec2, density: Double) -> Bool {
    density > wholePageDensity(pageSize: pageSize) * wholePageSlack
  }

  /// The memory of a mipmapped BGRA texture of this size.
  public static func textureBytes(width: Int, height: Int) -> Int { width * height * 4 * 4 / 3 }

  /// A tile's memory (its texture with the gutter and the mip chain): 1.44 MB.
  public static var tileBytes: Int { textureBytes(width: textureSize, height: textureSize) }
}

/// One tile of a page's raster: its level and its column and row at that level (the page's top-left is tile 0, 0).
public struct PDFTileKey: Hashable, Comparable, CustomStringConvertible {
  public let level: Int
  public let x: Int
  public let y: Int

  public init(level: Int, x: Int, y: Int) {
    self.level = level
    self.x = x
    self.y = y
  }

  public static func < (a: PDFTileKey, b: PDFTileKey) -> Bool {
    (a.level, a.y, a.x) < (b.level, b.y, b.x)
  }

  public var description: String { "L\(level)(\(x),\(y))" }

  /// Pixels a page unit at this tile's level.
  public var density: Double { PDFTileScheme.density(ofLevel: level) }
  /// The side of the tile's middle in page units.
  public var span: Double { Double(PDFTileScheme.tileSize) / density }

  /// The tile's middle, in page units (not cut by the page's edge).
  public var core: Rect { Rect(x: Double(x) * span, y: Double(y) * span, width: span, height: span) }

  /// What is rasterised for the tile: the core grown by the gutter on every side, `textureSize` pixels square.
  public var rasterRegion: Rect {
    let g = Double(PDFTileScheme.gutter) / density
    return Rect(x: Double(x) * span - g, y: Double(y) * span - g, width: span + 2 * g, height: span + 2 * g)
  }

  /// The part of the core inside a page of `pageSize` (nil if none).
  public func clippedCore(pageSize: Vec2) -> Rect? {
    let c = core
    let hi = Vec2(min(c.maxX, pageSize.x), min(c.maxY, pageSize.y))
    guard hi.x > c.minX, hi.y > c.minY else { return nil }
    return Rect(origin: c.origin, size: hi - c.origin)
  }

  /// Whether any of the tile is on a page of `pageSize`.
  public func exists(pageSize: Vec2) -> Bool { clippedCore(pageSize: pageSize) != nil }

  /// The tile one level coarser that holds this one (nil at the coarsest level).
  public var parent: PDFTileKey? {
    level > PDFTileScheme.levels.lowerBound ? PDFTileKey(level: level - 1, x: x >> 1, y: y >> 1) : nil
  }

  /// The four tiles one level finer that make this one (empty at the finest level).
  public var children: [PDFTileKey] {
    guard level < PDFTileScheme.levels.upperBound else { return [] }
    return [0, 1].flatMap { dy in [0, 1].map { dx in PDFTileKey(level: level + 1, x: 2 * x + dx, y: 2 * y + dy) } }
  }

  /// The tiles of `level` that `rect` (page units) overlaps, within a page of `pageSize`, row by row.
  public static func tiles(level: Int, covering rect: Rect, pageSize: Vec2) -> [PDFTileKey] {
    let span = Double(PDFTileScheme.tileSize) / PDFTileScheme.density(ofLevel: level)
    let lo = Vec2(max(rect.minX, 0), max(rect.minY, 0))
    let hi = Vec2(min(rect.maxX, pageSize.x), min(rect.maxY, pageSize.y))
    guard hi.x > lo.x, hi.y > lo.y else { return [] }
    let x0 = Int((lo.x / span).rounded(.down)), y0 = Int((lo.y / span).rounded(.down))
    let x1 = max(Int((hi.x / span).rounded(.up)) - 1, x0), y1 = max(Int((hi.y / span).rounded(.up)) - 1, y0)
    var out: [PDFTileKey] = []
    out.reserveCapacity((x1 - x0 + 1) * (y1 - y0 + 1))
    for y in y0...y1 { for x in x0...x1 { out.append(PDFTileKey(level: level, x: x, y: y)) } }
    return out
  }
}

/// What to draw of one page's PDF this frame, and what to ask for.
public struct PDFTilePlan: Equatable {
  /// The level in use; nil when the whole-page raster is enough (no tile is drawn or asked for).
  public var level: Int?
  /// The tiles to draw over the whole-page raster, coarsest first (so a finer tile covers a coarser one under it): the tiles of the level in
  /// use that are ready, and for each one that is not, the nearest coarser tile that is, or the finer tiles that make it up.
  public var draw: [PDFTileKey]
  /// The tiles of the level in use that are not ready, nearest the middle of the view first.
  public var wanted: [PDFTileKey]
  /// How many needed tiles were covered by another level's.
  public var fallbacks: Int

  public static let wholePageOnly = PDFTilePlan(level: nil, draw: [], wanted: [], fallbacks: 0)
}

/// Chooses the tiles of a page for a zoom and a view: pure, so every rule is a unit test (`PDFTileTests`).
///
/// A tile that is wanted and not ready is never a hole: the whole-page raster is under everything, and over it the best that is
/// ready, in this order: a coarser tile that holds it (zooming in: the blurrier picture stays until the sharp one lands), then the
/// finer tiles that make it up (zooming out), then nothing (the whole page shows).
public enum PDFTilePlanner {
  /// How many levels below a missing tile are searched for finer tiles to stand in for it (4, then 16 tiles to look up).
  public static let finerSearchDepth = 2

  /// - Parameters:
  ///   - pageSize: the page, in page units.
  ///   - density: device pixels the glass shows per page unit (the zoom times the screen's scale).
  ///   - visible: the part of the page in view (and a margin), in page units.
  ///   - isReady: whether a tile's texture is in the cache.
  public static func plan(pageSize: Vec2, density: Double, visible: Rect, isReady: (PDFTileKey) -> Bool) -> PDFTilePlan {
    guard PDFTileScheme.needsTiles(pageSize: pageSize, density: density) else { return .wholePageOnly }
    let level = PDFTileScheme.level(forDensity: density)
    let needed = PDFTileKey.tiles(level: level, covering: visible, pageSize: pageSize)
    var drawn: Set<PDFTileKey> = []
    var wanted: [PDFTileKey] = []
    var fallbacks = 0
    for tile in needed {
      if isReady(tile) { drawn.insert(tile); continue }
      wanted.append(tile)
      if let cover = stand(in: tile, pageSize: pageSize, isReady: isReady) {
        drawn.formUnion(cover)
        fallbacks += 1
      }
    }
    let middle = visible.mid
    wanted.sort { distance($0, to: middle) < distance($1, to: middle) }
    return PDFTilePlan(level: level, draw: drawn.sorted(), wanted: wanted, fallbacks: fallbacks)
  }

  private static func distance(_ tile: PDFTileKey, to point: Vec2) -> Double {
    let d = tile.core.mid - point
    return d.x * d.x + d.y * d.y
  }

  /// The ready tiles that show the place of `tile` instead of it: its nearest coarser ancestor, else the finer tiles under it.
  private static func stand(in tile: PDFTileKey, pageSize: Vec2, isReady: (PDFTileKey) -> Bool) -> [PDFTileKey]? {
    var ancestor = tile.parent
    while let a = ancestor {
      if isReady(a) { return [a] }
      ancestor = a.parent
    }
    return finer(tile, depth: finerSearchDepth, pageSize: pageSize, isReady: isReady)
  }

  /// The ready tiles that together cover `tile`'s place on the page, up to `depth` levels finer; nil if some part has none.
  private static func finer(_ tile: PDFTileKey, depth: Int, pageSize: Vec2, isReady: (PDFTileKey) -> Bool) -> [PDFTileKey]? {
    guard depth > 0 else { return nil }
    var out: [PDFTileKey] = []
    let kids = tile.children.filter { $0.exists(pageSize: pageSize) }
    guard !kids.isEmpty else { return nil }
    for kid in kids {
      if isReady(kid) { out.append(kid); continue }
      guard let below = finer(kid, depth: depth - 1, pageSize: pageSize, isReady: isReady) else { return nil }
      out += below
    }
    return out
  }
}
