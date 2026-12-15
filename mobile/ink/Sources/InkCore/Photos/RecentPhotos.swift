import Foundation

/// What the app may read from the photo library.
public enum PhotoAccess: Equatable {
  /// Never asked: the image tool asks the first time it opens, not before.
  case notDetermined
  case authorized
  /// "Selected photos": the recents come from the user's selection.
  case limited
  /// Denied or restricted: only the system gallery (`PHPickerViewController` needs no permission).
  case denied

  public var canRead: Bool { self == .authorized || self == .limited }
}

/// The photo library as the image tool sees it (a strategy: PhotoKit on a device, a fake in tests and in UI tests). Thumbnails are small
/// encoded pictures (JPEG or PNG bytes), so the model stays free of any UI type. Every completion is called on the main queue.
public protocol PhotoLibrarySource: AnyObject {
  var access: PhotoAccess { get }
  func requestAccess(_ done: @escaping (PhotoAccess) -> Void)
  /// Newest first, at most `limit` identifiers. Asynchronous: the first read of a real library costs tens of milliseconds (measured 43-47 ms on
  /// the simulator when it ran on the main thread at notebook open), so PhotoKit is read off the main thread.
  func recentIdentifiers(limit: Int, _ done: @escaping ([String]) -> Void)
  /// A thumbnail whose longer side is `side` points (decoded at the screen's scale by the source).
  func thumbnail(for id: String, side: Double, _ done: @escaping (Data?) -> Void)
  /// The picture itself, as the library has it (HEIC, JPEG, PNG), for the importer.
  func imageData(for id: String, _ done: @escaping (Data?) -> Void)
  /// Called when the library (or the limited selection) changes.
  var onChange: (() -> Void)? { get set }
  /// Limited access: let the user pick which photos the app sees.
  func manageLimitedSelection()
}

public extension PhotoLibrarySource {
  func manageLimitedSelection() {}
}

/// One of the recent photos, its thumbnail already made.
public struct RecentPhoto: Equatable {
  public let id: String
  public let thumbnail: Data

  public init(id: String, thumbnail: Data) {
    self.id = id
    self.thumbnail = thumbnail
  }
}

/// The image tool's "newest photos": prefetched when a notebook opens (only if access was granted already: it never asks then), so the strip
/// is filled the moment the tool opens; asks for access the first time the tool opens; refreshes when the library changes. Denied: no
/// recents, the gallery entry only. Pure logic over a `PhotoLibrarySource`: main thread only, observed through `onChange`.
public final class RecentPhotosProvider {
  public static let count = 5
  /// Thumbnail side in points.
  public static let thumbnailSide = 72.0

  public private(set) var access: PhotoAccess
  public private(set) var recents: [RecentPhoto] = []
  /// The newest identifiers or their thumbnails are on their way.
  public var loading: Bool { listingInFlight || thumbnailsInFlight }
  private var listingInFlight = false
  private var thumbnailsInFlight = false
  /// Called after any change of `access`, `recents` or `loading`.
  public var onChange: (() -> Void)?
  /// How many times the library was asked for thumbnails (tests: a prefetch plus an open makes one load, not two).
  public private(set) var loads = 0

  private let source: PhotoLibrarySource
  private var loadedIdentifiers: [String] = []
  private var generation = 0
  /// The latest request for the newest identifiers (only its answer is used).
  private var listing = 0

  public init(source: PhotoLibrarySource) {
    self.source = source
    access = source.access
    source.onChange = { [weak self] in self?.reload(force: true) }
  }

  /// When a notebook opens: load the thumbnails if the library may be read, and never prompt.
  public func prefetch() {
    update(access: source.access)
    guard access.canRead else { return }
    reload(force: false)
  }

  /// When the image tool opens: asks the first time, then loads what is not loaded.
  public func prepareForPicker() {
    update(access: source.access)
    if access == .notDetermined {
      source.requestAccess { [weak self] granted in
        guard let self else { return }
        self.update(access: granted)
        guard self.access.canRead else { self.setRecents([], ids: []); return }
        self.reload(force: false)
      }
      return
    }
    guard access.canRead else {
      setRecents([], ids: [])
      return
    }
    reload(force: false)
  }

  public func imageData(for photo: RecentPhoto, _ done: @escaping (Data?) -> Void) { source.imageData(for: photo.id, done) }

  /// Limited access: the system's "select more photos" sheet (the change observer reloads the strip afterwards).
  public func manageLimitedSelection() { source.manageLimitedSelection() }

  private func update(access new: PhotoAccess) {
    guard access != new else { return }
    access = new
    onChange?()
  }

  private func setRecents(_ list: [RecentPhoto], ids: [String]) {
    recents = list
    loadedIdentifiers = ids
    thumbnailsInFlight = false
    onChange?()
  }

  private func reload(force: Bool) {
    update(access: source.access)
    guard access.canRead else {
      setRecents([], ids: [])
      return
    }
    listing += 1
    let asked = listing
    listingInFlight = true
    source.recentIdentifiers(limit: Self.count) { [weak self] ids in
      // A newer listing was asked for meanwhile: it answers instead.
      guard let self, asked == self.listing else { return }
      self.listingInFlight = false
      self.load(ids, force: force)
    }
    if listingInFlight { onChange?() }
  }

  /// Makes the thumbnails of `ids` (all of them at once), unless they are what the strip already shows.
  private func load(_ ids: [String], force: Bool) {
    guard access.canRead, force || ids != loadedIdentifiers || recents.count != ids.count else {
      onChange?()   // (the listing is over)
      return
    }
    guard !ids.isEmpty else {
      setRecents([], ids: [])
      return
    }
    generation += 1
    let mine = generation
    loads += 1
    thumbnailsInFlight = true
    onChange?()
    // All of them at once: the strip appears together, not one by one.
    var made = [Data?](repeating: nil, count: ids.count)
    var waiting = ids.count
    for (index, id) in ids.enumerated() {
      source.thumbnail(for: id, side: Self.thumbnailSide) { [weak self] data in
        guard let self, mine == self.generation else { return }
        made[index] = data
        waiting -= 1
        if waiting == 0 {
          self.setRecents(zip(ids, made).compactMap { id, data in data.map { RecentPhoto(id: id, thumbnail: $0) } }, ids: ids)
        }
      }
    }
  }
}
