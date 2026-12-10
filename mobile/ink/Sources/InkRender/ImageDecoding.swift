import Foundation
import CoreGraphics
import ImageIO
import InkCore

/// A picture decoded for the GPU: premultiplied BGRA, sRGB, rows from the top, no padding.
public struct DecodedImage {
  public let width: Int
  public let height: Int
  public let bgra: [UInt8]

  public init(width: Int, height: Int, bgra: [UInt8]) {
    self.width = width
    self.height = height
    self.bgra = bgra
  }
}

/// Where the renderer gets the pixels of an image asset, at a size it asks for. Called on a decode queue, never on the main thread; a
/// source may be slow. The app's reads the notebook's files and decodes them with ImageIO; a test's makes pixels from a formula.
public protocol ImagePixelSource: AnyObject {
  /// The picture, its longer side at most `maxSide` pixels (smaller if the picture is: never scaled up).
  func decode(_ asset: AssetID, maxSide: Int) throws -> DecodedImage
}

public enum ImageDecodeFailure: Error, CustomStringConvertible {
  case unreadable
  case tooLarge

  public var description: String {
    switch self {
    case .unreadable: return "the picture could not be decoded"
    case .tooLarge: return "the picture is too large"
    }
  }
}

/// Decodes the files of an `AssetStore` with ImageIO: downsampled while decoding (a 12-megapixel photo is never held at full size to make a
/// 1024-pixel texture), the photo's orientation applied, converted to sRGB.
public final class AssetPixelSource: ImagePixelSource {
  private let assets: AssetStore

  public init(assets: AssetStore) { self.assets = assets }

  public func decode(_ asset: AssetID, maxSide: Int) throws -> DecodedImage {
    try ImageDecoder.decode(try assets.data(for: asset), maxSide: maxSide)
  }
}

public enum ImageDecoder {
  /// The size a picture is shown at (its orientation applied) without decoding its pixels.
  public static func size(of data: Data) -> (width: Int, height: Int)? {
    guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
          CGImageSourceGetCount(source) > 0,
          let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
          let w = properties[kCGImagePropertyPixelWidth] as? Int, let h = properties[kCGImagePropertyPixelHeight] as? Int, w > 0, h > 0 else { return nil }
    let orientation = (properties[kCGImagePropertyOrientation] as? Int) ?? 1
    // Orientations 5...8 are turned a quarter: the picture is shown with its sides swapped.
    return (5...8).contains(orientation) ? (h, w) : (w, h)
  }

  public static func decode(_ data: Data, maxSide: Int) throws -> DecodedImage {
    guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
          let shown = size(of: data) else { throw ImageDecodeFailure.unreadable }
    let side = max(1, min(maxSide, max(shown.width, shown.height)))
    let options: [CFString: Any] = [
      kCGImageSourceCreateThumbnailFromImageAlways: true,
      kCGImageSourceCreateThumbnailWithTransform: true,
      kCGImageSourceThumbnailMaxPixelSize: side,
      kCGImageSourceShouldCacheImmediately: true,
    ]
    guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { throw ImageDecodeFailure.unreadable }
    return try pixels(of: cg)
  }

  /// Draws a CGImage into premultiplied BGRA sRGB bytes.
  static func pixels(of cg: CGImage) throws -> DecodedImage {
    let width = cg.width, height = cg.height
    guard width > 0, height > 0, width <= 16384, height <= 16384 else { throw ImageDecodeFailure.tooLarge }
    var bytes = [UInt8](repeating: 0, count: width * height * 4)
    let space = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
    let info = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
    let drawn = bytes.withUnsafeMutableBytes { raw -> Bool in
      guard let context = CGContext(data: raw.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: space, bitmapInfo: info) else { return false }
      context.interpolationQuality = .high
      context.draw(cg, in: CGRect(x: 0, y: 0, width: width, height: height))
      return true
    }
    guard drawn else { throw ImageDecodeFailure.unreadable }
    return DecodedImage(width: width, height: height, bgra: bytes)
  }
}

/// What import makes of a picture before it is stored: the bytes to keep and the size it is shown at.
public struct ImportedImage {
  public let data: Data
  public let pixelWidth: Int
  public let pixelHeight: Int
  /// The picture was larger than `ImageImporter.maximumSide` and was re-encoded smaller (the original is not kept).
  public let downsampled: Bool
}

/// Import: a file from the photo picker or the pasteboard (HEIC, JPEG, PNG, TIFF, GIF...) becomes something the notebook keeps.
///
/// **A picture is kept as it came** (the original file's bytes, so nothing is lost to a second compression, a Live Photo's still stays a
/// still, and the same photo inserted twice is one file), **unless its longer side is over `maximumSide` pixels (4096)**: then it is
/// decoded once at 4096 and kept as that, JPEG at 0.9 (PNG when it has transparency). 4096 is what the renderer's largest texture is, so
/// nothing sharper could ever be shown; a 100-megapixel panorama would otherwise cost the notebook tens of megabytes and every later
/// decode a full-size pass. Runs off the main thread (a 12-megapixel HEIC takes about 60 ms on an A12X to measure, more to re-encode).
public enum ImageImporter {
  public static let maximumSide = 4096

  public static func prepare(_ data: Data) throws -> ImportedImage {
    guard let shown = ImageDecoder.size(of: data) else { throw ImageDecodeFailure.unreadable }
    guard max(shown.width, shown.height) > maximumSide else {
      return ImportedImage(data: data, pixelWidth: shown.width, pixelHeight: shown.height, downsampled: false)
    }
    guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { throw ImageDecodeFailure.unreadable }
    let options: [CFString: Any] = [
      kCGImageSourceCreateThumbnailFromImageAlways: true,
      kCGImageSourceCreateThumbnailWithTransform: true,
      kCGImageSourceThumbnailMaxPixelSize: maximumSide,
      kCGImageSourceShouldCacheImmediately: true,
    ]
    guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { throw ImageDecodeFailure.unreadable }
    let hasAlpha: Bool
    switch cg.alphaInfo {
    case .none, .noneSkipFirst, .noneSkipLast: hasAlpha = false
    default: hasAlpha = true
    }
    let out = NSMutableData()
    let type = (hasAlpha ? "public.png" : "public.jpeg") as CFString
    guard let destination = CGImageDestinationCreateWithData(out, type, 1, nil) else { throw ImageDecodeFailure.unreadable }
    CGImageDestinationAddImage(destination, cg, hasAlpha ? nil : [kCGImageDestinationLossyCompressionQuality: 0.9] as CFDictionary)
    guard CGImageDestinationFinalize(destination) else { throw ImageDecodeFailure.unreadable }
    return ImportedImage(data: out as Data, pixelWidth: cg.width, pixelHeight: cg.height, downsampled: true)
  }
}
