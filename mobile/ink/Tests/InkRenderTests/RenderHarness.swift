import XCTest
import Metal
import simd
import InkCore
@testable import InkRender

/// Renders the ink of one page into an offscreen texture with the real pipelines and reads it back:
/// what the render tests compare with each other and with the CPU reference.
enum RenderHarness {
  struct Image {
    let size: Int
    let bytes: [UInt8]
    /// The red channel, 0...1 (the tests draw white ink on black).
    func value(_ x: Int, _ y: Int) -> Double { Double(bytes[(y * size + x) * 4 + 2]) / 255 }
  }

  /// A square page of `page` units drawn at `pixelsPerUnit` device pixels per unit, white ink on black.
  /// `resources` lets a test keep the GPU buffers between renders (what an edit must update in place); `visible` is the part of
  /// the page the layer may cull to (the whole page by default).
  static func render(context: MetalContext, store: StrokeStore, page: Page, pixelsPerUnit: Int, resources existing: StrokeRenderResources? = nil, visible: Rect? = nil) throws -> Image {
    guard context.device.hasUnifiedMemory else { throw XCTSkip("readback below assumes unified memory") }
    let resources = try existing ?? StrokeRenderResources(context: context, store: store)
    let pixels = Int(page.size.x) * pixelsPerUnit
    let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: pixels, height: pixels, mipmapped: false)
    descriptor.usage = .renderTarget
    descriptor.storageMode = .shared
    let texture = try XCTUnwrap(context.device.makeTexture(descriptor: descriptor))
    let pass = try XCTUnwrap(context.makePass(color: texture, clear: MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)))
    let commands = try XCTUnwrap(context.queue.makeCommandBuffer())
    let encoder = try XCTUnwrap(commands.makeRenderCommandEncoder(descriptor: pass))
    var uniforms = PageUniforms()
    uniforms.size = SIMD2<Float>(Float(page.size.x), Float(page.size.y))
    uniforms.viewport = uniforms.size
    uniforms.scale = 1
    uniforms.pixelsPerPoint = Float(pixelsPerUnit)
    resources.beginFrame()
    resources.encode(page: page, geometry: uniforms, visible: visible ?? Rect(origin: .zero, size: page.size), into: encoder)
    resources.endFrame()
    encoder.endEncoding()
    commands.commit()
    commands.waitUntilCompleted()
    var bytes = [UInt8](repeating: 0, count: pixels * pixels * 4)
    texture.getBytes(&bytes, bytesPerRow: pixels * 4, from: MTLRegionMake2D(0, 0, pixels, pixels), mipmapLevel: 0)
    return Image(size: pixels, bytes: bytes)
  }
}
