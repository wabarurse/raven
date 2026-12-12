import Foundation
import CoreGraphics
import ImageIO
import InkCore

/// A scan as an image to the stored form: opaque, the longer side capped at `ScanLimits.maxSide`, JPEG at 0.85.
public enum ScanImageEncoder {
  public static func encode(_ image: CGImage) throws -> ScannedPage {
    let w = Double(image.width), h = Double(image.height)
    guard w >= 1, h >= 1 else { throw ScanError("This scan is empty.") }
    let ratio = min(1, ScanLimits.maxSide / max(w, h))
    let width = max(1, Int((w * ratio).rounded())), height = max(1, Int((h * ratio).rounded()))
    guard let context = CGContext(
      data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { throw ScanError("Could not prepare this scan.") }
    context.interpolationQuality = .high
    context.setFillColor(CGColor(gray: 1, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    guard let drawn = context.makeImage() else { throw ScanError("Could not prepare this scan.") }
    let out = NSMutableData()
    guard let destination = CGImageDestinationCreateWithData(out, "public.jpeg" as CFString, 1, nil) else { throw ScanError("Could not encode this scan.") }
    CGImageDestinationAddImage(destination, drawn, [kCGImageDestinationLossyCompressionQuality: ScanLimits.jpegQuality] as CFDictionary)
    guard CGImageDestinationFinalize(destination) else { throw ScanError("Could not encode this scan.") }
    return ScannedPage(jpeg: out as Data, width: width, height: height)
  }
}

/// Scanned pages as a PDF: one page per scan, the JPEG embedded as it is (CoreGraphics passes a JPEG's bytes through), the page's shorter side 612 points
/// and the other in the scan's proportion. A scanned page is imported as a PDF page (the notebook's PDF path: the file is kept once by its hash in the
/// notebook's assets, rasterised by tile at the zoom in view, ink and pictures over it, synced as any asset), so a scan needs no format of its own.
public enum ScanPDFBuilder {
  public static let shorterSide = 612.0

  /// The page's size in points for a scan of this proportion.
  public static func pageSize(aspect: Double) -> CGSize {
    let a = aspect.isFinite && aspect > 0.05 && aspect < 20 ? aspect : 612.0 / 792.0
    return a <= 1 ? CGSize(width: shorterSide, height: (shorterSide / a).rounded()) : CGSize(width: (shorterSide * a).rounded(), height: shorterSide)
  }

  public static func makePDF(_ pages: [ScannedPage]) throws -> Data {
    guard !pages.isEmpty else { throw ScanError("There is nothing to import.") }
    let data = NSMutableData()
    guard let consumer = CGDataConsumer(data: data as CFMutableData) else { throw ScanError("Could not prepare the pages.") }
    var first = CGRect(origin: .zero, size: pageSize(aspect: pages[0].aspect))
    guard let context = CGContext(consumer: consumer, mediaBox: &first, nil) else { throw ScanError("Could not prepare the pages.") }
    for page in pages {
      guard let provider = CGDataProvider(data: page.jpeg as CFData),
            let image = CGImage(jpegDataProviderSource: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent) else { throw ScanError("A scan could not be read.") }
      var box = CGRect(origin: .zero, size: pageSize(aspect: page.aspect))
      context.beginPDFPage([kCGPDFContextMediaBox as String: NSData(bytes: &box, length: MemoryLayout<CGRect>.size)] as CFDictionary)
      context.draw(image, in: box)
      context.endPDFPage()
    }
    context.closePDF()
    return data as Data
  }
}
