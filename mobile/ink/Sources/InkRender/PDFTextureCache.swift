import Foundation
import Metal
import InkCore

/// What a texture of the PDF cache is of: the whole raster of a page, or one tile of it.
public struct PDFTextureKey: Hashable {
  public let page: PDFPageRef
  /// nil: the whole-page raster.
  public let tile: PDFTileKey?

  public init(page: PDFPageRef, tile: PDFTileKey? = nil) {
    self.page = page
    self.tile = tile
  }

  public static func whole(_ page: PDFPageRef) -> PDFTextureKey { PDFTextureKey(page: page) }
}

/// What the cache holds and has done, for the HUD and the tests.
public struct PDFTextureStatistics: Equatable {
  public var textures = 0
  public var tiles = 0
  public var bytes = 0
  public var pending = 0
  public var waiting = 0
  public var rasters = 0
  public var failures = 0
  public var lastRasterMs = 0.0
  public var evictions = 0
  /// The most bytes the cache has held at any moment since launch (a texture landing counts the moment it lands).
  public var peakBytes = 0

  public init() {}
}

/// The GPU textures of the PDF pages: the whole raster of each page in view and its neighbours, and tiles of the pages in view at the
/// zoom they are seen at (the scheme is `PDFTileScheme`), made off the main thread, kept within a memory budget.
///
/// **Memory.** 160 MB, a budget of its own beside the images' 192 MB (so a notebook of pictures and PDFs holds both): mip chains included, a
/// tile is 1.44 MB (520 x 520 with the gutter), a whole-page raster of a Letter page 17 MB. At the largest zoom a view needs about 30 tiles
/// (44 MB), and a zoom between two levels briefly holds both levels' (88 MB) beside three whole pages (51 MB): the budget holds that. What the
/// frame being drawn uses is never evicted (even if that is over the budget: it never loses a texture it is drawing); the rest goes least
/// recently drawn first, and of two drawn equally long ago the finer tile first (the coarse ones are the fallback that keeps a page from ever
/// being blank), whole-page rasters last.
///
/// **Scheduling.** Every frame says what it wants (`want`) with a priority (smaller first): the whole raster of a page in view, then the tiles
/// in view nearest the middle of the screen first, then the whole rasters of the pages just outside. At the end of the frame whatever was not
/// wanted this frame and has not started is dropped, so the queue always holds what the screen needs NOW (a fling that passed a page does not
/// leave its rasters in the queue). At most two rasters run at once, off the main thread; a raster that lands wakes a frame (`onReady`) and
/// starts the next one at once. A raster that fails is not tried again (the page stays on white paper) and is counted.
public final class PDFTextureCache {
  public static let defaultBudget = 160 * 1024 * 1024
  public static let maximumConcurrentRasters = 2

  private struct Entry {
    var texture: MTLTexture
    var bytes: Int
    var lastUsed: UInt64
    /// A whole-page raster's width: a larger one asked for later replaces it (the smaller is drawn until the larger lands).
    var pixelWidth: Int
  }

  private struct Job {
    var key: PDFTextureKey
    var job: PDFRasterJob
    var priority: Double
  }

  private let device: MTLDevice
  private let queue: MTLCommandQueue
  private let source: PDFPageRasterizer
  public let budget: Int
  public let isSynchronous: Bool
  private var entries: [PDFTextureKey: Entry] = [:]
  private var running: Set<PDFTextureKey> = []
  /// The bytes the rasters under way will hold when they land.
  private var runningBytes: [PDFTextureKey: Int] = [:]
  private var failed: Set<PDFTextureKey> = []
  private var waiting: [PDFTextureKey: Job] = [:]
  private var wantedThisFrame: Set<PDFTextureKey> = []
  /// The whole-page rasters the last frame asked for or asked to keep (the pages in view and their neighbours): never evicted while
  /// another texture is, so a page next to the view is not white when it comes in. (`keep` during a frame adds to `wantedThisFrame`.)
  private var pinnedWhole: Set<PDFTextureKey> = []
  /// The last frame that drew (what it drew is never evicted, and is all a memory warning keeps).
  private var currentFrame: UInt64 = 0
  private var inFrame = false
  private let rasterQueue: DispatchQueue
  public private(set) var statistics = PDFTextureStatistics()
  /// Called on the main queue when a texture has arrived (a frame should draw it).
  public var onReady: (() -> Void)?

  /// `synchronous` rasterises on the calling thread and completes at once (tests that read pixels back).
  public init(device: MTLDevice, queue: MTLCommandQueue, source: PDFPageRasterizer, budget: Int = PDFTextureCache.defaultBudget, synchronous: Bool = false) {
    self.device = device
    self.queue = queue
    self.source = source
    self.budget = budget
    isSynchronous = synchronous
    rasterQueue = DispatchQueue(label: "ink.pdf-raster", qos: .userInitiated, attributes: .concurrent)
  }

  // MARK: Reading

  public func hasTexture(_ key: PDFTextureKey) -> Bool { entries[key] != nil }
  public func isFailed(_ key: PDFTextureKey) -> Bool { failed.contains(key) }
  public func isPending(_ key: PDFTextureKey) -> Bool { running.contains(key) || waiting[key] != nil }

  /// Every key with a texture (the tests).
  public var residentKeys: Set<PDFTextureKey> { Set(entries.keys) }

  /// Whether a texture of `bytes` more fits in the budget beside what cannot be evicted (what the current frame draws and the pinned whole
  /// pages) and what is being made: anything else would make room. Asking for what does not fit, and is not drawn, only feeds the eviction (it
  /// lands, the frame's end evicts it, the next idle moment asks again, forever: measured at the greatest zoom before the pins).
  public func hasRoom(forBytes bytes: Int) -> Bool {
    let kept = entries.reduce(0) { $0 + (isKept($1.key, $1.value) ? $1.value.bytes : 0) }
    return kept + runningBytes.values.reduce(0, +) + bytes <= budget
  }

  /// A texture that is not evicted: drawn by the current frame, or a whole-page raster pinned (in view or a neighbour).
  private func isKept(_ key: PDFTextureKey, _ entry: Entry) -> Bool {
    entry.lastUsed >= currentFrame && currentFrame > 0 || (key.tile == nil && (pinnedWhole.contains(key) || wantedThisFrame.contains(key)))
  }

  /// Keeps a whole-page raster that is resident (a neighbour of the view): it is pinned like the ones the frame asks for.
  public func keep(_ key: PDFTextureKey) {
    guard key.tile == nil, entries[key] != nil else { return }
    if inFrame { wantedThisFrame.insert(key) } else { pinnedWhole.insert(key) }
  }

  /// The texture, marking it used by `frame` (it is not evicted at the frame's end); nil if there is none (yet).
  public func texture(_ key: PDFTextureKey, frame: UInt64) -> MTLTexture? {
    guard var entry = entries[key] else { return nil }
    currentFrame = max(currentFrame, frame)
    entry.lastUsed = frame
    entries[key] = entry
    return entry.texture
  }

  // MARK: Asking

  /// The frame begins: what is wanted from now to `endFrame` is what this frame needs.
  public func beginFrame() {
    inFrame = true
    wantedThisFrame.removeAll(keepingCapacity: true)
  }

  /// Asks for a texture (a no-op if there is one, it is under way, or it failed). Priority: smaller first. Outside a frame the request
  /// is queued at once and stays until something else replaces it (the idle moment's neighbours).
  public func want(_ job: PDFRasterJob, tile: PDFTileKey?, priority: Double) {
    let key = PDFTextureKey(page: job.page, tile: tile)
    if inFrame { wantedThisFrame.insert(key) }
    if let entry = entries[key], tile != nil || entry.pixelWidth >= job.pixelWidth { return }
    if failed.contains(key) || running.contains(key) { return }
    waiting[key] = Job(key: key, job: job, priority: priority)
    if !inFrame || isSynchronous { pump() }
  }

  /// The frame ends: what it did not ask for and has not started is dropped, rasters start up to the limit, and the budget is kept.
  public func endFrame(_ frame: UInt64) {
    inFrame = false
    currentFrame = max(currentFrame, frame)
    for key in Array(waiting.keys) where !wantedThisFrame.contains(key) { waiting[key] = nil }
    pinnedWhole = Set(wantedThisFrame.filter { $0.tile == nil })
    pump()
    evict(keeping: frame)
    updateTotals()
  }

  // MARK: Rasterising

  private func pump() {
    while running.count < Self.maximumConcurrentRasters, let next = waiting.values.min(by: { $0.priority < $1.priority }) {
      waiting[next.key] = nil
      start(next)
    }
    statistics.pending = running.count
    statistics.waiting = waiting.count
  }

  private func start(_ job: Job) {
    running.insert(job.key)
    runningBytes[job.key] = ImageTextureCache.textureBytes(width: job.job.pixelWidth, height: job.job.pixelHeight)
    let work = { [source, device, queue] () -> (MTLTexture?, Double) in
      let started = ProcessInfo.processInfo.systemUptime
      guard let image = try? source.rasterize(job.job), let texture = ImageTextureCache.makeTexture(image, device: device, queue: queue) else { return (nil, 0) }
      texture.label = "pdf \(job.key.page) \(job.key.tile.map { "\($0)" } ?? "whole")"
      return (texture, (ProcessInfo.processInfo.systemUptime - started) * 1000)
    }
    if isSynchronous {
      let (texture, ms) = work()
      finish(job.key, texture: texture, ms: ms)
      return
    }
    rasterQueue.async { [weak self] in
      let (texture, ms) = work()
      DispatchQueue.main.async { self?.finish(job.key, texture: texture, ms: ms) }
    }
  }

  private func finish(_ key: PDFTextureKey, texture: MTLTexture?, ms: Double) {
    running.remove(key)
    runningBytes[key] = nil
    if let texture {
      let bytes = ImageTextureCache.textureBytes(width: texture.width, height: texture.height)
      statistics.rasters += 1
      statistics.lastRasterMs = ms
      // Room is made BEFORE the texture goes in (evicting only at a frame's end let a fling's rasters pile up between two frames: 201 MB on an
      // iPhone against 160): the least recently drawn textures the last frame did not draw go until it fits. If what is left (the last frame's own
      // textures and the pinned whole pages) leaves no room, a raster the last frame did not ask for is dropped, not kept over the budget; one it
      // did ask for (`wantedThisFrame` still holds the last frame's wants between frames) is kept (it is on the glass next frame: the visible set may be over the budget, and a visible tile is never given up).
      let replaced = entries[key]   // (an upgrade replaces what is on the glass: it is kept whatever the room)
      entries[key] = nil   // (an upgrade of a whole page: the old one is replaced, so it is not counted twice and cannot be its own victim)
      makeRoom(forBytes: bytes)
      if currentBytes + bytes > budget && replaced == nil && !wantedThisFrame.contains(key) {
        statistics.evictions += 1
      } else {
        // One frame of grace: it is not evicted before the frame that wanted it has had it.
        entries[key] = Entry(texture: texture, bytes: bytes, lastUsed: currentFrame, pixelWidth: texture.width)
      }
    } else {
      failed.insert(key)
      statistics.failures += 1
    }
    updateTotals()
    // A raster ended: the next starts at once, and (off the main thread's own call) a frame draws what landed.
    pump()
    if !isSynchronous { onReady?() }
  }

  // MARK: The budget

  private var currentBytes: Int { entries.values.reduce(0) { $0 + $1.bytes } }

  private func evict(keeping frame: UInt64) { makeRoom(forBytes: 0, frame: frame, sparingWanted: false) }

  /// Evicts until `bytes` more fit in the budget, or nothing evictable is left. Not evictable: what `frame` drew (the current frame by default),
  /// what the frame drew, the pinned whole pages, and (when a raster lands, `sparingWanted`) what the current or last frame asked for. Tiles go before whole pages (a whole page is what keeps a page from being white), each least recently drawn first,
  /// of equal age the finer tile first.
  private func makeRoom(forBytes bytes: Int, frame: UInt64? = nil, sparingWanted: Bool = true) {
    let frame = frame ?? currentFrame
    var total = currentBytes
    guard total + bytes > budget else { return }
    let victims = entries.filter { $0.value.lastUsed < frame && !((sparingWanted && wantedThisFrame.contains($0.key)) || ($0.key.tile == nil && (pinnedWhole.contains($0.key) || wantedThisFrame.contains($0.key)))) }.sorted { a, b in
      let wa = a.key.tile == nil, wb = b.key.tile == nil
      if wa != wb { return !wa }
      if a.value.lastUsed != b.value.lastUsed { return a.value.lastUsed < b.value.lastUsed }
      return (a.key.tile?.level ?? -1) > (b.key.tile?.level ?? -1)
    }
    for (key, entry) in victims where total + bytes > budget {
      total -= entry.bytes
      entries[key] = nil
      statistics.evictions += 1
    }
  }

  /// A memory warning: drops every texture the last frame did not draw (the neighbours' whole pages, tiles of other levels and places), and
  /// unpins the neighbours. What is on the glass stays: dropping it only had it rastered again at once (measured: 160 MB -> 16 MB -> 137 MB
  /// within 0.13 s), and a page in view is never white.
  public func purge() {
    for (key, entry) in entries where entry.lastUsed < currentFrame { entries[key] = nil }
    pinnedWhole.removeAll()
    waiting.removeAll()
    updateTotals()
  }

  /// The notebook left the screen (another tab came to the front): every texture goes, the ones on the glass too. A raster still running
  /// lands into an empty cache (and goes with the cache).
  public func removeAll() {
    entries.removeAll()
    pinnedWhole.removeAll()
    waiting.removeAll()
    updateTotals()
  }

  private func updateTotals() {
    statistics.textures = entries.count
    statistics.tiles = entries.keys.filter { $0.tile != nil }.count
    statistics.bytes = entries.values.reduce(0) { $0 + $1.bytes }
    statistics.peakBytes = max(statistics.peakBytes, statistics.bytes)
    statistics.pending = running.count
    statistics.waiting = waiting.count
  }
}
