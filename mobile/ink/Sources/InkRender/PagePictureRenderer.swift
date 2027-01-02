import Foundation
import CoreGraphics
import ImageIO
import InkCore

/// What a page picture may be: the server takes a PNG of at most 3 MB and 2000 px a side (docs/mcp.md), and the agent that reads the pages sends the last
/// pictures with every request, so a picture is kept small: at most 700 KB (about 1 MB as base64) and as small as readability allows.
public enum PictureLimits {
  /// The width a page is drawn at: handwriting stays readable to a reader that looks at the whole page.
  public static let targetWidth = 1200
  /// The server refuses a side above this.
  public static let maxSide = 2000
  /// A picture over this is made smaller: first fewer colours, then fewer pixels. (The server's own limit is 3 MB.)
  public static let maxBytes = 700_000
  /// The server refuses a body above this.
  public static let serverMaxBytes = 3 << 20
  /// The widths tried, widest first. Below `readableWidth` only when nothing else fits.
  public static let widths = [1200, 1100, 1000, 900, 800, 700, 580, 480]
  public static let readableWidth = 1000
  /// The colour steps tried at each width, most colours first: the page's own colours, then palettes (or grey levels) of this many.
  public static let colourSteps = [256, 64, 32, 16]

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
  /// How many colours (or grey levels) the picture was cut to to get small enough; nil: all of the page's own.
  public let colours: Int?
}

/// The pixels of a rendered page as a PNG: 8-bit gray when every pixel is grey (a third of the bytes, the same picture), else colour. Ink colours carry
/// meaning (a red correction, a highlighter), so a page with any colour in it is never flattened to grey; when it has to get smaller it gets a palette
/// (`PictureQuantizer`: the page's own colours, fewer) and a grey page fewer grey levels.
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

  /// `colours` nil: every colour the page has. Else a palette of that many (a grey page: that many grey levels).
  public static func encode(_ image: NotebookRenderer.RenderedImage, colours: Int? = nil) -> PagePicture? {
    let gray = isGray(image)
    let cg: CGImage?
    if gray {
      var plane = [UInt8](repeating: 0, count: image.width * image.height)
      let levels = colours.map { max($0, 2) } ?? 256
      image.bytes.withUnsafeBufferPointer { p in
        if levels >= 256 {
          for i in 0..<plane.count { plane[i] = p[i * 4] }
        } else {
          // Evenly spaced levels, black and white always among them.
          let steps = levels - 1
          for i in 0..<plane.count { plane[i] = UInt8((Int(p[i * 4]) * steps + 127) / 255 * 255 / steps) }
        }
      }
      cg = CGDataProvider(data: Data(plane) as CFData).flatMap {
        CGImage(
          width: image.width, height: image.height, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: image.width,
          space: CGColorSpace(name: CGColorSpace.genericGrayGamma2_2) ?? CGColorSpaceCreateDeviceGray(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue),
          provider: $0, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
      }
    } else if let colours {
      let q = PictureQuantizer.quantize(bgra: image.bytes, colours: min(max(colours, 2), 256))
      cg = q.palette.withUnsafeBufferPointer { table in
        guard let base = CGColorSpace(name: CGColorSpace.sRGB), let space = CGColorSpace(indexedBaseSpace: base, last: q.count - 1, colorTable: table.baseAddress!),
              let provider = CGDataProvider(data: Data(q.indices) as CFData) else { return nil }
        return CGImage(
          width: image.width, height: image.height, bitsPerComponent: 8, bitsPerPixel: 8, bytesPerRow: image.width, space: space,
          bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.none.rawValue), provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
      }
    } else {
      cg = PNGEncoder.cgImage(image)
    }
    guard let cg else { return nil }
    let out = NSMutableData()
    guard let destination = CGImageDestinationCreateWithData(out, "public.png" as CFString, 1, nil) else { return nil }
    CGImageDestinationAddImage(destination, cg, nil)
    guard CGImageDestinationFinalize(destination) else { return nil }
    return PagePicture(png: out as Data, width: image.width, height: image.height, isGray: gray, colours: colours)
  }
}

/// Draws a page of a saved notebook the way the owner sees it (the engine's own renderer: paper, PDF, pictures, ink, opaque) at about 1200 px wide for the
/// server's page pictures, and keeps it under `PictureLimits.maxBytes`: when the PNG is too big (a dense page in many colours, a photographic scan) it gets
/// fewer colours first, then fewer pixels (not below 1000 px wide unless nothing else fits); a page is never left out. One page at a time (the preview
/// renderer holds a lock), off the main thread: the caller is a background queue.
public final class PagePictureRenderer {
  private let renderer: PagePreviewRenderer

  public init(renderer: PagePreviewRenderer) { self.renderer = renderer }

  /// nil: the notebook or the page cannot be read or drawn.
  public func picture(notebook url: URL, pageID: PageID) -> PagePicture? {
    guard let opened = renderer.openPage(notebook: url, pageID: pageID) else { return nil }
    var tried = Set<Int>()
    var smallest: PagePicture?
    for width in PictureLimits.widths {
      let pixels = PictureLimits.pixelWidth(pageSize: opened.page.size, wanted: width)
      guard tried.insert(pixels).inserted else { continue }   // a tall page is already as narrow as its height asks: the same picture again is no help
      guard let image = renderer.previewImage(page: opened.page, storage: opened.storage, assets: opened.assets, width: pixels) else { return nil }
      for colours in [nil] + PictureLimits.colourSteps.map({ Optional($0) }) {
        guard let picture = PictureEncoder.encode(image, colours: colours) else { continue }
        if picture.png.count <= PictureLimits.maxBytes { return picture }
        if smallest == nil || picture.png.count < smallest!.png.count { smallest = picture }
      }
    }
    // Nothing fits the small limit (a page of pure noise): the smallest there was, if the server takes it.
    return smallest.flatMap { $0.png.count <= PictureLimits.serverMaxBytes && max($0.width, $0.height) <= PictureLimits.maxSide ? $0 : nil }
  }
}
