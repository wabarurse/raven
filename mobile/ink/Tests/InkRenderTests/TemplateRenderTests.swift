import XCTest
import Metal
@testable import InkCore
@testable import InkRender

/// Each page template, drawn by the Metal page layers into an offscreen texture, against a CPU
/// reference that knows nothing about the shader: it supersamples the ruling (64 samples per
/// pixel per axis), applies the documented rules and blends in 8-bit sRGB like the GPU does.
///
/// The ruling rules under test:
///   - lines sit at multiples of the pitch (page width / 37.4) from the page's top-left, every
///     width a fraction of the page width (2/1688), so they scale with the page;
///   - a line is never thinner than half a point on the screen;
///   - the ruling fades out between 9 and 3 device pixels per cell (smoothstep), so a zoomed-out
///     page never moires;
///   - coverage is the exact area of the line in the pixel (an anti-aliased, stable edge).
final class TemplateRenderTests: XCTestCase {
  /// The fit on an 834 pt wide iPad: the zoom a notebook opens at.
  static let fit = 834.0 * 0.65 / 612.0
  /// The maximum zoom as a multiple of the fit on that iPad (about 9.5: `CameraLimits`).
  static let maxFactor = CameraLimits(content: Rect(x: 0, y: 0, width: 612, height: 792), viewport: Vec2(834, 1194)).maxZoom / fit
  /// (name, zoom as a multiple of the fit). 1 = opens here; below 1 is the rubber band under the
  /// minimum, down to where the ruling has faded away.
  static let zooms: [(String, Double)] = [("fit", 1), ("1.3x", 1.3), ("2x", 2), ("max", maxFactor), ("half-fit", 0.5), ("quarter-fit", 0.25), ("faded", 0.12)]

  let points = 120.0
  let scale = 2.0
  var pixels: Int { Int(points * scale) }

  private var context: MetalContext!
  private var renderer: NotebookRenderer!

  override func setUpWithError() throws {
    guard let device = MTLCreateSystemDefaultDevice() else { throw XCTSkip("no Metal device on this machine") }
    context = try MetalContext(device: device)
    renderer = try NotebookRenderer(context: context)
  }

  // MARK: Render

  struct Rendered {
    var bytes: [UInt8]   // BGRA
    var camera: Camera
    var frame: Rect      // the page, in notebook space
    var page: Page
    func rgb(_ x: Int, _ y: Int, width: Int) -> (r: Double, g: Double, b: Double) {
      let i = (y * width + x) * 4
      return (Double(bytes[i + 2]), Double(bytes[i + 1]), Double(bytes[i]))
    }
  }

  func render(_ template: PageTemplate, zoom: Double, shift: Vec2 = .zero) throws -> Rendered {
    let document = Document(pageCount: 1, template: template)
    let layout = NotebookLayout(document: document)
    let frame = layout.frames[0].rect
    let camera = Camera(centre: frame.mid + shift, zoom: zoom, viewport: Vec2(points, points))
    let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: context.pixelFormat, width: pixels, height: pixels, mipmapped: false)
    descriptor.usage = [.renderTarget, .shaderRead]
    descriptor.storageMode = context.device.hasUnifiedMemory ? .shared : .managed
    let texture = try XCTUnwrap(context.device.makeTexture(descriptor: descriptor))
    let ok = renderer.render(scene: NotebookScene(pages: document.pages, layout: layout), camera: camera, pixelsPerPoint: scale, into: texture)
    XCTAssertTrue(ok, "the frame rendered")
    var bytes = [UInt8](repeating: 0, count: pixels * pixels * 4)
    texture.getBytes(&bytes, bytesPerRow: pixels * 4, from: MTLRegionMake2D(0, 0, pixels, pixels), mipmapLevel: 0)
    return Rendered(bytes: bytes, camera: camera, frame: frame, page: document.pages[0])
  }

  // MARK: CPU reference

  /// Fraction of device pixel column/row `i` covered by lines along one axis (64 samples).
  func axisCoverage(count: Int, viewCentre: Double, pageOrigin: Double, camera: Camera, centre: Double, spacing: Double, halfWidth: Double) -> [Double] {
    let samples = 64
    return (0..<count).map { i in
      var hits = 0
      for s in 0..<samples {
        let viewPoint = (Double(i) + (Double(s) + 0.5) / Double(samples)) / scale
        let page = (viewPoint - viewCentre) / camera.zoom + centre - pageOrigin
        let nearest = (page / spacing).rounded() * spacing
        if abs(page - nearest) <= halfWidth { hits += 1 }
      }
      return Double(hits) / Double(samples)
    }
  }

  func smoothstep(_ lo: Double, _ hi: Double, _ x: Double) -> Double {
    let t = min(max((x - lo) / (hi - lo), 0), 1)
    return t * t * (3 - 2 * t)
  }

  /// The expected colour (0...255 per channel) of every device pixel, nil outside the page's interior.
  func reference(_ r: Rendered) -> [(Double, Double, Double)?] {
    let paper = r.page.paper
    let n = pixels
    var cx = [Double](repeating: 0, count: n), cy = cx
    var fade = 1.0
    var ink = RGBA(0, 0, 0, 0)
    var grid = false
    switch paper.ruling {
    case .none: break
    case .grid(let spacing, let width, let color), .lined(let spacing, let width, let color):
      if case .grid = paper.ruling { grid = true }
      ink = color
      let half = max(width, 0.5 / r.camera.zoom) / 2
      fade = smoothstep(3, 9, spacing * r.camera.zoom * scale)
      cy = axisCoverage(count: n, viewCentre: points / 2, pageOrigin: r.frame.minY, camera: r.camera, centre: r.camera.centre.y, spacing: spacing, halfWidth: half)
      if grid { cx = axisCoverage(count: n, viewCentre: points / 2, pageOrigin: r.frame.minX, camera: r.camera, centre: r.camera.centre.x, spacing: spacing, halfWidth: half) }
    }
    // The page's interior in device pixels, 3 px in from every edge (the edge has its own ramp).
    let topLeft = r.camera.viewPoint(fromNotebook: r.frame.origin) * scale
    let bottomRight = r.camera.viewPoint(fromNotebook: Vec2(r.frame.maxX, r.frame.maxY)) * scale
    var out: [(Double, Double, Double)?] = []
    out.reserveCapacity(n * n)
    for y in 0..<n {
      for x in 0..<n {
        let inside = Double(x) + 0.5 > topLeft.x + 3 && Double(x) + 0.5 < bottomRight.x - 3 && Double(y) + 0.5 > topLeft.y + 3 && Double(y) + 0.5 < bottomRight.y - 3
        guard inside else { out.append(nil); continue }
        let coverage = grid ? 1 - (1 - cx[x]) * (1 - cy[y]) : cy[y]
        let a = coverage * fade * ink.a
        func mix(_ fill: Double, _ line: Double) -> Double { ((fill + (line - fill) * a) * 255).rounded() }
        out.append((mix(paper.fill.r, ink.r), mix(paper.fill.g, ink.g), mix(paper.fill.b, ink.b)))
      }
    }
    return out
  }

  // MARK: Tests

  func testEveryTemplateMatchesTheCPUReferenceAtEveryZoom() throws {
    for template in PageTemplate.all {
      for (name, factor) in Self.zooms {
        let rendered = try render(template, zoom: Self.fit * factor)
        let expected = reference(rendered)
        var compared = 0
        var worst = 0.0
        var worstAt = ""
        for y in 0..<pixels {
          for x in 0..<pixels {
            guard let e = expected[y * pixels + x] else { continue }
            let got = rendered.rgb(x, y, width: pixels)
            let d = max(abs(got.r - e.0), abs(got.g - e.1), abs(got.b - e.2))
            compared += 1
            if d > worst { worst = d; worstAt = "(\(x), \(y)) got \(got) want \(e)" }
          }
        }
        XCTAssertGreaterThan(compared, 400, "\(template.string) at \(name): enough of the page is in view to compare")
        XCTAssertLessThanOrEqual(worst, 3, "\(template.string) at \(name): worst channel difference \(worst) at \(worstAt)")
      }
    }
  }

  func testRulingIsVisibleAtTheFitAndGoneWhenFarOut() throws {
    func contrast(_ template: PageTemplate, _ factor: Double) throws -> Double {
      let r = try render(template, zoom: Self.fit * factor)
      let fill = r.page.paper.fill
      var most = 0.0
      let expected = reference(r)
      for y in 0..<pixels { for x in 0..<pixels where expected[y * pixels + x] != nil {
        let p = r.rgb(x, y, width: pixels)
        most = max(most, abs(p.r - fill.r * 255), abs(p.g - fill.g * 255), abs(p.b - fill.b * 255))
      } }
      return most
    }
    for template in [PageTemplate.gridLight, .gridDark, .linedLight, .linedDark] {
      let atFit = try contrast(template, 1), quarter = try contrast(template, 0.25), faded = try contrast(template, 0.12)
      XCTAssertGreaterThan(atFit, 15, "\(template.string): the ruling shows at the fit")
      XCTAssertLessThan(quarter, atFit + 0.5, "\(template.string): fading, not growing, when zoomed out")
      XCTAssertLessThan(faded, 4, "\(template.string): faded away far out (no moire)")
    }
    for template in [PageTemplate.blankLight, .blankDark] {
      XCTAssertLessThanOrEqual(try contrast(template, 1), 1, "\(template.string): blank is flat")
    }
  }

  func testTheGroundBehindThePageIsTheSameForEveryTemplate() throws {
    // Far out the corner is bare ground. ravenh darkens nothing behind a dark page: neither do we.
    let ground = (r: 0x22, g: 0x22, b: 0x24)
    for template in PageTemplate.all {
      let r = try render(template, zoom: Self.fit * 0.12)
      let p = r.rgb(0, 0, width: pixels)
      XCTAssertEqual(p.r, Double(ground.r), accuracy: 1, template.string)
      XCTAssertEqual(p.g, Double(ground.g), accuracy: 1, template.string)
      XCTAssertEqual(p.b, Double(ground.b), accuracy: 1, template.string)
    }
  }

  func testTheRulingScalesWithThePageNotTheScreen() throws {
    // The same page region at 2x the zoom shows lines twice as far apart and twice as thick, in
    // device pixels: the picture at 2x is the picture at 1x enlarged. Compare line centres.
    func lineRows(_ factor: Double) throws -> [Double] {
      let r = try render(.linedLight, zoom: Self.fit * factor)
      var rows: [Double] = []
      for y in 0..<pixels {
        let p = r.rgb(pixels / 3, y, width: pixels)
        rows.append(255 - p.r)
      }
      // Centre of mass of each run of rows darker than the fill.
      var centres: [Double] = []
      var weight = 0.0, moment = 0.0
      for (y, v) in rows.enumerated() {
        if v > 1 { weight += v; moment += v * (Double(y) + 0.5) } else if weight > 0 { centres.append(moment / weight); weight = 0; moment = 0 }
      }
      return centres
    }
    let one = try lineRows(1), two = try lineRows(2)
    XCTAssertGreaterThanOrEqual(one.count, 5)
    XCTAssertGreaterThanOrEqual(two.count, 4)
    // The runs at the top and bottom of the picture may be cut by its edge: measure between the middle ones.
    let pitchOne = (one[2] - one[1]), pitchTwo = (two[2] - two[1])
    XCTAssertEqual(pitchOne, 612 / 37.4 * Self.fit * scale, accuracy: 0.1, "pitch in device pixels at the fit")
    XCTAssertEqual(pitchTwo, 2 * pitchOne, accuracy: 0.2, "twice the zoom, twice the pitch")
  }
}
