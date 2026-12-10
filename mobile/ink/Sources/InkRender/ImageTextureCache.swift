import Foundation
import Metal
import InkCore

/// What the cache holds and has done, for the HUD and the tests.
public struct ImageTextureStatistics: Equatable {
  public var textures = 0
  public var bytes = 0
  public var pending = 0
  public var decodes = 0
  public var failures = 0
  public var lastDecodeMs = 0.0
  public var evictions = 0

  public init() {}
}

/// The GPU textures of the notebook's images: made lazily, mipmapped, at a resolution that follows how large the image is on the glass,
/// kept within a memory budget and evicted least recently drawn first.
///
/// **Resolution tiers.** A picture is decoded at 512, 1024, 2048 or 4096 pixels on its longer side (never above its own size): the
/// first request is at most 1024 (a few milliseconds, so a placeholder is on screen for a frame or two, not a second); when the image is
/// shown larger than its texture, the next tier is decoded in the background and replaces the texture when it is ready, the old one drawn
/// until then (no flash, no blank). A texture is never replaced by a smaller one: zooming out keeps the sharper texture, whose mip chain
/// filters it down without shimmer, until the budget needs the room.
///
/// **Memory.** 192 MB of textures (mip chains included: a 4096 x 3072 picture is 67 MB, a 2048 one 17 MB, a 1024 one 4 MB), the plan's
/// number for an iPad Pro 2018 that iOS kills near 2 GB of footprint. Entries used by the frame being drawn are never evicted; an upgrade
/// that would not fit even after evicting everything unused is not started (the image stays at its tier). Decoding runs on two threads at
/// most, off the main one; the texture upload and its mip chain are made on the decode thread too, so the main thread only swaps a pointer.
public final class ImageTextureCache {
  public static let tiers = [512, 1024, 2048, 4096]
  public static let defaultBudget = 192 * 1024 * 1024
  /// The first decode of a picture is at most this large.
  public static let firstTier = 1024

  private struct Entry {
    var texture: MTLTexture?
    /// The tier the texture was made for (not its pixel size: a small picture is decoded below its tier).
    var tier = 0
    var bytes = 0
    var lastUsed: UInt64 = 0
    var pending: Int?
    var failed = false
  }

  private let device: MTLDevice
  private let queue: MTLCommandQueue
  private let source: ImagePixelSource
  public let budget: Int
  private var entries: [AssetID: Entry] = [:]
  private let decodeQueue: OperationQueue
  private let synchronous: Bool
  public private(set) var statistics = ImageTextureStatistics()
  /// Called on the main queue when a texture has arrived (a frame should draw it).
  public var onReady: (() -> Void)?

  /// `synchronous` decodes on the calling thread and completes at once (tests that read pixels back).
  public init(device: MTLDevice, queue: MTLCommandQueue, source: ImagePixelSource, budget: Int = ImageTextureCache.defaultBudget, synchronous: Bool = false) {
    self.device = device
    self.queue = queue
    self.source = source
    self.budget = budget
    self.synchronous = synchronous
    decodeQueue = OperationQueue()
    decodeQueue.maxConcurrentOperationCount = 2
    decodeQueue.qualityOfService = .userInitiated
    decodeQueue.name = "ink.image-decode"
  }

  // MARK: Tiers

  /// The smallest tier that holds `pixels` on the longer side, the largest when none does.
  public static func tier(forPixels pixels: Double) -> Int { tiers.first { Double($0) >= pixels } ?? tiers[tiers.count - 1] }

  /// What a picture of `pixelWidth` x `pixelHeight` is worth at most (its own size's tier).
  public static func ceilingTier(pixelWidth: Int, pixelHeight: Int) -> Int { tier(forPixels: Double(max(pixelWidth, pixelHeight))) }

  /// The memory of a texture of this size with its mip chain.
  public static func textureBytes(width: Int, height: Int) -> Int { width * height * 4 * 4 / 3 }

  // MARK: Asking

  /// The best texture there is for `asset` now (nil: none yet, draw a placeholder), asking for one at `wantTier` if the one there is smaller
  /// (or none). `frame` is the frame being drawn: what it uses is not evicted at its end.
  public func texture(for asset: AssetID, wantTier: Int, ceiling: Int, frame: UInt64) -> MTLTexture? {
    var entry = entries[asset] ?? Entry()
    entry.lastUsed = frame
    let goal = min(max(wantTier, ImageTextureCache.tiers[0]), ceiling)
    let target = entry.texture == nil ? min(goal, ImageTextureCache.firstTier) : goal
    if entry.tier < target, entry.pending == nil, !entry.failed {
      entries[asset] = entry
      // The sharpest tier up to the goal that the budget can hold (a goal that is too big for it asks for the next one down).
      var tier = target
      while tier > entry.tier, !canAfford(tier, excluding: asset) { tier = ImageTextureCache.tiers.last { $0 < tier } ?? 0 }
      if tier > entry.tier { request(asset, tier: tier) }
      entry = entries[asset] ?? entry
      entry.lastUsed = frame
    }
    entries[asset] = entry
    return entry.texture
  }

  /// Asks for a first texture of every asset in `assets` that has none (the pages about to scroll into view), without drawing.
  @discardableResult
  public func warm(_ assets: [(id: AssetID, ceiling: Int)], frame: UInt64) -> Bool {
    var asked = false
    for (id, ceiling) in assets {
      let entry = entries[id]
      if entry?.texture != nil || entry?.pending != nil || entry?.failed == true { continue }
      _ = texture(for: id, wantTier: ImageTextureCache.tiers[0], ceiling: ceiling, frame: frame)
      asked = true
    }
    return asked
  }

  public func hasTexture(for asset: AssetID) -> Bool { entries[asset]?.texture != nil }
  public func tier(of asset: AssetID) -> Int { entries[asset]?.tier ?? 0 }
  public func isPending(_ asset: AssetID) -> Bool { entries[asset]?.pending != nil }

  /// Whether an upgrade to `tier` fits the budget once every texture not used by the frame in hand has gone.
  private func canAfford(_ tier: Int, excluding asset: AssetID) -> Bool {
    let estimate = ImageTextureCache.textureBytes(width: tier, height: tier * 3 / 4)
    if tier <= ImageTextureCache.firstTier { return true }
    let current = entries[asset]?.bytes ?? 0
    // What the newest frame drew cannot be freed to make room; the rest can. A decode under way for one of those counts at the size it will
    // land at (several images of one frame asking for a sharp tier together must not all be started on the room that is there now).
    let newestFrame = entries.values.map { $0.lastUsed }.max() ?? 0
    let kept = entries.filter { $0.key != asset && $0.value.lastUsed == newestFrame }.reduce(0) { total, item in
      let landing = item.value.pending.map { ImageTextureCache.textureBytes(width: $0, height: $0 * 3 / 4) } ?? 0
      return total + max(item.value.bytes, landing)
    }
    return kept + estimate - current <= budget
  }

  // MARK: Decoding

  private func request(_ asset: AssetID, tier: Int) {
    guard var entry = entries[asset] else { return }
    entry.pending = tier
    entries[asset] = entry
    statistics.pending += 1
    let work = { [source, device, queue] () -> (MTLTexture?, Double) in
      let started = ProcessInfo.processInfo.systemUptime
      guard let decoded = try? source.decode(asset, maxSide: tier), let texture = Self.makeTexture(decoded, device: device, queue: queue) else { return (nil, 0) }
      return (texture, (ProcessInfo.processInfo.systemUptime - started) * 1000)
    }
    if synchronous {
      let (texture, ms) = work()
      finish(asset, tier: tier, texture: texture, ms: ms)
      return
    }
    decodeQueue.addOperation { [weak self] in
      let (texture, ms) = work()
      DispatchQueue.main.async { self?.finish(asset, tier: tier, texture: texture, ms: ms) }
    }
  }

  private func finish(_ asset: AssetID, tier: Int, texture: MTLTexture?, ms: Double) {
    statistics.pending = max(statistics.pending - 1, 0)
    guard var entry = entries[asset] else { return }
    entry.pending = nil
    if let texture {
      entry.texture = texture
      entry.tier = tier
      entry.bytes = ImageTextureCache.textureBytes(width: texture.width, height: texture.height)
      statistics.decodes += 1
      statistics.lastDecodeMs = ms
    } else {
      entry.failed = true
      statistics.failures += 1
    }
    entries[asset] = entry
    updateTotals()
    onReady?()
  }

  /// Uploads the pixels into a mipmapped texture and builds its chain on the GPU, waiting for it here (a decode thread, never the main one).
  static func makeTexture(_ image: DecodedImage, device: MTLDevice, queue: MTLCommandQueue) -> MTLTexture? {
    let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: image.width, height: image.height, mipmapped: true)
    descriptor.usage = .shaderRead
    descriptor.storageMode = .shared
    guard let texture = device.makeTexture(descriptor: descriptor) else { return nil }
    texture.label = "image \(image.width)x\(image.height)"
    image.bgra.withUnsafeBytes { raw in
      texture.replace(region: MTLRegionMake2D(0, 0, image.width, image.height), mipmapLevel: 0, withBytes: raw.baseAddress!, bytesPerRow: image.width * 4)
    }
    if texture.mipmapLevelCount > 1, let commands = queue.makeCommandBuffer(), let blit = commands.makeBlitCommandEncoder() {
      blit.generateMipmaps(for: texture)
      blit.endEncoding()
      commands.commit()
      commands.waitUntilCompleted()
    }
    return texture
  }

  // MARK: The end of a frame

  /// Frees least recently drawn textures (not used by `frame`) until the cache is within its budget.
  public func endFrame(_ frame: UInt64) {
    var total = entries.values.reduce(0) { $0 + $1.bytes }
    if total > budget {
      let victims = entries.filter { $0.value.texture != nil && $0.value.lastUsed < frame && $0.value.pending == nil }.sorted { $0.value.lastUsed < $1.value.lastUsed }
      for (id, entry) in victims where total > budget {
        total -= entry.bytes
        entries[id] = Entry(lastUsed: entry.lastUsed)
        statistics.evictions += 1
      }
    }
    updateTotals()
  }

  /// Drops every texture (a memory warning).
  public func purge() {
    for (id, entry) in entries where entry.pending == nil { entries[id] = Entry(lastUsed: entry.lastUsed) }
    updateTotals()
  }

  private func updateTotals() {
    statistics.textures = entries.values.filter { $0.texture != nil }.count
    statistics.bytes = entries.values.reduce(0) { $0 + $1.bytes }
  }
}
