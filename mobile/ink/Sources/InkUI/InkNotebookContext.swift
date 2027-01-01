#if canImport(UIKit)
import Foundation
import InkCore

/// Everything the notebook screen and the app's toolbar share: the notebook (document, strokes, its file), the
/// undo stack, the pen in hand and the input preferences. Built once at launch from the launch options, so the
/// toolbar (SwiftUI) and the view controller (UIKit) look at the very same objects.
public struct InkNotebookContext {
  public let options: InkLaunchOptions
  public let document: Document
  public let strokes: StrokeStore
  /// What the pages hold: the strokes and the images (the one context the tools, the commands and the renderer share).
  public let content: NotebookContent
  public var images: ImageStore { content.images }
  /// The bytes of the notebook's images (files named by their hash in the notebook's directory; memory when nothing is kept).
  public let assets: AssetStore
  /// The notebook's file; nil when nothing is kept (a test run, generated content, or a file that could not be opened).
  public let storage: NotebookStorage?
  public let commands: CommandStack
  public let configuration: PenConfigurationStore
  public let eraser: EraserConfigurationStore
  /// What the tools show on the page (the eraser's ring), and the eraser's numbers.
  public let cursor = ToolCursor()
  public let eraserStatistics = EraserStatistics()
  public let preferences: InkPreferences
  /// Why the notebook on disk could not be opened (the app then runs on an empty notebook and keeps nothing), if so.
  public let openError: String?

  public static let defaultNotebookName = "notebook"
  static let testSuite = "ravenink.uitest"
  /// The test run's settings were wiped at this launch (`-RAVENINK_FRESH`).
  private static var freshSettingsWiped = false

  public static func documentsURL(_ name: String) -> URL {
    FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent(name)
  }

  public static func notebookURL(_ name: String) -> URL { documentsURL(name + ".inkbook") }

  /// `notebookURL` is the package of a library notebook (the app opens one notebook after another; each is its own context): it is opened (or
  /// created) there whatever the launch flags say about persistence, and never deleted by `-RAVENINK_FRESH`.
  public static func open(options: InkLaunchOptions = .current, notebookURL: URL? = nil) -> InkNotebookContext {
    // A test run keeps its settings in a suite of their own (wiped by FRESH or when it keeps no notebook), so a
    // test never inherits the owner's pen and the owner never inherits a test's.
    let persistence: InkLaunchOptions.Persistence = notebookURL == nil ? options.persistence : .named("library")
    var defaults = UserDefaults.standard
    if options.uiTest, let suite = UserDefaults(suiteName: testSuite) {
      // FRESH wipes them once per launch: the app opens a context per notebook (each tab), and a wipe at every open had each tab start with
      // the default pen and "pencil only" again, whatever the run set in the tab before.
      if (options.fresh && !freshSettingsWiped) || persistence == .none { suite.removePersistentDomain(forName: testSuite) }
      if options.fresh { freshSettingsWiped = true }
      defaults = suite
    }
    let configuration = PenConfigurationStore(defaults: defaults)
    let eraser = EraserConfigurationStore(defaults: defaults)
    let preferences = InkPreferences(defaults: defaults)
    if let pencilOnly = options.pencilOnly { preferences.drawWithPencilOnly = pencilOnly }
    applyPen(options.penSettings, to: configuration)
    applyEraser(options.eraserSettings, to: eraser)

    var storage: NotebookStorage?
    var failure: String?
    var document = options.makeDocument()
    let strokes = StrokeStore()
    let images = ImageStore()
    var assets: AssetStore = MemoryAssetStore()
    switch persistence {
    case .none:
      break
    case .standard, .named:
      let name: String
      if case .named(let n) = persistence { name = n } else { name = defaultNotebookName }
      let url = notebookURL ?? Self.notebookURL(name)
      if options.fresh && notebookURL == nil { try? FileManager.default.removeItem(at: url) }
      do {
        let opened = try NotebookStorage.open(at: url, makePages: { document.pages }, newPageTemplate: document.newPageTemplate)
        document = Document(pages: opened.pages)
        // The notebook keeps its own template for pages added next; the launch default (the last pick, or
        // -RAVENINK_TEMPLATE) seeds only a notebook that has none (new, or written before manifests kept one).
        document.newPageTemplate = opened.storage.newPageTemplate ?? options.initialTemplate()
        strokes.attach(source: opened.storage)
        images.attach(source: opened.storage)
        assets = DirectoryAssetStore(notebook: url)
        storage = opened.storage
      } catch let problem {
        // Never replace a notebook that cannot be read: run on an empty one and keep nothing.
        storage = nil
        assets = MemoryAssetStore()
        document = options.makeDocument()
        failure = "could not open the notebook \(name): \(problem)"
      }
    }
    let content = NotebookContent(strokes: strokes, images: images)
    return InkNotebookContext(
      options: options, document: document, strokes: strokes, content: content, assets: assets, storage: storage, commands: CommandStack(content: content),
      configuration: configuration, eraser: eraser, preferences: preferences, openError: failure)
  }

  static func applyEraser(_ settings: [String: String], to store: EraserConfigurationStore) {
    guard !settings.isEmpty else { return }
    var c = store.configuration
    if let v = settings["size"].flatMap(Double.init) { c.size = v }
    if let mode = settings["mode"].flatMap(EraserMode.init(rawValue:)) { c.mode = mode }
    if let v = settings["autoDeselect"].flatMap(Bool.init) { c.autoDeselect = v }
    store.configuration = c
  }

  static func applyPen(_ settings: [String: String], to store: PenConfigurationStore) {
    guard !settings.isEmpty else { return }
    var c = store.configuration
    if let v = settings["thickness"].flatMap(Double.init) { c.thickness = v }
    if let v = settings["sensitivity"].flatMap(Double.init) { c.pressureSensitivity = v }
    if let v = settings["sharpness"].flatMap(Double.init) { c.tipSharpness = v }
    if let hex = settings["color"].flatMap({ UInt32($0, radix: 16) }) { c.color = InkColor(hex: hex) }
    store.configuration = c
  }
}
#endif
