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

/// A polyline (a line with corners, a rectangle, an arrow's shaft) is a stroke along its pieces: the pen's width is the stroke's diameter, the corners stay sharp (each piece
/// ends exactly on the next one's start).
public struct PolylineConverter: ContentConverter {
  public init() {}
  public func handles(_ content: GNContent) -> Bool { if case .polyline = content { return true } else { return false } }

  public func convert(_ content: GNContent, geometry g: PageGeometry, mint: IdentityMint, into out: inout ConvertedPageContent) {
    guard case .polyline(let p) = content, p.points.count >= 2 else { return }
    let r = Float(g.length(p.width) / 2)
    let nodes = p.points.map { g.point($0) }.map { StrokeNode(x: Float($0.x), y: Float($0.y), r: r) }
    var chain = [nodes[0]]
    for i in 1..<nodes.count { chain += StrokeChain.line(from: nodes[i - 1], to: nodes[i]).dropFirst() }
    out.strokes.append(Stroke(id: mint.stroke(), color: ColorMapping.ink(p.color), nodes: chain))
  }
}

/// A circle or ellipse is a closed stroke: quadratic pieces whose ends lie on the ellipse and whose controls lie where the tangents meet (an affine copy of the circle's
/// quadratic approximation: its error is under 0.04 % of the radius at the 24-unit pieces used here).
public struct EllipseConverter: ContentConverter {
  public init() {}
  public func handles(_ content: GNContent) -> Bool { if case .ellipse = content { return true } else { return false } }

  public func convert(_ content: GNContent, geometry g: PageGeometry, mint: IdentityMint, into out: inout ConvertedPageContent) {
    guard case .ellipse(let e) = content else { return }
    let centre = g.point(e.center)
    let rx = g.length(e.radii.x), ry = g.length(e.radii.y)
    let r = Float(g.length(e.width) / 2)
    let pieces = max(8, Int((2 * Double.pi * max(rx, ry) / StrokeChain.maximumSegmentLength).rounded(.up)))
    let step = 2 * Double.pi / Double(pieces)
    let control = 1 / cos(step / 2)
    let (s, c) = (sin(e.angle), cos(e.angle))
    func node(_ t: Double, _ scale: Double) -> StrokeNode {
      let x = rx * cos(t) * scale, y = ry * sin(t) * scale
      return StrokeNode(x: Float(centre.x + x * c - y * s), y: Float(centre.y + x * s + y * c), r: r)
    }
    var nodes = [node(0, 1)]
    for i in 0..<pieces {
      nodes.append(node((Double(i) + 0.5) * step, control))
      nodes.append(i == pieces - 1 ? nodes[0] : node(Double(i + 1) * step, 1))
    }
    out.strokes.append(Stroke(id: mint.stroke(), color: ColorMapping.ink(e.color), nodes: nodes))
  }
}

/// A picture: the file goes into the notebook's assets by its SHA-256, the item holds where it is (centre, width, turn) and which part shows (crop). Ravenink draws
/// pictures under the ink (its fixed layer order), so a picture that Goodnotes had above some strokes is reported.
public struct ImageConverter: ContentConverter {
  /// A proportion that differs from the file's by more than this (4 %) is stored resampled; a smaller difference is under half a point on a 12-point picture and keeps the file.
  public static let stretchTolerance = 0.04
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
    var data = image.data
    var shown = pixels
    // Goodnotes lets a picture be stretched on the page (a white patch over a line of text is one small file pulled out 30 times); ravenink keeps a picture's proportion, so a
    // picture whose frame differs from its file's proportion by more than the tolerance is stored once more, resampled to the frame's proportion, and that file is the picture.
    let frameAspect = image.size.x / image.size.y
    let fileAspect = Double(pixels.width) / Double(pixels.height)
    if image.size.y > 0, image.size.y.isFinite, abs(frameAspect / fileAspect - 1) > Self.stretchTolerance, let baked = PictureStretch.resampled(image.data, toAspect: frameAspect, pixelsAreOriented: pixels) {
      data = baked.data
      shown = (baked.width, baked.height)
      out.notes.append(String(format: "a picture was stretched on the page (its frame's proportion differs from its file's by %.0f%%): stored at the frame's proportion", abs(frameAspect / fileAspect - 1) * 100))
    }
    let asset = AssetHash.id(of: data)
    out.assets[asset] = data
    out.images.append(ImageItem(id: mint.image(), asset: asset, pixelWidth: shown.width, pixelHeight: shown.height, center: g.point(image.center),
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

/// Resamples a picture to another proportion (the stretch Goodnotes shows), keeping about the same number of pixels, the file's kind (JPEG stays JPEG, anything else
/// becomes PNG) and its EXIF turn applied.
enum PictureStretch {
  static func resampled(_ data: Data, toAspect aspect: Double, pixelsAreOriented original: (width: Int, height: Int)) -> (data: Data, width: Int, height: Int)? {
    guard aspect.isFinite, aspect > 0 else { return nil }
    guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
    let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                    kCGImageSourceThumbnailMaxPixelSize: max(original.width, original.height)]
    guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
    let area = Double(original.width * original.height)
    var w = (area * aspect).squareRoot(), h = w / aspect
    let longest = max(w, h)
    if longest > 4096 { w *= 4096 / longest; h *= 4096 / longest }
    let width = max(1, Int(w.rounded())), height = max(1, Int(h.rounded()))
    guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
    context.interpolationQuality = .high
    context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
    guard let drawn = context.makeImage() else { return nil }
    let isJPEG = (CGImageSourceGetType(source) as String?) == "public.jpeg"
    let out = NSMutableData()
    guard let destination = CGImageDestinationCreateWithData(out, (isJPEG ? "public.jpeg" : "public.png") as CFString, 1, nil) else { return nil }
    CGImageDestinationAddImage(destination, drawn, isJPEG ? [kCGImageDestinationLossyCompressionQuality: 0.92] as CFDictionary : nil)
    guard CGImageDestinationFinalize(destination) else { return nil }
    return (out as Data, width, height)
  }
}
