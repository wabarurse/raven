import UIKit
import InkCore
import InkLibrary
import InkRender

/// Covers and page thumbnails: a page of a saved notebook drawn by the engine's own renderer (real paper colour, ruling, ink, images, PDF), kept as a
/// PNG in the caches directory under a key that changes when what is drawn does (so a stale one is never shown and an unchanged one is never redrawn),
/// and as a decoded image in memory. All drawing happens on one background queue; a screen asks and is handed the picture when it is ready.
final class PreviewService {
  private let directory: URL
  private let queue = DispatchQueue(label: "ink.previews", qos: .utility)
  private let memory = NSCache<NSString, UIImage>()
  private var renderer: PagePreviewRenderer?
  private var rendererFailed = false
  private let rendererLock = NSLock()
  /// The server's page pictures are drawn on a queue of their own, at the lowest priority, so a cover the library wants is never behind one.
  private let pictureQueue = DispatchQueue(label: "ink.pictures", qos: .background)
  private let library: NotebookLibrary

  init(library: NotebookLibrary, directory: URL? = nil) {
    self.library = library
    self.directory = directory ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("ink-previews")
    try? FileManager.default.createDirectory(at: self.directory, withIntermediateDirectories: true)
    memory.countLimit = 200
  }

  /// The cover (page 1) of a notebook at `width` pixels. The key follows the notebook's last edit.
  func cover(of record: NotebookRecord, width: Int = 440) async -> UIImage? {
    let key = "cover-\(record.id.uuidString.lowercased())-\(Int(record.editedAt.timeIntervalSince1970 * 1000))-\(width)"
    return await image(key: key, prefix: "cover-\(record.id.uuidString.lowercased())-") { renderer in
      renderer.previewPNG(notebook: self.library.packageURL(record.id), pageIndex: 0, width: width)
    }
  }

  /// The cover PNG this device has already drawn for the notebook's current state, or nil (read from the cache, never drawn here): what the sync sends the server.
  func currentCoverPNG(of record: NotebookRecord, width: Int = 440) -> Data? {
    let key = "cover-\(record.id.uuidString.lowercased())-\(Int(record.editedAt.timeIntervalSince1970 * 1000))-\(width)"
    return try? Data(contentsOf: directory.appendingPathComponent(key + ".png"))
  }

  /// One page of an open notebook (its file must be saved: the page overview saves the notebook first), `width` pixels wide.
  func thumbnail(of page: Page, in notebook: UUID, width: Int = 200) async -> UIImage? {
    let package = library.packageURL(notebook)
    let file = package.appendingPathComponent(NotebookPackage.pagesDirectory).appendingPathComponent(NotebookPackage.fileName(for: page.id))
    let attributes = try? FileManager.default.attributesOfItem(atPath: file.path)
    let stamp = ((attributes?[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0) * 1000
    let background = page.background.templateString ?? "pdf\(page.background.pdfPage?.index ?? 0)"
    let key = "page-\(page.id.raw.uuidString.lowercased())-\(Int(stamp))-\(background)-\(width)"
    return await image(key: key, prefix: "page-\(page.id.raw.uuidString.lowercased())-") { renderer in
      renderer.previewPNG(notebook: package, pageID: page.id, width: width)
    }
  }

  /// The PNG of a page as it goes to the server (`PagePictureRenderer`: about 1200 px wide, inside the server's limits), drawn off the main thread with the
  /// renderer the covers use (one at a time: the renderer holds a lock while it draws). nil: the page cannot be drawn.
  func pagePicture(notebook package: URL, page: PageID) async -> Data? {
    await withCheckedContinuation { continuation in
      pictureQueue.async { [self] in
        guard let renderer = sharedRenderer() else { continuation.resume(returning: nil); return }
        continuation.resume(returning: PagePictureRenderer(renderer: renderer).picture(notebook: package, pageID: page)?.png)
      }
    }
  }

  func forget(notebook: UUID) {
    let prefix = "cover-\(notebook.uuidString.lowercased())-"
    queue.async { [directory] in
      for name in (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? [] where name.hasPrefix(prefix) { try? FileManager.default.removeItem(at: directory.appendingPathComponent(name)) }
    }
  }

  // MARK: Internals

  private func sharedRenderer() -> PagePreviewRenderer? {
    rendererLock.lock()
    defer { rendererLock.unlock() }
    if renderer == nil && !rendererFailed {
      renderer = try? PagePreviewRenderer()
      rendererFailed = renderer == nil
    }
    return renderer
  }

  private func image(key: String, prefix: String, draw: @escaping (PagePreviewRenderer) -> Data?) async -> UIImage? {
    if let hit = memory.object(forKey: key as NSString) { return hit }
    return await withCheckedContinuation { continuation in
      queue.async { [self] in
        let file = directory.appendingPathComponent(key + ".png")
        var data = try? Data(contentsOf: file)
        if data == nil {
          if let renderer = sharedRenderer(), let drawn = draw(renderer) {
            data = drawn
            try? drawn.write(to: file, options: .atomic)
            // Older pictures of the same cover or page are of no use now.
            for name in (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? [] where name.hasPrefix(prefix) && name != key + ".png" {
              try? FileManager.default.removeItem(at: directory.appendingPathComponent(name))
            }
          }
        }
        let image = data.flatMap { UIImage(data: $0) }
        if let image { memory.setObject(image, forKey: key as NSString) }
        continuation.resume(returning: image)
      }
    }
  }
}
