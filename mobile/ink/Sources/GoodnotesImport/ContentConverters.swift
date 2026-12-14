import Foundation
import GoodnotesDecoder
import ImageIO
import InkCore

/// What converting one page's items made.
public struct ConvertedPageContent {
  public var strokes: [Stroke] = []
  public var images: [ImageItem] = []
  /// Image files to store, by hash.
  public var assets: [AssetID: Data] = [:]
  /// Notes for the report: things that were changed or could not be carried over, with the reason.
  public var notes: [String] = []
}

/// Where converters get fresh ids. Stroke ids count up from 1 across the notebook; a picture's id is derived from its page and its place on it
/// (`DeterministicID.image`), so converting a file twice gives the same bytes.
public final class IdentityMint {
  private var nextStroke: UInt64 = 1
  private var page = PageID(UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)))
  private var imagesOnPage = 0
  public init() {}

  /// Pictures made from now on belong to `page`.
  public func begin(page: PageID) {
    self.page = page
    imagesOnPage = 0
  }
  public func stroke() -> StrokeID {
    defer { nextStroke += 1 }
    return StrokeID(nextStroke)
  }
  public var strokesMade: UInt64 { nextStroke - 1 }
  public func image() -> ImageID {
    defer { imagesOnPage += 1 }
    return DeterministicID.image(page: page, index: imagesOnPage)
  }
}

/// Strategy: turns one kind of Goodnotes content into ravenink items. Converters are tried in order; the first that `handles` the content converts it.
public protocol ContentConverter {
  func handles(_ content: GNContent) -> Bool
  func convert(_ content: GNContent, geometry: PageGeometry, mint: IdentityMint, into out: inout ConvertedPageContent)
}

/// `InkColor` from Goodnotes' float components: the exact byte each float rounds to (0.948 x 255 = 241.7 -> 242), alpha kept.
enum ColorMapping {
  static func ink(_ c: GNColor) -> InkColor {
    InkColor(RGBA(Double(c.r), Double(c.g), Double(c.b), Double(c.a)))
  }
}

/// A variable-width stroke is already ravenink's stroke: a chain of quadratic segments in (x, y, radius), alternating control and end nodes. Only the scale changes.
public struct StrokeConverter: ContentConverter {
  public init() {}
  public func handles(_ content: GNContent) -> Bool { if case .stroke = content { return true } else { return false } }

  public func convert(_ content: GNContent, geometry g: PageGeometry, mint: IdentityMint, into out: inout ConvertedPageContent) {
    guard case .stroke(let s) = content else { return }
    func node(_ n: GNNode) -> StrokeNode { StrokeNode(x: Float(Double(n.x) * g.scale), y: Float(Double(n.y) * g.scale), r: Float(Double(n.r) * g.scale)) }
    var nodes = [node(s.start)]
    for seg in s.segments {
      nodes.append(node(seg.control))
      nodes.append(node(seg.end))
    }
    out.strokes.append(Stroke(id: mint.stroke(), color: ColorMapping.ink(s.color), nodes: nodes))
  }
}

/// A straight line is a stroke: the pen's width is the stroke's diameter, so its radius is half of it.
public struct LineConverter: ContentConverter {
  public init() {}
  public func handles(_ content: GNContent) -> Bool { if case .line = content { return true } else { return false } }

  public func convert(_ content: GNContent, geometry g: PageGeometry, mint: IdentityMint, into out: inout ConvertedPageContent) {
    guard case .line(let l) = content else { return }
    let a = g.point(l.from), b = g.point(l.to)
    let r = Float(g.length(l.width) / 2)
    let nodes = StrokeChain.line(from: StrokeNode(x: Float(a.x), y: Float(a.y), r: r), to: StrokeNode(x: Float(b.x), y: Float(b.y), r: r))
    out.strokes.append(Stroke(id: mint.stroke(), color: ColorMapping.ink(l.color), nodes: nodes))
  }
}

/// A picture: the file goes into the notebook's assets by its SHA-256, the item holds where it is (centre, width, turn) and which part shows (crop). Ravenink draws
/// pictures under the ink (its fixed layer order), so a picture that Goodnotes had above some strokes is reported.
public struct ImageConverter: ContentConverter {
  public init() {}
  public func handles(_ content: GNContent) -> Bool { if case .image = content { return true } else { return false } }

  public func convert(_ content: GNContent, geometry g: PageGeometry, mint: IdentityMint, into out: inout ConvertedPageContent) {
    guard case .image(let image) = content else { return }
    guard let pixels = Self.pixelSize(of: image.data) else {
      out.notes.append("a picture of \(image.data.count) bytes could not be read as an image: skipped")
      return
    }
    let crop = CropRect(x0: image.crop.x0, y0: image.crop.y0, x1: image.crop.x1, y1: image.crop.y1)
    guard crop.isValid, image.size.x > 0 else {
      out.notes.append("a picture with an unusable crop or width was skipped")
      return
    }
    let asset = AssetHash.id(of: image.data)
    out.assets[asset] = image.data
    out.images.append(ImageItem(id: mint.image(), asset: asset, pixelWidth: pixels.width, pixelHeight: pixels.height, center: g.point(image.center),
                                width: g.length(image.size.x), angle: image.angle, crop: crop))
  }

  /// The picture's size as it is shown: the file's pixels with the EXIF orientation applied (a quarter turn swaps the sides).
  static func pixelSize(of data: Data) -> (width: Int, height: Int)? {
    guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
          let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
          let w = properties[kCGImagePropertyPixelWidth] as? Int, let h = properties[kCGImagePropertyPixelHeight] as? Int, w > 0, h > 0 else { return nil }
    let orientation = properties[kCGImagePropertyOrientation] as? Int ?? 1
    return (5...8).contains(orientation) ? (h, w) : (w, h)
  }
}
