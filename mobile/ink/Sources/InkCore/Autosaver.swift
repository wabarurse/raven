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
public final class Autosaver: StrokeStoreObserver, DocumentObserver {
  public let storage: NotebookStorage
  private let document: Document
  private let store: StrokeStore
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

  public init(storage: NotebookStorage, document: Document, store: StrokeStore, delay: TimeInterval = 1.0, maximumDelay: TimeInterval = 5.0) {
    self.storage = storage
    self.document = document
    self.store = store
    self.delay = delay
    self.maximumDelay = maximumDelay
    queue = DispatchQueue(label: "ink.autosave", qos: .utility)
    store.observers.add(self)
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

  public func document(_ document: Document, didChange change: DocumentChange) {
    switch change {
    case .pageAdded, .pageChanged, .newPageTemplateChanged:
      // The manifest holds every page's template and the template of pages added next.
      manifestDirty = true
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
    var snapshots: [PageID: [Stroke]] = [:]
    for id in dirty where !store.unreadablePages.contains(id) { snapshots[id] = store.strokes(on: id)?.strokes ?? [] }
    dirty.removeAll()
    manifestDirty = false
    firstDirty = nil
    token += 1
    let storage = storage
    queue.async { [weak self] in
      var failure: String?
      do { try storage.write(pages: pages, strokes: snapshots, newPageTemplate: newPageTemplate) } catch { failure = "\(error)" }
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
