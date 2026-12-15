import XCTest
import Metal
import CoreGraphics
import ImageIO
import InkCore
@testable import InkRender

/// Pictures made from a formula: four flat quadrants (red top-left, green top-right, blue bottom-left, yellow bottom-right), so a pixel's
/// expected colour is a function of where it is in the picture, whatever the zoom, the turn or the texture's size.
final class PatternPixelSource: ImagePixelSource {
  /// The picture's own size in pixels, by asset (the same for every asset not listed).
  var nativeSize = (width: 64, height: 32)
  var sizes: [AssetID: (width: Int, height: Int)] = [:]
  private(set) var requests: [(asset: AssetID, maxSide: Int)] = []
  private let lock = NSLock()
  /// When set, `decode` waits for it (a decode that takes a while).
  var gate: DispatchSemaphore?
  var failing: Set<AssetID> = []

  func decode(_ asset: AssetID, maxSide: Int) throws -> DecodedImage {
    gate?.wait()
    lock.lock(); requests.append((asset, maxSide)); lock.unlock()
    if failing.contains(asset) { throw ImageDecodeFailure.unreadable }
    let native = sizes[asset] ?? nativeSize
    let scale = min(1.0, Double(maxSide) / Double(max(native.width, native.height)))
    let w = max(Int((Double(native.width) * scale).rounded()), 1), h = max(Int((Double(native.height) * scale).rounded()), 1)
    var bytes = [UInt8](repeating: 255, count: w * h * 4)
    for y in 0..<h {
      for x in 0..<w {
        let (r, g, b) = Self.quadrant(u: (Double(x) + 0.5) / Double(w), v: (Double(y) + 0.5) / Double(h))
        let o = (y * w + x) * 4
        bytes[o] = b; bytes[o + 1] = g; bytes[o + 2] = r; bytes[o + 3] = 255
      }
    }
    return DecodedImage(width: w, height: h, bgra: bytes)
  }

  /// The colour of a point of the picture, u and v from 0 to 1 from its top-left corner.
  static func quadrant(u: Double, v: Double) -> (r: UInt8, g: UInt8, b: UInt8) {
    switch (u < 0.5, v < 0.5) {
    case (true, true): return (255, 0, 0)
    case (false, true): return (0, 255, 0)
    case (true, false): return (0, 0, 255)
    case (false, false): return (255, 255, 0)
    }
  }
}

/// A scene of one 200 x 200 page with blank paper, drawn through the renderer the app uses (paper, images, ink) into bytes.
struct ImageScene {
  let context: MetalContext
  let page: Page
  /// Every page of the scene (the first is `page`).
  let pages: [Page]
  let content: NotebookContent
  let pixels: PatternPixelSource
  let renderer: NotebookRenderer
  let scene: NotebookScene
  static let paper: UInt8 = 0x2B

  init(budget: Int = ImageTextureCache.defaultBudget, pixels: PatternPixelSource = PatternPixelSource(), synchronous: Bool = true, pageCount: Int = 1, unionFetch: Bool? = nil) throws {
    guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("no Metal device") }
    do { context = try MetalContext(unionFetch: unionFetch) } catch MetalContext.Failure.noFramebufferFetch { throw XCTSkip("no framebuffer fetch on this GPU") }
    pages = (0..<pageCount).map { _ in Page(size: Vec2(200, 200), paper: PaperTemplate.blank.makePaper()) }
    page = pages[0]
    var counter: UInt64 = 0
    content = NotebookContent(strokes: StrokeStore(), images: ImageStore(makeID: { counter += 1; return counter }))
    self.pixels = pixels
    renderer = try NotebookRenderer.contentRenderer(context: context, content: content, pixels: pixels, textureBudget: budget, synchronousImages: synchronous)
    scene = NotebookScene(pages: pages, layout: NotebookLayout(pages: pages))
  }

  func asset(_ n: UInt8) -> AssetID { AssetID(bytes: [UInt8](repeating: n, count: 32))! }

  /// An image 100 units wide (64 x 32 pixels: 50 high), its middle at (x, y).
  @discardableResult
  func add(x: Double = 100, y: Double = 100, width: Double = 100, angle: Double = 0, asset n: UInt8 = 1, on target: Page? = nil) -> ImageItem {
    let item = ImageItem(id: content.images.makeImageID(), asset: asset(n), pixelWidth: 64, pixelHeight: 32, center: Vec2(x, y), width: width, angle: angle)
    content.images.append([item], to: (target ?? page).id)
    return item
  }

  struct Picture {
    let width: Int
    let height: Int
    let bytes: [UInt8]
    let origin: Vec2
    let pixelsPerUnit: Double

    /// (r, g, b) of the pixel holding the page point `p`.
    func rgb(at p: Vec2) -> (UInt8, UInt8, UInt8) {
      let x = min(max(Int(((p.x - origin.x) * pixelsPerUnit).rounded(.down)), 0), width - 1)
      let y = min(max(Int(((p.y - origin.y) * pixelsPerUnit).rounded(.down)), 0), height - 1)
      let o = (y * width + x) * 4
      return (bytes[o + 2], bytes[o + 1], bytes[o])
    }
  }

  /// The page's interior (10 ... 190) at `ppu` device pixels a unit.
  /// The lifted selection is drawn as on the screen (a screenshot, `renderRegion`, leaves it out).
  func render(ppu: Double, rect: Rect = Rect(x: 10, y: 10, width: 180, height: 180), of target: Page? = nil) throws -> Picture {
    let pending = renderer.submitRegion(scene: scene, page: (target ?? page).id, rect: rect, pixelsPerUnit: ppu, showingSelection: true)
    let image = try XCTUnwrap(pending?.finish())
    return Picture(width: image.width, height: image.height, bytes: image.bytes, origin: rect.origin, pixelsPerUnit: ppu)
  }

  /// What a pixel at the page point `p` should be: the picture's colour inside any image (the topmost), the paper outside all.
  func expected(_ p: Vec2, images: [ImageItem]) -> (UInt8, UInt8, UInt8) {
    for item in images.reversed() {
      let q = item.local(p)
      if abs(q.x) <= item.width / 2, abs(q.y) <= item.height / 2 {
        return PatternPixelSource.quadrant(u: q.x / item.width + 0.5, v: q.y / item.height + 0.5)
      }
    }
    return (Self.paper, Self.paper, Self.paper)
  }

  /// How far a point is from every edge of the image and of the quadrant boundaries, in page units (a pixel near one is a blend).
  static func clearance(_ p: Vec2, of item: ImageItem) -> Double {
    let q = item.local(p)
    return min(item.width / 2 - abs(q.x), item.height / 2 - abs(q.y), abs(q.x), abs(q.y))
  }
}

/// The bytes of a small quadrant picture as a file (PNG or JPEG), optionally with an EXIF orientation.
enum TestImageFiles {
  static func make(width: Int, height: Int, type: String = "public.png", orientation: Int? = nil, alpha: Bool = false) -> Data {
    var bytes = [UInt8](repeating: 255, count: width * height * 4)
    for y in 0..<height {
      for x in 0..<width {
        let (r, g, b) = PatternPixelSource.quadrant(u: (Double(x) + 0.5) / Double(width), v: (Double(y) + 0.5) / Double(height))
        let o = (y * width + x) * 4
        bytes[o] = b; bytes[o + 1] = g; bytes[o + 2] = r; bytes[o + 3] = alpha && x % 2 == 0 ? 128 : 255
        if alpha && x % 2 == 0 { bytes[o] = b / 2; bytes[o + 1] = g / 2; bytes[o + 2] = r / 2 }
      }
    }
    let info = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    let cg = bytes.withUnsafeMutableBytes { raw in
      CGContext(data: raw.baseAddress, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4, space: space, bitmapInfo: info)!.makeImage()!
    }
    let out = NSMutableData()
    let destination = CGImageDestinationCreateWithData(out, type as CFString, 1, nil)!
    var properties: [CFString: Any] = [:]
    if let orientation { properties[kCGImagePropertyOrientation] = orientation }
    CGImageDestinationAddImage(destination, cg, properties as CFDictionary)
    CGImageDestinationFinalize(destination)
    return out as Data
  }
}
