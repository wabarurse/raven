import XCTest
import PDFKit
import CoreGraphics
import ImageIO
import InkCore
@testable import InkRender

/// "New page > Image": the picture is the page's background (a one-page PDF on the scans' road), not a picture object on a page.
final class ImagePageTests: XCTestCase {
  func png(_ width: Int, _ height: Int, left: (UInt8, UInt8, UInt8) = (230, 30, 30), right: (UInt8, UInt8, UInt8) = (30, 30, 230)) throws -> Data {
    let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
    context.setFillColor(CGColor(red: Double(left.0) / 255, green: Double(left.1) / 255, blue: Double(left.2) / 255, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: width / 2, height: height))
    context.setFillColor(CGColor(red: Double(right.0) / 255, green: Double(right.1) / 255, blue: Double(right.2) / 255, alpha: 1))
    context.fill(CGRect(x: width / 2, y: 0, width: width - width / 2, height: height))
    let out = NSMutableData()
    let destination = try XCTUnwrap(CGImageDestinationCreateWithData(out, "public.png" as CFString, 1, nil))
    CGImageDestinationAddImage(destination, try XCTUnwrap(context.makeImage()), nil)
    XCTAssertTrue(CGImageDestinationFinalize(destination))
    return out as Data
  }

  func testThePageIsAsWideAsANotebookPageAndAsTallAsThePicturesProportion() throws {
    let portrait = try PDFImporter.prepare(try ImagePagePDF.makePDF(imageData: try png(300, 400)))
    XCTAssertEqual(portrait.pages.count, 1)
    XCTAssertEqual(portrait.pages[0].size.x, 612, accuracy: 0.5)
    XCTAssertEqual(portrait.pages[0].size.y, 612 * 4 / 3, accuracy: 1)
    let landscape = try PDFImporter.prepare(try ImagePagePDF.makePDF(imageData: try png(400, 300)))
    XCTAssertEqual(landscape.pages[0].size.x, 612, accuracy: 0.5, "a landscape picture fits the width too")
    XCTAssertEqual(landscape.pages[0].size.y, 612 * 3 / 4, accuracy: 1)
  }

  func testAVeryTallOrFlatPictureKeepsItsProportionWithinTheCap() {
    let tall = ImagePagePDF.pageSize(aspect: 0.1)
    XCTAssertEqual(tall.height, 3200)
    XCTAssertEqual(tall.width / tall.height, 0.1, accuracy: 0.001)
    let flat = ImagePagePDF.pageSize(aspect: 20)
    XCTAssertEqual(flat.height, 100)
    XCTAssertEqual(flat.width / flat.height, 20, accuracy: 0.01, "a panorama keeps its proportion (it was squashed to 612 x 100)")
    XCTAssertEqual(ImagePagePDF.pageSize(aspect: .nan).width, 612)
  }

  func testABigPictureIsShrunkToTheScanCapAndStoredAsAJPEGInThePDF() throws {
    let data = try ImagePagePDF.makePDF(imageData: try png(4400, 3300))
    XCTAssertNotNil(data.range(of: Data("DCTDecode".utf8)), "a JPEG stream")
    XCTAssertLessThan(data.count, 2_000_000, "2200 px of JPEG, not the 4400 px bitmap (58 MB)")
    XCTAssertThrowsError(try ImagePagePDF.makePDF(imageData: Data("not a picture".utf8)))
  }

  func testTheSamePictureIsTheSameAssetAndTwoPagesShareOneFile() throws {
    let directory = FileManager.default.temporaryDirectory.appendingPathComponent("ink-imgpage-\(UUID().uuidString).inkbook")
    defer { try? FileManager.default.removeItem(at: directory) }
    let assets = DirectoryAssetStore(notebook: directory)
    let source = try png(600, 800)
    let first = try assets.put(try ImagePagePDF.makePDF(imageData: source))
    let second = try assets.put(try ImagePagePDF.makePDF(imageData: source))
    XCTAssertEqual(first, second, "content-named: the same picture is stored once")
    XCTAssertEqual(assets.statistics.files, 1)
    let other = try assets.put(try ImagePagePDF.makePDF(imageData: try png(600, 800, left: (10, 200, 10))))
    XCTAssertNotEqual(first, other)
    XCTAssertEqual(assets.statistics.files, 2)
  }

  func testTheImagePageHasABackgroundAndNoPictureObjectAndOneUndoTakesItOut() throws {
    let document = Document(pageCount: 3, template: .gridDark)
    let assets = MemoryAssetStore()
    let images = ImageStore()
    let commands = CommandStack(content: NotebookContent(strokes: StrokeStore(), images: images))
    let prepared = try PDFImporter.prepare(try ImagePagePDF.makePDF(imageData: try png(300, 400)))
    let asset = try assets.put(prepared.data)
    let before = document.pages.map { $0.id }
    let page = Page(size: prepared.pages[0].size, background: .pdf(PDFPageRef(asset: asset, index: 0)))
    commands.perform(InsertPagesCommand(document: document, pages: [page], at: 1))
    XCTAssertEqual(document.pages.count, 4)
    XCTAssertTrue(document.pages[1].background.isPDF, "the picture is the background")
    XCTAssertEqual(images.images(on: page.id).count, 0, "no picture object on the page: nothing to select, move or crop")
    commands.undo()
    XCTAssertEqual(document.pages.map { $0.id }, before, "one undo removes the page")
  }

  func testThePageIsDrawnInThePicturesColoursFillingThePage() throws {
    let assets = MemoryAssetStore()
    let prepared = try PDFImporter.prepare(try ImagePagePDF.makePDF(imageData: try png(800, 600)))
    let asset = try assets.put(prepared.data)
    let size = prepared.pages[0].size
    let raster = try CGPDFPageRasterizer(assets: assets).rasterize(
      PDFRasterJob(page: PDFPageRef(asset: asset, index: 0), pageSize: size, region: Rect(origin: .zero, size: size), pixelWidth: 306, pixelHeight: Int((306 * size.y / size.x).rounded())))
    func pixel(_ x: Int, _ y: Int) -> (Int, Int, Int) { let i = (y * raster.width + x) * 4; return (Int(raster.bgra[i + 2]), Int(raster.bgra[i + 1]), Int(raster.bgra[i])) }
    let corner = pixel(2, 2), left = pixel(40, raster.height / 2), right = pixel(raster.width - 40, raster.height / 2)
    XCTAssertGreaterThan(corner.0, 190, "the picture reaches the page's corner: no white margin")
    XCTAssertGreaterThan(left.0, 190); XCTAssertGreaterThan(right.2, 190)
  }

  /// The hand-written file is a PDF every reader opens the same way: CoreGraphics, PDFKit (its own parser), one page at the picture's size, and its
  /// xref points at every object.
  func testTheHandWrittenPDFOpensInCoreGraphicsAndPDFKitAndItsXrefIsRight() throws {
    let data = try ImagePagePDF.makePDF(imageData: try png(1200, 800))
    let cg = try XCTUnwrap(CGPDFDocument(CGDataProvider(data: data as CFData)!))
    XCTAssertEqual(cg.numberOfPages, 1)
    let box = try XCTUnwrap(cg.page(at: 1)).getBoxRect(.mediaBox)
    XCTAssertEqual(Double(box.width), 612, accuracy: 0.5)
    XCTAssertEqual(Double(box.height), 408, accuracy: 0.5)
    let kit = try XCTUnwrap(PDFDocument(data: data), "PDFKit opens it")
    XCTAssertEqual(kit.pageCount, 1)
    XCTAssertEqual(Double(try XCTUnwrap(kit.page(at: 0)).bounds(for: .mediaBox).width), 612, accuracy: 0.5)
    // Every xref entry names the byte where "<n> 0 obj" starts.
    let text = String(decoding: data, as: UTF8.self)
    let startxref = try XCTUnwrap(text.range(of: "startxref\n", options: .backwards))
    let xrefOffset = try XCTUnwrap(Int(text[startxref.upperBound...].prefix { $0.isNumber }))
    let bytes = [UInt8](data)
    XCTAssertEqual(String(decoding: bytes[xrefOffset..<xrefOffset + 4], as: UTF8.self), "xref")
    let lines = String(decoding: bytes[xrefOffset...], as: UTF8.self).split(separator: "\n")
    for (n, line) in lines[3..<8].enumerated() {
      let offset = try XCTUnwrap(Int(line.prefix(10)))
      let head = "\(n + 1) 0 obj"
      XCTAssertEqual(String(decoding: bytes[offset..<offset + head.utf8.count], as: UTF8.self), head, "xref entry \(n + 1)")
    }
  }

  /// A photo taken turned (EXIF orientation 6: the camera held upright, the pixels stored sideways) is a portrait page; a PNG with transparency is drawn
  /// over white, never black.
  func testAPhotosOrientationIsAppliedAndTransparencyBecomesWhite() throws {
    // 800 x 600 pixels stored with orientation 6 → shown 600 x 800 (portrait).
    let context = try XCTUnwrap(CGContext(data: nil, width: 800, height: 600, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
    context.setFillColor(CGColor(red: 0.9, green: 0.1, blue: 0.1, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: 800, height: 600))
    let jpeg = NSMutableData()
    let destination = try XCTUnwrap(CGImageDestinationCreateWithData(jpeg, "public.jpeg" as CFString, 1, nil))
    CGImageDestinationAddImage(destination, try XCTUnwrap(context.makeImage()), [kCGImagePropertyOrientation: 6] as CFDictionary)
    XCTAssertTrue(CGImageDestinationFinalize(destination))
    let turned = try XCTUnwrap(CGPDFDocument(CGDataProvider(data: try ImagePagePDF.makePDF(imageData: jpeg as Data) as CFData)!)?.page(at: 1)).getBoxRect(.mediaBox)
    XCTAssertGreaterThan(turned.height, turned.width, "portrait, as the photo is seen")

    let clear = try XCTUnwrap(CGContext(data: nil, width: 400, height: 300, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    clear.clear(CGRect(x: 0, y: 0, width: 400, height: 300))
    let png = NSMutableData()
    let d2 = try XCTUnwrap(CGImageDestinationCreateWithData(png, "public.png" as CFString, 1, nil))
    CGImageDestinationAddImage(d2, try XCTUnwrap(clear.makeImage()), nil)
    XCTAssertTrue(CGImageDestinationFinalize(d2))
    let assets = MemoryAssetStore()
    let prepared = try PDFImporter.prepare(try ImagePagePDF.makePDF(imageData: png as Data))
    let asset = try assets.put(prepared.data)
    let size = prepared.pages[0].size
    let raster = try CGPDFPageRasterizer(assets: assets).rasterize(
      PDFRasterJob(page: PDFPageRef(asset: asset, index: 0), pageSize: size, region: Rect(origin: .zero, size: size), pixelWidth: 100, pixelHeight: Int((100 * size.y / size.x).rounded())))
    let i = (raster.height / 2 * raster.width + 50) * 4
    XCTAssertGreaterThan(Int(raster.bgra[i]) + Int(raster.bgra[i + 1]) + Int(raster.bgra[i + 2]), 700, "transparent pixels are white")
  }
}
