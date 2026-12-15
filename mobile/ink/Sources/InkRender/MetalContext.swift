import Foundation
import Metal
import QuartzCore
import InkCore

/// The Metal objects every renderer shares: device, queue, the compiled shader libraries (one per
/// source: paper, ink) and a cache of pipeline states keyed by their vertex and fragment
/// functions. Created once per app.
public final class MetalContext {
  public let device: MTLDevice
  public let queue: MTLCommandQueue
  public let libraries: [MTLLibrary]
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

  public init(device: MTLDevice? = MTLCreateSystemDefaultDevice(), pixelFormat: MTLPixelFormat = .bgra8Unorm, sources: [String]? = nil) throws {
    guard let device else { throw Failure.noDevice }
    guard let queue = device.makeCommandQueue() else { throw Failure.noQueue }
    self.device = device
    self.queue = queue
    self.pixelFormat = pixelFormat
    libraries = try (sources ?? ShaderSource.all).map { try device.makeLibrary(source: $0, options: nil) }
  }

  /// The function called `name` from whichever library has it.
  public func function(named name: String) throws -> MTLFunction {
    for library in libraries { if let f = library.makeFunction(name: name) { return f } }
    throw Failure.missingFunction(name)
  }

  /// Premultiplied-alpha "over" pipeline for a vertex and a fragment function, built once. The
  /// page layers share `pageQuadVertex`; the ink has its own vertex functions.
  public func pipeline(vertex vertexName: String = "pageQuadVertex", fragment fragmentName: String) throws -> MTLRenderPipelineState {
    let key = vertexName + "|" + fragmentName
    if let cached = pipelines[key] { return cached }
    let descriptor = MTLRenderPipelineDescriptor()
    descriptor.label = key
    descriptor.vertexFunction = try function(named: vertexName)
    descriptor.fragmentFunction = try function(named: fragmentName)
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
    pipelines[key] = state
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
