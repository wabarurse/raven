import Foundation

/// Saves a notebook's changes: after a quiet moment, off the main thread, only the pages that changed.
///
/// It watches the stroke store and the document. A change marks its page dirty and (re)arms a timer
/// (`delay` after the last change, but never later than `maximumDelay` after the first unsaved one, so
/// a long writing session still saves). When it fires, `flush` takes what is dirty on the main thread
/// (each page's stroke list is an array value: copying it shares storage, so this is O(dirty pages),
/// not O(strokes)) and hands it to the storage queue, where the page files are encoded and written
/// atomically, then the manifest. Pen-up costs a set insertion and a timer.
///
/// A template switch (of a page, or of the template of pages added next) is an edit of the manifest.
///
/// Not an edit, so not saved: the live stroke (until pen-up folds it into the page) and strokes read
/// from the file.
public final class Autosaver: StrokeStoreObserver, ImageStoreObserver, DocumentObserver {
  public let storage: NotebookStorage
  private let document: Document
  private let store: StrokeStore
  private let images: ImageStore?
  public var delay: TimeInterval
  public var maximumDelay: TimeInterval
  private let queue: DispatchQueue

  private var dirty: Set<PageID> = []
  private var manifestDirty = false
  private var firstDirty: TimeInterval?
  private var token = 0
  /// Writes completed (main thread).
  public private(set) var saves = 0
  /// The last write's error, if it failed (the next successful write clears it).
  public private(set) var lastError: String?
  /// Called on the main thread after each completed write.
  public var onSaved: (() -> Void)?

  public init(storage: NotebookStorage, document: Document, store: StrokeStore, images: ImageStore? = nil, delay: TimeInterval = 1.0, maximumDelay: TimeInterval = 5.0) {
    self.storage = storage
    self.document = document
    self.store = store
    self.images = images
    self.delay = delay
    self.maximumDelay = maximumDelay
    queue = DispatchQueue(label: "ink.autosave", qos: .utility)
    store.observers.add(self)
    images?.observers.add(self)
    document.observers.add(self)
  }

  public var hasUnsavedChanges: Bool { !dirty.isEmpty || manifestDirty }

  /// Pages whose file could not be read and that were edited since: their edits live in memory only. The damaged
  /// file is never replaced (writing the page would overwrite what might still be recovered with the little drawn
  /// since), so the owner can find it, and the readout and the HUD say how many there are.
  public private(set) var heldBackPages: Set<PageID> = []

  public func strokeStore(_ store: StrokeStore, page: PageID, didChange change: StrokeChange) {
    switch change {
    case .live, .loaded: return
    default:
      if store.unreadablePages.contains(page) { heldBackPages.insert(page); return }
      dirty.insert(page)
      touched()
    }
  }

  /// An edit of a page's images saves the page (its file holds the strokes and the images); a page read from the file is not an edit.
  public func imageStore(_ store: ImageStore, page: PageID, didChange change: ImageChange) {
    if case .loaded = change { return }
    if store.unreadablePages.contains(page) || self.store.unreadablePages.contains(page) { heldBackPages.insert(page); return }
    dirty.insert(page)
    touched()
  }

  public func document(_ document: Document, didChange change: DocumentChange) {
    switch change {
    case .pageAdded, .pageChanged, .newPageTemplateChanged, .pagesRemoved, .pageMoved:
      // The manifest holds every page (its template or PDF page), their order, and the template of pages added next.
      manifestDirty = true
    case .pagesInserted(let index, let count):
      manifestDirty = true
      // Pages that come back (the undo of a deletion) have no file any more (a save drops the files of pages the manifest no longer lists):
      // they are written again, with what the stores still hold of them.
      for page in document.pages[index..<min(index + count, document.pages.count)] where !store.unreadablePages.contains(page.id) { dirty.insert(page.id) }
    case .pagesReplaced:
      manifestDirty = true
      for page in document.pages where !store.unreadablePages.contains(page.id) { dirty.insert(page.id) }
    }
    touched()
  }

  private func touched() {
    let now = ProcessInfo.processInfo.systemUptime
    if firstDirty == nil { firstDirty = now }
    token += 1
    let mine = token
    let wait = min(delay, max(maximumDelay - (now - (firstDirty ?? now)), 0))
    DispatchQueue.main.asyncAfter(deadline: .now() + wait) { [weak self] in
      guard let self, self.token == mine else { return }
      self.flush()
    }
  }

  /// Starts writing what is unsaved now (main thread); returns at once. The app calls it when it leaves the foreground.
  public func flush() {
    guard hasUnsavedChanges else { return }
    let pages = document.pages
    let newPageTemplate = document.newPageTemplate
    var snapshots: [PageID: NotebookStorage.PageSnapshot] = [:]
    for id in dirty where !store.unreadablePages.contains(id) && !(images?.unreadablePages.contains(id) ?? false) {
      // A page file holds both: whichever kind was edited, the other is read first if it is not in memory (never saved as empty).
      store.ensureLoaded(id)
      images?.ensureLoaded(id)
      snapshots[id] = NotebookStorage.PageSnapshot(strokes: store.strokes(on: id)?.strokes ?? [], images: images?.images(on: id) ?? [])
    }
    dirty.removeAll()
    manifestDirty = false
    firstDirty = nil
    token += 1
    let storage = storage
    queue.async { [weak self] in
      var failure: String?
      do { try storage.write(pages: pages, content: snapshots, newPageTemplate: newPageTemplate) } catch { failure = "\(error)" }
      DispatchQueue.main.async {
        guard let self else { return }
        if let failure {
          // Keep it dirty and try again after the next quiet moment.
          self.lastError = failure
          self.dirty.formUnion(snapshots.keys)
          self.manifestDirty = true
          self.touched()
        } else {
          self.lastError = nil
          self.saves += 1
        }
        self.onSaved?()
      }
    }
  }

  /// Blocks until every write started so far has finished (before the process ends, and in tests).
  public func waitUntilWritten() { queue.sync {} }
}
