import XCTest
import Metal
import InkCore
@testable import InkRender

/// The PDF texture cache: its memory budget and what is evicted first, what the frame being drawn keeps, the order rasters run in and
/// what is dropped from the queue, a failed raster, the purge.
final class PDFCacheTests: XCTestCase {
  let size = Vec2(612, 792)
  let page = PDFPageRef(asset: AssetID(bytes: [UInt8](repeating: 3, count: 32))!, index: 0)

  func makeCache(budget: Int, source: PDFPageRasterizer, synchronous: Bool) throws -> PDFTextureCache {
    guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else { throw XCTSkip("no Metal device") }
    return PDFTextureCache(device: device, queue: queue, source: source, budget: budget, synchronous: synchronous)
  }

  func tileJob(_ tile: PDFTileKey) -> PDFRasterJob {
    PDFRasterJob(page: page, pageSize: size, region: tile.rasterRegion, pixelWidth: PDFTileScheme.textureSize, pixelHeight: PDFTileScheme.textureSize)
  }

  func wholeJob() -> PDFRasterJob {
    let p = PDFTileScheme.wholePagePixels(pageSize: size)
    return PDFRasterJob(page: page, pageSize: size, region: Rect(origin: .zero, size: size), pixelWidth: p.width, pixelHeight: p.height)
  }

  func key(_ level: Int, _ x: Int, _ y: Int = 0) -> PDFTileKey { PDFTileKey(level: level, x: x, y: y) }

  // MARK: Memory

  func testATextureIsCountedWithItsMipChainAndTheBudgetHoldsFewerThanAHundredTiles() throws {
    let cache = try makeCache(budget: PDFTextureCache.defaultBudget, source: FormulaPDFRasterizer(), synchronous: true)
    cache.beginFrame()
    cache.want(tileJob(key(2, 0)), tile: key(2, 0), priority: 1)
    cache.want(wholeJob(), tile: nil, priority: 0)
    cache.endFrame(1)
    XCTAssertEqual(cache.statistics.textures, 2)
    XCTAssertEqual(cache.statistics.tiles, 1)
    let pixels = PDFTileScheme.wholePagePixels(pageSize: size)
    XCTAssertEqual(cache.statistics.bytes, PDFTileScheme.tileBytes + PDFTileScheme.textureBytes(width: pixels.width, height: pixels.height))
    XCTAssertEqual(PDFTextureCache.defaultBudget / PDFTileScheme.tileBytes, 116, "160 MB is 116 tiles of 1.44 MB: a view at the greatest zoom of an iPad Pro 11 draws 88 (level 5 with the overscan)")
  }

  func testWhatTheFrameDrewStaysAndTheRestGoesDownToTheBudget() throws {
    let budget = PDFTileScheme.tileBytes * 4 + 1000
    let cache = try makeCache(budget: budget, source: FormulaPDFRasterizer(), synchronous: true)
    let tiles = (0..<10).map { key(3, $0) }
    cache.beginFrame()
    for (rank, tile) in tiles.enumerated() { cache.want(tileJob(tile), tile: tile, priority: Double(rank)) }
    cache.endFrame(1)
    XCTAssertEqual(cache.statistics.textures, 4, "ten were made and none drawn: the budget keeps four")
    XCTAssertLessThanOrEqual(cache.statistics.bytes, budget)
    XCTAssertEqual(cache.statistics.evictions, 6)

    // Frame 2 draws six of what is there... only four are: ask again, draw all ten, in one frame: nothing the frame draws is evicted.
    cache.beginFrame()
    for (rank, tile) in tiles.enumerated() { cache.want(tileJob(tile), tile: tile, priority: Double(rank)) }
    for tile in tiles { XCTAssertNotNil(cache.texture(PDFTextureKey(page: page, tile: tile), frame: 2), "\(tile) is drawn by frame 2") }
    cache.endFrame(2)
    XCTAssertEqual(cache.statistics.textures, 10, "a frame never loses a texture it is drawing, even over the budget")
    XCTAssertGreaterThan(cache.statistics.bytes, budget)

    // Frame 3 draws nothing: the cache is back within the budget.
    cache.beginFrame()
    cache.endFrame(3)
    XCTAssertLessThanOrEqual(cache.statistics.bytes, budget)
  }

  /// Room is made BEFORE a landed raster goes in: the cache never holds more than its budget at any moment (`peakBytes`), where evicting only at
  /// a frame's end let rasters landing between two frames pile up (201 MB on an iPhone against 160).
  func testALandingRasterEvictsTheLeastRecentlyDrawnFirstAndTheCacheNeverPassesItsBudget() throws {
    let budget = PDFTileScheme.tileBytes * 4 + 1000
    let cache = try makeCache(budget: budget, source: FormulaPDFRasterizer(), synchronous: true)
    let old = (0..<4).map { key(3, $0) }
    cache.beginFrame()
    for (rank, tile) in old.enumerated() { cache.want(tileJob(tile), tile: tile, priority: Double(rank)) }
    for tile in old { _ = cache.texture(PDFTextureKey(page: page, tile: tile), frame: 1) }
    cache.endFrame(1)
    XCTAssertEqual(cache.statistics.textures, 4)

    // Frame 2 draws two of them and wants a fifth, which lands in the middle of the frame: one of the two it did not draw goes to make room.
    let fifth = key(3, 4)
    cache.beginFrame()
    _ = cache.texture(PDFTextureKey(page: page, tile: old[0]), frame: 2)
    _ = cache.texture(PDFTextureKey(page: page, tile: old[1]), frame: 2)
    cache.want(tileJob(fifth), tile: fifth, priority: 0)
    XCTAssertTrue(cache.hasTexture(PDFTextureKey(page: page, tile: fifth)))
    XCTAssertTrue(cache.hasTexture(PDFTextureKey(page: page, tile: old[0])) && cache.hasTexture(PDFTextureKey(page: page, tile: old[1])), "what the frame drew stays")
    XCTAssertEqual(cache.statistics.textures, 4, "one of the two not drawn went before the fifth came in")
    XCTAssertLessThanOrEqual(cache.statistics.peakBytes, budget, "the cache never passed its budget, not even for an instant")
    cache.endFrame(2)
    XCTAssertLessThanOrEqual(cache.statistics.bytes, budget)
  }

  func testARasterNobodyAskedForIsDroppedWhenItDoesNotFitAndAWantedOneIsKept() throws {
    let budget = PDFTileScheme.tileBytes * 2 + 1000
    let cache = try makeCache(budget: budget, source: FormulaPDFRasterizer(), synchronous: true)
    cache.beginFrame()
    for x in 0..<2 { cache.want(tileJob(key(3, x)), tile: key(3, x), priority: Double(x)) }
    for x in 0..<2 { _ = cache.texture(PDFTextureKey(page: page, tile: key(3, x)), frame: 1) }
    cache.endFrame(1)
    // Between frames something the last frame did not ask for lands with no room: it is dropped, nothing the frame drew is.
    cache.want(tileJob(key(3, 9)), tile: key(3, 9), priority: 0)
    XCTAssertFalse(cache.hasTexture(PDFTextureKey(page: page, tile: key(3, 9))))
    XCTAssertEqual(cache.statistics.textures, 2)
    XCTAssertLessThanOrEqual(cache.statistics.peakBytes, budget)
    // The visible set itself may be over the budget: a tile the frame asked for is kept, whatever else is.
    cache.beginFrame()
    for x in 0..<3 { cache.want(tileJob(key(4, x)), tile: key(4, x), priority: Double(x)) }
    XCTAssertEqual((0..<3).filter { cache.hasTexture(PDFTextureKey(page: page, tile: key(4, $0))) }.count, 3, "all three wanted tiles are kept")
    cache.endFrame(2)
  }

  func testALargerWholePageRasterReplacesASmallerOneAndASmallerIsNeverAskedForOverALarger() throws {
    let formula = FormulaPDFRasterizer()
    let cache = try makeCache(budget: PDFTextureCache.defaultBudget, source: formula, synchronous: true)
    func job(_ side: Int) -> PDFRasterJob {
      let p = PDFTileScheme.wholePagePixels(pageSize: size, longSide: side)
      return PDFRasterJob(page: page, pageSize: size, region: Rect(origin: .zero, size: size), pixelWidth: p.width, pixelHeight: p.height)
    }
    cache.beginFrame()
    cache.want(job(1024), tile: nil, priority: 0)
    _ = cache.texture(.whole(page), frame: 1)
    cache.endFrame(1)
    XCTAssertEqual(cache.statistics.bytes, PDFTileScheme.textureBytes(width: 792, height: 1024))
    cache.beginFrame()
    cache.want(job(2048), tile: nil, priority: 0)
    _ = cache.texture(.whole(page), frame: 2)
    cache.endFrame(2)
    XCTAssertEqual(cache.statistics.textures, 1, "replaced, not added")
    XCTAssertEqual(cache.statistics.bytes, PDFTileScheme.textureBytes(width: 1583, height: 2048), "the larger one's bytes only")
    XCTAssertEqual(formula.requests.count, 2)
    cache.beginFrame()
    cache.want(job(1024), tile: nil, priority: 0)
    cache.endFrame(3)
    XCTAssertEqual(formula.requests.count, 2, "nothing smaller is made over a larger")
  }

  func testOfTexturesDrawnEquallyLongAgoFinerTilesGoFirstAndWholePagesLast() throws {
    let tile = PDFTileScheme.tileBytes
    let whole = PDFTileScheme.textureBytes(width: PDFTileScheme.wholePagePixels(pageSize: size).width, height: PDFTileScheme.wholePagePixels(pageSize: size).height)
    // Room for the whole page and two tiles.
    let cache = try makeCache(budget: whole + tile * 2 + 1000, source: FormulaPDFRasterizer(), synchronous: true)
    cache.beginFrame()
    cache.want(wholeJob(), tile: nil, priority: 0)
    for tile in [key(1, 0), key(3, 0), key(5, 0), key(2, 0)] { cache.want(tileJob(tile), tile: tile, priority: 1) }
    // Drawn by frame 1 all alike.
    for tile in [key(1, 0), key(3, 0), key(5, 0), key(2, 0)] { _ = cache.texture(PDFTextureKey(page: page, tile: tile), frame: 1) }
    _ = cache.texture(.whole(page), frame: 1)
    cache.endFrame(1)
    XCTAssertEqual(cache.statistics.textures, 5, "frame 1 drew all five: kept")
    cache.beginFrame()
    cache.endFrame(2)
    let kept = cache.residentKeys
    XCTAssertTrue(kept.contains(.whole(page)), "the whole page is the last to go")
    XCTAssertTrue(kept.contains(PDFTextureKey(page: page, tile: key(1, 0))), "the coarsest tile is next to last")
    XCTAssertTrue(kept.contains(PDFTextureKey(page: page, tile: key(2, 0))))
    XCTAssertFalse(kept.contains(PDFTextureKey(page: page, tile: key(5, 0))), "the finest went first")
    XCTAssertFalse(kept.contains(PDFTextureKey(page: page, tile: key(3, 0))))
    XCTAssertEqual(kept.count, 3)
  }

  func testAMemoryWarningDropsEverythingTheLastFrameDidNotDraw() throws {
    let cache = try makeCache(budget: PDFTextureCache.defaultBudget, source: FormulaPDFRasterizer(), synchronous: true)
    let other = PDFPageRef(asset: page.asset, index: 1)
    cache.beginFrame()
    cache.want(wholeJob(), tile: nil, priority: 0)
    cache.want(tileJob(key(2, 0)), tile: key(2, 0), priority: 1)
    cache.want(PDFRasterJob(page: other, pageSize: size, region: Rect(origin: .zero, size: size), pixelWidth: 100, pixelHeight: 130), tile: nil, priority: 2)
    _ = cache.texture(.whole(page), frame: 5)
    _ = cache.texture(PDFTextureKey(page: page, tile: key(2, 0)), frame: 5)
    cache.endFrame(5)
    XCTAssertEqual(cache.statistics.textures, 3)
    cache.purge()
    XCTAssertEqual(cache.residentKeys, [.whole(page), PDFTextureKey(page: page, tile: key(2, 0))],
                   "what is on the glass stays (dropping it only had it rastered again at once); the other page's whole raster goes")
  }

  func testANotebookLeavingTheScreenDropsEveryTextureTheOnesOnTheGlassToo() throws {
    let cache = try makeCache(budget: PDFTextureCache.defaultBudget, source: FormulaPDFRasterizer(), synchronous: true)
    cache.beginFrame()
    cache.want(wholeJob(), tile: nil, priority: 0)
    cache.want(tileJob(key(2, 0)), tile: key(2, 0), priority: 1)
    _ = cache.texture(.whole(page), frame: 5)
    cache.endFrame(5)
    XCTAssertEqual(cache.statistics.textures, 2)
    cache.removeAll()
    XCTAssertEqual(cache.statistics.textures, 0)
    XCTAssertEqual(cache.statistics.bytes, 0, "a tab switched away from keeps none of its PDF rasters (SwiftUI may hold its screen until the next switch)")
  }

  // MARK: Scheduling

  func testRastersRunInPriorityOrderAndWhatTheFrameNoLongerWantsIsDropped() throws {
    let formula = FormulaPDFRasterizer()
    let gate = DispatchSemaphore(value: 0)
    formula.gate = gate
    defer { for _ in 0..<50 { gate.signal() } }
    let cache = try makeCache(budget: PDFTextureCache.defaultBudget, source: formula, synchronous: false)
    let tiles = (0..<5).map { key(3, $0) }
    let priorities: [Double] = [3, 1, 2, 0, 4]

    cache.beginFrame()
    for (tile, priority) in zip(tiles, priorities) { cache.want(tileJob(tile), tile: tile, priority: priority) }
    XCTAssertTrue(formula.requests.isEmpty, "inside a frame nothing starts until the frame has said everything it wants")
    cache.endFrame(1)
    XCTAssertTrue(spin { formula.requests.count == 2 })
    XCTAssertEqual(Set(formula.requests.map { $0.region.minX }), Set([tiles[3], tiles[1]].map { $0.rasterRegion.minX }), "the two most urgent run first, two at a time")
    XCTAssertEqual(cache.statistics.pending, 2)
    XCTAssertEqual(cache.statistics.waiting, 3)

    // The next frame wants only one of the three waiting: the other two are dropped.
    cache.beginFrame()
    cache.want(tileJob(tiles[2]), tile: tiles[2], priority: 0)
    cache.endFrame(2)
    XCTAssertEqual(cache.statistics.waiting, 1)
    for _ in 0..<50 { gate.signal() }
    XCTAssertTrue(spin { cache.statistics.pending == 0 && cache.statistics.waiting == 0 })
    XCTAssertEqual(formula.requests.count, 3, "five were asked for, three were made")
    XCTAssertTrue(cache.hasTexture(PDFTextureKey(page: page, tile: tiles[2])))
    XCTAssertFalse(cache.hasTexture(PDFTextureKey(page: page, tile: tiles[0])))
    XCTAssertFalse(cache.hasTexture(PDFTextureKey(page: page, tile: tiles[4])))
  }

  func testAtMostTwoRastersRunAtOnce() throws {
    let formula = FormulaPDFRasterizer()
    let gate = DispatchSemaphore(value: 0)
    formula.gate = gate
    defer { for _ in 0..<50 { gate.signal() } }
    let cache = try makeCache(budget: PDFTextureCache.defaultBudget, source: formula, synchronous: false)
    for x in 0..<8 { cache.want(tileJob(key(3, x)), tile: key(3, x), priority: Double(x)) }
    XCTAssertTrue(spin { formula.requests.count >= 2 })
    Thread.sleep(forTimeInterval: 0.1)
    XCTAssertEqual(formula.requests.count, 2, "the limit holds while both are busy")
    XCTAssertEqual(PDFTextureCache.maximumConcurrentRasters, 2)
  }

  func testAFailedRasterIsCountedAndNeverAskedForAgain() throws {
    let formula = FormulaPDFRasterizer()
    formula.fails = { $0.pixelWidth == PDFTileScheme.textureSize }
    let cache = try makeCache(budget: PDFTextureCache.defaultBudget, source: formula, synchronous: true)
    let tile = key(2, 0)
    for _ in 0..<3 { cache.want(tileJob(tile), tile: tile, priority: 0) }
    XCTAssertEqual(formula.requests.count, 1)
    XCTAssertEqual(cache.statistics.failures, 1)
    XCTAssertTrue(cache.isFailed(PDFTextureKey(page: page, tile: tile)))
    XCTAssertFalse(cache.hasTexture(PDFTextureKey(page: page, tile: tile)))
    cache.want(wholeJob(), tile: nil, priority: 0)
    XCTAssertTrue(cache.hasTexture(.whole(page)), "one failure does not stop the others")
  }

  func testATextureThatArrivesWakesAFrame() throws {
    let formula = FormulaPDFRasterizer()
    let cache = try makeCache(budget: PDFTextureCache.defaultBudget, source: formula, synchronous: false)
    var woken = 0
    cache.onReady = { woken += 1 }
    cache.want(wholeJob(), tile: nil, priority: 0)
    XCTAssertTrue(spin { woken >= 1 })
    XCTAssertTrue(cache.hasTexture(.whole(page)))
  }

  // MARK: Neighbours only into free room

  func testANeighboursWholePageIsAskedForOnlyIfItFitsSoAViewNearTheBudgetComesToRest() throws {
    // Two Letter pages; the budget holds one whole page and a little: the page in view uses it, the neighbour does not fit.
    // (Rendered at 1 pixel a unit: the glass wants the small whole-page raster, 1024 pixels on its longer side.)
    let small = PDFTileScheme.wholePagePixels(pageSize: size, longSide: 1024)
    let whole = PDFTileScheme.textureBytes(width: small.width, height: small.height)
    let rasterizer = FormulaPDFRasterizer()
    let scene = try PDFScene(sizes: [size, size], rasterizer: rasterizer, synchronous: true, budget: whole + PDFTileScheme.tileBytes)
    let resources = scene.resources
    resources.pages = scene.pages
    resources.beginFrame()
    _ = try scene.render(Rect(x: 0, y: 0, width: 100, height: 100), ppu: 1)
    resources.endFrame()
    XCTAssertTrue(scene.cache.hasTexture(.whole(scene.pages[0].background.pdfPage!)))
    XCTAssertFalse(scene.cache.hasRoom(forBytes: whole))
    // At rest the idle loop asks for the neighbours again and again until nothing is asked: it must stop at once, not raster and evict forever.
    let before = rasterizer.requests.count
    for _ in 0..<5 {
      XCTAssertFalse(resources.prepare([scene.pages[1].id]), "nothing is asked for that does not fit")
      resources.beginFrame()
      _ = try scene.render(Rect(x: 0, y: 0, width: 100, height: 100), ppu: 1)
      resources.endFrame()
    }
    XCTAssertEqual(rasterizer.requests.count, before, "no raster made only to be evicted")
    XCTAssertEqual(scene.cache.statistics.evictions, 0)

    // With room, the neighbour is asked for (and kept).
    let roomy = try PDFScene(sizes: [size, size], rasterizer: FormulaPDFRasterizer(), synchronous: true)
    roomy.resources.pages = roomy.pages
    XCTAssertTrue(roomy.resources.prepare([roomy.pages[1].id]))
    XCTAssertTrue(roomy.cache.hasTexture(.whole(roomy.pages[1].background.pdfPage!)))
  }

  func testANeighboursWholePageTakesTheRoomOfAPageLeftBehindAndStaysWhileItIsANeighbour() throws {
    // Room for two whole pages: page 3 was drawn earlier and left behind; the view is on page 1, page 2 is its neighbour (a fling going down).
    // (Rendered at 1 pixel a unit: the glass wants the small whole-page raster, 1024 pixels on its longer side.)
    let small = PDFTileScheme.wholePagePixels(pageSize: size, longSide: 1024)
    let whole = PDFTileScheme.textureBytes(width: small.width, height: small.height)
    let rasterizer = FormulaPDFRasterizer()
    let scene = try PDFScene(sizes: [size, size, size], rasterizer: rasterizer, synchronous: true, budget: 2 * whole + 1000)
    let resources = scene.resources
    resources.pages = scene.pages
    let ref = { (i: Int) in PDFTextureKey.whole(scene.pages[i].background.pdfPage!) }
    func frame(drawing index: Int, neighbours: [Int]) throws {
      resources.beginFrame()
      // The middle of the page: the renderer's overscan around the region reaches no other page.
      _ = try scene.render(Rect(x: 250, y: 350, width: 100, height: 100), ppu: 1, page: index)
      resources.prepare(neighbours.map { scene.pages[$0].id })
      resources.endFrame()
    }
    try frame(drawing: 2, neighbours: [])
    try frame(drawing: 0, neighbours: [])
    XCTAssertEqual(scene.cache.residentKeys, [ref(0), ref(2)])
    try frame(drawing: 0, neighbours: [1])
    XCTAssertEqual(scene.cache.residentKeys, [ref(0), ref(1)], "the neighbour was made in the room of the page left behind (before, the cache was 'full' and it stayed white)")
    let rasters = rasterizer.requests.count
    for _ in 0..<5 { try frame(drawing: 0, neighbours: [1]) }
    XCTAssertEqual(scene.cache.residentKeys, [ref(0), ref(1)], "kept while it is a neighbour")
    XCTAssertEqual(rasterizer.requests.count, rasters, "and never made again")
  }

  func testAPinnedNeighbourOutlastsTilesTheViewNoLongerDraws() throws {
    let whole = PDFTileScheme.textureBytes(width: PDFTileScheme.wholePagePixels(pageSize: size).width, height: PDFTileScheme.wholePagePixels(pageSize: size).height)
    let scene = try PDFScene(sizes: [size, size], rasterizer: FormulaPDFRasterizer(), synchronous: true, budget: 2 * whole + 4 * PDFTileScheme.tileBytes)
    let resources = scene.resources
    resources.pages = scene.pages
    // Zoomed in on page 1 (level 3 tiles), with page 2's whole raster as a neighbour.
    resources.beginFrame()
    _ = try scene.render(Rect(x: 0, y: 0, width: 120, height: 120), ppu: 8, page: 0)
    resources.prepare([scene.pages[1].id])
    resources.endFrame()
    let neighbour = PDFTextureKey.whole(scene.pages[1].background.pdfPage!)
    XCTAssertTrue(scene.cache.hasTexture(neighbour))
    // Elsewhere on page 1: new tiles push the budget; the old tiles go, the neighbour stays.
    for step in 1...3 {
      resources.beginFrame()
      _ = try scene.render(Rect(x: Double(step) * 130, y: Double(step) * 130, width: 120, height: 120), ppu: 8, page: 0)
      resources.prepare([scene.pages[1].id])
      resources.endFrame()
      XCTAssertTrue(scene.cache.hasTexture(neighbour), "step \(step): the neighbour's whole page is pinned")
    }
  }
}
