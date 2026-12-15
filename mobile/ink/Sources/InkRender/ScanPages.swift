import Foundation
import CoreGraphics
import ImageIO
import InkCore

/// A scan as an image to the stored form: opaque, the longer side capped at `ScanLimits.maxSide`, JPEG at 0.85.
public enum ScanImageEncoder {
  public static func encode(_ image: CGImage, quality: Double = ScanLimits.jpegQuality, maxSide: Double = ScanLimits.maxSide) throws -> ScannedPage {
    let w = Double(image.width), h = Double(image.height)
    guard w >= 1, h >= 1 else { throw ScanError("This scan is empty.") }
    let ratio = min(1, maxSide / max(w, h))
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
    CGImageDestinationAddImage(destination, drawn, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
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

/// A picture as a PAGE (the new-page menu's "Image"): the picture is the page's background, not an object on it. It takes the PDF page road of scans: the
/// picture is shrunk to the scans' cap (2200 px on the long side, JPEG 0.85, opaque, its orientation applied) and made the one page of a small PDF (written by hand, so the same picture is always the same bytes) whose
/// page is as wide as a notebook page and as tall as the picture's proportion asks; the PDF is imported like any other (kept once by its hash in the
/// notebook's assets, synced as an asset, drawn by tile, ink over it, nothing on it to select, move, crop or erase). All of it runs off the main thread.
public enum ImagePagePDF {
  /// The page's size in points: as wide as a notebook page, as tall as the picture's proportion asks, the height within 100...3200 (a taller or flatter
  /// picture keeps its proportion at another width rather than being stretched or cut).
  public static func pageSize(aspect: Double) -> CGSize {
    let width = PageSize.standard.x
    let a = aspect.isFinite && aspect > 0 ? aspect : PageSize.standard.x / PageSize.standard.y
    let height = width / a
    if height > 3200 { return CGSize(width: (3200 * a).rounded(), height: 3200) }
    // (Wider than tall past 612 x 100: the height stays 100 and the page widens with the picture, so it is never squashed.)
    if height < 100 { return CGSize(width: (100 * a).rounded(), height: 100) }
    return CGSize(width: width, height: height.rounded())
  }

  /// The one-page PDF of the picture in `data` (JPEG, PNG, HEIC, whatever ImageIO reads). Throws a message the app shows when it is not a picture.
  public static func makePDF(imageData data: Data) throws -> Data {
    let options = [kCGImageSourceShouldCache: false] as CFDictionary
    guard let source = CGImageSourceCreateWithData(data as CFData, options) else { throw ScanError("This is not a picture.") }
    // Decoded straight to the cap (ImageIO never holds the full-size bitmap) with the photo's orientation applied.
    let thumbnail = [
      kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
      kCGImageSourceThumbnailMaxPixelSize: Int(ScanLimits.maxSide), kCGImageSourceShouldCacheImmediately: true,
    ] as CFDictionary
    guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbnail) else { throw ScanError("This picture could not be read.") }
    let page = try ScanImageEncoder.encode(image)
    return pdf(jpeg: page.jpeg, pixelWidth: page.width, pixelHeight: page.height, pageSize: pageSize(aspect: page.aspect))
  }

  /// The one-page PDF of an already encoded page picture (`ScanImageEncoder`), drawn over a page of exactly `pageSize` points: for a caller that composes the
  /// picture on a page-shaped canvas itself (the importer of ravenh's notebooks). The same bytes for the same picture and size.
  public static func makePDF(page: ScannedPage, pageSize: CGSize) -> Data {
    pdf(jpeg: page.jpeg, pixelWidth: page.width, pixelHeight: page.height, pageSize: pageSize)
  }

  /// The PDF written by hand: catalog, pages, one page that draws the JPEG over the whole page, the JPEG as it is (a DCT stream). Written by hand, and not by
  /// CoreGraphics, so that the bytes depend on the picture alone (CoreGraphics stamps a date and a random id): the same picture is the same file, so the notebook
  /// (assets are named by the hash of their bytes) keeps it once, however many pages it makes and whenever they are made.
  static func pdf(jpeg: Data, pixelWidth: Int, pixelHeight: Int, pageSize: CGSize) -> Data {
    var out = Data("%PDF-1.4\n".utf8)
    var offsets: [Int] = []
    func object(_ number: Int, _ body: String, stream: Data? = nil) {
      offsets.append(out.count)
      out.append(Data("\(number) 0 obj\n\(body)".utf8))
      if let stream {
        out.append(Data("\nstream\n".utf8)); out.append(stream); out.append(Data("\nendstream".utf8))
      }
      out.append(Data("\nendobj\n".utf8))
    }
    let w = Int(pageSize.width.rounded()), h = Int(pageSize.height.rounded())
    let content = Data("q \(w) 0 0 \(h) 0 0 cm /Im0 Do Q".utf8)
    object(1, "<< /Type /Catalog /Pages 2 0 R >>")
    object(2, "<< /Type /Pages /Kids [3 0 R] /Count 1 >>")
    object(3, "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 \(w) \(h)] /Resources << /XObject << /Im0 5 0 R >> >> /Contents 4 0 R >>")
    object(4, "<< /Length \(content.count) >>", stream: content)
    object(5, "<< /Type /XObject /Subtype /Image /Width \(pixelWidth) /Height \(pixelHeight) /ColorSpace /DeviceRGB /BitsPerComponent 8 /Filter /DCTDecode /Length \(jpeg.count) >>", stream: jpeg)
    let xref = out.count
    var table = "xref\n0 6\n0000000000 65535 f \n"
    for offset in offsets { table += String(format: "%010d 00000 n \n", offset) }
    table += "trailer\n<< /Size 6 /Root 1 0 R >>\nstartxref\n\(xref)\n%%EOF\n"
    out.append(Data(table.utf8))
    return out
  }
}
