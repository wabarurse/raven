#if canImport(UIKit)
import UIKit
import ImageIO
import UniformTypeIdentifiers
import InkCore

/// "Share" on a selected picture: the system share sheet with the picture itself, no preview in between. A picture that shows all of its pixels
/// is shared as the file it was imported as (the original bytes, with the extension of what they are); one that is cropped is shared as the
/// cropped picture (the original pixels of the crop window, as a PNG: nothing of the notebook, no ink, no paper). The work is the share item's,
/// on the system's thread, so the sheet opens at once with a small placeholder; the main thread decodes nothing at the tap but a thumbnail.
final class PictureShareItem: UIActivityItemProvider, @unchecked Sendable {
  private let crop: CropRect
  private let data: () -> Data?

  /// `data`: the original bytes of the picture (read when an activity asks, off the main thread).
  init(crop: CropRect, placeholder: UIImage, data: @escaping () -> Data?) {
    self.crop = crop
    self.data = data
    super.init(placeholderItem: placeholder)
  }

  override var item: Any {
    guard let bytes = data() else { return placeholderItem as Any }
    if let file = Self.file(for: bytes, crop: crop) { return file }
    return placeholderItem as Any
  }

  /// The file to share: the original bytes when nothing is cropped away, else the cropped pixels as a PNG.
  static func file(for bytes: Data, crop: CropRect) -> URL? {
    let name = "ravenink-picture-\(UUID().uuidString)"
    if crop.isFull {
      let type = (CGImageSourceCreateWithData(bytes as CFData, nil).flatMap { CGImageSourceGetType($0) } as String?).flatMap { UTType($0) }
      let url = FileManager.default.temporaryDirectory.appendingPathComponent(name).appendingPathExtension(type?.preferredFilenameExtension ?? "img")
      return (try? bytes.write(to: url, options: .atomic)) == nil ? nil : url
    }
    guard let png = croppedPNG(of: bytes, crop: crop) else { return nil }
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(name).appendingPathExtension("png")
    return (try? png.write(to: url, options: .atomic)) == nil ? nil : url
  }

  /// The pixels of `crop` (fractions of the picture as it is shown, its orientation applied) as PNG bytes.
  static func croppedPNG(of bytes: Data, crop: CropRect) -> Data? {
    guard let source = CGImageSourceCreateWithData(bytes as CFData, nil),
          let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
          let w = properties[kCGImagePropertyPixelWidth] as? Int, let h = properties[kCGImagePropertyPixelHeight] as? Int else { return nil }
    // The thumbnail call with the transform applies the orientation; asked for the longest side it is the whole picture.
    let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                    kCGImageSourceThumbnailMaxPixelSize: max(w, h), kCGImageSourceShouldCacheImmediately: true]
    guard let whole = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
    let rect = CGRect(x: CGFloat(whole.width) * crop.x0, y: CGFloat(whole.height) * crop.y0,
                      width: CGFloat(whole.width) * crop.width, height: CGFloat(whole.height) * crop.height).integral
    guard let piece = whole.cropping(to: rect.intersection(CGRect(x: 0, y: 0, width: whole.width, height: whole.height))) else { return nil }
    let out = NSMutableData()
    guard let destination = CGImageDestinationCreateWithData(out, UTType.png.identifier as CFString, 1, nil) else { return nil }
    CGImageDestinationAddImage(destination, piece, nil)
    return CGImageDestinationFinalize(destination) ? out as Data : nil
  }

  /// A small picture of the picture for the sheet's preview (the placeholder).
  static func thumbnail(of bytes: Data, crop: CropRect) -> UIImage {
    guard let source = CGImageSourceCreateWithData(bytes as CFData, nil) else { return UIImage() }
    let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageIfAbsent: true, kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: 320]
    guard let whole = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return UIImage() }
    let rect = CGRect(x: CGFloat(whole.width) * crop.x0, y: CGFloat(whole.height) * crop.y0, width: CGFloat(whole.width) * crop.width, height: CGFloat(whole.height) * crop.height).integral
    return UIImage(cgImage: whole.cropping(to: rect) ?? whole)
  }
}
#endif
