import XCTest
import Metal
import simd
import InkCore
@testable import InkRender

/// The eraser's ring is drawn in page units through the camera: its outer edge is `radius x zoom` points from the centre at every zoom.
final class RingRenderTests: XCTestCase {
  func renderRing(context: MetalContext, ring: ToolCursor.Ring, camera: Camera, pixelsPerPoint: Int) throws -> (size: Int, bytes: [UInt8]) {
    let w = Int(camera.viewport.x) * pixelsPerPoint, h = Int(camera.viewport.y) * pixelsPerPoint
    let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: w, height: h, mipmapped: false)
    descriptor.usage = .renderTarget
    descriptor.storageMode = .shared
    let texture = try XCTUnwrap(context.device.makeTexture(descriptor: descriptor))
    let pass = try XCTUnwrap(context.makePass(color: texture, clear: MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)))
    let commands = try XCTUnwrap(context.queue.makeCommandBuffer())
    let encoder = try XCTUnwrap(commands.makeRenderCommandEncoder(descriptor: pass))
    let renderer = try CursorRingRenderer(context: context)
    renderer.encode(ring, camera: camera, pixelsPerPoint: Float(pixelsPerPoint), into: encoder)
    encoder.endEncoding()
    commands.commit()
    commands.waitUntilCompleted()
    var bytes = [UInt8](repeating: 0, count: w * h * 4)
    texture.getBytes(&bytes, bytesPerRow: w * 4, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
    return (w, bytes)
  }

  func testTheRingsOuterEdgeIsRadiusTimesZoomFromTheCentreAtEveryZoom() throws {
    guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("no Metal device") }
    let context = try MetalContext()
    guard context.device.hasUnifiedMemory else { throw XCTSkip("readback assumes unified memory") }
    for zoom in [0.8, 1.4, 3.0, 8.0] {
      let radiusUnits = 9.0
      let viewport = Vec2(200, 200)
      let camera = Camera(centre: Vec2(300, 400), zoom: zoom, viewport: viewport)
      // A ring centred on the camera centre sits in the middle of the view whatever the zoom.
      let image = try renderRing(context: context, ring: ToolCursor.Ring(centre: Vec2(300, 400), radius: radiusUnits), camera: camera, pixelsPerPoint: 2)
      let w = image.size
      let cy = w / 2, cx = w / 2
      func red(_ x: Int, _ y: Int) -> Double { Double(image.bytes[(y * w + x) * 4 + 2]) / 255 }
      let expected = radiusUnits * zoom * 2   // device pixels
      guard expected + 8 < Double(w / 2) else { continue }
      // The outermost pixel along the row that is part of the light ring (more than half of its 0.92), right and left.
      var right = cx, left = cx
      for x in cx..<w where red(x, cy) > 0.46 { right = x }
      for x in stride(from: cx, through: 0, by: -1) where red(x, cy) > 0.46 { left = x }
      XCTAssertEqual(Double(right - cx) + 0.5, expected, accuracy: 1.1, "zoom \(zoom): right edge")
      XCTAssertEqual(Double(cx - left) - 0.5, expected, accuracy: 1.1, "zoom \(zoom): left edge")
      XCTAssertEqual((Double(right - left) + 1) / 2, expected, accuracy: 1.1, "zoom \(zoom): diameter / 2")
      XCTAssertEqual(red(cx + Int(expected) + 6, cy), 0, accuracy: 0.01, "nothing beyond the halo")
      XCTAssertEqual(red(cx, cy), 0.06, accuracy: 0.02, "a faint tint inside")
      XCTAssertGreaterThan(red(cx + Int(expected) - 1, cy), 0.8, "the ring itself is light")
    }
  }

  func testTheRingFollowsTheCameraNotTheView() throws {
    guard MTLCreateSystemDefaultDevice() != nil else { throw XCTSkip("no Metal device") }
    let context = try MetalContext()
    guard context.device.hasUnifiedMemory else { throw XCTSkip("readback assumes unified memory") }
    // The same notebook point under two cameras lands where the camera puts it.
    let ring = ToolCursor.Ring(centre: Vec2(310, 410), radius: 6)
    for centre in [Vec2(300, 400), Vec2(290, 380)] {
      let camera = Camera(centre: centre, zoom: 2, viewport: Vec2(200, 200))
      let image = try renderRing(context: context, ring: ring, camera: camera, pixelsPerPoint: 2)
      let expected = camera.viewPoint(fromNotebook: ring.centre)
      let w = image.size
      // The brightest pixel of the ring is on its circle: find the centroid of the light pixels.
      var sx = 0.0, sy = 0.0, n = 0.0
      for y in 0..<w { for x in 0..<w where image.bytes[(y * w + x) * 4 + 2] > 200 { sx += Double(x); sy += Double(y); n += 1 } }
      XCTAssertGreaterThan(n, 10)
      XCTAssertEqual(sx / n / 2, expected.x, accuracy: 0.6)
      XCTAssertEqual(sy / n / 2, expected.y, accuracy: 0.6)
    }
  }
}
