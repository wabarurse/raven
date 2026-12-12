import Foundation
import CoreGraphics
import ImageIO

/// Bytes of a rendered region to a PNG (what a screenshot shares and a copy puts on the pasteboard for other apps). Opaque: the
/// renderer clears to the paper's colour, so the alpha channel is skipped.
public enum PNGEncoder {
  /// The picture as a `CGImage` over the same bytes (no encoding: what a preview shows at once).
  public static func cgImage(_ image: NotebookRenderer.RenderedImage) -> CGImage? {
    guard let provider = CGDataProvider(data: Data(image.bytes) as CFData) else { return nil }
    return CGImage(
      width: image.width, height: image.height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: image.width * 4,
      space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
      bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue),
      provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
  }

  public static func encode(_ image: NotebookRenderer.RenderedImage) -> Data? {
    guard let cg = cgImage(image) else { return nil }
    let out = NSMutableData()
    guard let destination = CGImageDestinationCreateWithData(out, "public.png" as CFString, 1, nil) else { return nil }
    CGImageDestinationAddImage(destination, cg, nil)
    guard CGImageDestinationFinalize(destination) else { return nil }
    return out as Data
  }

  /// The size of a PNG from its header (tests): width and height as 4-byte big-endian numbers at offsets 16 and 20.
  public static func size(ofPNG data: Data) -> (width: Int, height: Int)? {
    guard data.count > 24, data.prefix(8) == Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) else { return nil }
    func u32(_ at: Int) -> Int { data[at..<(at + 4)].reduce(0) { $0 << 8 | Int($1) } }
    return (u32(16), u32(20))
  }
}
