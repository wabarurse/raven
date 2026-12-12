import XCTest
import CoreGraphics
import InkCore
@testable import InkRender

/// Scanned pages as pages: the encoder's cap and the JPEG, the PDF built from scans (the page's size follows the scan's proportion), the import through the
/// PDF path as pages with one undo, and the page drawn by the PDF rasteriser in the scan's colours.
final class ScanPagesTests: XCTestCase {
  /// A flat-colour RGB image of `width` x `height`, `left` on the left half and `right` on the right.
  func image(_ width: Int, _ height: Int, left: (UInt8, UInt8, UInt8), right: (UInt8, UInt8, UInt8)) throws -> CGImage {
    let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
    context.setFillColor(CGColor(red: Double(left.0) / 255, green: Double(left.1) / 255, blue: Double(left.2) / 255, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: width / 2, height: height))
    context.setFillColor(CGColor(red: Double(right.0) / 255, green: Double(right.1) / 255, blue: Double(right.2) / 255, alpha: 1))
    context.fill(CGRect(x: width / 2, y: 0, width: width - width / 2, height: height))
    return try XCTUnwrap(context.makeImage())
  }

  func scan(_ width: Int, _ height: Int, left: (UInt8, UInt8, UInt8) = (230, 30, 30), right: (UInt8, UInt8, UInt8) = (30, 30, 230)) throws -> ScannedPage {
    try ScanImageEncoder.encode(try image(width, height, left: left, right: right))
  }

  func testTheEncoderCapsTheLongSideAndWritesAJPEG() throws {
    let big = try scan(3000, 4000)
    XCTAssertEqual(big.height, 2200)
    XCTAssertEqual(big.width, 1650)
    XCTAssertEqual(Array(big.jpeg.prefix(2)), [0xFF, 0xD8], "a JPEG")
    let small = try scan(800, 600)
    XCTAssertEqual(small.width, 800, "a small scan is not enlarged")
    XCTAssertEqual(small.height, 600)
    XCTAssertEqual(try scan(2200, 1000).width, 2200, "a scan exactly at the cap is kept")
  }

  func testThePDFHasOnePagePerScanSizedByItsProportion() throws {
    let pages = [try scan(850, 1100), try scan(1100, 850), try scan(600, 600)]
    let data = try ScanPDFBuilder.makePDF(pages)
    let imported = try PDFImporter.prepare(data)
    XCTAssertEqual(imported.pages.count, 3)
    XCTAssertEqual(imported.pages[0].size.x, 612, accuracy: 0.5, "a portrait scan is 612 wide")
    XCTAssertEqual(imported.pages[0].size.y, 612 * 1100 / 850, accuracy: 1)
    XCTAssertEqual(imported.pages[1].size.y, 612, accuracy: 0.5, "a landscape scan is 612 tall")
    XCTAssertEqual(imported.pages[1].size.x, 612 * 1100 / 850, accuracy: 1)
    XCTAssertEqual(imported.pages[2].size.x, imported.pages[2].size.y, accuracy: 0.5)
    XCTAssertThrowsError(try ScanPDFBuilder.makePDF([]))
  }

  func testTheJPEGGoesIntoThePDFWithoutBeingRecompressed() throws {
    let page = try scan(850, 1100)
    let data = try ScanPDFBuilder.makePDF([page])
    XCTAssertNotNil(data.range(of: Data("DCTDecode".utf8)), "the image is a DCT (JPEG) stream")
    XCTAssertLessThan(data.count, page.jpeg.count + 20_000, "about the JPEG's own size, not a decoded bitmap's")
  }

  func testScannedPagesImportAsPagesAfterTheCurrentOneWithOneUndo() throws {
    let document = Document(pageCount: 3, template: .gridDark)
    let assets = MemoryAssetStore()
    let store = StrokeStore()
    let commands = CommandStack(content: NotebookContent(strokes: store, images: ImageStore()))
    let prepared = try PDFImporter.prepare(try ScanPDFBuilder.makePDF([try scan(850, 1100), try scan(1100, 850)]))
    let asset = try assets.put(prepared.data)
    let before = document.pages.map { $0.id }
    let new = prepared.pages.enumerated().map { Page(size: $1.size, background: .pdf(PDFPageRef(asset: asset, index: $0))) }
    commands.perform(InsertPagesCommand(document: document, pages: new, at: 1))
    XCTAssertEqual(document.pages.count, 5)
    XCTAssertEqual(document.pages[0].id, before[0])
    XCTAssertTrue(document.pages[1].background.isPDF && document.pages[2].background.isPDF)
    XCTAssertEqual(document.pages[3].id, before[1], "the pages after the current one moved down")
    XCTAssertEqual(commands.undoCount, 1)
    commands.undo()
    XCTAssertEqual(document.pages.map { $0.id }, before, "one undo takes every scanned page out")
  }

  func testThePageIsDrawnInTheScansColours() throws {
    let page = try scan(850, 1100, left: (230, 30, 30), right: (30, 30, 230))
    let assets = MemoryAssetStore()
    let prepared = try PDFImporter.prepare(try ScanPDFBuilder.makePDF([page]))
    let asset = try assets.put(prepared.data)
    let ref = PDFPageRef(asset: asset, index: 0)
    let size = prepared.pages[0].size
    let raster = try CGPDFPageRasterizer(assets: assets).rasterize(
      PDFRasterJob(page: ref, pageSize: size, region: Rect(origin: .zero, size: size), pixelWidth: 306, pixelHeight: Int((306 * size.y / size.x).rounded())))
    func pixel(_ x: Int, _ y: Int) -> (Int, Int, Int) { let i = (y * raster.width + x) * 4; return (Int(raster.bgra[i + 2]), Int(raster.bgra[i + 1]), Int(raster.bgra[i])) }
    let left = pixel(60, raster.height / 2), right = pixel(raster.width - 60, raster.height / 2)
    XCTAssertGreaterThan(left.0, 190); XCTAssertLessThan(left.2, 90)
    XCTAssertGreaterThan(right.2, 190); XCTAssertLessThan(right.0, 90)
  }
}
