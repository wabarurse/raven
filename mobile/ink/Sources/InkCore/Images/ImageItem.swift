import Foundation
import simd

/// The identity of one image on a page. Random (not counted): ids of images on pages that are not read yet can never collide with new
/// ones, so the notebook keeps no "next id" for them. Never zero.
public struct ImageID: Hashable, Comparable {
  public let raw: UInt64
  public init(_ raw: UInt64) { self.raw = raw }
  public static func < (a: ImageID, b: ImageID) -> Bool { a.raw < b.raw }
}

/// The identity of an image's bytes: the SHA-256 of the file as stored. The same photo inserted twice is one file; the page file names
/// the file by it.
public struct AssetID: Hashable, CustomStringConvertible {
  public static let byteCount = 32
  public let bytes: [UInt8]

  public init?(bytes: [UInt8]) {
    guard bytes.count == Self.byteCount else { return nil }
    self.bytes = bytes
  }

  public init?(hex: String) {
    guard hex.count == Self.byteCount * 2 else { return nil }
    var out: [UInt8] = []
    var index = hex.startIndex
    while index < hex.endIndex {
      let next = hex.index(index, offsetBy: 2)
      guard let byte = UInt8(hex[index..<next], radix: 16) else { return nil }
      out.append(byte)
      index = next
    }
    bytes = out
  }

  public var hex: String { bytes.map { String(format: "%02x", $0) }.joined() }
  public var description: String { String(hex.prefix(12)) }
}

/// A picture on a page, in the page's own units: where its middle is, how wide it is (its height follows from the pixels' aspect: an
/// image is never stretched), and how far it is turned. A similarity of the page, exactly as ink is: moving, resizing about a corner and
/// turning change these three numbers and nothing else, so an image is one with its page in every movement.
///
/// The pixels live in a file of the notebook (`asset`); the item holds only their size. A copy of an item is another item with the same
/// asset.
///
/// **Crop.** `crop` is the part of the picture that shows (`CropRect`, fractions of the whole picture; the whole by default). `width` and
/// `height`, the corners, the bounds, hit-tests and every transform are those of the SHOWN part, so a cropped picture is selected, moved,
/// resized and drawn as the rectangle it looks like; the pixels of `pixelWidth` x `pixelHeight` are the whole picture's.
public struct ImageItem: Equatable {
  public let id: ImageID
  public let asset: AssetID
  /// The stored picture's size, as it is shown (the orientation of a photo already applied).
  public let pixelWidth: Int
  public let pixelHeight: Int
  /// Page units.
  public var center: Vec2
  public var width: Double
  /// Radians, y down: positive turns clockwise on the screen.
  public var angle: Double
  /// The part of the picture that shows.
  public var crop: CropRect

  public init(id: ImageID, asset: AssetID, pixelWidth: Int, pixelHeight: Int, center: Vec2, width: Double, angle: Double = 0, crop: CropRect = .full) {
    self.id = id
    self.asset = asset
    self.pixelWidth = max(pixelWidth, 1)
    self.pixelHeight = max(pixelHeight, 1)
    self.center = center
    self.width = width
    self.angle = angle
    self.crop = crop
  }

  /// Height over width of the part that shows.
  public var aspect: Double { Double(pixelHeight) * crop.height / (Double(pixelWidth) * crop.width) }
  public var height: Double { width * aspect }
  public var size: Vec2 { Vec2(width, height) }

  /// The image's own axes in the page: unit vectors along its width and along its height.
  public var axes: (u: Vec2, v: Vec2) { (Vec2(cos(angle), sin(angle)), Vec2(-sin(angle), cos(angle))) }

  /// Top-left, top-right, bottom-right, bottom-left of the picture, in page units.
  public var corners: [Vec2] {
    let (u, v) = axes
    let hu = u * (width / 2), hv = v * (height / 2)
    return [center - hu - hv, center + hu - hv, center + hu + hv, center - hu + hv]
  }

  /// The smallest axis-aligned rectangle that holds the picture.
  public var bounds: Rect {
    let c = corners
    let lo = Vec2(c.map { $0.x }.min()!, c.map { $0.y }.min()!)
    let hi = Vec2(c.map { $0.x }.max()!, c.map { $0.y }.max()!)
    return Rect(origin: lo, size: hi - lo)
  }

  /// Where a page point is in the picture's own axes, from its middle (x along its width, y along its height).
  public func local(_ p: Vec2) -> Vec2 {
    let (u, v) = axes
    let d = p - center
    return Vec2(simd_dot(d, u), simd_dot(d, v))
  }

  /// Whether a page point is on the picture, or within `slack` page units of it.
  public func contains(_ p: Vec2, slack: Double = 0) -> Bool {
    let q = local(p)
    return abs(q.x) <= width / 2 + slack && abs(q.y) <= height / 2 + slack
  }

  /// The picture moved by `t`: its middle through it, its width times its scale, turned by its angle. Same id and asset.
  public func transformed(by t: Similarity2D) -> ImageItem {
    var out = self
    out.center = t.apply(center)
    out.width = width * t.scale
    out.angle = angle + t.angle
    return out
  }

  /// The same picture as another item (new id), moved by `offset`.
  public func copy(id: ImageID, offset: Vec2) -> ImageItem {
    ImageItem(id: id, asset: asset, pixelWidth: pixelWidth, pixelHeight: pixelHeight, center: center + offset, width: width, angle: angle, crop: crop)
  }

  /// The WHOLE picture's width in page units at this item's scale (the shown part's width over the share of it that shows).
  public var fullWidth: Double { width / crop.width }

  /// This picture showing `newCrop` instead, with the picture itself staying exactly where it is on the page: the part that keeps showing does
  /// not move or change size (cropping in cuts the edges off, widening again brings them back where they were). Same id and asset.
  public func cropped(to newCrop: CropRect) -> ImageItem {
    let r = newCrop.clamped()
    let (u, v) = axes
    let fullHeight = fullWidth * Double(pixelHeight) / Double(pixelWidth)
    // The whole picture's middle, and the new window's middle, in the picture's own axes (x along its width, y along its height).
    let wholeMiddle = center - u * (((crop.x0 + crop.x1) / 2 - 0.5) * fullWidth) - v * (((crop.y0 + crop.y1) / 2 - 0.5) * fullHeight)
    var out = self
    out.crop = r
    out.center = wholeMiddle + u * (((r.x0 + r.x1) / 2 - 0.5) * fullWidth) + v * (((r.y0 + r.y1) / 2 - 0.5) * fullHeight)
    out.width = fullWidth * r.width
    return out
  }

  /// The whole picture, as it lies on the page now (what the crop mode shows dimmed).
  public var whole: ImageItem { cropped(to: .full) }
}
