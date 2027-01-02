import SwiftUI
import InkCore
import InkLibrary
import InkUI

/// The open notebook as the screen sees it: the pen, the eraser, the tool in hand, undo and redo, the page in view, the pages. It watches the
/// objects the engine's view controller uses (they are built once, in `InkNotebookContext`) and publishes what the chrome shows; the chrome's
/// buttons call back through it. One per open notebook; the app drops it (after saving) when another tab comes to the front.
enum PhotoStripMode { case picture, page }

final class NotebookScreenModel: ObservableObject, Identifiable, PenConfigurationObserver, EraserConfigurationObserver, CommandStackObserver, InkPreferencesObserver, ToolControllerObserver, DocumentObserver, CameraObserver {
  let id: UUID
  let context: InkNotebookContext
  let controller: NotebookViewController
  /// The question bar of this notebook ("Ask" in the lasso's menu).
  let askBar: AskBarModel
  @Published private(set) var configuration: PenConfiguration
  @Published private(set) var eraser: EraserConfiguration
  @Published private(set) var activeTool: ToolID
  @Published private(set) var canUndo = false
  @Published private(set) var canRedo = false
  @Published private(set) var pencilOnly: Bool
  /// The page in the middle of the screen (0-based) and the page count.
  @Published private(set) var pageIndex = 0
  @Published private(set) var pageCount: Int
  /// Bumped when the pages change (added, deleted, moved, a template switched): the page overview redraws.
  @Published private(set) var pagesRevision = 0
  @Published private(set) var template: PageTemplate?
  /// The image tool's photos in the tool row: nil while they are hidden; `.picture` puts the photo ON the page, `.page` makes it a page of its own.
  @Published var photoStrip: PhotoStripMode?
  @Published var latency = LatencyPolicy.lowLatency
  // (PDFs handed over before the screen exists are kept by the controller and imported once its view loads.)
  private var lastPage = -1

  init(id: UUID, context: InkNotebookContext, onSaved: @escaping () -> Void) {
    self.id = id
    self.context = context
    let screen = NotebookViewController(context: context, embedded: true)
    controller = screen
    askBar = MainActor.assumeIsolated { AskBarModel(controller: screen.ask) }   // the app makes this on the main thread
    configuration = context.configuration.configuration
    eraser = context.eraser.configuration
    activeTool = context.options.tool.map { ToolID($0) } ?? .pen
    pencilOnly = context.preferences.drawWithPencilOnly
    pageCount = context.document.pages.count
    template = context.document.pages.first?.background.template
    context.configuration.observers.add(self)
    context.eraser.observers.add(self)
    context.commands.observers.add(self)
    context.preferences.observers.add(self)
    context.document.observers.add(self)
    controller.tools.observers.add(self)
    controller.session.movement.cameraObservers.add(self)
    controller.onSaved = onSaved
    // A test's stand-in for a saturated pick in the system colour picker on a wide-gamut screen (Display P3 green: extended sRGB -0.51, 1.02, -0.31):
    // the same conversion the picker's bindings run.
    if context.options.uiTest, UserDefaults.standard.bool(forKey: "RAVENINK_TEST_P3_PICK") { setColour(Color(.displayP3, red: 0, green: 1, blue: 0).inkColor) }
  }

  var document: InkCore.Document { context.document }

  /// Where ask talks to (Settings' address) and what it is asking about; with no address "Ask" calls `needsAddress` (the app opens Settings).
  func configureAsk(settings: AskSettings, title: @escaping () -> String, needsAddress: @escaping () -> Void) {
    let id = self.id.uuidString.lowercased()
    MainActor.assumeIsolated { askBar.configure(settings: settings, notebook: { (id, title()) }, needsAddress: needsAddress) }
  }

  /// "Go to content": the camera on what is written on the page in view (or its top when it is empty).
  func goToContent() { controller.jumpToContent(page: max(pageIndex, 0)) }

  /// Saves the notebook now (a stroke in progress is committed first): before the tab changes, the app goes to the background or the pages are drawn.
  func close() { controller.prepareToClose() }

  /// Another tab comes to the front: saved, then what it holds of the GPU (PDF rasters, picture textures) is let go at once.
  func retire() {
    controller.prepareToClose()
    controller.releaseForClose()
  }

  // MARK: Observers

  func penConfigurationDidChange(_ store: PenConfigurationStore) { configuration = store.configuration }
  func eraserConfigurationDidChange(_ store: EraserConfigurationStore) { eraser = store.configuration }
  func toolControllerDidSelect(_ controller: ToolController) { activeTool = controller.active.identifier }
  func commandStackDidChange(_ stack: CommandStack) { canUndo = stack.canUndo; canRedo = stack.canRedo }
  func inkPreferencesDidChange(_ preferences: InkPreferences) { pencilOnly = preferences.drawWithPencilOnly }

  func document(_ document: InkCore.Document, didChange change: DocumentChange) {
    pageCount = document.pages.count
    pagesRevision += 1
    refreshPage()
  }

  func cameraDidChange(_ source: CameraSource) { refreshPage() }

  private func refreshPage() {
    let index = controller.currentPageIndex
    let current = controller.currentTemplate
    if index != pageIndex { pageIndex = index }
    if current != template { template = current }
  }

  // MARK: The chrome's calls

  func setThickness(_ v: Double) { context.configuration.configuration.thickness = v }
  func setSensitivity(_ v: Double) { context.configuration.configuration.pressureSensitivity = v }
  func setSharpness(_ v: Double) { context.configuration.configuration.tipSharpness = v }
  func setColour(_ colour: InkColor) { context.configuration.configuration.color = colour }
  func setEraserSize(_ v: Double) { context.eraser.configuration.size = v }
  func setEraserMode(_ mode: EraserMode) { context.eraser.configuration.mode = mode }
  func setEraserAutoDeselect(_ on: Bool) { context.eraser.configuration.autoDeselect = on }
  func selectTool(_ identifier: ToolID) { controller.selectTool(identifier) }
  func setPencilOnly(_ on: Bool) { context.preferences.drawWithPencilOnly = on }
  /// The gallery: the system's photo picker (a generated picture in a test run that inserts those).
  func insertImage() { controller.presentImagePicker() }
  /// Whether the image button opens the photo strip (else it goes straight to the picker: a test run with a generated picture).
  var imageButtonOpensTool: Bool { controller.imageButtonOpensTool }
  var recentPhotos: RecentPhotosModel? { controller.recentPhotos }
  func insertRecentPhoto(_ id: String) { controller.insertRecentPhoto(id: id) }
  func importPDF() { controller.presentPDFPicker() }
  func undo() { controller.undo() }
  func redo() { controller.redo() }
  /// The header's "new page" (a tap): a page after the one in view with the same paper.
  func quickNewPage() { controller.addPageAfterCurrent() }
  /// "New page > Template": a page after the one in view with this paper (which becomes the default for pages added next).
  func newPage(template: PageTemplate) { controller.addPageAfterCurrent(template: template) }
  /// "New page > Image": a page whose BACKGROUND is a picture (not a picture on a page). With the photo strip (the real app) the strip opens in its page mode
  /// (the recent photos and the gallery); without one (a test's generated picture) the picture is made a page at once.
  func newPageWithImage() {
    if controller.imageButtonOpensTool && controller.recentPhotos != nil { photoStrip = .page } else { controller.presentImagePickerForPage() }
  }
  func insertRecentPhotoAsPage(_ id: String) { controller.insertRecentPhotoAsPage(id: id) }
  func insertImageAsPage() { controller.presentImagePickerForPage() }
  func jump(to page: Int) { controller.scroll(toPage: page) }
  @discardableResult func deletePages(_ ids: Set<PageID>) -> Bool { controller.deletePages(ids: ids) }
  @discardableResult func movePage(from: Int, to: Int) -> Bool { controller.movePage(from: from, to: to) }

  @discardableResult func duplicatePages(_ ids: Set<PageID>) -> Bool { controller.duplicatePages(ids: ids) }
  /// The page overview's "Move": these pages to the end of another notebook (one undo step).
  @discardableResult func movePages(_ ids: Set<PageID>, to destination: PageTransferDestination) -> Bool { controller.movePages(ids: ids, to: destination) }

  func setLatency(_ policy: LatencyPolicy) { latency = policy; controller.latencyPolicy = policy }
}

extension Color {
  init(ink: InkColor) { self.init(red: Double(ink.red) / 255, green: Double(ink.green) / 255, blue: Double(ink.blue) / 255) }

  var inkColor: InkColor {
    var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
    UIColor(self).getRed(&r, green: &g, blue: &b, alpha: &a)
    // The system picker (the pen popover's well and the tool row's "+") hands over extended sRGB: a saturated pick on a P3 screen has
    // components below 0 and above 1, which `UInt8(_:)` traps on.
    return InkColor(extendedRed: Double(r), green: Double(g), blue: Double(b))
  }
}
