import Foundation
import simd

public extension PageItemKind {
  static let images: PageItemKind = "images"
}

/// Images that are selected together: the image kind of page item. Holds the images themselves (values, in z-order, bottom first), so the
/// selection layer, the clipboard and the commands need not look anything up.
public final class ImageSet: PageItemSet {
  public let kind = PageItemKind.images
  public let page: PageID
  public let images: [ImageItem]
  public let ids: Set<ImageID>
  public let bounds: Rect

  /// A set may not be shrunk below this many page units on its longer side (an image smaller than a fingertip cannot be found again).
  public static let minimumSide = 12.0

  public init(page: PageID, images: [ImageItem], bounds: Rect? = nil) {
    self.page = page
    self.images = images
    ids = Set(images.map { $0.id })
    self.bounds = bounds ?? Self.bounds(of: images)
  }

  public static func bounds(of images: [ImageItem]) -> Rect {
    var box: Rect?
    for image in images { box = box.map { $0.union(image.bounds) } ?? image.bounds }
    return box ?? Rect(origin: .zero, size: .zero)
  }

  public var count: Int { images.count }
  public var rawIDs: Set<UInt64> { Set(ids.map { $0.raw }) }

  public var smallestScale: Double {
    let side = max(bounds.width, bounds.height)
    return side > 0 ? min(Self.minimumSide / side, 1) : 1
  }

  // MARK: PageItemSet

  public func relocated(by t: Similarity2D, onto target: PageID, content: PageContent) -> Relocation? {
    guard !images.isEmpty else { return nil }
    let store = content.images
    store.ensureLoaded(page)
    store.ensureLoaded(target)
    let moved = images.map { $0.transformed(by: t) }
    var steps: [ImageEditCommand.Step] = []
    if target == page {
      // One edit: the originals out where they are, their moved versions in on top of the page's other images.
      let source = store.images(on: page)
      var changes = ImageEdit.removing(ids, from: source).changes
      changes.append(.init(index: source.count, removed: [], inserted: moved))
      steps.append(.init(page: page, edit: ImageEdit(changes: changes)))
    } else {
      steps.append(.init(page: page, edit: ImageEdit.removing(ids, from: store.images(on: page))))
      steps.append(.init(page: target, edit: ImageEdit.appending(moved, toListOf: store.count(on: target))))
    }
    return Relocation(command: ImageEditCommand(name: "move", steps: steps), result: ImageSet(page: target, images: moved))
  }

  public func removal(content: PageContent) -> Command? {
    let store = content.images
    store.ensureLoaded(page)
    let edit = ImageEdit.removing(ids, from: store.images(on: page))
    guard !edit.isEmpty else { return nil }
    return ImageEditCommand(name: "delete", steps: [.init(page: page, edit: edit)])
  }

  public func clipItem() -> ClipItem { ImageClip(images: images, bounds: bounds) }
}

/// Images off the page: what a copy keeps. They refer to the notebook's files by name, so a paste costs no bytes (and a clip pasted into
/// another notebook has nothing to show: a clip is for the notebook it was copied from).
///
/// Archive (little-endian): u8 version, varint count, then per image: 32 bytes of asset, varint pixel width, varint pixel
/// height, f64 centre x, f64 centre y, f64 width, f64 angle, and from version 2 f64 x0, y0, x1, y1 of the crop (version 1: the whole picture).
/// Ids are not kept: a paste makes new ones.
public struct ImageClip: ClipItem {
  public static let currentVersion: UInt8 = 2
  public let kind = PageItemKind.images
  public let images: [ImageItem]
  public let bounds: Rect

  public init(images: [ImageItem], bounds: Rect? = nil) {
    self.images = images
    self.bounds = bounds ?? ImageSet.bounds(of: images)
  }

  public func encoded() -> Data {
    var w = ByteWriter()
    w.u8(Self.currentVersion)
    w.varint(UInt64(images.count))
    for image in images {
      w.bytes(Data(image.asset.bytes))
      w.varint(UInt64(image.pixelWidth))
      w.varint(UInt64(image.pixelHeight))
      w.f64(image.center.x)
      w.f64(image.center.y)
      w.f64(image.width)
      w.f64(image.angle)
      w.f64(image.crop.x0)
      w.f64(image.crop.y0)
      w.f64(image.crop.x1)
      w.f64(image.crop.y1)
    }
    return w.data
  }

  public static func decode(_ data: Data) throws -> ImageClip {
    var r = ByteReader(data)
    let version = try r.u8()
    guard version >= 1 else { throw ClipboardArchive.Failure.corrupt("image clip version \(version)") }
    guard version <= currentVersion else { throw ClipboardArchive.Failure.unsupportedVersion(Int(version)) }
    let n = try r.count()
    var images: [ImageItem] = []
    for i in 0..<n {
      guard let asset = AssetID(bytes: Array(try r.bytes(AssetID.byteCount))) else { throw ClipboardArchive.Failure.corrupt("image asset") }
      let pw = Int(try r.varint()), ph = Int(try r.varint())
      let cx = try r.f64(), cy = try r.f64(), width = try r.f64(), angle = try r.f64()
      guard pw > 0, ph > 0, pw < 1 << 20, ph < 1 << 20, width.isFinite, width > 0, cx.isFinite, cy.isFinite, angle.isFinite else { throw ClipboardArchive.Failure.corrupt("image geometry") }
      var crop = CropRect.full
      if version >= 2 {
        crop = CropRect(x0: try r.f64(), y0: try r.f64(), x1: try r.f64(), y1: try r.f64())
        guard crop.isValid else { throw ClipboardArchive.Failure.corrupt("image crop") }
      }
      images.append(ImageItem(id: ImageID(UInt64(i + 1)), asset: asset, pixelWidth: pw, pixelHeight: ph, center: Vec2(cx, cy), width: width, angle: angle, crop: crop))
    }
    return ImageClip(images: images)
  }

  public func pasted(onto page: PageID, offset: Vec2, content: PageContent) -> Relocation? {
    guard !images.isEmpty else { return nil }
    let store = content.images
    store.ensureLoaded(page)
    var made: [ImageItem] = []
    var taken = Set<ImageID>()
    for image in images {
      // Fresh ids that differ from each other (the store only knows ids already in it).
      var id = store.makeImageID()
      while taken.contains(id) { id = store.makeImageID() }
      taken.insert(id)
      made.append(image.copy(id: id, offset: offset))
    }
    let edit = ImageEdit.appending(made, toListOf: store.count(on: page))
    let box = Similarity2D.translation(offset).bounds(of: bounds)
    return Relocation(command: ImageEditCommand(name: "paste", steps: [.init(page: page, edit: edit)]), result: ImageSet(page: page, images: made, bounds: box))
  }
}

/// The image kind's handler: a loop picks the images at least half of whose area it holds; a tap picks the topmost image under it.
public struct ImageItemHandler: PageItemHandler {
  public let kind = PageItemKind.images
  public let zRank = ZRank.images
  /// The share of an image's area a loop must hold to select it.
  public static let selectedShare = 0.5

  public init() {}

  public func items(inside mask: LassoMask, on page: PageID, pageSize: Vec2, content: PageContent) -> PageItemSet? {
    content.images.ensureLoaded(page)
    let picked = ImageSelector.images(in: content.images.images(on: page), mask: mask)
    return picked.isEmpty ? nil : ImageSet(page: page, images: picked)
  }

  public func item(at point: Vec2, reach: Double, on page: PageID, pageSize: Vec2, content: PageContent) -> PageItemSet? {
    content.images.ensureLoaded(page)
    guard let hit = ImageSelector.image(at: point, reach: reach, in: content.images.images(on: page)) else { return nil }
    return ImageSet(page: page, images: [hit])
  }

  public func decodeClipItem(_ data: Data) throws -> ClipItem { try ImageClip.decode(data) }
}

/// The rules that choose images, pure.
public enum ImageSelector {
  /// Samples per side of the grid laid over an image to measure how much of it a loop holds (24 x 24: the share is exact to about 4 %,
  /// and an image costs 576 mask lookups).
  public static let samplesPerSide = 24

  /// The share (0...1) of an image's area inside the loop, found by sampling the middle of each cell of a grid over the picture.
  public static func insideShare(of image: ImageItem, in mask: LassoMask) -> Double {
    guard !mask.isEmpty, mask.bounds.intersects(image.bounds) else { return 0 }
    let n = samplesPerSide
    let (u, v) = image.axes
    let origin = image.center - u * (image.width / 2) - v * (image.height / 2)
    var inside = 0
    for j in 0..<n {
      for i in 0..<n {
        let p = origin + u * (image.width * (Double(i) + 0.5) / Double(n)) + v * (image.height * (Double(j) + 0.5) / Double(n))
        if mask.contains(p) { inside += 1 }
      }
    }
    return Double(inside) / Double(n * n)
  }

  /// The images the loop selects, in z-order.
  public static func images(in list: [ImageItem], mask: LassoMask) -> [ImageItem] {
    list.filter { insideShare(of: $0, in: mask) >= ImageItemHandler.selectedShare }
  }

  /// The topmost image a point is on (or within `reach` page units of).
  public static func image(at point: Vec2, reach: Double, in list: [ImageItem]) -> ImageItem? {
    list.last { $0.contains(point, slack: reach) }
  }
}

/// How big a newly inserted image is: its pixels at one page unit each, at most 60 % of the page's width and of its height (a photo is
/// never larger than that, a screenshot is), and at least 96 units on its longer side (a small icon is still easy to grab). Aspect kept.
public enum ImagePlacement {
  public static let maximumPageShare = 0.6
  public static let minimumLongSide = 96.0

  public static func width(pixelWidth: Int, pixelHeight: Int, pageSize: Vec2) -> Double {
    let aspect = Double(max(pixelHeight, 1)) / Double(max(pixelWidth, 1))
    var width = Double(pixelWidth)
    width = min(width, pageSize.x * maximumPageShare, pageSize.y * maximumPageShare / aspect)
    let longSide = max(width, width * aspect)
    if longSide < minimumLongSide { width *= minimumLongSide / longSide }
    return width
  }

  /// The clip (one image, its middle at the page's origin: `SelectionController.place` puts it where it belongs) of a new image.
  public static func clip(asset: AssetID, pixelWidth: Int, pixelHeight: Int, pageSize: Vec2) -> ImageClip {
    let width = width(pixelWidth: pixelWidth, pixelHeight: pixelHeight, pageSize: pageSize)
    return ImageClip(images: [ImageItem(id: ImageID(1), asset: asset, pixelWidth: pixelWidth, pixelHeight: pixelHeight, center: .zero, width: width)])
  }
}

public extension SelectionController {
  /// A new image centred on the notebook point `point`, on the page under it (or the nearest), moved the least that keeps it on the page,
  /// on top of the page's images and under its ink, as the new selection: one undo step, "image".
  @discardableResult
  func insertImage(asset: AssetID, pixelWidth: Int, pixelHeight: Int, centredAt point: Vec2) -> Bool {
    guard let frame = frame(nearest: point) else { return false }
    let clip = ImagePlacement.clip(asset: asset, pixelWidth: pixelWidth, pixelHeight: pixelHeight, pageSize: frame.rect.size)
    return place([clip], centredAt: point, name: "image")
  }
}
