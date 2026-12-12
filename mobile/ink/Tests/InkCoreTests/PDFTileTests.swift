import XCTest
@testable import InkCore

/// The raster scheme and the planner: levels per zoom, the geometry of a tile and its gutter, which tiles a view needs, and what stands in for
/// one that is not ready (coarser, then finer, then the whole page).
final class PDFTileTests: XCTestCase {
  let letter = Vec2(612, 792)

  func key(_ level: Int, _ x: Int, _ y: Int) -> PDFTileKey { PDFTileKey(level: level, x: x, y: y) }

  func plan(density: Double, visible: Rect, ready: Set<PDFTileKey> = [], page: Vec2? = nil) -> PDFTilePlan {
    PDFTilePlanner.plan(pageSize: page ?? letter, density: density, visible: visible) { ready.contains($0) }
  }

  // MARK: Levels

  func testTheLevelIsTheSmallestDensityThatCoversWhatTheGlassShows() {
    XCTAssertEqual(PDFTileScheme.level(forDensity: 2), 1)
    XCTAssertEqual(PDFTileScheme.level(forDensity: 2.01), 1, "magnified up to 1.1x")
    XCTAssertEqual(PDFTileScheme.level(forDensity: 2.21), 2)
    XCTAssertEqual(PDFTileScheme.level(forDensity: 4), 2)
    XCTAssertEqual(PDFTileScheme.level(forDensity: 5), 3)
    XCTAssertEqual(PDFTileScheme.level(forDensity: 16.8), 4, "the greatest zoom of an iPad Pro 11 is 16.8 pixels a unit: level 4 magnified 1.05x")
    XCTAssertEqual(PDFTileScheme.level(forDensity: 27.5), 5, "and of a 12.9: still level 5 (32 pixels a unit)")
    XCTAssertEqual(PDFTileScheme.level(forDensity: 1000), 5, "never past the finest level")
    XCTAssertEqual(PDFTileScheme.level(forDensity: 0.3), 0)
    XCTAssertEqual(PDFTileScheme.level(forDensity: .nan), 0)
    XCTAssertEqual(PDFTileScheme.density(ofLevel: 3), 8)
  }

  func testTheWholePageRasterIsAtMost2048OnItsLongerSide() {
    let pixels = PDFTileScheme.wholePagePixels(pageSize: letter)
    XCTAssertEqual(pixels.height, 2048, "792 x (2048 / 792) does not round up to 2049")
    XCTAssertEqual(pixels.width, 1583)
    let landscape = PDFTileScheme.wholePagePixels(pageSize: Vec2(842, 595))
    XCTAssertEqual(landscape.width, 2048)
    XCTAssertEqual(landscape.height, 1448)
    let tiny = PDFTileScheme.wholePagePixels(pageSize: Vec2(100, 200))
    XCTAssertEqual(tiny.height, 1600, "a small page is rasterised at 8 pixels a unit at most: tiles do the rest")
    XCTAssertEqual(PDFTileScheme.wholePageDensity(pageSize: Vec2(3000, 3200)), 0.64, accuracy: 1e-12)
  }

  func testTheWholePageRasterIsMadeAtTheSizeTheGlassCanUse() {
    // An iPhone 17 Pro at the fit of a notebook whose widest page is 842 wide: 0.31 points a unit, 3 pixels a point.
    let phone = 0.31 * 3
    XCTAssertEqual(PDFTileScheme.wholePageLongSide(forDensity: phone, pageSize: letter), 1024, "a Letter page is 740 pixels tall on that glass")
    XCTAssertEqual(PDFTileScheme.wholePagePixels(pageSize: letter, longSide: 1024).height, 1024)
    XCTAssertEqual(PDFTileScheme.wholePagePixels(pageSize: letter, longSide: 1024).width, 792)
    XCTAssertEqual(PDFTileScheme.textureBytes(width: 792, height: 1024), 792 * 1024 * 16 / 3, "4.3 MB with its mips: a quarter of the large one's")
    // An iPad Pro 11 at the fit: 0.886 points a unit, 2 pixels a point.
    XCTAssertEqual(PDFTileScheme.wholePageLongSide(forDensity: 0.886 * 2, pageSize: letter), 2048)
    XCTAssertEqual(PDFTileScheme.wholePageLongSide(forDensity: 1024 * 1.15 / 792 - 0.001, pageSize: letter), 1024, "up to 15 % over what the small raster has")
    XCTAssertEqual(PDFTileScheme.wholePageLongSide(forDensity: 1024 * 1.15 / 792 + 0.001, pageSize: letter), 2048)
    XCTAssertEqual(PDFTileScheme.wholePageLongSide(forDensity: 40, pageSize: letter), 2048, "never above the largest: tiles do the rest")
    XCTAssertEqual(PDFTileScheme.wholePageLongSide(forDensity: 0, pageSize: letter), 1024)
    XCTAssertTrue(PDFTileScheme.needsTiles(pageSize: letter, density: 3.0), "tiles still begin where the LARGE raster ends, not the small one")
    XCTAssertFalse(PDFTileScheme.needsTiles(pageSize: letter, density: 2.8))
  }

  func testTheFitOfAnIPadProNeedsNoTilesAndTheNextLevelOfZoomDoes() {
    XCTAssertFalse(PDFTileScheme.needsTiles(pageSize: letter, density: 2.8), "0.65 of 834 over 612 is 0.886 a point, 1.77 a pixel; even 2.8 is within the whole raster's 15 %")
    XCTAssertFalse(PDFTileScheme.needsTiles(pageSize: letter, density: 1.77))
    XCTAssertTrue(PDFTileScheme.needsTiles(pageSize: letter, density: 3.0))
    XCTAssertTrue(PDFTileScheme.needsTiles(pageSize: letter, density: 16.8))
  }

  // MARK: One tile

  func testATilesGeometryAndItsGutter() {
    let tile = key(2, 1, 3)
    XCTAssertEqual(tile.density, 4)
    XCTAssertEqual(tile.span, 128)
    XCTAssertEqual(tile.core, Rect(x: 128, y: 384, width: 128, height: 128))
    // 4 pixels of gutter at 4 pixels a unit: one unit on every side, so 130 units = 520 pixels.
    XCTAssertEqual(tile.rasterRegion, Rect(x: 127, y: 383, width: 130, height: 130))
    XCTAssertEqual(tile.rasterRegion.width * tile.density, Double(PDFTileScheme.textureSize))
    XCTAssertEqual(PDFTileScheme.textureSize, 520)
    XCTAssertEqual(PDFTileScheme.tileBytes, 520 * 520 * 4 * 4 / 3)
  }

  func testATileAtThePageEdgeIsCutByIt() {
    XCTAssertEqual(key(2, 4, 0).clippedCore(pageSize: letter), Rect(x: 512, y: 0, width: 100, height: 128), "the page is 612 wide: 512 ... 640 is cut to 100")
    XCTAssertEqual(key(2, 4, 6).clippedCore(pageSize: letter), Rect(x: 512, y: 768, width: 100, height: 24))
    XCTAssertNil(key(2, 5, 0).clippedCore(pageSize: letter), "a tile wholly off the page does not exist")
    XCTAssertTrue(key(2, 0, 0).exists(pageSize: letter))
    XCTAssertFalse(key(2, 0, 7).exists(pageSize: letter), "(896 is past 792)")
  }

  func testParentsAndChildrenNest() {
    let tile = key(3, 5, 2)
    XCTAssertEqual(tile.parent, key(2, 2, 1))
    XCTAssertEqual(Set(key(2, 2, 1).children), [key(3, 4, 2), key(3, 5, 2), key(3, 4, 3), key(3, 5, 3)])
    XCTAssertNil(key(0, 0, 0).parent)
    XCTAssertTrue(key(5, 0, 0).children.isEmpty)
    for child in key(2, 2, 1).children {
      XCTAssertEqual(child.parent, key(2, 2, 1))
      let c = child.core, p = key(2, 2, 1).core
      XCTAssertTrue(c.minX >= p.minX && c.maxX <= p.maxX && c.minY >= p.minY && c.maxY <= p.maxY, "a child lies inside its parent")
    }
  }

  func testTheTilesAViewCoversAreTheOnesItOverlapsWithinThePage() {
    let tiles = PDFTileKey.tiles(level: 2, covering: Rect(x: 0, y: 0, width: 256, height: 256), pageSize: letter)
    XCTAssertEqual(tiles, [key(2, 0, 0), key(2, 1, 0), key(2, 0, 1), key(2, 1, 1)], "128-unit tiles: 2 x 2, row by row")
    XCTAssertEqual(PDFTileKey.tiles(level: 2, covering: Rect(x: 0, y: 0, width: 128, height: 128), pageSize: letter), [key(2, 0, 0)], "exactly one tile: its edge is not the next one's")
    XCTAssertEqual(PDFTileKey.tiles(level: 2, covering: Rect(x: -500, y: -500, width: 5000, height: 5000), pageSize: letter).count, 5 * 7, "ceil(612 / 128) x ceil(792 / 128)")
    XCTAssertTrue(PDFTileKey.tiles(level: 2, covering: Rect(x: 700, y: 0, width: 50, height: 50), pageSize: letter).isEmpty)
    XCTAssertEqual(PDFTileKey.tiles(level: 2, covering: Rect(x: 0, y: 0, width: 5000, height: 5000), pageSize: Vec2(300, 300)).count, 9, "a page smaller than a tile row: 3 x 3 of 128")
  }

  // MARK: The plan

  func testAtTheFitTheWholePageIsAllThatIsDrawn() {
    let p = plan(density: 1.77, visible: Rect(x: 0, y: 0, width: 612, height: 792))
    XCTAssertEqual(p, .wholePageOnly)
    XCTAssertNil(p.level)
  }

  func testZoomedInTheTilesOfThatLevelAreWantedNearestTheMiddleFirst() {
    let view = Rect(x: 200, y: 300, width: 250, height: 250)
    let p = plan(density: 4, visible: view)
    XCTAssertEqual(p.level, 2)
    XCTAssertEqual(Set(p.wanted), Set(PDFTileKey.tiles(level: 2, covering: view, pageSize: letter)))
    XCTAssertTrue(p.wanted.allSatisfy { $0.level == 2 })
    XCTAssertTrue(p.draw.isEmpty, "nothing is ready: the whole page shows")
    let middle = view.mid
    let distances = p.wanted.map { hypot($0.core.mid.x - middle.x, $0.core.mid.y - middle.y) }
    XCTAssertEqual(distances, distances.sorted(), "the middle of the screen is rasterised first")
    XCTAssertEqual(p.fallbacks, 0)
  }

  func testTilesThatAreReadyAreDrawnAndOnlyTheOthersAreWanted() {
    let view = Rect(x: 0, y: 0, width: 256, height: 256)
    let ready: Set<PDFTileKey> = [key(2, 0, 0), key(2, 1, 1)]
    let p = plan(density: 4, visible: view, ready: ready)
    XCTAssertEqual(Set(p.draw), ready)
    XCTAssertEqual(Set(p.wanted), [key(2, 1, 0), key(2, 0, 1)])
  }

  func testACoarserTileStandsInForAMissingOneUntilTheSharpOneLands() {
    let view = Rect(x: 0, y: 0, width: 256, height: 256)
    // Zoomed in from level 1: its one tile holds all four of level 2.
    let p = plan(density: 4, visible: view, ready: [key(1, 0, 0)])
    XCTAssertEqual(p.draw, [key(1, 0, 0)], "drawn once, though four tiles lean on it")
    XCTAssertEqual(p.wanted.count, 4)
    XCTAssertEqual(p.fallbacks, 4)
    // Two levels coarser works too.
    let q = plan(density: 9, visible: Rect(x: 0, y: 0, width: 100, height: 100), ready: [key(1, 0, 0)])
    XCTAssertEqual(q.level, 4)
    XCTAssertEqual(q.draw, [key(1, 0, 0)])
  }

  func testFinerTilesStandInWhenZoomingOutAndOnlyIfTheyCoverTheWholePlace() {
    let view = Rect(x: 0, y: 0, width: 100, height: 100)   // level 2: one tile, (0, 0)
    let children = key(2, 0, 0).children
    XCTAssertEqual(children.first?.level, 3)
    let covered = plan(density: 4, visible: view, ready: Set(children))
    XCTAssertEqual(Set(covered.draw), Set(children), "the four finer tiles show where the coarse one is not ready")
    XCTAssertEqual(covered.wanted, [key(2, 0, 0)])
    let partial = plan(density: 4, visible: view, ready: Set(children.dropLast()))
    XCTAssertTrue(partial.draw.isEmpty, "three of four is a hole: the whole page shows instead, never a half-picture")
    // Two levels finer: 16 tiles of level 4 under one of level 2.
    let grandchildren = children.flatMap { $0.children }
    let deep = plan(density: 4, visible: view, ready: Set(grandchildren))
    XCTAssertEqual(Set(deep.draw), Set(grandchildren))
  }

  func testTheDrawListIsCoarsestFirstSoAFinerTileCoversTheOneUnderIt() {
    let view = Rect(x: 0, y: 0, width: 256, height: 256)
    let p = plan(density: 4, visible: view, ready: [key(1, 0, 0), key(2, 1, 1)])
    XCTAssertEqual(p.draw, [key(1, 0, 0), key(2, 1, 1)])
    XCTAssertEqual(p.draw, p.draw.sorted())
  }

  func testNothingOutsideTheViewIsWantedOrDrawn() {
    let view = Rect(x: 300, y: 400, width: 10, height: 10)
    let p = plan(density: 8, visible: view, ready: [key(3, 0, 0)])
    XCTAssertTrue(p.wanted.allSatisfy { $0.core.intersects(view) })
    XCTAssertTrue(p.draw.isEmpty, "a ready tile somewhere else is not drawn")
    XCTAssertEqual(p.wanted.count, 1)
  }

  func testAFinerCoverOnlyNeedsTheChildrenThatAreOnThePage() {
    // Page 792 high: tile (2, 4, 6) covers y 768 ... 896, so only the two upper level-3 children (y 768 ... 832) are on the page ... and
    // of those only the ones at y < 792: (3, 8, 12) and (3, 9, 12).
    let view = Rect(x: 520, y: 770, width: 50, height: 20)
    let tile = key(2, 4, 6)
    let kids = tile.children.filter { $0.exists(pageSize: letter) }
    XCTAssertEqual(kids.count, 2)
    let p = plan(density: 4, visible: view, ready: Set(kids))
    XCTAssertEqual(Set(p.draw), Set(kids))
  }

  func testAPageSmallerThanTheScreenNeedsTheTilesOfItsWholeAreaOnly() {
    let small = Vec2(200, 200)
    let p = plan(density: 12, visible: Rect(x: -1000, y: -1000, width: 5000, height: 5000), page: small)
    XCTAssertEqual(p.level, 4)
    XCTAssertEqual(Set(p.wanted), Set(PDFTileKey.tiles(level: 4, covering: Rect(x: 0, y: 0, width: 200, height: 200), pageSize: small)))
    XCTAssertEqual(p.wanted.count, 7 * 7, "level 4 is 32 units a tile: ceil(200 / 32) = 7")
  }
}
