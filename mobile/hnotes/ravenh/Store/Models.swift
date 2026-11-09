import Foundation

/// Handwritten notes in the exact DTO shapes the server API uses (service.go),
/// with file:// URLs in the url fields so the canvas consumes them unchanged.
enum HnoteLayout: String, Codable, CaseIterable {
  case pages
  case infinite
}

struct Hnote: Identifiable, Equatable, Hashable {
  let id: String
  var title: String?
  /// The first page's rendered preview (the cover; versioned, so it changes
  /// whenever page 1 is re-rendered). Nil until page 1 has been saved once.
  var previewUrl: String?
  var isPinned: Bool
  var layout: HnoteLayout
  var createdAt: String
  var updatedAt: String
  /// The first page's template: the cover placeholder until a preview exists.
  var coverTemplate: String? = nil
  /// When the notebook was moved to the trash; nil = live.
  var deletedAt: String? = nil

  var isTrashed: Bool { deletedAt != nil }
  var displayTitle: String { title?.isEmpty == false ? title! : "untitled" }
}

struct HnotePageImage: Identifiable, Equatable, Hashable {
  let id: String
  var x: Double
  var y: Double
  var width: Double
  var height: Double
  var rotation: Double
  var url: String
  var createdAt: String
  var updatedAt: String
}

struct HnotePage: Identifiable, Equatable, Hashable {
  let id: String
  var hnoteId: String
  var position: Int
  var drawingUrl: String?
  var previewUrl: String?
  var backgroundUrl: String?
  /// 'blank' | 'grid' (light), 'dark' | 'grid-dark' (dark), legacy 'lined'.
  /// Ignored when backgroundUrl (PDF import) is set.
  var template: String
  var images: [HnotePageImage]
  var createdAt: String
  var updatedAt: String
}

struct ImageGeometry: Equatable {
  var x: Double
  var y: Double
  var width: Double
  var height: Double
  var rotation: Double = 0
}

struct SyncStatus: Equatable {
  /// ISO timestamp of the last successful push, or nil if never pushed.
  var lastPushAt: String?
  /// Rows with unpushed changes (hnotes + pages + images + tombstones + bookmark edits).
  var pendingChanges: Int
  /// True while a push is in flight.
  var syncing: Bool
  /// Last sync error message, cleared by a successful pass.
  var lastError: String?
  /// The last error was a 401: the server wants an api token this device lacks or has wrong (Settings fixes it, retrying alone does not).
  var tokenRejected = false

  static let idle = SyncStatus(lastPushAt: nil, pendingChanges: 0, syncing: false, lastError: nil)
}

enum SyncResult: Equatable {
  case pushed(serverTime: String)
  case nothingDirty
  case alreadyRunning
}

/// Per-page background templates as the picker offers them: (blank, grid) ×
/// (light, dark). A dark fill is 'dark' or any '-dark' suffix.
struct PageTemplate: Identifiable, Hashable {
  let value: String
  let label: String
  var id: String { value }

  static let all: [PageTemplate] = [
    PageTemplate(value: "blank", label: "blank light"),
    PageTemplate(value: "grid", label: "grid light"),
    PageTemplate(value: "dark", label: "blank dark"),
    PageTemplate(value: "grid-dark", label: "grid dark"),
  ]
}

enum CanvasConstants {
  /// Local-first persist debounce: exportDrawing/exportPreview cost a render.
  static let localSaveDebounce: TimeInterval = 1.0
  /// The notebook load gate reveals the canvas anyway after this long (a bug must never leave "loading…" up forever).
  static let loadGateTimeout: TimeInterval = 4.0
  /// Push to the server this long after the last local write.
  static let pushDebounce: TimeInterval = 5.0
  /// 150 dpi matches what the server-side pdftoppm import used.
  static let pdfImportDpi: Double = 150
  static let pageAspectRatio: Double = 8.5 / 11
  static let pageMargin: Double = 16
  static let pageGap: Double = 24
  static let minZoom: Double = 0.5
  static let maxZoom: Double = 5.0
  static let defaultImageWidthFraction: Double = 0.4
  /// Screen points kept clear around the drawing when "jump to content" frames it.
  static let jumpToContentMargin: Double = 32

  /// The pen swatches (see `CanvasPalette.inks`: measured from the user's GoodNotes sample).
  static var colors: [(label: String, hex: String)] { CanvasPalette.inks }
  static let strokeWidths: [(label: String, value: Double)] = [
    ("thin", 2),
    ("medium", 5),
    ("thick", 10),
  ]
}
