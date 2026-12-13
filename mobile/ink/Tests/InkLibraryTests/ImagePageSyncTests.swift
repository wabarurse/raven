import XCTest
import CoreGraphics
import ImageIO
import InkCore
import InkRender
@testable import InkLibrary

/// An image page's picture is an asset of the notebook like a PDF's: named by its hash, listed for the sync once however many pages show it.
final class ImagePageSyncTests: XCTestCase {
  func testAnImagePagesAssetIsAContentNamedFileTheSyncListsOnce() throws {
    let root = temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let library = try NotebookLibrary(root: root)
    let record = try library.create(title: "Pictures", template: .gridDark)
    let package = library.packageURL(record.id)
    let context = try XCTUnwrap(CGContext(data: nil, width: 300, height: 400, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
    context.setFillColor(CGColor(red: 0.2, green: 0.5, blue: 0.8, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: 300, height: 400))
    let png = NSMutableData()
    let destination = try XCTUnwrap(CGImageDestinationCreateWithData(png, "public.png" as CFString, 1, nil))
    CGImageDestinationAddImage(destination, try XCTUnwrap(context.makeImage()), nil)
    XCTAssertTrue(CGImageDestinationFinalize(destination))

    let assets = DirectoryAssetStore(notebook: package)
    let a = try assets.put(try ImagePagePDF.makePDF(imageData: png as Data))
    let b = try assets.put(try ImagePagePDF.makePDF(imageData: png as Data))
    XCTAssertEqual(a, b)
    let listed = PackageFiles.scan(package).filter { if case .asset = $0.kind { return true } else { return false } }
    XCTAssertEqual(listed.map { $0.name }, ["assets/" + a.hex], "one file, named by its hash, for the sync")
  }
}
