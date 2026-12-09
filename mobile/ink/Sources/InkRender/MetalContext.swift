import Foundation
import Metal
import QuartzCore
import InkCore

/// The Metal objects every renderer shares: device, queue, the compiled shader library and a
/// cache of pipeline states (one per fragment function). Created once per app.
public final class MetalContext {
  public let device: MTLDevice
  public let queue: MTLCommandQueue
  public let library: MTLLibrary
  public let pixelFormat: MTLPixelFormat
  private var pipelines: [String: MTLRenderPipelineState] = [:]

  public enum Failure: Error, CustomStringConvertible {
    case noDevice
    case noQueue
    case missingFunction(String)

    public var description: String {
      switch self {
      case .noDevice: return "no Metal device"
      case .noQueue: return "could not create a command queue"
      case .missingFunction(let name): return "shader function \(name) not found"
      }
    }
  }

  public init(device: MTLDevice? = MTLCreateSystemDefaultDevice(), pixelFormat: MTLPixelFormat = .bgra8Unorm) throws {
    guard let device else { throw Failure.noDevice }
    guard let queue = device.makeCommandQueue() else { throw Failure.noQueue }
    self.device = device
    self.queue = queue
    self.pixelFormat = pixelFormat
    library = try device.makeLibrary(source: ShaderSource.pages, options: nil)
  }

  /// Premultiplied-alpha "over" pipeline: the shared quad vertex function and one fragment function.
  public func pipeline(fragment name: String) throws -> MTLRenderPipelineState {
    if let cached = pipelines[name] { return cached }
    guard let vertex = library.makeFunction(name: "pageQuadVertex") else { throw Failure.missingFunction("pageQuadVertex") }
    guard let fragment = library.makeFunction(name: name) else { throw Failure.missingFunction(name) }
    let descriptor = MTLRenderPipelineDescriptor()
    descriptor.label = name
    descriptor.vertexFunction = vertex
    descriptor.fragmentFunction = fragment
    let attachment = descriptor.colorAttachments[0]!
    attachment.pixelFormat = pixelFormat
    attachment.isBlendingEnabled = true
    attachment.rgbBlendOperation = .add
    attachment.alphaBlendOperation = .add
    attachment.sourceRGBBlendFactor = .one
    attachment.sourceAlphaBlendFactor = .one
    attachment.destinationRGBBlendFactor = .oneMinusSourceAlpha
    attachment.destinationAlphaBlendFactor = .oneMinusSourceAlpha
    let state = try device.makeRenderPipelineState(descriptor: descriptor)
    pipelines[name] = state
    return state
  }

  /// A layer configured for this context (pixel format, device); the view adds it to its tree.
  public func configure(_ layer: CAMetalLayer) {
    layer.device = device
    layer.pixelFormat = pixelFormat
    layer.framebufferOnly = true
  }
}

extension SIMD4 where Scalar == Float {
  init(_ c: RGBA) {
    self.init(Float(c.r), Float(c.g), Float(c.b), Float(c.a))
  }
}

func simd2f(_ v: Vec2) -> SIMD2<Float> { SIMD2<Float>(Float(v.x), Float(v.y)) }
