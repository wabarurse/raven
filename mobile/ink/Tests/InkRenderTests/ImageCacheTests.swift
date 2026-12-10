import XCTest
import Metal
import InkCore
@testable import InkRender

/// The texture cache (tiers, upgrades, the memory budget, eviction) and the ImageIO side (decode sizes, orientation, import's cap).
final class ImageCacheTests: XCTestCase {
  private func makeCache(budget: Int, pixels: PatternPixelSource) throws -> ImageTextureCache {
    guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else { throw XCTSkip("no Metal device") }
    return ImageTextureCache(device: device, queue: queue, source: pixels, budget: budget, synchronous: true)
  }

  private func asset(_ n: UInt8) -> AssetID { AssetID(bytes: [UInt8](repeating: n, count: 32))! }

  // MARK: Tiers

  func testTiersFollowTheSizeOnTheGlassAndStopAtThePicturesOwnSize() {
    XCTAssertEqual(ImageTextureCache.tier(forPixels: 100), 512)
    XCTAssertEqual(ImageTextureCache.tier(forPixels: 600), 1024)
    XCTAssertEqual(ImageTextureCache.tier(forPixels: 2049), 4096)
    XCTAssertEqual(ImageTextureCache.tier(forPixels: 9000), 4096, "never above the largest")
    XCTAssertEqual(ImageTextureCache.ceilingTier(pixelWidth: 800, pixelHeight: 600), 1024, "an 800-pixel picture is worth at most 1024")
    XCTAssertEqual(ImageTextureCache.textureBytes(width: 4096, height: 3072), 4096 * 3072 * 4 * 4 / 3)
  }

  func testTheFirstRequestIsSmallAndALaterOneUpgradesWithoutEverGoingBack() throws {
    let pixels = PatternPixelSource()
    pixels.nativeSize = (4000, 3000)
    let cache = try makeCache(budget: 400 * 1024 * 1024, pixels: pixels)
    let a = asset(1)
    XCTAssertNotNil(cache.texture(for: a, wantTier: 4096, ceiling: 4096, frame: 1))
    XCTAssertEqual(cache.tier(of: a), 1024, "a first texture is at most 1024: quick, so the placeholder is short-lived")
    XCTAssertNotNil(cache.texture(for: a, wantTier: 4096, ceiling: 4096, frame: 2))
    XCTAssertEqual(cache.tier(of: a), 4096, "shown larger than its texture: the next decode makes the sharp one")
    XCTAssertEqual(pixels.requests.map { $0.maxSide }, [1024, 4096])
    _ = cache.texture(for: a, wantTier: 512, ceiling: 4096, frame: 3)
    XCTAssertEqual(cache.tier(of: a), 4096, "zoomed out: the sharp texture stays (its mips filter it)")
    XCTAssertEqual(pixels.requests.count, 2, "and nothing is decoded again")
  }

  func testAPictureIsNeverDecodedAboveItsOwnCeiling() throws {
    let pixels = PatternPixelSource()
    pixels.nativeSize = (700, 500)
    let cache = try makeCache(budget: 400 * 1024 * 1024, pixels: pixels)
    let a = asset(1)
    for frame in 1...4 { _ = cache.texture(for: a, wantTier: 4096, ceiling: ImageTextureCache.ceilingTier(pixelWidth: 700, pixelHeight: 500), frame: UInt64(frame)) }
    XCTAssertEqual(pixels.requests.map { $0.maxSide }, [1024], "700 pixels: one decode at 1024 (the picture's own size), then nothing")
    XCTAssertEqual(cache.tier(of: a), 1024)
  }

  func testTheTextureIsAtTheDecodedSizeWithAFullMipChain() throws {
    let pixels = PatternPixelSource()
    pixels.nativeSize = (640, 320)
    let cache = try makeCache(budget: 400 * 1024 * 1024, pixels: pixels)
    let texture = try XCTUnwrap(cache.texture(for: asset(1), wantTier: 1024, ceiling: 1024, frame: 1))
    XCTAssertEqual(texture.width, 640)
    XCTAssertEqual(texture.height, 320)
    XCTAssertEqual(texture.mipmapLevelCount, 10, "640 x 320 down to 1 x 1")
    XCTAssertEqual(texture.pixelFormat, .bgra8Unorm)
  }

  // MARK: The budget

  func testTheLeastRecentlyDrawnTexturesGoWhenTheBudgetIsPassedAndThoseOfTheFrameStay() throws {
    let pixels = PatternPixelSource()
    pixels.nativeSize = (1024, 768)
    let one = ImageTextureCache.textureBytes(width: 1024, height: 768)
    let cache = try makeCache(budget: one * 2 + one / 2, pixels: pixels)
    for (frame, n) in [(1, 1), (2, 2), (3, 3)] as [(Int, UInt8)] {
      _ = cache.texture(for: asset(n), wantTier: 1024, ceiling: 1024, frame: UInt64(frame))
      cache.endFrame(UInt64(frame))
    }
    XCTAssertEqual(cache.statistics.textures, 2, "three would not fit")
    XCTAssertFalse(cache.hasTexture(for: asset(1)), "the one drawn longest ago went")
    XCTAssertTrue(cache.hasTexture(for: asset(2)) && cache.hasTexture(for: asset(3)))
    XCTAssertEqual(cache.statistics.evictions, 1)
    XCTAssertLessThanOrEqual(cache.statistics.bytes, cache.budget)

    // Everything one frame draws is kept even if it is more than the budget: a frame never loses a picture it is drawing.
    for n in 1...3 { _ = cache.texture(for: asset(UInt8(n)), wantTier: 1024, ceiling: 1024, frame: 10) }
    cache.endFrame(10)
    XCTAssertEqual(cache.statistics.textures, 3)
    XCTAssertGreaterThan(cache.statistics.bytes, cache.budget)
    // The next frame draws only one: the others are the first to go.
    _ = cache.texture(for: asset(3), wantTier: 1024, ceiling: 1024, frame: 11)
    cache.endFrame(11)
    XCTAssertEqual(cache.statistics.textures, 2)
    XCTAssertTrue(cache.hasTexture(for: asset(3)))
  }

  func testAnUpgradeThatCouldNeverFitAsksForTheSharpestOneThatDoes() throws {
    let pixels = PatternPixelSource()
    pixels.nativeSize = (4096, 3072)
    let cache = try makeCache(budget: 30 * 1024 * 1024, pixels: pixels)   // a 4096 x 3072 texture is 67 MB
    let a = asset(1)
    for frame in 1...3 { _ = cache.texture(for: a, wantTier: 4096, ceiling: 4096, frame: UInt64(frame)) }
    XCTAssertEqual(cache.tier(of: a), 2048, "the 4096 texture (67 MB) cannot fit: the next tier down (17 MB) is what the picture gets")
    XCTAssertLessThan(cache.statistics.bytes, 30 * 1024 * 1024)
    XCTAssertFalse(pixels.requests.contains { $0.maxSide == 4096 }, "never even decoded")
  }

  /// Four large pictures in one frame, all shown large enough to want 4096 (a zoom over a page of photos): upgrades already under way count
  /// against the budget, so the textures that land fit it (before, each upgrade saw only the textures already there: 4 x 67 MB started).
  func testUpgradesUnderWayCountAgainstTheBudget() throws {
    guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else { throw XCTSkip("no Metal device") }
    let pixels = PatternPixelSource()
    pixels.nativeSize = (4096, 3072)
    let budget = 100 * 1024 * 1024
    let cache = ImageTextureCache(device: device, queue: queue, source: pixels, budget: budget, synchronous: false)
    let assets = (1...4).map { asset(UInt8($0)) }
    func settle() {
      let deadline = Date().addingTimeInterval(20)
      while cache.statistics.pending > 0 && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
    }
    for a in assets { _ = cache.texture(for: a, wantTier: 4096, ceiling: 4096, frame: 1) }
    cache.endFrame(1)
    settle()
    XCTAssertEqual(cache.statistics.textures, 4, "first textures at 1024")
    for a in assets { _ = cache.texture(for: a, wantTier: 4096, ceiling: 4096, frame: 2) }
    cache.endFrame(2)
    settle()
    for a in assets { _ = cache.texture(for: a, wantTier: 4096, ceiling: 4096, frame: 3) }
    cache.endFrame(3)
    settle()
    XCTAssertLessThanOrEqual(cache.statistics.bytes, budget, "what landed fits the budget: \(cache.statistics.bytes / 1_048_576) MB, tiers \(assets.map { cache.tier(of: $0) })")
    XCTAssertTrue(assets.contains { cache.tier(of: $0) >= 2048 }, "and something was still sharpened")
  }

  /// Twenty pictures stacked in one place, all drawn by every frame and all wanting their sharpest tier (the twenty-picture UI test zoomed
  /// in): what the rest of a frame will draw counts too, not only what it drew so far (before: 294 MB of textures on a 192 MB budget).
  func testWhatTheRestOfTheFrameDrawsCountsAgainstTheBudget() throws {
    guard let device = MTLCreateSystemDefaultDevice(), let queue = device.makeCommandQueue() else { throw XCTSkip("no Metal device") }
    let pixels = PatternPixelSource()
    pixels.nativeSize = (3000, 2000)
    let budget = ImageTextureCache.defaultBudget
    let cache = ImageTextureCache(device: device, queue: queue, source: pixels, budget: budget, synchronous: false)
    let assets = (1...20).map { asset(UInt8($0)) }
    for frame in 1...6 {
      for a in assets { _ = cache.texture(for: a, wantTier: 4096, ceiling: 4096, frame: UInt64(frame)) }
      cache.endFrame(UInt64(frame))
      let deadline = Date().addingTimeInterval(30)
      while cache.statistics.pending > 0 && Date() < deadline { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
    }
    XCTAssertEqual(cache.statistics.textures, 20)
    XCTAssertLessThanOrEqual(cache.statistics.bytes, budget, "\(cache.statistics.bytes / 1_048_576) MB, tiers \(assets.map { cache.tier(of: $0) })")
  }

  func testAFailedPictureIsMarkedAndNotAskedForAgain() throws {
    let pixels = PatternPixelSource()
    pixels.failing = [asset(1)]
    let cache = try makeCache(budget: 100 * 1024 * 1024, pixels: pixels)
    XCTAssertNil(cache.texture(for: asset(1), wantTier: 512, ceiling: 512, frame: 1))
    XCTAssertNil(cache.texture(for: asset(1), wantTier: 512, ceiling: 512, frame: 2))
    XCTAssertEqual(pixels.requests.count, 1)
    XCTAssertEqual(cache.statistics.failures, 1)
  }

  func testWarmingStartsTexturesForPagesNotYetInView() throws {
    let pixels = PatternPixelSource()
    let cache = try makeCache(budget: 100 * 1024 * 1024, pixels: pixels)
    XCTAssertTrue(cache.warm([(asset(1), 512), (asset(2), 512)], frame: 1))
    XCTAssertTrue(cache.hasTexture(for: asset(1)) && cache.hasTexture(for: asset(2)))
    XCTAssertFalse(cache.warm([(asset(1), 512)], frame: 2), "nothing new to start")
  }

  func testPurgeDropsEveryTextureAndTheyComeBackOnDemand() throws {
    let pixels = PatternPixelSource()
    let cache = try makeCache(budget: 100 * 1024 * 1024, pixels: pixels)
    _ = cache.texture(for: asset(1), wantTier: 512, ceiling: 512, frame: 1)
    cache.purge()
    XCTAssertEqual(cache.statistics.textures, 0)
    XCTAssertEqual(cache.statistics.bytes, 0)
    XCTAssertNotNil(cache.texture(for: asset(1), wantTier: 512, ceiling: 512, frame: 2))
  }

  // MARK: ImageIO

  func testDecodingDownsamplesToTheTierAndNeverScalesUp() throws {
    let file = TestImageFiles.make(width: 600, height: 300)
    let small = try ImageDecoder.decode(file, maxSide: 256)
    XCTAssertEqual(small.width, 256)
    XCTAssertEqual(small.height, 128)
    let whole = try ImageDecoder.decode(file, maxSide: 4096)
    XCTAssertEqual(whole.width, 600, "asked for more than it has: its own size")
    XCTAssertEqual(whole.height, 300)
    // Premultiplied BGRA, rows from the top: the top-left quadrant is red, the bottom-right yellow.
    func pixel(_ x: Int, _ y: Int) -> (r: UInt8, g: UInt8, b: UInt8) { let o = (y * whole.width + x) * 4; return (whole.bgra[o + 2], whole.bgra[o + 1], whole.bgra[o]) }
    XCTAssertEqual(Int(pixel(100, 50).r), 255, accuracy: 2)
    XCTAssertEqual(Int(pixel(100, 50).g), 0, accuracy: 2)
    XCTAssertEqual(Int(pixel(500, 250).r), 255, accuracy: 2)
    XCTAssertEqual(Int(pixel(500, 250).g), 255, accuracy: 2)
    XCTAssertEqual(Int(pixel(100, 250).b), 255, accuracy: 2)
  }

  func testAnExifOrientationTurnsTheShownSizeAndTheDecode() throws {
    let file = TestImageFiles.make(width: 400, height: 200, type: "public.jpeg", orientation: 6)
    let size = try XCTUnwrap(ImageDecoder.size(of: file))
    XCTAssertEqual(size.width, 200, "a photo stored sideways is shown upright: its sides swap")
    XCTAssertEqual(size.height, 400)
    let decoded = try ImageDecoder.decode(file, maxSide: 4096)
    XCTAssertEqual(decoded.width, 200)
    XCTAssertEqual(decoded.height, 400)
  }

  func testImportKeepsTheOriginalBytesUnderTheCapAndShrinksAboveIt() throws {
    let small = TestImageFiles.make(width: 300, height: 200, type: "public.jpeg")
    let kept = try ImageImporter.prepare(small)
    XCTAssertEqual(kept.data, small, "as it came")
    XCTAssertFalse(kept.downsampled)
    XCTAssertEqual(kept.pixelWidth, 300)

    let wide = TestImageFiles.make(width: 5000, height: 400)
    let cut = try ImageImporter.prepare(wide)
    XCTAssertTrue(cut.downsampled)
    XCTAssertEqual(cut.pixelWidth, ImageImporter.maximumSide)
    XCTAssertEqual(cut.pixelHeight, 328, accuracy: 1)
    XCTAssertNotEqual(cut.data, wide)
    XCTAssertEqual(ImageDecoder.size(of: cut.data)?.width, ImageImporter.maximumSide, "what is stored really is that size")
    let exactly = TestImageFiles.make(width: 4096, height: 100)
    XCTAssertFalse(try ImageImporter.prepare(exactly).downsampled, "4096 itself is kept")
  }

  func testImportOfSomethingThatIsNotAPictureFails() {
    XCTAssertThrowsError(try ImageImporter.prepare(Data("not an image".utf8)))
    XCTAssertThrowsError(try ImageDecoder.decode(Data(), maxSide: 100))
  }

  func testTheAssetSourceReadsTheNotebooksFilesThroughTheDecoder() throws {
    let assets = MemoryAssetStore()
    let id = try assets.put(TestImageFiles.make(width: 64, height: 32))
    let decoded = try AssetPixelSource(assets: assets).decode(id, maxSide: 1024)
    XCTAssertEqual(decoded.width, 64)
    XCTAssertThrowsError(try AssetPixelSource(assets: assets).decode(asset(9), maxSide: 1024))
  }
}
