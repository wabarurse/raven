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
  private var unionTexture: MTLTexture?

  /// The second colour attachment every pass has: per pixel, which stroke last drew there and how much
  /// of it that stroke covers (see `ShaderSource.strokeBody`). Integer, so it is never blended.
  public static let unionPixelFormat = MTLPixelFormat.r32Uint

  public enum Failure: Error, CustomStringConvertible {
    case noDevice
    case noQueue
    case missingFunction(String)
    case noFramebufferFetch

    public var description: String {
      switch self {
      case .noDevice: return "no Metal device"
      case .noQueue: return "could not create a command queue"
      case .missingFunction(let name): return "shader function \(name) not found"
      case .noFramebufferFetch: return "this GPU cannot read a render target in the fragment shader"
      }
    }
  }

  /// `unionFetch`: nil takes framebuffer fetch (the exact per-stroke union) where the GPU can, false makes the shaders without it (what the
  /// iOS Simulator gets: every segment composites on its own), true insists on it (throws where the GPU cannot). Tests build both.
  public init(device: MTLDevice? = MTLCreateSystemDefaultDevice(), pixelFormat: MTLPixelFormat = .bgra8Unorm, sources: [String]? = nil, unionFetch: Bool? = nil) throws {
    guard let device else { throw Failure.noDevice }
    guard let queue = device.makeCommandQueue() else { throw Failure.noQueue }
    self.device = device
    self.queue = queue
    self.pixelFormat = pixelFormat
    // Framebuffer fetch (the exact per-stroke union) first; a GPU that cannot read a render target in the
    // fragment shader (the iOS Simulator) gets the same shaders without it.
    let list = sources ?? ShaderSource.all
    // (The simulator compiles the library and refuses only the pipeline, so a pipeline is the test.)
    if unionFetch != false, let fetching = try? list.map({ try device.makeLibrary(source: $0, options: Self.options(unionFetch: true)) }),
       Self.canBuildStrokePipeline(device: device, libraries: fetching, pixelFormat: pixelFormat) {
      libraries = fetching
      exactUnion = true
    } else {
      guard unionFetch != true else { throw Failure.noFramebufferFetch }
      libraries = try list.map { try device.makeLibrary(source: $0, options: Self.options(unionFetch: false)) }
      exactUnion = false
    }
  }

  /// Whether strokes are composited as the exact union of their segments (framebuffer fetch). False on the
  /// iOS Simulator, where each segment composites on its own.
  public let exactUnion: Bool

  /// Whether the stroke fragment shader (the one that reads the union attachment) makes a pipeline on this
  /// device. True when the libraries have no stroke shader (nothing reads a render target then).
  private static func canBuildStrokePipeline(device: MTLDevice, libraries: [MTLLibrary], pixelFormat: MTLPixelFormat) -> Bool {
    guard let fragment = libraries.lazy.compactMap({ $0.makeFunction(name: "strokeSegmentFragment") }).first else { return true }
    guard let vertex = libraries.lazy.compactMap({ $0.makeFunction(name: "strokeSegmentVertex") }).first else { return true }
    let descriptor = MTLRenderPipelineDescriptor()
    descriptor.vertexFunction = vertex
    descriptor.fragmentFunction = fragment
    descriptor.colorAttachments[0].pixelFormat = pixelFormat
    descriptor.colorAttachments[1].pixelFormat = unionPixelFormat
    return (try? device.makeRenderPipelineState(descriptor: descriptor)) != nil
  }

  private static func options(unionFetch: Bool) -> MTLCompileOptions {
    let options = MTLCompileOptions()
    options.preprocessorMacros = ["INK_UNION_FETCH": NSNumber(value: unionFetch ? 1 : 0)]
    return options
  }

  /// The function called `name` from whichever library has it.
  public func function(named name: String) throws -> MTLFunction {
    for library in libraries { if let f = library.makeFunction(name: name) { return f } }
    throw Failure.missingFunction(name)
  }

  /// Premultiplied-alpha "over" pipeline for a vertex and a fragment function, built once. The
  /// page layers share `pageQuadVertex`; the ink has its own vertex functions.
  ///
  /// Every pipeline declares the union attachment, because the pass has it (Metal requires the formats
  /// to agree); only the ink's (`writesUnion`) may write it, the paper layers leave it untouched.
  public func pipeline(vertex vertexName: String = "pageQuadVertex", fragment fragmentName: String, writesUnion: Bool = false) throws -> MTLRenderPipelineState {
    let key = vertexName + "|" + fragmentName + (writesUnion ? "|union" : "")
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
    let union = descriptor.colorAttachments[1]!
    union.pixelFormat = Self.unionPixelFormat
    union.isBlendingEnabled = false
    union.writeMask = writesUnion ? .all : []
    let state = try device.makeRenderPipelineState(descriptor: descriptor)
    pipelines[key] = state
    return state
  }

  /// A render pass into `color` that clears it to `clear` and has the union attachment, cleared too and
  /// never stored: on a device it is memoryless (it lives in tile memory only), elsewhere a private
  /// texture of the same size, kept between frames.
  public func makePass(color: MTLTexture, clear: MTLClearColor, storeColor: MTLStoreAction = .store) -> MTLRenderPassDescriptor? {
    let width = color.width, height = color.height
    if unionTexture == nil || unionTexture!.width != width || unionTexture!.height != height {
      let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: Self.unionPixelFormat, width: width, height: height, mipmapped: false)
      descriptor.usage = .renderTarget
      #if os(iOS) && !targetEnvironment(simulator)
      descriptor.storageMode = .memoryless
      #else
      descriptor.storageMode = .private
      #endif
      guard let texture = device.makeTexture(descriptor: descriptor) else { return nil }
      texture.label = "stroke union"
      unionTexture = texture
    }
    let pass = MTLRenderPassDescriptor()
    pass.colorAttachments[0].texture = color
    pass.colorAttachments[0].loadAction = .clear
    pass.colorAttachments[0].storeAction = storeColor
    pass.colorAttachments[0].clearColor = clear
    pass.colorAttachments[1].texture = unionTexture
    pass.colorAttachments[1].loadAction = .clear
    pass.colorAttachments[1].storeAction = .dontCare
    pass.colorAttachments[1].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
    return pass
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
