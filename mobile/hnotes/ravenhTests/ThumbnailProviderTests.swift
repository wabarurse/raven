import UIKit
import XCTest
@testable import ravenh

/// The home grid's covers: `ThumbnailProvider` decodes a stored preview once
/// per (version, size), downsampled, off the main thread; a rewritten page 1
/// (new ?v=) reloads and evicts the stale version; a missing preview is nil
/// (the card keeps its template placeholder).
@MainActor
final class ThumbnailProviderTests: XCTestCase {
  private func writePng(width: Int, height: Int, color: UIColor) throws -> URL {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent("thumb-\(UUID().uuidString).png")
    addTeardownBlock { try? FileManager.default.removeItem(at: url) }
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    let image = UIGraphicsImageRenderer(size: CGSize(width: width, height: height), format: format).image { ctx in
      color.setFill()
      ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
    }
    try XCTUnwrap(image.pngData()).write(to: url)
    return url
  }

  func testDecodesDownsampledOnceAndServesTheCache() async throws {
    let provider = ThumbnailProvider()
    let file = try writePng(width: 850, height: 1100, color: .red)
    let url = file.absoluteString + "?v=1"

    XCTAssertNil(provider.cached(url, maxPixel: 200), "nothing cached before the first load")
    let loaded = await provider.thumbnail(url, maxPixel: 200)
    let cg = try XCTUnwrap(loaded?.cgImage)
    XCTAssertEqual(max(cg.width, cg.height), 200, "decoded straight to the target size")
    XCTAssertEqual(provider.decodeCount, 1)

    // A second ask (a card scrolled back into view) is a synchronous hit.
    XCTAssertNotNil(provider.cached(url, maxPixel: 200))
    _ = await provider.thumbnail(url, maxPixel: 200)
    XCTAssertEqual(provider.decodeCount, 1, "a cache hit never decodes again")
  }

  func testConcurrentRequestsShareOneDecode() async throws {
    let provider = ThumbnailProvider()
    let url = try writePng(width: 400, height: 520, color: .blue).absoluteString + "?v=a"
    async let a = provider.thumbnail(url, maxPixel: 120)
    async let b = provider.thumbnail(url, maxPixel: 120)
    let (first, second) = await (a, b)
    XCTAssertNotNil(first)
    XCTAssertNotNil(second)
    XCTAssertEqual(provider.decodeCount, 1, "in-flight decodes are deduplicated")
  }

  func testNewVersionReloadsAndEvictsTheStaleOne() async throws {
    let provider = ThumbnailProvider()
    let file = try writePng(width: 300, height: 400, color: .green)
    let v1 = file.absoluteString + "?v=2026-01-01", v2 = file.absoluteString + "?v=2026-01-02"
    _ = await provider.thumbnail(v1, maxPixel: 100)
    XCTAssertNotNil(provider.cached(v1, maxPixel: 100))
    _ = await provider.thumbnail(v2, maxPixel: 100)
    XCTAssertEqual(provider.decodeCount, 2, "page 1 re-rendered → a fresh decode")
    XCTAssertNotNil(provider.cached(v2, maxPixel: 100))
    XCTAssertNil(provider.cached(v1, maxPixel: 100), "the stale version is dropped")
  }

  func testMissingPreviewIsNil() async {
    let provider = ThumbnailProvider()
    let none = await provider.thumbnail(nil, maxPixel: 100)
    XCTAssertNil(none)
    let gone = FileManager.default.temporaryDirectory.appendingPathComponent("no-such-\(UUID().uuidString).png").absoluteString + "?v=1"
    let missing = await provider.thumbnail(gone, maxPixel: 100)
    XCTAssertNil(missing)
    XCTAssertNil(provider.cached(gone, maxPixel: 100))
  }
}
