import XCTest
import Metal
import InkCore
@testable import InkRender

/// A PDF page's pixels made from a formula: a grid of flat cells (`cell` page units on a side) whose colour is a function of the cell, so a
/// pixel's expected colour is known wherever the page is looked at, however it was tiled. Never white (the paper under a PDF page is), never
/// the ground.
final class FormulaPDFRasterizer: PDFPageRasterizer {
  /// The side of a cell in page units: 0.5 is two texels at level 2 (4 pixels a unit), so any texel put in the wrong place shows.
  var cell = 0.5
  /// When set, every pixel of every tile is this colour (r, g, b); a whole-page raster is `wholeFlat`, else this too (a test that wants a gap
  /// between tiles to show gives the whole page another colour).
  var flat: (UInt8, UInt8, UInt8)?
  var wholeFlat: (UInt8, UInt8, UInt8)?
  /// When set, `rasterize` waits for it after recording the request (a raster that takes a while).
  var gate: DispatchSemaphore?
  /// Whether a job fails.
  var fails: (PDFRasterJob) -> Bool = { _ in false }
  private let lock = NSLock()
  private var started: [PDFRasterJob] = []

  var requests: [PDFRasterJob] { lock.lock(); defer { lock.unlock() }; return started }

  func rasterize(_ job: PDFRasterJob) throws -> DecodedImage {
    lock.lock(); started.append(job); lock.unlock()
    gate?.wait()
    if fails(job) { throw PDFFailure.unreadable }
    let w = job.pixelWidth, h = job.pixelHeight
    let isWhole = job.region == Rect(origin: .zero, size: job.pageSize)
    let constant = isWhole ? (wholeFlat ?? flat) : flat
    var bytes = [UInt8](repeating: 255, count: w * h * 4)
    for j in 0..<h {
      let y = job.region.minY + (Double(j) + 0.5) / Double(h) * job.region.height
      for i in 0..<w {
        let x = job.region.minX + (Double(i) + 0.5) / Double(w) * job.region.width
        let (r, g, b) = constant ?? Self.colour(x: x, y: y, cell: cell)
        let o = (j * w + i) * 4
        bytes[o] = b; bytes[o + 1] = g; bytes[o + 2] = r; bytes[o + 3] = 255
      }
    }
    return DecodedImage(width: w, height: h, bgra: bytes)
  }

  /// The colour of the cell the page point (x, y) is in: channels between 40 and 199, so never white.
  static func colour(x: Double, y: Double, cell: Double) -> (UInt8, UInt8, UInt8) {
    let ix = Int((x / cell).rounded(.down)), iy = Int((y / cell).rounded(.down))
    func channel(_ v: Int, _ mod: Int) -> UInt8 { UInt8(40 + ((v % mod) + mod) % mod) }
    return (channel(ix * 37, 160), channel(iy * 59, 160), channel((ix + iy) * 23 + 11, 160))
  }
}

/// Pumps the main run loop (rasters land there) until `condition` holds or `timeout` passes.
func spin(timeout: TimeInterval = 15, until condition: () -> Bool) -> Bool {
  let end = Date().addingTimeInterval(timeout)
  while !condition(), Date() < end { RunLoop.current.run(until: Date().addingTimeInterval(0.005)) }
  return condition()
}

/// Pages that are PDF pages, drawn through the renderer the app uses (paper, the PDF, images, ink), read back by region.
struct PDFScene {
  let context: MetalContext
  let pages: [Page]
  let content: NotebookContent
  let renderer: NotebookRenderer
  let scene: NotebookScene
  let rasterizer: PDFPageRasterizer

  static func asset(_ n: UInt8 = 1) -> AssetID { AssetID(bytes: [UInt8](repeating: n, count: 32))! }

  /// `sizes`: one PDF page of each size (page i of PDF 1).
  init(sizes: [Vec2] = [Vec2(612, 792)], rasterizer: PDFPageRasterizer, synchronous: Bool = true, budget: Int = PDFTextureCache.defaultBudget, pixels: ImagePixelSource = PatternPixelSource()) throws {
    guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("no Metal device") }
    context = try MetalContext()
    pages = sizes.enumerated().map { Page(size: $1, background: .pdf(PDFPageRef(asset: Self.asset(), index: $0))) }
    var counter: UInt64 = 0
    content = NotebookContent(strokes: StrokeStore(), images: ImageStore(makeID: { counter += 1; return counter }))
    self.rasterizer = rasterizer
    renderer = try NotebookRenderer.contentRenderer(
      context: context, content: content, pixels: pixels, pdf: rasterizer, pdfBudget: budget, synchronousImages: true, synchronousPDF: synchronous)
    scene = NotebookScene(pages: pages, layout: NotebookLayout(pages: pages))
  }

  var resources: PDFRenderResources { renderer.pdfResources! }
  var cache: PDFTextureCache { resources.textureCache }

  /// `rect` of page `index` at `ppu` device pixels a page unit.
  func render(_ rect: Rect, ppu: Double, page index: Int = 0) throws -> ImageScene.Picture {
    let pending = renderer.submitRegion(scene: scene, page: pages[index].id, rect: rect, pixelsPerUnit: ppu, showingSelection: true)
    let image = try XCTUnwrap(pending?.finish())
    return ImageScene.Picture(width: image.width, height: image.height, bytes: image.bytes, origin: rect.origin, pixelsPerUnit: ppu)
  }

  /// Every pixel of `picture` against the formula at the pixel's centre. Returns how many differ by more than `tolerance`, and the first.
  static func mismatches(_ picture: ImageScene.Picture, cell: Double, tolerance: Int = 1, skipNearEdges edge: Double = 0) -> (count: Int, first: String) {
    var count = 0
    var first = ""
    for j in 0..<picture.height {
      let y = picture.origin.y + (Double(j) + 0.5) / picture.pixelsPerUnit
      for i in 0..<picture.width {
        let x = picture.origin.x + (Double(i) + 0.5) / picture.pixelsPerUnit
        if edge > 0 {
          let fx = x / cell - (x / cell).rounded(.down), fy = y / cell - (y / cell).rounded(.down)
          let dx = min(fx, 1 - fx) * cell, dy = min(fy, 1 - fy) * cell
          if dx < edge || dy < edge { continue }
        }
        let want = FormulaPDFRasterizer.colour(x: x, y: y, cell: cell)
        let o = (j * picture.width + i) * 4
        let got = (picture.bytes[o + 2], picture.bytes[o + 1], picture.bytes[o])
        if abs(Int(got.0) - Int(want.0)) > tolerance || abs(Int(got.1) - Int(want.1)) > tolerance || abs(Int(got.2) - Int(want.2)) > tolerance {
          count += 1
          if first.isEmpty { first = "pixel (\(i), \(j)) = page (\(x), \(y)): got \(got), wanted \(want)" }
        }
      }
    }
    return (count, first)
  }
}
