import Combine
import Foundation
import SwiftUI

/// One open notebook: the canvas controller, its pages, the per-page save
/// queue and the tool state. Port of the data half of HnoteScreen.svelte —
/// every canvas event lands here, is written through the repo, and the app
/// model is told so the list refreshes and a push is scheduled.
@MainActor
final class NotebookModel: ObservableObject {
  let hnoteId: String
  let app: AppModel
  let canvas: HnoteCanvasController
  /// The header's inline rename (draft + commit). Not forwarded to this
  /// model's `objectWillChange`: typing re-renders the title field alone.
  let titleEditor = TitleEditor()

  @Published private(set) var hnote: Hnote?
  @Published private(set) var pages: [HnotePage] = []
  @Published private(set) var activePageId: String?
  @Published private(set) var activePageIndex = 0
  @Published private(set) var histories: [String: (canUndo: Bool, canRedo: Bool)] = [:]
  @Published private(set) var saving = false
  /// The load gate: true once the current page's drawing, background and media
  /// are decoded and laid out (mirrors `canvas.isReady`, which `HnoteCanvasView`
  /// gates on). A page whose blob could not be read opens the gate as soon as
  /// no sync pass is running — nothing more is coming; while one runs, the
  /// placeholder shows the sync status instead.
  @Published private(set) var isReady = false
  private var subscriptions: Set<AnyCancellable> = []
  @Published var saveError: String?
  @Published var toast: String?
  /// The tool in hand. Pen and highlighter are two toolbar tools (D5), each
  /// with its own colour and width memory; the canvas sees the highlighter as
  /// PencilKit's pen tool with the marker nib.
  @Published var tool: CanvasTool = .pen {
    didSet {
      guard tool != oldValue else { return }
      previousTool = oldValue
      if oldValue.inks { lastInkTool = oldValue }
      if tool.inks { lastInkTool = tool }
      applyToolToCanvas()
    }
  }
  /// The tool before the current one ("switch to previous", auto-return).
  private(set) var previousTool: CanvasTool = .pen
  /// The last inking tool (pen or highlighter) — what the eraser toggles back to.
  private(set) var lastInkTool: CanvasTool = .pen
  /// The pen's nib (fountain / chisel / ball). An old `ravenh.nib` of
  /// "highlighter" (before the highlighter got its own tool) reads as the fountain pen.
  @Published var nib: PenNib = {
    let stored = UserDefaults.standard.string(forKey: "ravenh.nib").flatMap(PenNib.init(rawValue:)) ?? .fountain
    return stored == .highlighter ? .fountain : stored
  }() {
    didSet {
      // Compatibility: picking the marker "nib" means the highlighter tool.
      if nib == .highlighter { nib = oldValue == .highlighter ? .fountain : oldValue; tool = .highlighter; return }
      UserDefaults.standard.set(nib.rawValue, forKey: "ravenh.nib")
      if tool == .pen { canvas.setNib(nib) }
    }
  }

  /// The writing-feel preferences (eraser, auto-return, scribble, Pencil).
  let prefs: InkPreferences

  // The active tool, composed GoodNotes-style from two independent rows: the
  // selected colour × the selected width (of the tool's own sets). This device only.
  let colors: ColorPresetStore
  let highlighterColors: ColorPresetStore
  let penWidths: WidthPresetStore
  let highlighterWidths: WidthPresetStore

  /// The colour / width rows the toolbar shows: the highlighter's while it is
  /// in hand, else the pen's.
  var colorStore: ColorPresetStore { showsHighlighterRows ? highlighterColors : colors }
  var widths: WidthPresetStore { showsHighlighterRows ? highlighterWidths : penWidths }
  private var showsHighlighterRows: Bool { tool == .highlighter || (!tool.inks && lastInkTool == .highlighter) }
  var color: String { colorStore.selectedHex }
  var strokeWidth: Double { widths.selectedWidth }
  /// The ink in hand (nib + colour + width).
  var currentPen: Pen { Pen(nib: showsHighlighterRows ? .highlighter : nib, colorHex: color, width: CGFloat(strokeWidth)) }

  /// Pushes the tool and the ink that goes with it to the canvas.
  private func applyToolToCanvas() {
    canvas.setTool(tool)
    canvas.setNib(currentPen.nib)
    canvas.setColor(color)
    canvas.setStrokeWidth(strokeWidth)
  }

  /// Picks a colour swatch (and the last ink tool, if another tool was in hand).
  func selectColor(_ preset: ColorPreset) {
    if !tool.inks { tool = lastInkTool }
    colorStore.select(id: preset.id)
    canvas.setColor(color)
  }

  /// Picks a width preset (and the last ink tool, if another tool was in hand).
  func selectWidth(_ preset: WidthPreset) {
    if !tool.inks { tool = lastInkTool }
    widths.select(id: preset.id)
    canvas.setStrokeWidth(strokeWidth)
  }

  // MARK: Quick tools (auto-return, Apple Pencil)

  /// Which popover a Pencil shortcut asked the toolbar to open.
  enum ToolbarPopover: Equatable { case colors, widths }
  @Published var requestedPopover: ToolbarPopover?

  /// An eraser stroke / tap lifted or a lasso selection was dismissed: back to
  /// the previous tool when auto-return is on (off by default, D2).
  func toolUseFinished() {
    guard prefs.autoReturn, tool == .eraser || tool == .lasso else { return }
    tool = previousTool == tool ? lastInkTool : previousTool
  }

  /// A Pencil double-tap or squeeze, given the system's preferred action for it
  /// (Settings → Apple Pencil; D4: honoured unless the user turned that off).
  func pencilShortcut(_ systemAction: UIPencilPreferredAction) {
    switch prefs.shortcut(for: systemAction) {
    case .toggleEraser: tool = tool == .eraser ? (previousTool == .eraser ? lastInkTool : previousTool) : .eraser
    case .previousTool: tool = previousTool
    case .showColors: requestedPopover = .colors
    case .showInkAttributes: requestedPopover = .widths
    case .ignore: break
    }
  }

  private func applyPrefs() {
    canvas.setEraser(prefs.eraser)
    canvas.setScribbleToErase(prefs.scribbleToErase)
  }

  /// The colour wheel / picker: recolours the selected swatch.
  func editColor(_ hex: String) {
    guard let selected = colorStore.selected else { return }
    colorStore.update(id: selected.id, hex: hex)
    canvas.setColor(color)
  }

  /// The width slider: resizes the selected width preset.
  func editWidth(_ width: Double) {
    guard let selected = widths.selected else { return }
    widths.update(id: selected.id, width: width)
    canvas.setStrokeWidth(strokeWidth)
  }

  /// A new swatch next to the one in hand, selected so the wheel edits it.
  @discardableResult
  func addColor() -> ColorPreset? {
    let added = colorStore.addVariant()
    canvas.setColor(color)
    return added
  }

  func removeColor(_ preset: ColorPreset) {
    colorStore.remove(id: preset.id)
    canvas.setColor(color)
  }

  /// Where an infinite canvas was looking last time, on this device only.
  let viewports: ViewportStore
  private var saves: PageSaveQueue!
  private var composites: [String: String] = [:]
  private var creatingOverscrollPage = false
  private var pendingEdits = 0

  var infinite: Bool { hnote?.layout == .infinite }
  var title: String { hnote?.displayTitle ?? "untitled" }
  /// Image geometry is normalised to the page: (width, height) of a Letter
  /// page, or (width, width) on an infinite canvas whose height keeps changing.
  var imageUnitAspect: Double { infinite ? 1 : CanvasConstants.pageAspectRatio }
  var activePage: HnotePage? { pages.first { $0.id == activePageId } }
  var canUndo: Bool { activePageId.flatMap { histories[$0]?.canUndo } ?? false }
  var canRedo: Bool { activePageId.flatMap { histories[$0]?.canRedo } ?? false }

  init(
    hnoteId: String, app: AppModel, viewports: ViewportStore = ViewportStore(),
    colors: ColorPresetStore? = nil, penWidths: WidthPresetStore? = nil, highlighterWidths: WidthPresetStore? = nil,
    highlighterColors: ColorPresetStore? = nil, prefs: InkPreferences? = nil
  ) {
    self.colors = colors ?? ColorPresetStore()
    self.highlighterColors = highlighterColors ?? ColorPresetStore.highlighter()
    self.prefs = prefs ?? InkPreferences.shared
    self.penWidths = penWidths ?? WidthPresetStore(kind: .pen)
    self.highlighterWidths = highlighterWidths ?? WidthPresetStore(kind: .highlighter)
    self.hnoteId = hnoteId
    self.app = app
    self.viewports = viewports
    let hnote = try? app.repo.getHnote(hnoteId)
    self.hnote = hnote
    canvas = HnoteCanvasController(layout: hnote?.layout ?? .pages)
    saves = PageSaveQueue(
      delay: CanvasConstants.localSaveDebounce,
      changed: { [weak self] pending in self?.saving = pending },
      failed: { [weak self] _ in self?.saveError = "save failed — tap retry to save your changes." },
      save: { [weak self] pageId in try await self?.savePage(pageId) })
    applyToolToCanvas()
    applyPrefs()
    wireCanvas()
    // The toolbar and popover observe this model; the rows change underneath it.
    for store in [self.colors.objectWillChange, self.highlighterColors.objectWillChange, self.penWidths.objectWillChange, self.highlighterWidths.objectWillChange] {
      store.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &subscriptions)
    }
    // Settings / the eraser popover change the preferences; the canvas follows
    // (after the change lands: `objectWillChange` fires before it).
    self.prefs.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] _ in
      self?.objectWillChange.send()
      self?.applyPrefs()
    }.store(in: &subscriptions)
    canvas.$isReady.receive(on: RunLoop.main).sink { [weak self] ready in self?.isReady = ready }.store(in: &subscriptions)
    // A rename from another device (a sync pass) reaches the header; an open
    // rename field keeps its draft — the title editor is never written here.
    app.$hnotes.receive(on: RunLoop.main).sink { [weak self] list in
      guard let self, let fresh = list.first(where: { $0.id == self.hnoteId }), fresh.title != self.hnote?.title else { return }
      self.hnote?.title = fresh.title
    }.store(in: &subscriptions)
    app.$status.receive(on: RunLoop.main).sink { [weak self] status in self?.reconsiderLoadGate(syncing: status.syncing) }.store(in: &subscriptions)
    reloadPages()
    // An infinite note reopens where it was left, not at the origin. Applied by
    // the canvas's first layout, so the origin is never shown first.
    if hnote?.layout == .infinite, let last = viewports.load(hnoteId) { canvas.restoreViewport(last) }
  }

  // MARK: - Pages → canvas

  func reloadPages() {
    hnote = try? app.repo.getHnote(hnoteId)
    var list = (try? app.repo.listPages(hnoteId)) ?? []
    // A brand-new notebook has zero pages — give it one automatically.
    if list.isEmpty, hnote != nil, let page = try? app.repo.createPage(hnoteId, template: "blank") {
      list = [page]
      app.changed()
    }
    pages = list
    if !list.isEmpty, !list.contains(where: { $0.id == activePageId }) {
      activePageIndex = min(activePageIndex, list.count - 1)
      activePageId = list[activePageIndex].id
    }
    canvas.setPages(list)
    // Ink, template and media must all reach desktop through a fresh composite.
    for page in list {
      let signature = "\(page.template)|\(page.backgroundUrl ?? "")|\(page.images.map { "\($0.id):\($0.x),\($0.y),\($0.width),\($0.height),\($0.rotation)" }.joined(separator: ";"))"
      let previous = composites[page.id]
      composites[page.id] = signature
      if (previous != nil && previous != signature) || (previous == nil && page.previewUrl == nil) { saves.schedule(page.id) }
    }
    for pageId in composites.keys where !list.contains(where: { $0.id == pageId }) {
      composites[pageId] = nil
      saves.forget(pageId)
    }
  }

  private func reconsiderLoadGate(syncing: Bool) {
    guard !canvas.isReady else { canvas.loadingDetail = nil; return }
    canvas.loadingDetail = syncing ? "syncing…" : nil
    if canvas.loadState == "failed", !syncing { canvas.showDespiteFailedLoad() }
  }

  private func wireCanvas() {
    canvas.onLoadStateChanged = { [weak self] _ in
      guard let self else { return }
      self.reconsiderLoadGate(syncing: self.app.status.syncing)
    }
    canvas.onReady = { [weak self] elapsedMs in
      guard let self else { return }
      NSLog("[ravenh] notebook %@ ready %d ms after open", self.hnoteId, elapsedMs)
    }
    canvas.onHistoryChanged = { [weak self] pageId, undo, redo in self?.histories[pageId] = (undo, redo) }
    canvas.onImagesRestored = { [weak self] pageId, images in self?.edit { try $0.restorePageImages(pageId, images: images) } }
    canvas.onDrawingChanged = { [weak self] pageId in self?.saves.schedule(pageId) }
    canvas.onActivePageChange = { [weak self] index, _ in self?.activePageChange(index) }
    canvas.onRequestCreatePage = { [weak self] in self?.overscrollCreatePage() }
    canvas.onRequestPenTool = { [weak self] in self?.toolUseFinished() }
    canvas.onPencilShortcut = { [weak self] action in self?.pencilShortcut(action) }
    canvas.onPageLongPress = { [weak self] pageId in self?.pageLongPressed = pageId }
    canvas.onImageTransformChanged = { [weak self] _, imageId, geometry in self?.edit { try $0.updatePageImage(imageId, geometry: geometry) } }
    canvas.onSelectionScreenshot = { [weak self] path in
      if let url = URL(string: path) { self?.shareItem = ShareItem(url: url, cleanup: url) }
    }
    canvas.onImageDeleteRequested = { [weak self] _, imageId in self?.edit { try $0.deletePageImage(imageId) } }
    canvas.onPasteImage = { [weak self] pageId, path, aspectRatio, x, y in
      guard let self, let source = URL(string: path) else { return }
      let width = CanvasConstants.defaultImageWidthFraction
      let height = width * self.imageUnitAspect * aspectRatio
      self.edit { try $0.addPageImage(pageId, source: source, geometry: ImageGeometry(x: x - width / 2, y: y - height / 2, width: width, height: height)) }
      try? FileManager.default.removeItem(at: source)
    }
  }

  /// Two-finger long-press on a page asks to delete it (paged notebooks only).
  @Published var pageLongPressed: String?
  @Published var shareItem: ShareItem?

  // MARK: - Writes

  /// A repo write from a canvas event: run, refresh, schedule a push.
  func edit(_ body: (HnoteRepo) throws -> Void) {
    do {
      try body(app.repo)
      reloadPages()
      app.changed()
    } catch {
      saveError = "could not save the last edit. please try it again."
      NSLog("[ravenh] edit failed: %@", error.localizedDescription)
    }
  }

  private func savePage(_ pageId: String) async throws {
    // Never start an export while the Pencil is down: wait for the lift (at
    // most a few seconds — a held stroke must not block saving forever).
    var waits = 0
    while canvas.ground.isStrokeActive, waits < 100 {
      try? await Task.sleep(nanoseconds: 50_000_000)
      waits += 1
    }
    // Unique names + serial page saves prevent an older export consuming a
    // newer export's file while the native encoder finishes asynchronously.
    let version = UUID().uuidString
    let tmp = FileManager.default.temporaryDirectory
    let drawingTmp = tmp.appendingPathComponent("hnote_\(hnoteId)_page_\(pageId)_\(version)_drawing.bin")
    let previewTmp = tmp.appendingPathComponent("hnote_\(hnoteId)_page_\(pageId)_\(version)_preview.png")
    defer {
      try? FileManager.default.removeItem(at: drawingTmp)
      try? FileManager.default.removeItem(at: previewTmp)
    }
    try await canvas.exportDrawingToFile(pageId: pageId, url: drawingTmp)
    try await canvas.exportPreviewToFile(pageId: pageId, url: previewTmp, scale: 2)
    try app.repo.savePageDrawing(pageId, drawingTmp: drawingTmp, previewTmp: previewTmp)
    saveError = nil
    // Previews changed; the list's thumbnails and the push schedule follow.
    hnote = try? app.repo.getHnote(hnoteId)
    pages = (try? app.repo.listPages(hnoteId)) ?? pages
    app.changed()
  }

  func flushAll() async throws {
    do {
      try await saves.flush()
      saveError = nil
    } catch {
      saveError = "save failed — tap retry to save your changes."
      throw error
    }
  }

  /// Remember where an infinite canvas is looking (local only), so the next
  /// open — or the next launch, if the app is killed in the background —
  /// restores it. A no-op for paged notebooks.
  func rememberViewport() {
    guard infinite, let viewport = canvas.viewport else { return }
    viewports.save(viewport, for: hnoteId)
  }

  /// "jump to content": frame the drawing's bounding box, for when the viewport
  /// is lost somewhere on the boundless canvas. An empty canvas goes home to the origin.
  func jumpToContent() {
    guard infinite else { return }
    canvas.jumpToContent()
    rememberViewport()
  }

  /// Leaving the screen: flush pending saves (they export from the live
  /// canvas, which this model keeps alive until they land).
  func leave() {
    // Leaving with the rename field open (back, another tab, the library) keeps the new name.
    commitTitle()
    rememberViewport()
    Task { [self] in
      do { try await flushAll() } catch {
        do { try await flushAll() } catch { NSLog("[ravenh] could not save notebook on exit: %@", error.localizedDescription) }
      }
    }
  }

  func retrySave() { Task { try? await flushAll() } }

  // MARK: - Navigation within the notebook

  private func activePageChange(_ index: Int) {
    guard index >= 0, index < pages.count else { return }
    let next = pages[index].id
    if let current = activePageId, current != next {
      Task { do { try await saves.flushPage(current) } catch { saveError = "save failed — tap retry to save your changes." } }
    }
    activePageIndex = index
    activePageId = next
  }

  private func overscrollCreatePage() {
    guard !infinite, !pages.isEmpty, !creatingOverscrollPage else { return }
    creatingOverscrollPage = true
    defer { creatingOverscrollPage = false }
    let template = activePage?.template ?? "blank"
    let count = pages.count
    if let page = try? app.repo.createPage(hnoteId, template: template) {
      activePageId = page.id
      activePageIndex = count
      reloadPages()
      app.changed()
    }
  }

  func addPage(template: String) async {
    guard !infinite else { return }
    try? await flushAll()
    do {
      let page = try app.repo.createPage(hnoteId, template: template)
      reloadPages()
      app.changed()
      if let position = pages.firstIndex(where: { $0.id == page.id }) {
        activePageId = page.id
        activePageIndex = position
        try? await canvas.scrollToPage(index: position)
      }
    } catch { saveError = error.localizedDescription }
  }

  func jump(to index: Int) {
    guard index >= 0, index < pages.count else { return }
    activePageIndex = index
    activePageId = pages[index].id
    Task { try? await canvas.scrollToPage(index: index) }
  }

  func setCanvasTemplate(_ template: String) {
    guard let pageId = activePageId else { return }
    edit { try $0.setPageTemplate(pageId, template: template) }
  }

  /// Writes a new title: the hnote row only — the pages and the canvas are
  /// untouched — then the list and tab strip refresh and a push is scheduled.
  func rename(_ title: String) {
    do {
      if let updated = try app.repo.updateHnote(hnoteId, title: .some(title.isEmpty ? nil : title)) { hnote = updated }
      app.changed()
    } catch {
      saveError = "could not save the last edit. please try it again."
      NSLog("[ravenh] rename failed: %@", error.localizedDescription)
    }
  }

  /// Opens the header's rename field on the stored title.
  func beginTitleEdit() { titleEditor.begin(current: hnote?.title) }

  /// Ends a rename (return, focus loss, a canvas tap, leaving): one write if
  /// the title changed, none otherwise. Safe to call when not editing.
  func commitTitle() {
    if let title = titleEditor.commit() { rename(title) }
  }

  func deletePage(_ pageId: String) async {
    guard !infinite else { return }
    do {
      try await flushAll()
      try app.repo.deletePage(pageId)
      saves.forget(pageId)
      reloadPages()
      app.changed()
    } catch { /* keep unsaved content */ }
  }

  func undo() { guard let id = activePageId else { return }; Task { try? await canvas.undo(pageId: id) } }
  func redo() { guard let id = activePageId else { return }; Task { try? await canvas.redo(pageId: id) } }

  // MARK: - Media

  func addImage(data: Data) async {
    guard let pageId = activePageId, let image = UIImage(data: data), image.size.width > 0 else { toast = "add image failed — could not add this image."; return }
    let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("hnote-image-\(UUID().uuidString).png")
    defer { try? FileManager.default.removeItem(at: tmp) }
    do {
      try (image.pngData() ?? data).write(to: tmp)
      let width = CanvasConstants.defaultImageWidthFraction
      let height = width * imageUnitAspect * (image.size.height / image.size.width)
      edit { try $0.addPageImage(pageId, source: tmp, geometry: ImageGeometry(x: 0.5 - width / 2, y: 0.5 - height / 2, width: width, height: height)) }
    } catch { toast = "add image failed — could not add this image." }
  }

  /// Rasterized fully on-device (PDFKit) — import works offline.
  func importPdf(_ picked: URL) async {
    guard !infinite else { return }
    let scoped = picked.startAccessingSecurityScopedResource()
    defer { if scoped { picked.stopAccessingSecurityScopedResource() } }
    let outputDir = FileManager.default.temporaryDirectory.appendingPathComponent("hnote_\(hnoteId)_pdf_import_\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: outputDir) }
    do {
      let pages = try await Task.detached(priority: .userInitiated) { try HnotePdf.rasterize(picked, outputDir: outputDir) }.value
      try app.repo.importPdf(hnoteId, pageImages: pages)
      reloadPages()
      app.changed()
    } catch {
      NSLog("[ravenh] pdf import failed: %@", error.localizedDescription)
      toast = "import failed — could not import this pdf."
    }
  }

  /// Compose pages (their preview composites, else backgrounds) into one PDF
  /// and hand it to the share sheet. An infinite note's single tall preview is
  /// tiled into US-Letter pages rather than shrunk onto one.
  func exportPdf(pageIds: Set<String>? = nil) async {
    do {
      try await flushAll()
      let latest = try app.repo.listPages(hnoteId).filter { pageIds?.contains($0.id) ?? true }
      guard !latest.isEmpty else { return }
      let filename = "\(title)_\(hnoteId).pdf".replacingOccurrences(of: "/", with: "_")
      let dir = FileManager.default.temporaryDirectory.appendingPathComponent("hnote-export-\(UUID().uuidString)")
      let output = dir.appendingPathComponent(filename)
      let tile = infinite
      let exportPages = latest.map { HnotePdf.ExportPage(preview: HnotePdf.rawFileUrl($0.previewUrl), background: HnotePdf.rawFileUrl($0.backgroundUrl), tile: tile) }
      try await Task.detached(priority: .userInitiated) { try HnotePdf.exportPages(exportPages, to: output) }.value
      shareItem = ShareItem(url: output, cleanup: dir)
    } catch {
      NSLog("[ravenh] export failed: %@", error.localizedDescription)
      toast = "export failed — could not export this document."
    }
  }

  /// UI-test hook: ink the active page without a Pencil.
  func drawTestStroke() async {
    guard let pageId = activePageId else { return }
    let points = stride(from: 0, through: 200, by: 10).map { CGPoint(x: 60 + Double($0), y: 120 + 40 * sin(Double($0) / 25)) }
    try? await canvas.drawStroke(pageId: pageId, points: points)
  }

  /// UI-test hook: hold PencilKit's stroke state on the active page for four
  /// seconds (the simulator has no Pencil), see `HnotePageView.holdStrokeForTest`.
  func holdTestStroke() { canvas.holdTestStroke(seconds: 4) }

  /// UI-test hook: pan an infinite canvas far enough that the test ink is off screen.
  func panTestViewportAway() async {
    guard infinite else { return }
    try? await canvas.pan(dx: 900, dy: 1400)
    viewportReadout = viewportDescription
  }

  /// UI-test hook: the viewport and whether the drawing's bounding box is on
  /// screen, as text the test can read (XCUITest cannot see inside PencilKit).
  @Published var viewportReadout = ""
  var viewportDescription: String {
    guard let viewport = canvas.viewport else { return "viewport: none" }
    let seen = canvas.contentIsVisible.map { $0 ? "content visible" : "content off screen" } ?? "no content"
    return String(format: "viewport %.0f,%.0f x%.2f — %@", viewport.centerX, viewport.centerY, viewport.zoom, seen)
  }
  func refreshViewportReadout() {
    viewportReadout = viewportDescription
    gestureReadout = canvas.gestureReadout()
  }

  /// UI-test hook (`ravenhUITests/GestureMatrixTests`): the ground view's
  /// `key=value` readout of offset, zoom, content size, page count, the active
  /// page's stroke count and centring, and PencilKit's gesture state.
  @Published var gestureReadout = ""
}

struct ShareItem: Identifiable {
  let id = UUID()
  let url: URL
  /// Deleted once the share sheet is dismissed.
  let cleanup: URL
}
