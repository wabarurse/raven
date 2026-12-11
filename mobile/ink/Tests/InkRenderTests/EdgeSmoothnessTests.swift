import XCTest
import Metal
import simd
import ImageIO
import CoreGraphics
import UniformTypeIdentifiers
import InkCore
@testable import InkRender

/// Owner, 2026-12-11, on the iPad: "the pen strokes feel a little grainy as in like the edges arent smooth".
///
/// The cause: the Pencil's samples were read with `UITouch.location(in:)`, which UIKit rounds to the
/// screen's pixel grid (half a point on a 2x iPad), instead of `preciseLocation(in:)` (Apple, WWDC 2016
/// session 220: "without the precise locations, you will add some staircase patterns to your drawing").
/// The stroke builder fits its centre line to within 0.2 view points of the samples, finer than the
/// rounding (up to 0.25 pt per axis), so the staircase reached the ink: the edge wobbled by up to half a
/// device pixel every few pixels along a shallow line.
///
/// These tests synthesise Pencil input at 240 Hz (a little sensor jitter and force noise) along known smooth
/// paths, build the stroke with the real `StrokeBuilder` at three zooms, and measure how far the ink's edge
/// strays from a smooth curve (in device pixels at 2x), for samples as `preciseLocation` gives them and as
/// `location` gives them (rounded to half a point). `INK_EDGE_ARTIFACTS=<dir>` also writes before/after crops.
final class EdgeSmoothnessTests: XCTestCase {
  static let screenScale = 2.0
  /// iPad Pro 11 portrait at fit (542 pt of a 612-unit Letter page), zoomed out and zoomed in.
  static let zooms: [(String, Double)] = [("out", 0.6), ("fit", 542.0 / 612.0), ("in", 2.0)]

  /// A smooth path in VIEW points over time, with the Pencil's force along it.
  struct Path {
    let name: String
    let duration: Double
    let point: (Double) -> Vec2
    let force: (Double) -> Double
  }

  static let paths: [Path] = [
    // Slow handwriting-like waves, ~70 pt/s (no loops: the edge search along the normal must not meet the stroke again).
    Path(name: "slow-waves", duration: 2.0,
         point: { t in Vec2(60 + 60 * t, 80 + 14 * sin(t * 2 * .pi * 1.2) + 3 * sin(t * 5)) },
         force: { t in 0.22 + 0.04 * sin(t * 5) }),
    // A fast shallow diagonal (17 degrees), ~500 pt/s: where a staircase shows most.
    Path(name: "fast-line", duration: 0.5,
         point: { t in Vec2(40 + 480 * t, 120 + 147 * t) },
         force: { t in 0.25 + 0.03 * sin(t * 9) }),
    // A slow, nearly horizontal line (3 degrees), ~80 pt/s.
    Path(name: "slow-flat", duration: 2.5,
         point: { t in Vec2(40 + 80 * t, 60 + 4.2 * t) },
         force: { t in 0.24 + 0.02 * sin(t * 4) }),
    // A medium circle, ~150 pt/s.
    Path(name: "circle", duration: 1.6,
         point: { t in Vec2(440 + 38 * cos(t * 2 * .pi / 1.6 * 0.95), 90 + 38 * sin(t * 2 * .pi / 1.6 * 0.95)) },
         force: { t in 0.26 + 0.03 * sin(t * 7) }),
  ]

  /// Deterministic Gaussian noise.
  struct Noise {
    var state: UInt64
    mutating func uniform() -> Double {
      state = state &* 6364136223846793005 &+ 1442695040888963407
      return (Double(state >> 11) + 0.5) / Double(1 << 53)
    }
    mutating func gaussian() -> Double { sqrt(-2 * log(uniform())) * cos(2 * .pi * uniform()) }
  }

  enum Reading: String { case precise, rounded }

  /// The samples a Pencil would give along `path`: 240 Hz, 0.03 pt of position jitter, 0.006 of force noise;
  /// `rounded` rounds each position to the pixel grid as `UITouch.location(in:)` does.
  static func samples(_ path: Path, reading: Reading, seed: UInt64) -> [ViewSample] {
    var noise = Noise(state: seed)
    var out: [ViewSample] = []
    let n = Int(path.duration * 240)
    for i in 0...n {
      let t = Double(i) / 240
      var p = path.point(t) + Vec2(noise.gaussian(), noise.gaussian()) * 0.03
      if reading == .rounded { p = (p * screenScale).rounded(.toNearestOrAwayFromZero) / screenScale }
      let f = min(max(path.force(t) + noise.gaussian() * 0.006, 0), 1)
      out.append(ViewSample(position: p, time: 100 + t, force: f, hasForce: true))
    }
    return out
  }

  /// The stroke the pen tool builds from those samples at `zoom` (view = page x zoom, page origin at the view's).
  static func stroke(_ samples: [ViewSample], zoom: Double, configuration: PenConfiguration) -> Stroke {
    var builder = StrokeBuilder(settings: StrokeBuilderSettings(configuration: configuration, zoom: zoom))
    builder.append(samples.map { PenSample(point: $0.position / zoom, time: $0.time, force: $0.force, hasForce: true) })
    return Stroke(id: StrokeID(1), color: configuration.color, nodes: builder.nodes())
  }

  struct Roughness {
    var rms: Double
    var p99: Double
    var max: Double
  }

  /// How far the ink's edge strays from a smooth curve, device pixels. Walks the true path in steps of half a
  /// device pixel (ends excluded: three widths, or the taper), finds both edges along the path's normal, and
  /// takes each edge's offset minus its own Gaussian average over 2 view points (4 device pixels) either side:
  /// what is left is wobble shorter than a few pixels, the grain the eye reads as a rough edge.
  static func edgeRoughness(_ stroke: Stroke, path: Path, zoom: Double, configuration: PenConfiguration) -> Roughness {
    let devicePerUnit = zoom * screenScale
    // The true path in page units, by arc length.
    var truth: [Vec2] = []
    let fine = 4000
    for i in 0...fine { truth.append(path.point(path.duration * Double(i) / Double(fine)) / zoom) }
    var arcs = [0.0]
    for i in 1..<truth.count { arcs.append(arcs[i - 1] + simd_length(truth[i] - truth[i - 1])) }
    let total = arcs.last!
    let step = 0.5 / devicePerUnit
    let skip = max(3 * configuration.thickness, configuration.taper.length + configuration.thickness)
    let reach = 3 * configuration.thickness
    let segments = (0..<stroke.segmentCount).map { stroke.segment($0) }
    var sides: [[Double]] = [[], []]
    var s = skip
    var j = 0
    while s < total - skip {
      while arcs[j + 1] < s { j += 1 }
      let u = (s - arcs[j]) / (arcs[j + 1] - arcs[j])
      let c = truth[j] + (truth[j + 1] - truth[j]) * u
      let d = simd_normalize(truth[j + 1] - truth[j])
      let normal = Vec2(-d.y, d.x)
      let near = segments.filter { seg in
        let b = seg.bounds
        return c.x > b.minX - reach && c.x < b.maxX + reach && c.y > b.minY - reach && c.y < b.maxY + reach
      }
      func distance(_ p: Vec2) -> Double { near.reduce(Double.infinity) { min($0, StrokeGeometry.signedDistance($1, to: p)) } }
      for (k, sign) in [1.0, -1.0].enumerated() {
        var lo = 0.0, hi = reach
        for _ in 0..<26 {
          let mid = (lo + hi) / 2
          if distance(c + normal * (sign * mid)) < 0 { lo = mid } else { hi = mid }
        }
        sides[k].append((lo + hi) / 2 * devicePerUnit)
      }
      s += step
    }
    var residuals: [Double] = []
    let sigma = 4.0 / 0.5   // in steps: 4 device pixels
    let half = Int(3 * sigma)
    for e in sides {
      guard e.count > 2 * half + 1 else { continue }
      for i in half..<(e.count - half) {
        var sum = 0.0, weight = 0.0
        for k in -half...half {
          let w = exp(-0.5 * Double(k * k) / (sigma * sigma))
          sum += w * e[i + k]
          weight += w
        }
        residuals.append(e[i] - sum / weight)
      }
    }
    let sorted = residuals.map(abs).sorted()
    let rms = sqrt(residuals.reduce(0) { $0 + $1 * $1 } / Double(max(residuals.count, 1)))
    return Roughness(rms: rms, p99: sorted.isEmpty ? 0 : sorted[Int(Double(sorted.count - 1) * 0.99)], max: sorted.last ?? 0)
  }

  static let configurations: [(String, PenConfiguration)] = [
    ("default-2.2", PenConfiguration.default),
    ("thin-1", PenConfiguration(thickness: 1, colorPacked: PenConfiguration.default.colorPacked, pressureSensitivity: 0.5, tipSharpness: 0.35)),
    ("thick-6", PenConfiguration(thickness: 6, colorPacked: InkColor(hex: 0x65B4F1).packed, pressureSensitivity: 0.5, tipSharpness: 0.35)),
  ]

  /// Precise samples give an edge that strays from a smooth curve by a small fraction of a pixel; samples
  /// rounded to the pixel grid (what the app read before) give one several times rougher.
  func testPreciseSamplesGiveSmoothEdgesRoundedOnesDoNot() {
    var report = ["path\tzoom\tpen\treading\trms px\tp99 px\tmax px\tsegments"]
    var worstPrecise = 0.0
    var ratios: [Double] = []
    for path in Self.paths {
      for (zoomName, zoom) in Self.zooms {
        for (penName, configuration) in Self.configurations {
          // A 12 pt line on 28 pt waves: the crests bend tighter than its half-width, so a normal from the path
          // meets the ink of the other flank and the edge cannot be measured that way.
          if path.name == "slow-waves" && zoomName == "in" && penName == "thick-6" { continue }
          var row: [Reading: Roughness] = [:]
          for reading in [Reading.rounded, .precise] {
            let samples = Self.samples(path, reading: reading, seed: 7)
            let stroke = Self.stroke(samples, zoom: zoom, configuration: configuration)
            let r = Self.edgeRoughness(stroke, path: path, zoom: zoom, configuration: configuration)
            row[reading] = r
            report.append(String(format: "%@\t%@\t%@\t%@\t%.3f\t%.3f\t%.3f\t%d", path.name, zoomName, penName, reading.rawValue, r.rms, r.p99, r.max, stroke.segmentCount))
          }
          worstPrecise = max(worstPrecise, row[.precise]!.rms)
          ratios.append(row[.rounded]!.rms / max(row[.precise]!.rms, 1e-6))
        }
      }
    }
    let text = report.joined(separator: "\n")
    print(text)
    if let dir = ProcessInfo.processInfo.environment["INK_EDGE_ARTIFACTS"] {
      try? text.write(toFile: dir + "/edge-roughness.tsv", atomically: true, encoding: .utf8)
    }
    XCTAssertLessThan(worstPrecise, 0.08, "precise samples: the edge's short wobble is under a tenth of a pixel (rms)")
    XCTAssertGreaterThan(ratios.min()!, 2, "rounded samples are rougher in every case")
    XCTAssertGreaterThan(ratios.sorted()[ratios.count / 2], 5, "and typically several times rougher")
  }

  // MARK: Crops

  /// Renders `strokes` with the real pipeline at 2x over a page `size` units at `zoom`: coverage per pixel
  /// (white ink on black; the shader blends straight sRGB colours, so any ink over any paper is
  /// paper + (ink - paper) x coverage per channel, exactly what the drawable gets).
  static func renderCoverage(context: MetalContext, strokes: [Stroke], size: Vec2, zoom: Double) throws -> (width: Int, height: Int, coverage: [Double]) {
    let store = StrokeStore()
    let page = Page(size: size, paper: PaperTemplate.blank.makePaper())
    store.append(contentsOf: strokes.map { Stroke(id: store.makeStrokeID(), color: InkColor(hex: 0xFFFFFF), nodes: $0.nodes) }, to: page.id)
    let resources = try StrokeRenderResources(context: context, store: store)
    let width = Int((size.x * zoom * screenScale).rounded(.up)), height = Int((size.y * zoom * screenScale).rounded(.up))
    let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false)
    descriptor.usage = .renderTarget
    descriptor.storageMode = .shared
    let texture = try XCTUnwrap(context.device.makeTexture(descriptor: descriptor))
    let pass = try XCTUnwrap(context.makePass(color: texture, clear: MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)))
    let commands = try XCTUnwrap(context.queue.makeCommandBuffer())
    let encoder = try XCTUnwrap(commands.makeRenderCommandEncoder(descriptor: pass))
    var uniforms = PageUniforms()
    uniforms.size = SIMD2<Float>(Float(size.x), Float(size.y))
    uniforms.viewport = SIMD2<Float>(Float(Double(width) / screenScale), Float(Double(height) / screenScale))
    uniforms.scale = Float(zoom)
    uniforms.pixelsPerPoint = Float(screenScale)
    resources.beginFrame()
    resources.encode(page: page, geometry: uniforms, visible: Rect(origin: .zero, size: size), into: encoder)
    resources.endFrame()
    encoder.endEncoding()
    commands.commit()
    commands.waitUntilCompleted()
    var bytes = [UInt8](repeating: 0, count: width * height * 4)
    texture.getBytes(&bytes, bytesPerRow: width * 4, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
    return (width, height, (0..<(width * height)).map { Double(bytes[$0 * 4 + 2]) / 255 })
  }

  /// Ink over the dark page (#2b2b2b), as the drawable blends it, magnified `magnify` times with no smoothing.
  static func writePNG(_ coverage: [Double], width: Int, height: Int, crop: (x: Int, y: Int, w: Int, h: Int), ink: (Double, Double, Double), magnify: Int, to path: String) {
    let paper = 43.0 / 255
    let w = crop.w * magnify, h = crop.h * magnify
    var pixels = [UInt8](repeating: 255, count: w * h * 4)
    for y in 0..<h {
      for x in 0..<w {
        let sx = min(crop.x + x / magnify, width - 1), sy = min(crop.y + y / magnify, height - 1)
        let c = coverage[sy * width + sx]
        let i = (y * w + x) * 4
        pixels[i] = UInt8((paper + (ink.0 - paper) * c) * 255 + 0.5)
        pixels[i + 1] = UInt8((paper + (ink.1 - paper) * c) * 255 + 0.5)
        pixels[i + 2] = UInt8((paper + (ink.2 - paper) * c) * 255 + 0.5)
      }
    }
    let space = CGColorSpace(name: CGColorSpace.sRGB)!
    guard let ctx = CGContext(data: &pixels, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue),
          let image = ctx.makeImage(),
          let dest = CGImageDestinationCreateWithURL(URL(fileURLWithPath: path) as CFURL, UTType.png.identifier as CFString, 1, nil) else { return }
    CGImageDestinationAddImage(dest, image, nil)
    CGImageDestinationFinalize(dest)
  }

  /// Before/after crops (only with `INK_EDGE_ARTIFACTS`): the same synthetic strokes from rounded and from
  /// precise samples, rendered by the real pipeline at 2x, white and blue ink on the dark page.
  func testWriteBeforeAfterCrops() throws {
    guard let dir = ProcessInfo.processInfo.environment["INK_EDGE_ARTIFACTS"] else { throw XCTSkip("set INK_EDGE_ARTIFACTS to write crops") }
    guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("no Metal device") }
    let context = try MetalContext()
    for (zoomName, zoom) in Self.zooms {
      for (penName, configuration) in Self.configurations where penName != "thick-6" || zoomName == "fit" {
        for reading in [Reading.rounded, .precise] {
          let strokes = Self.paths.map { Self.stroke(Self.samples($0, reading: reading, seed: 7), zoom: zoom, configuration: configuration) }
          let size = Vec2(560, 300) / zoom
          let image = try Self.renderCoverage(context: context, strokes: strokes, size: size, zoom: zoom)
          let ink = configuration.color
          let rgb = (Double(ink.red) / 255, Double(ink.green) / 255, Double(ink.blue) / 255)
          // Whole sheet at 1:1, and a 4x crop of the fast shallow line and the waves.
          Self.writePNG(image.coverage, width: image.width, height: image.height, crop: (0, 0, image.width, image.height), ink: rgb, magnify: 1,
                        to: "\(dir)/sheet-\(zoomName)-\(penName)-\(reading.rawValue).png")
          let lineStart = Self.paths[1].point(0.2) * Self.screenScale
          Self.writePNG(image.coverage, width: image.width, height: image.height, crop: (Int(lineStart.x), Int(lineStart.y) - 30, 160, 90), ink: rgb, magnify: 5,
                        to: "\(dir)/line-\(zoomName)-\(penName)-\(reading.rawValue)-x5.png")
          Self.writePNG(image.coverage, width: image.width, height: image.height, crop: (100, 110, 160, 90), ink: rgb, magnify: 5,
                        to: "\(dir)/waves-\(zoomName)-\(penName)-\(reading.rawValue)-x5.png")
        }
      }
    }
  }
}

/// Measurement kept for the record (runs only with `INK_EDGE_ARTIFACTS`): the other suspect for grainy edges, the
/// shader's one-pixel linear antialiasing ramp blended in gamma space, against an 8x8 supersampled, linear-light
/// reference. 2026-12-11 (fast shallow line, default pen, fit, M-series GPU): the ramp is within 0.011 (mean) of
/// the exact pixel area; gamma-space blending sets edge pixels about 26 levels darker than linear light (a
/// uniformly crisper edge, not grain) and adds 0.4 percentage points of per-column brightness ripple, against
/// 1.6 points over 3.4 points for rounded samples. So the blend was left alone (changing it would change how
/// heavy every line looks).
final class EdgeAntialiasProbe: XCTestCase {
  func srgbToLinear(_ c: Double) -> Double { c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
  func linearToSrgb(_ c: Double) -> Double { c <= 0.0031308 ? c * 12.92 : 1.055 * pow(c, 1 / 2.4) - 0.055 }

  func testAntialiasingAgainstSupersampledReference() throws {
    for reading in [EdgeSmoothnessTests.Reading.rounded, .precise] { try probe(reading) }
  }

  func probe(_ reading: EdgeSmoothnessTests.Reading) throws {
    guard ProcessInfo.processInfo.environment["INK_EDGE_ARTIFACTS"] != nil else { throw XCTSkip("probe") }
    let context = try MetalContext()
    let zoom = 542.0 / 612.0
    let config = PenConfiguration.default
    let path = EdgeSmoothnessTests.paths[1]
    let stroke = EdgeSmoothnessTests.stroke(EdgeSmoothnessTests.samples(path, reading: reading, seed: 7), zoom: zoom, configuration: config)
    let size = Vec2(560, 300) / zoom
    let img = try EdgeSmoothnessTests.renderCoverage(context: context, strokes: [stroke], size: size, zoom: zoom)
    let dpu = zoom * 2
    let paper = 43.0 / 255, ink = 243.0 / 255
    var coverErr = 0.0, coverMax = 0.0, n = 0.0, gammaErr = 0.0, linErr = 0.0
    var colG: [Double] = [], colL: [Double] = [], colR: [Double] = []
    let x0 = Int(path.point(path.duration * 0.25).x * 2), x1 = Int(path.point(path.duration * 0.75).x * 2)
    for x in x0..<x1 {
      var sg = 0.0, sl = 0.0, sr = 0.0
      for y in 0..<img.height {
        let c = img.coverage[y * img.width + x]
        // 8x8 supersampled area coverage.
        var inside = 0.0
        let center = Vec2(Double(x) + 0.5, Double(y) + 0.5) / dpu
        if StrokeGeometry.signedDistance(stroke, to: center) > 1.5 / dpu { continue }
        for j in 0..<8 { for i in 0..<8 {
          let p = Vec2(Double(x) + (Double(i) + 0.5) / 8, Double(y) + (Double(j) + 0.5) / 8) / dpu
          if StrokeGeometry.signedDistance(stroke, to: p) < 0 { inside += 1 }
        } }
        let a = inside / 64
        let gamma = paper + (ink - paper) * c                      // what the drawable gets now (sRGB value)
        let linear = linearToSrgb(srgbToLinear(paper) + (srgbToLinear(ink) - srgbToLinear(paper)) * c)
        let reference = linearToSrgb(srgbToLinear(paper) + (srgbToLinear(ink) - srgbToLinear(paper)) * a)
        if a > 0.01 && a < 0.99 {
          coverErr += abs(c - a); coverMax = max(coverMax, abs(c - a)); n += 1
          gammaErr += abs(gamma - reference) * 255; linErr += abs(linear - reference) * 255
        }
        sg += srgbToLinear(gamma) - srgbToLinear(paper); sl += srgbToLinear(linear) - srgbToLinear(paper); sr += srgbToLinear(reference) - srgbToLinear(paper)
      }
      colG.append(sg); colL.append(sl); colR.append(sr)
    }
    func ripple(_ v: [Double]) -> Double { let m = v.reduce(0, +) / Double(v.count); return sqrt(v.reduce(0) { $0 + ($1 - m) * ($1 - m) } / Double(v.count)) / m * 100 }
    print(reading.rawValue, String(format: "edge pixels %.0f: |ramp - area| mean %.4f max %.4f; vs linear-light supersampled ref, 8-bit levels: gamma blend %.2f, linear blend %.2f", n, coverErr / n, coverMax, gammaErr / n, linErr / n))
    print(reading.rawValue, String(format: "roping (light per column, %% rms): gamma %.2f linear %.2f reference %.2f", ripple(colG), ripple(colL), ripple(colR)))
  }
}
