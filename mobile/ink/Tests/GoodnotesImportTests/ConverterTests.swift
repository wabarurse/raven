import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import XCTest
import GoodnotesDecoder
import GoodnotesFixtures
import InkCore
@testable import GoodnotesImport

func makeImage(width: Int, height: Int, orientation: Int? = nil) -> Data {
  let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
  context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
  context.fill(CGRect(x: 0, y: 0, width: width, height: height))
  let out = NSMutableData()
  let destination = CGImageDestinationCreateWithData(out as CFMutableData, (orientation == nil ? UTType.png : UTType.jpeg).identifier as CFString, 1, nil)!
  CGImageDestinationAddImage(destination, context.makeImage()!, orientation.map { [kCGImagePropertyOrientation: $0] as CFDictionary })
  CGImageDestinationFinalize(destination)
  return out as Data
}

final class StrokeConversionTests: XCTestCase {
  let geometry = PageGeometry(scale: 0.5, size: Vec2(561, 726))

  func convert(_ content: GNContent, _ converter: ContentConverter, geometry: PageGeometry? = nil) -> ConvertedPageContent {
    var out = ConvertedPageContent()
    converter.convert(content, geometry: geometry ?? self.geometry, mint: IdentityMint(), into: &out)
    return out
  }

  func testAStrokeKeepsItsChainAndScalesPositionAndRadiusTogether() {
    let s = GNStroke(color: GNColor(1, 1, 1), start: GNNode(x: 10, y: 20, r: 1), segments: [(GNNode(x: 14, y: 24, r: 2), GNNode(x: 20, y: 20, r: 3)), (GNNode(x: 26, y: 16, r: 4), GNNode(x: 30, y: 20, r: 1))])
    let out = convert(.stroke(s), StrokeConverter())
    XCTAssertEqual(out.strokes.count, 1)
    XCTAssertEqual(out.strokes[0].nodes, [StrokeNode(x: 5, y: 10, r: 0.5), StrokeNode(x: 7, y: 12, r: 1), StrokeNode(x: 10, y: 10, r: 1.5), StrokeNode(x: 13, y: 8, r: 2), StrokeNode(x: 15, y: 10, r: 0.5)])
    XCTAssertEqual(out.strokes[0].segmentCount, 2)
    XCTAssertEqual(out.strokes[0].segment(1).a, StrokeNode(x: 10, y: 10, r: 1.5), "segments share their end node as in ravenink's chain")
  }

  func testAStrokeWithNoSegmentsIsADot() {
    let out = convert(.stroke(GNStroke(color: GNColor(1, 0, 0), start: GNNode(x: 4, y: 4, r: 2), segments: [])), StrokeConverter())
    XCTAssertTrue(out.strokes[0].isDot)
    XCTAssertEqual(out.strokes[0].nodes, [StrokeNode(x: 2, y: 2, r: 1)])
  }

  func testColoursAreTheExactBytesTheFloatsRoundToAlphaKept() {
    let cases: [(GNColor, [UInt8])] = [
      (GNColor(0.948, 0.948, 0.948, 1), [242, 242, 242, 255]),
      (GNColor(0.4, 0.708, 0.953, 1), [102, 181, 243, 255]),
      (GNColor(1, 0.495, 0.599, 0.5), [255, 126, 153, 128]),
      (GNColor(0, 0, 0, 0), [0, 0, 0, 0]),
    ]
    for (color, want) in cases {
      let out = convert(.stroke(GNStroke(color: color, start: GNNode(x: 1, y: 1, r: 1), segments: [])), StrokeConverter())
      let c = out.strokes[0].color
      XCTAssertEqual([c.red, c.green, c.blue, c.alpha], want, "\(color)")
    }
  }

  func testAStraightLineIsAStrokeWhoseDiameterIsThePensWidth() {
    let line = GNLine(color: GNColor(0.4, 0.7, 0.9), from: GNPoint(0, 100), to: GNPoint(100, 100), width: 1.3)
    let out = convert(.line(line), LineConverter(), geometry: PageGeometry(scale: 1, size: Vec2(612, 792)))
    let s = out.strokes[0]
    XCTAssertEqual(s.nodes.first, StrokeNode(x: 0, y: 100, r: 0.65))
    XCTAssertEqual(s.nodes.last, StrokeNode(x: 100, y: 100, r: 0.65))
    XCTAssertTrue(s.nodes.allSatisfy { $0.y == 100 && $0.r == 0.65 })
    XCTAssertGreaterThan(s.segmentCount, 1, "cut into short pieces like ravenink's own lines")
  }

  func testStrokeIdsAreCountedFromOneAcrossConverters() {
    let mint = IdentityMint()
    var out = ConvertedPageContent()
    for _ in 0..<3 { StrokeConverter().convert(.stroke(GNStroke(color: GNColor(1, 1, 1), start: GNNode(x: 1, y: 1, r: 1), segments: [])), geometry: geometry, mint: mint, into: &out) }
    LineConverter().convert(.line(GNLine(color: GNColor(1, 1, 1), from: GNPoint(0, 0), to: GNPoint(1, 1), width: 1)), geometry: geometry, mint: mint, into: &out)
    XCTAssertEqual(out.strokes.map { $0.id.raw }, [1, 2, 3, 4])
    XCTAssertEqual(mint.strokesMade, 4)
  }
}

final class ImageConversionTests: XCTestCase {
  let geometry = PageGeometry(scale: 0.5, size: Vec2(561, 726))

  func testPlacementSizeTurnAndCropCarryOver() throws {
    let data = makeImage(width: 40, height: 20)
    let image = GNImage(data: data, center: GNPoint(200, 300), size: GNPoint(100, 50), angle: 0.5, crop: (0.1, 0.2, 0.9, 1))
    var out = ConvertedPageContent()
    ImageConverter().convert(.image(image), geometry: geometry, mint: IdentityMint(), into: &out)
    let item = try XCTUnwrap(out.images.first)
    XCTAssertEqual(item.center, Vec2(100, 150))
    XCTAssertEqual(item.width, 50)
    XCTAssertEqual(item.angle, 0.5)
    XCTAssertEqual(item.crop, CropRect(x0: 0.1, y0: 0.2, x1: 0.9, y1: 1))
    XCTAssertEqual(item.pixelWidth, 40)
    XCTAssertEqual(item.pixelHeight, 20)
    XCTAssertEqual(item.asset, AssetHash.id(of: data))
    XCTAssertEqual(out.assets[item.asset], data)
  }

  func testTheSamePictureTwiceIsOneAsset() {
    let data = makeImage(width: 8, height: 8)
    var out = ConvertedPageContent()
    let mint = IdentityMint()
    for x in [10.0, 50.0] { ImageConverter().convert(.image(GNImage(data: data, center: GNPoint(x, 10), size: GNPoint(20, 20))), geometry: geometry, mint: mint, into: &out) }
    XCTAssertEqual(out.images.count, 2)
    XCTAssertEqual(out.assets.count, 1)
    XCTAssertNotEqual(out.images[0].id, out.images[1].id)
  }

  func testAPhotoTurnedByItsExifOrientationIsMeasuredAsShown() throws {
    let rotated = makeImage(width: 60, height: 30, orientation: 6)
    var out = ConvertedPageContent()
    ImageConverter().convert(.image(GNImage(data: rotated, center: GNPoint(0, 0), size: GNPoint(30, 60))), geometry: geometry, mint: IdentityMint(), into: &out)
    let item = try XCTUnwrap(out.images.first)
    XCTAssertEqual(item.pixelWidth, 30)
    XCTAssertEqual(item.pixelHeight, 60)
  }

  func testAnUnreadablePictureIsSkippedWithANote() {
    var out = ConvertedPageContent()
    ImageConverter().convert(.image(GNImage(data: Data([1, 2, 3]), center: GNPoint(0, 0), size: GNPoint(10, 10))), geometry: geometry, mint: IdentityMint(), into: &out)
    XCTAssertTrue(out.images.isEmpty)
    XCTAssertEqual(out.notes.count, 1)
  }
}

final class NotebookConversionTests: XCTestCase {
  let white = GNColor(1, 1, 1)

  func document(_ pages: [GoodnotesFixture.Page], configure: (GoodnotesFixture) -> Void = { _ in }) throws -> GNDocument {
    let f = GoodnotesFixture()
    f.pages = pages
    configure(f)
    return try GoodnotesReader().read(try ZipArchive(data: f.data())).document
  }

  func testAPDFPageBecomesARavenPDFPageScaledSoInkAndPaperStayOne() throws {
    let items: [GoodnotesFixture.Item] = [.stroke(color: white, start: GNNode(x: 561, y: 726, r: 2.2), segments: [], z: 1)]
    let doc = try document([GoodnotesFixture.Page(id: GoodnotesFixture.pageID(1), order: "a", items: items)])
    let converted = try GoodnotesConverter().convert(doc)
    let page = converted.pages[0]
    XCTAssertEqual(page.size, Vec2(612, 792), "the PDF's own size in points")
    XCTAssertEqual(page.background.pdfPage?.index, 0)
    let pdf = try XCTUnwrap(doc.attachments.values.first).data
    XCTAssertEqual(page.background.pdfPage?.asset, AssetHash.id(of: pdf))
    XCTAssertEqual(converted.assets[AssetHash.id(of: pdf)], pdf)
    let stroke = try XCTUnwrap(converted.content[page.id]?.strokes.first)
    let scale = 612.0 / 1122.0
    XCTAssertEqual(Double(stroke.nodes[0].x), 561 * scale, accuracy: 1e-3)
    XCTAssertEqual(Double(stroke.nodes[0].y), 726 * scale, accuracy: 1e-3)
    XCTAssertEqual(Double(stroke.nodes[0].r), 2.2 * scale, accuracy: 1e-4)
    XCTAssertEqual(converted.pageReports[0].scale, scale, accuracy: 1e-9)
    XCTAssertTrue(converted.pageReports[0].notes.isEmpty)
  }

  func testKeepUnitsLeavesEveryNumberAsStored() throws {
    let doc = try document([GoodnotesFixture.Page(id: GoodnotesFixture.pageID(1), order: "a", items: [.stroke(color: white, start: GNNode(x: 100, y: 200, r: 1.5), segments: [], z: 1)])])
    var options = ConversionOptions()
    options.scaling = .keepUnits
    let converted = try GoodnotesConverter(options: options).convert(doc)
    XCTAssertEqual(converted.pages[0].size, Vec2(1122, 1452))
    XCTAssertEqual(converted.content[converted.pages[0].id]?.strokes[0].nodes, [StrokeNode(x: 100, y: 200, r: 1.5)])
  }

  func testPlainPaperKeepsItsColourAndIsScaledToLetterWidth() throws {
    let doc = try document([GoodnotesFixture.Page(id: GoodnotesFixture.pageID(1), order: "a", items: [], size: GNPoint(800, 600), attachment: nil)])
    let page = try GoodnotesConverter().convert(doc).pages[0]
    XCTAssertEqual(page.size.x, 612, accuracy: 1e-9)
    XCTAssertEqual(page.size.y, 459, accuracy: 1e-9)
    XCTAssertNil(page.background.pdfPage)
    XCTAssertEqual(page.paper.fill, RGBA(0.10000000149011612, 0.20000000298023224, 0.30000001192092896, 1))
  }

  func testAPaperWhoseProportionDiffersIsReported() throws {
    let doc = try document([GoodnotesFixture.Page(id: GoodnotesFixture.pageID(1), order: "a", items: [], size: GNPoint(1122, 1200))])
    let report = try GoodnotesConverter().convert(doc).pageReports[0]
    XCTAssertTrue(report.notes.contains { $0.contains("proportion differs") }, "\(report.notes)")
  }

  func testPagesKeepTheirOrderAndStrokesKeepTheirZOrder() throws {
    let a = GoodnotesFixture.Page(id: GoodnotesFixture.pageID(2), order: "b", items: [])
    let items: [GoodnotesFixture.Item] = (0..<6).map { .stroke(color: white, start: GNNode(x: Float(10 * (6 - $0)), y: 1, r: 1), segments: [], z: 6 - $0) }
    let b = GoodnotesFixture.Page(id: GoodnotesFixture.pageID(1), order: "a", items: items)
    let converted = try GoodnotesConverter().convert(try document([a, b]))
    XCTAssertEqual(converted.pages.count, 2)
    let strokes = try XCTUnwrap(converted.content[converted.pages[0].id]?.strokes)
    let scale = Float(612.0 / 1122.0)
    XCTAssertEqual(strokes.map { $0.nodes[0].x }, [10, 20, 30, 40, 50, 60].map { Float($0) * scale }, "bottom first: x grows with z")
    XCTAssertEqual(strokes.map { $0.id.raw }, [1, 2, 3, 4, 5, 6])
    XCTAssertNil(converted.content[converted.pages[1].id], "an empty page has no content")
  }

  func testAnImageOnAPageIsConvertedWithThePage() throws {
    var doc = try document([GoodnotesFixture.Page(id: GoodnotesFixture.pageID(1), order: "a", items: [])])
    doc.pages[0].items.append(GNItem(z: 1, content: .image(GNImage(data: makeImage(width: 10, height: 5), center: GNPoint(561, 726), size: GNPoint(200, 100)))))
    let converted = try GoodnotesConverter().convert(doc)
    let image = try XCTUnwrap(converted.content[converted.pages[0].id]?.images.first)
    XCTAssertEqual(image.width, 200 * 612.0 / 1122.0, accuracy: 1e-9)
    XCTAssertEqual(converted.pageReports[0].images, 1)
    XCTAssertNotNil(converted.assets[image.asset])
  }
}
