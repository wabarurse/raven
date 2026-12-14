import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import XCTest
import GoodnotesDecoder
import InkCore
@testable import GoodnotesImport

/// "With all the strokes, images etc": a notebook whose pages use two pages of one PDF (portrait, then landscape) and hold a picture under ink, through the
/// converter, the writer and the app's own reader. The owner's file holds no picture, and Goodnotes' picture item is not decoded yet, so the document is a model.
final class PictureAndPDFTests: TempDirTestCase {
  /// A PDF of two pages: 612 x 792 with a light band, then 792 x 612 (landscape) with a dark one.
  static func twoPagePDF() -> Data {
    let data = NSMutableData()
    let consumer = CGDataConsumer(data: data as CFMutableData)!
    let context = CGContext(consumer: consumer, mediaBox: nil, nil)!
    for (w, h, grey) in [(612.0, 792.0, 0.85), (792.0, 612.0, 0.25)] {
      var box = CGRect(x: 0, y: 0, width: w, height: h)
      context.beginPDFPage([kCGPDFContextMediaBox as String: Data(bytes: &box, count: MemoryLayout<CGRect>.size)] as CFDictionary)
      context.setFillColor(CGColor(red: grey, green: grey, blue: grey, alpha: 1))
      context.fill(box)
      context.setFillColor(CGColor(red: 0.2, green: 0.5, blue: 0.9, alpha: 1))
      context.fill(CGRect(x: 0, y: h - 60, width: w, height: 60))
      context.endPDFPage()
    }
    context.closePDF()
    return data as Data
  }

  /// A 400 x 300 photo-like picture (a gradient), PNG.
  static func picture() -> Data {
    let context = CGContext(data: nil, width: 400, height: 300, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let gradient = CGGradient(colorSpace: CGColorSpaceCreateDeviceRGB(), colorComponents: [0.95, 0.45, 0.2, 1, 0.2, 0.3, 0.8, 1], locations: [0, 1], count: 2)!
    context.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: 400, y: 300), options: [])
    let out = NSMutableData()
    let destination = CGImageDestinationCreateWithData(out as CFMutableData, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(destination, context.makeImage()!, nil)
    CGImageDestinationFinalize(destination)
    return out as Data
  }

  static func document() -> GNDocument {
    let pdfID = UUID()
    let ink = GNColor(0.4, 0.708, 0.953, 1)
    let stroke = GNStroke(color: ink, start: GNNode(x: 200, y: 700, r: 1.5), segments: [(GNNode(x: 560, y: 560, r: 2.2), GNNode(x: 920, y: 700, r: 0.8))])
    let photo = GNImage(data: picture(), center: GNPoint(561, 700), size: GNPoint(600, 450), angle: 0.1, crop: (0.05, 0, 1, 0.9))
    let portrait = GNPage(id: UUID(), size: GNPoint(1122, 1452), background: .pdf(attachment: pdfID, pageIndex: 0), items: [
      GNItem(z: 0, content: .image(photo)), GNItem(z: 1, content: .stroke(stroke)),
    ])
    let landscape = GNPage(id: UUID(), size: GNPoint(1452, 1122), background: .pdf(attachment: pdfID, pageIndex: 1), items: [GNItem(z: 0, content: .stroke(stroke))])
    return GNDocument(title: "Picture and PDF", pages: [portrait, landscape], attachments: [pdfID: GNAttachment(id: pdfID, data: twoPagePDF())])
  }

  func testAPictureUnderInkAndTwoPagesOfOnePDFReachThePackage() throws {
    let doc = Self.document()
    let converted = try GoodnotesConverter().convert(doc)
    let package = try NotebookWriter.write(converted, to: temp.appendingPathComponent("PicPDF.inkbook"))
    let back = try NotebookStorage.readAll(at: package)
    XCTAssertEqual(back.pages.count, 2)
    XCTAssertEqual(back.pages[0].size, Vec2(612, 792))
    XCTAssertEqual(back.pages[1].size, Vec2(792, 612), "the landscape PDF page keeps its own size")
    XCTAssertEqual(back.pages.map { $0.background.pdfPage?.index }, [0, 1], "each page draws its own page of the PDF")
    XCTAssertEqual(Set(back.pages.compactMap { $0.background.pdfPage?.asset }).count, 1, "the PDF is stored once")
    XCTAssertEqual(converted.pageReports[1].scale, 792.0 / 1452.0, accuracy: 1e-9)
    let store = DirectoryAssetStore(notebook: package)
    let image = try XCTUnwrap(back.images[back.pages[0].id]?.first)
    XCTAssertEqual(try store.data(for: image.asset), doc.pages[0].items[0].content.imageData)
    XCTAssertEqual(image.pixelWidth, 400)
    XCTAssertEqual(image.pixelHeight, 300)
    XCTAssertEqual(image.angle, 0.1, accuracy: 1e-12)
    XCTAssertEqual(image.crop, CropRect(x0: 0.05, y0: 0, x1: 1, y1: 0.9))
    XCTAssertEqual(image.center.x, 561 * 612.0 / 1122.0, accuracy: 1e-9)
    XCTAssertEqual(back.strokes[back.pages[0].id]?.count, 1, "the ink over the picture")
    XCTAssertEqual(Double(try XCTUnwrap(back.strokes[back.pages[1].id]?.first).nodes[1].r), 2.2 * 792.0 / 1452.0, accuracy: 1e-5)
    XCTAssertNoThrow(try store.data(for: try XCTUnwrap(back.pages[1].background.pdfPage).asset))
  }
}

private extension GNContent {
  var imageData: Data? { if case .image(let i) = self { return i.data } else { return nil } }
}

final class InkUnderPictureTests: XCTestCase {
  func testAStrokeGoodnotesHadUnderAPictureIsReported() throws {
    var doc = PictureAndPDFTests.document()
    // Page 1: the picture is z 0 and the stroke z 1 (over it): nothing to say.
    XCTAssertTrue(try GoodnotesConverter().convert(doc).pageReports[0].notes.isEmpty)
    // Put the picture above the stroke: ravenink will draw the stroke on top.
    doc.pages[0].items[0].z = 5
    doc.pages[0].items.sort { $0.z < $1.z }
    let notes = try GoodnotesConverter().convert(doc).pageReports[0].notes
    XCTAssertTrue(notes.contains { $0.contains("1 stroke was under a picture") }, "\(notes)")
  }
}
