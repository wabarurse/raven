import Foundation
import CoreGraphics
import ImageIO
import InkCore
import InkRender

/// A ravenh PDF / image page keeps a raster of the page (a 150-dpi PNG): ravenh drew it aspect-fit and centred on a white Letter page. This composes the same
/// picture on a white page of the imported page's size (the Letter region where ravenh had it) and makes it the one page of a PDF, the road ravenink's own
/// image pages and scans take (a PDF asset, kept once by its hash, drawn by tile, ink over it). Same bytes for the same input.
public enum BackgroundComposer {
  public struct Composed: Equatable {
    public var pdf: Data
    public var pageSize: Vec2
  }

  /// `letterOrigin`: where the drawing's Letter page sits on the new page (page units). The raster's long side is capped like a scan's.
  public static func compose(png: Data, pageSize: Vec2, letterOrigin: Vec2) throws -> Composed {
    guard let source = CGImageSourceCreateWithData(png as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
          let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { throw DrawingDecodeError("a page background is not a picture") }
    let letter = ImportCalibration.pageSize
    // Pixels per page unit: the raster's own density, but never past the cap on the page's long side.
    let native = max(Double(image.width) / letter.x, Double(image.height) / letter.y)
    let perUnit = min(native, ScanLimits.maxSide / max(pageSize.x, pageSize.y))
    let width = max(Int((pageSize.x * perUnit).rounded()), 1), height = max(Int((pageSize.y * perUnit).rounded()), 1)
    guard let context = CGContext(
      data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { throw DrawingDecodeError("a page background could not be prepared") }
    context.setFillColor(CGColor(gray: 1, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    context.interpolationQuality = .high
    // Aspect-fit inside the Letter region, centred (UIImageView.scaleAspectFit).
    let fit = min(letter.x / Double(image.width), letter.y / Double(image.height))
    let w = Double(image.width) * fit, h = Double(image.height) * fit
    let x = letterOrigin.x + (letter.x - w) / 2, yTop = letterOrigin.y + (letter.y - h) / 2
    // CoreGraphics' y is up; the page's is down.
    let rect = CGRect(x: x * perUnit, y: (pageSize.y - yTop - h) * perUnit, width: w * perUnit, height: h * perUnit)
    context.draw(image, in: rect)
    guard let composed = context.makeImage() else { throw DrawingDecodeError("a page background could not be prepared") }
    let page = try ScanImageEncoder.encode(composed, quality: ImportCalibration.backgroundQuality)
    return Composed(pdf: ImagePagePDF.makePDF(page: page, pageSize: CGSize(width: pageSize.x, height: pageSize.y)), pageSize: pageSize)
  }
}
