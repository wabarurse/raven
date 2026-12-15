import Foundation

/// What changed on one page's images, for whoever draws or saves them.
public enum ImageChange: Equatable {
  /// An edit (an insert, a removal, a move: `removed` images went out and `inserted` came in at their places).
  case edited(removed: Int, inserted: Int)
  /// A page's images were read from the notebook file (not an edit: nothing to save).
  case loaded(count: Int)
  case cleared
}

public protocol ImageStoreObserver: AnyObject {
  func imageStore(_ store: ImageStore, page: PageID, didChange change: ImageChange)
}

/// Where a notebook's images come from when they are not in memory yet: its page files, read page by page (any thread; the store applies
/// the result on the main one).
public protocol PageImageSource: AnyObject {
  func hasImages(on page: PageID) -> Bool
  func readImages(for page: PageID) throws -> [ImageItem]
}

/// Every page's images, in z-order (later is on top), keyed by `PageID`: the image kind's counterpart of `StrokeStore`, smaller because
/// a page holds a handful of images, not thousands of strokes, and every change is an `ImageEdit` that undo can invert. Pages are read
/// from the notebook file on demand. Main thread only.
public final class ImageStore {
  private var pages: [PageID: [ImageItem]] = [:]
  private var revisions: [PageID: UInt64] = [:]
  private var pageObservers: [PageID: ObserverList<ImageStoreObserver>] = [:]
  public let observers = ObserverList<ImageStoreObserver>()
  private let makeRawID: () -> UInt64

  public private(set) var source: PageImageSource?
  private var settled: Set<PageID> = []
  private var loading: Set<PageID> = []
  /// Pages whose images the file could not give: they show none, are never rewritten, and are listed for the HUD.
  public private(set) var unreadablePages: Set<PageID> = []
  private let loadQueue = DispatchQueue(label: "ink.image-load", qos: .userInitiated)
  private let applyQueue: DispatchQueue

  /// `makeID` is where new ids come from (random by default; a test passes a counter).
  public init(applyQueue: DispatchQueue = .main, makeID: @escaping () -> UInt64 = { UInt64.random(in: 1...UInt64.max) }) {
    self.applyQueue = applyQueue
    makeRawID = makeID
  }

  // MARK: Lazy loading

  public func attach(source: PageImageSource) {
    removeAll()
    self.source = source
  }

  public func isLoaded(_ page: PageID) -> Bool { source == nil || settled.contains(page) }

  /// Reads the page's images now if they are not in memory (every reader and writer of a page's images calls this first).
  public func ensureLoaded(_ page: PageID) {
    guard let source, !settled.contains(page) else { return }
    settled.insert(page)
    guard source.hasImages(on: page) else { return }
    do { insertLoaded(try source.readImages(for: page), on: page) } catch { unreadablePages.insert(page) }
  }

  /// Reads these pages' images on a background queue and applies each on the main one (the pages about to scroll into view).
  public func prefetch(_ ids: [PageID]) {
    guard let source else { return }
    for page in ids where !settled.contains(page) && !loading.contains(page) && source.hasImages(on: page) {
      loading.insert(page)
      loadQueue.async { [weak self] in
        let result = Result { try source.readImages(for: page) }
        self?.applyQueue.async {
          guard let self else { return }
          self.loading.remove(page)
          guard self.source === source, !self.settled.contains(page) else { return }
          self.settled.insert(page)
          switch result {
          case .success(let images): self.insertLoaded(images, on: page)
          case .failure: self.unreadablePages.insert(page)
          }
        }
      }
    }
  }

  private func insertLoaded(_ images: [ImageItem], on page: PageID) {
    guard !images.isEmpty else { return }
    pages[page] = images
    bump(page)
    announce(.loaded(count: images.count), on: page)
  }

  // MARK: Reading

  public func images(on page: PageID) -> [ImageItem] { pages[page] ?? [] }
  public func count(on page: PageID) -> Int { pages[page]?.count ?? 0 }
  public func image(_ id: ImageID, on page: PageID) -> ImageItem? { pages[page]?.first { $0.id == id } }
  public var pagesWithImages: [PageID] { pages.filter { !$0.value.isEmpty }.map { $0.key } }
  public var totalCount: Int { pages.values.reduce(0) { $0 + $1.count } }
  /// Counts the changes of a page's images (a layer that cached something about them compares it).
  public func revision(of page: PageID) -> UInt64 { revisions[page] ?? 0 }

  /// A fresh id, never zero and not in use anywhere in memory.
  public func makeImageID() -> ImageID {
    while true {
      let id = makeRawID()
      if id != 0, !pages.values.contains(where: { $0.contains { $0.id.raw == id } }) { return ImageID(id) }
    }
  }

  // MARK: Observing

  public func addObserver(_ observer: ImageStoreObserver, for page: PageID) {
    let list = pageObservers[page] ?? ObserverList<ImageStoreObserver>()
    list.add(observer)
    pageObservers[page] = list
  }

  public func removeObserver(_ observer: ImageStoreObserver, for page: PageID) { pageObservers[page]?.remove(observer) }

  // MARK: Changing

  /// Applies an edit made earlier (its `inverse` to undo it, the edit itself to redo it). False, and nothing changed, if it no longer fits.
  @discardableResult
  public func apply(_ edit: ImageEdit, on page: PageID) -> Bool {
    ensureLoaded(page)
    guard !edit.isEmpty else { return true }
    guard let next = edit.applied(to: pages[page] ?? []) else { return false }
    pages[page] = next
    bump(page)
    announce(.edited(removed: edit.removedCount, inserted: edit.insertedCount), on: page)
    return true
  }

  /// Puts images on top of the page's own. The returned edit takes them off again (`apply(edit.inverse)`).
  @discardableResult
  public func append(_ images: [ImageItem], to page: PageID) -> ImageEdit? {
    guard !images.isEmpty else { return nil }
    ensureLoaded(page)
    let edit = ImageEdit.appending(images, toListOf: count(on: page))
    return apply(edit, on: page) ? edit : nil
  }

  @discardableResult
  public func remove(_ ids: Set<ImageID>, from page: PageID) -> ImageEdit? {
    ensureLoaded(page)
    let edit = ImageEdit.removing(ids, from: images(on: page))
    guard !edit.isEmpty, apply(edit, on: page) else { return nil }
    return edit
  }

  public func removeAll(on page: PageID) {
    ensureLoaded(page)
    guard let list = pages[page], !list.isEmpty else { return }
    pages[page] = []
    bump(page)
    announce(.cleared, on: page)
  }

  /// Every page (loading another notebook).
  public func removeAll() {
    for page in pagesWithImages { removeAll(on: page) }
    pages.removeAll()
    source = nil
    settled.removeAll()
    loading.removeAll()
    unreadablePages.removeAll()
  }

  private func bump(_ page: PageID) { revisions[page, default: 0] += 1 }

  private func announce(_ change: ImageChange, on page: PageID) {
    pageObservers[page]?.notify { $0.imageStore(self, page: page, didChange: change) }
    observers.notify { $0.imageStore(self, page: page, didChange: change) }
  }
}
