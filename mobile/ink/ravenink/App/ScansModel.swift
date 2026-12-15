import UIKit
import ImageIO
import InkCore
import InkLibrary

/// The scanned-pages pool as the screens see it: the store, the scanner, and the actions on them: scan (open the scanner, keep what it returns) and delete.
/// The library's "scanned pages" section, the notebook's scan button and the "add to notebook" sheet all go through this one object. An observer of the
/// store; the screens watch it, none of them touches the files.
@MainActor
final class ScansModel: ObservableObject, ScanStoreObserver {
  let store: ScanStore
  let source: ScanSource
  /// True while the scanner is open or its pages are being kept.
  @Published private(set) var busy = false
  /// The last thing the person should read: no camera, camera access refused, a failed scan.
  @Published var notice: String?
  @Published private(set) var items: [ScanItem] = []

  private let thumbnails = NSCache<NSString, UIImage>()

  init(store: ScanStore, source: ScanSource) {
    self.store = store
    self.source = source
    items = store.items
    store.observers.add(self)
    thumbnails.countLimit = 150
  }

  nonisolated func scanStoreDidChange(_ store: ScanStore) {
    Task { @MainActor in self.items = store.items }
  }

  /// A device without a camera has no scan button (the simulator, unless a test gives it a generated scanner).
  var isSupported: Bool { source.isSupported }

  /// Opens the scanner and keeps every page it returns in the inbox (so a scan is never lost on its way to a notebook: it stays until it is added to one or
  /// discarded). Returns the kept items with their pages, in order; empty on cancel, and then, on a failure, `notice` says why.
  func scan() async -> (items: [ScanItem], pages: [ScannedPage]) {
    guard !busy else { return ([], []) }
    notice = nil
    guard source.isSupported else { notice = ScanError.noCamera.message; return ([], []) }
    busy = true
    defer { busy = false }
    do {
      let pages = try await source.scan()
      guard !pages.isEmpty else { return ([], []) }
      return (try store.add(pages), pages)
    } catch let error as ScanError {
      notice = error.message
      return ([], [])
    } catch {
      notice = "The scan failed: \(error.localizedDescription)"
      return ([], [])
    }
  }

  /// The pages of these scans went into a notebook: they leave the inbox.
  func appended(_ chosen: [ScanItem]) {
    do { try store.markAppended(chosen.map { $0.id }) } catch { notice = "Could not update the scan inbox." }
  }

  /// Scans waiting to be added to a notebook, newest session first.
  var pending: [ScanItem] { items }

  func delete(_ item: ScanItem) {
    do { try store.delete(item.id) } catch { notice = "Could not delete this scan." }
    thumbnails.removeObject(forKey: key(item, 0))
  }

  /// The kept scans as pages to import.
  func pages(for chosen: [ScanItem]) -> [ScannedPage] {
    chosen.compactMap { item in (try? store.data(for: item)).map { ScannedPage(jpeg: $0, width: item.width, height: item.height) } }
  }

  // MARK: Pictures

  private func key(_ item: ScanItem, _ side: Int) -> NSString { "\(item.id.uuidString)-\(side)" as NSString }

  /// The scan downsampled to `side` pixels on its longer side (ImageIO, off the main thread), cached.
  func image(for item: ScanItem, side: Int) async -> UIImage? {
    if let hit = thumbnails.object(forKey: key(item, side)) { return hit }
    let url = store.url(for: item)
    let made = await Task.detached(priority: .utility) { () -> UIImage? in
      guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
      let options: [CFString: Any] = [
        kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
        kCGImageSourceShouldCacheImmediately: true, kCGImageSourceThumbnailMaxPixelSize: side,
      ]
      return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary).map { UIImage(cgImage: $0) }
    }.value
    if let made { thumbnails.setObject(made, forKey: key(item, side)) }
    return made
  }
}
