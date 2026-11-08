import ImageIO
import SwiftUI
import UIKit

/// Decodes stored page previews (`preview.png` in the blob store) into
/// downsampled thumbnails — off the main thread, cached, one decode per key.
/// The home grid's covers and the page manager's thumbs both come through
/// here (`BlobThumbnail`).
///
/// Keys are the VERSIONED file URL (`…/preview.png?v=<updated_at>`) plus the
/// pixel size, so a re-rendered page 1 gets a new key and reloads by itself;
/// the stale version of the same file is dropped from the cache when the new
/// one lands. ImageIO's thumbnail path decodes straight to the target size, so
/// a grid of many notebooks never holds full-size page bitmaps.
@MainActor
final class ThumbnailProvider {
  static let shared = ThumbnailProvider()

  private let cache = NSCache<NSString, UIImage>()
  private var inFlight: [String: Task<UIImage?, Never>] = [:]
  /// Raw file path → the cache key last stored for it (to drop stale versions).
  private var latestKey: [String: String] = [:]
  /// Decodes since launch (UI-test readout and unit tests: a cache hit never decodes).
  private(set) var decodeCount = 0

  init(costLimit: Int = 96 * 1024 * 1024) {
    cache.totalCostLimit = costLimit
  }

  static func key(_ url: String, maxPixel: Int) -> String { "\(url)#\(maxPixel)" }

  /// The cached thumbnail, if any — synchronous, so a cell scrolled back into
  /// view draws its cover on the first frame instead of flashing the placeholder.
  func cached(_ url: String?, maxPixel: Int) -> UIImage? {
    guard let url else { return nil }
    return cache.object(forKey: Self.key(url, maxPixel: maxPixel) as NSString)
  }

  /// The thumbnail for `url` (a versioned file URL), at most `maxPixel` on its
  /// longer side. Nil when there is no file (no preview yet) or it won't decode.
  func thumbnail(_ url: String?, maxPixel: Int) async -> UIImage? {
    guard let url, let file = HnotePdf.rawFileUrl(url) else { return nil }
    let key = Self.key(url, maxPixel: maxPixel)
    if let hit = cache.object(forKey: key as NSString) { return hit }
    if let running = inFlight[key] { return await running.value }
    decodeCount += 1
    let task = Task.detached(priority: .utility) { Self.decode(file, maxPixel: maxPixel) }
    inFlight[key] = task
    let image = await task.value
    inFlight[key] = nil
    if let image {
      let slot = "\(file.path)#\(maxPixel)"
      if let stale = latestKey[slot], stale != key { cache.removeObject(forKey: stale as NSString) }
      latestKey[slot] = key
      cache.setObject(image, forKey: key as NSString, cost: Self.cost(image))
    }
    return image
  }

  func removeAll() {
    cache.removeAllObjects()
    latestKey = [:]
  }

  nonisolated static func decode(_ file: URL, maxPixel: Int) -> UIImage? {
    guard let source = CGImageSourceCreateWithURL(file as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
    let options: [CFString: Any] = [
      kCGImageSourceCreateThumbnailFromImageAlways: true,
      kCGImageSourceCreateThumbnailWithTransform: true,
      kCGImageSourceShouldCacheImmediately: true, // decode here, not on first draw (main thread)
      kCGImageSourceThumbnailMaxPixelSize: maxPixel,
    ]
    guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
    return UIImage(cgImage: cg)
  }

  private static func cost(_ image: UIImage) -> Int {
    guard let cg = image.cgImage else { return 1 }
    return cg.bytesPerRow * cg.height
  }
}

/// A page preview on its template-coloured paper, loaded through
/// `ThumbnailProvider`: the template placeholder shows until the preview is
/// decoded (or for good, when the page has no preview yet). The ?v=
/// cache-buster is part of the identity, so a rewritten preview reloads.
struct BlobThumbnail: View {
  let url: String?
  let template: String?
  /// Longest side of the decoded bitmap, in pixels.
  var maxPixel = 480
  var provider: ThumbnailProvider = .shared
  /// Told whether the preview is showing (true) or the placeholder (false).
  var onLoaded: ((Bool) -> Void)? = nil
  @State private var image: UIImage?

  var body: some View {
    ZStack {
      TemplateBackground(template: template)
      // The cache answers synchronously; while a NEW version decodes the old
      // image stays up (no placeholder flash on every stroke).
      if let shown = image ?? provider.cached(url, maxPixel: maxPixel) {
        Image(uiImage: shown).resizable().scaledToFit()
      }
    }
    .task(id: url) {
      let loaded = await provider.thumbnail(url, maxPixel: maxPixel)
      guard !Task.isCancelled else { return }
      image = loaded
      onLoaded?(loaded != nil)
    }
  }
}
