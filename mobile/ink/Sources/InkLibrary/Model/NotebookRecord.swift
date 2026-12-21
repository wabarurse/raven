import Foundation
import InkCore

/// The paper colour of a notebook's first page, as far as a library needs it: a placeholder of the right colour before the cover is drawn.
public enum CoverTone: String, Codable, Equatable {
  case dark
  case light

  /// Light when the paper is bright, or is a PDF's white sheet.
  public init(page: Page) {
    if page.background.isPDF { self = .light; return }
    let f = page.paper.fill
    self = (0.2126 * f.r + 0.7152 * f.g + 0.0722 * f.b) > 0.5 ? .light : .dark
  }
}

/// What the server and this device have agreed on for one notebook, and what is left to send.
public struct SyncMark: Codable, Equatable {
  /// The server's revision of this notebook that this device last saw (0: never synced): the base of the next push.
  public var serverRevision: Int64 = 0
  /// Local changes the server has not got.
  public var dirty = true
  /// The bytes last uploaded, by name in the package (`manifest`, `pages/<id>`, `assets/<hash>`) to their SHA-256, so only what changed goes up.
  public var uploaded: [String: String] = [:]
  public var lastSyncedAt: Date?

  public init() {}
}

/// One notebook of the library: its metadata. The notebook itself (pages, ink, images, PDFs) is its package on disk
/// (`NotebookLibrary.packageURL`). A value: the library hands copies out and takes changes back through its methods.
public struct NotebookRecord: Codable, Equatable, Identifiable {
  public var id: UUID
  public var title: String
  public var createdAt: Date
  /// The device's edit clock: set when the content or the metadata changes here, kept when it arrives from the server. Last-writer-wins compares it.
  public var editedAt: Date
  public var bookmarked = false
  public var pageCount = 1
  public var coverTone = CoverTone.dark
  /// The notebook holds a PDF page (the "PDFs" section).
  public var hasPDF = false
  /// The cover is out of date (the first page changed since it was drawn).
  public var coverStale = true
  public var openedAt: Date?
  /// Set while a deletion waits for the server to be told; the package is already gone from the screen's point of view.
  public var deletedAt: Date?
  public var sync = SyncMark()
  /// The first open lands on the first page's content (a notebook imported from an infinite canvas, whose one page is big): cleared once it has.
  public var landsOnContent: Bool?
  /// The folder the notebook is in (nil: the top of the library). A folder that is not in the library (deleted, not yet pulled) counts as the top:
  /// see `NotebookLibrary.folderOf(_:)`.
  public var folderID: UUID?

  public init(id: UUID = UUID(), title: String, now: Date) {
    self.id = id
    self.title = title
    createdAt = now
    editedAt = now
  }

  public var isDeleted: Bool { deletedAt != nil }
}

/// What the library keeps about a notebook's pages, read off its document when the notebook is saved.
public struct NotebookSummary: Equatable {
  public var pageCount: Int
  public var coverTone: CoverTone
  public var hasPDF: Bool

  public init(pageCount: Int, coverTone: CoverTone, hasPDF: Bool) {
    self.pageCount = pageCount
    self.coverTone = coverTone
    self.hasPDF = hasPDF
  }

  public init(pages: [Page]) {
    self.init(pageCount: pages.count, coverTone: pages.first.map { CoverTone(page: $0) } ?? .dark, hasPDF: pages.contains { $0.background.isPDF })
  }
}
