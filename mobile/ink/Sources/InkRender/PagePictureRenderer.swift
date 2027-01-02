import Foundation
import CoreGraphics
import ImageIO
import InkCore

/// What the server takes as a page picture (docs/mcp.md: a PNG, at most 3 MB and 2000 px a side, about 1200 px wide) and how a page is fitted to it.
public enum PictureLimits {
  /// The width a page is drawn at: handwriting stays readable to a reader that looks at the whole page.
  public static let targetWidth = 1200
  /// The server refuses a side above this.
  public static let maxSide = 2000
  /// The server refuses a body above 3 MiB; this leaves room under it.
  public static let maxBytes = 2_900_000
  /// A page that still does not fit is drawn narrower, in these steps, before the picture is given up.
  public static let fallbackWidths = [1000, 840, 700, 580, 480]

  /// The width in pixels for a page of `size` units at a wanted `width`: no side passes `maxSide` (a very tall page, an imported infinite canvas, is drawn narrower).
  public static func pixelWidth(pageSize size: Vec2, wanted width: Int = targetWidth) -> Int {
    guard size.x > 0, size.y > 0 else { return width }
    let byHeight = Int((Double(maxSide) * size.x / size.y).rounded(.down))
    return max(min(width, byHeight), 8)
  }
}

/// One page as it goes to the server.
public struct PagePicture {
  public let png: Data
  public let width: Int
  public let height: Int
  /// Encoded as 8-bit gray: the page has no colour in it (black, white and grey ink on white or dark paper), so nothing is lost.
  public let isGray: Bool
}

/// The pixels of a rendered page as a PNG: 8-bit gray when every pixel is grey (a third of the bytes, the same picture), else colour. Ink colours carry
/// meaning (a red correction, a highlighter), so a page with any colour in it is never flattened to grey or to a few colours.
public enum PictureEncoder {
  public static func isGray(_ image: NotebookRenderer.RenderedImage) -> Bool {
    image.bytes.withUnsafeBufferPointer { p in
      var i = 0
      let n = p.count - 3
      while i < n {
        if p[i] != p[i + 1] || p[i] != p[i + 2] { return false }
        i += 4
      }
      return true
    }
  }

  public static func encode(_ image: NotebookRenderer.RenderedImage) -> PagePicture? {
    let gray = isGray(image)
    let cg: CGImage?
    if gray {
      var plane = [UInt8](repeating: 0, count: image.width * image.height)
      image.bytes.withUnsafeBufferPointer { p in for i in 0..<plane.count { plane[i] = p[i * 4] } }
      cg = CGDataProvider(data: Data(plane) as CFData).flatMap {
        CGImage(
          width: image.width, height: image.height, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: image.width,
          space: CGColorSpace(name: CGColorSpace.genericGrayGamma2_2) ?? CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
          provider: $0, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
      }
    } else {
      cg = PNGEncoder.cgImage(image)
    }
    guard let cg else { return nil }
    let out = NSMutableData()
    guard let destination = CGImageDestinationCreateWithData(out, "public.png" as CFString, 1, nil) else { return nil }
    CGImageDestinationAddImage(destination, cg, nil)
    guard CGImageDestinationFinalize(destination) else { return nil }
    return PagePicture(png: out as Data, width: image.width, height: image.height, isGray: gray)
  }
}

/// Draws a page of a saved notebook the way the owner sees it (the engine's own renderer: paper, PDF, pictures, ink, opaque) at about 1200 px wide for the
/// server's page pictures. Never more than 2000 px a side and 3 MB: a page whose PNG is too big (a photographic scan) is drawn again a step narrower.
/// One page at a time (the preview renderer holds a lock), off the main thread: the caller is a background queue.
public final class PagePictureRenderer {
  private let renderer: PagePreviewRenderer

  public init(renderer: PagePreviewRenderer) { self.renderer = renderer }

  /// nil: the notebook or the page cannot be read, or no size gets the page under the limit.
  public func picture(notebook url: URL, pageID: PageID) -> PagePicture? {
    guard let opened = renderer.openPage(notebook: url, pageID: pageID) else { return nil }
    var tried = Set<Int>()
    for width in [PictureLimits.targetWidth] + PictureLimits.fallbackWidths {
      let pixels = PictureLimits.pixelWidth(pageSize: opened.page.size, wanted: width)
      guard tried.insert(pixels).inserted else { continue }   // a tall page is already as narrow as its height asks: the same picture again is no help
      guard let image = renderer.previewImage(page: opened.page, storage: opened.storage, assets: opened.assets, width: pixels),
            let picture = PictureEncoder.encode(image) else { return nil }
      if picture.png.count <= PictureLimits.maxBytes && max(picture.width, picture.height) <= PictureLimits.maxSide { return picture }
    }
    return nil
  }
}
