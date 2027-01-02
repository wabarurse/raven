#if canImport(UIKit)
import UIKit
import InkCore
import InkRender

/// Hosts a notebook: the Metal view, the finger and Pencil recognizers, the pull-to-add hint, the debug HUD
/// and the test readout, and wires them to a `NotebookSession`.
///
/// Only wiring lives here: when and how often frames are drawn is the `RenderCoordinator`'s
/// business (display link, needs-render flag, frame statistics), what moves the camera is the
/// session's `MovementDriver`, what the stylus does is the `ToolController`'s (the pen today), who owns a
/// touch is the `TouchArbiter`'s, and drawing is the `NotebookRenderer`'s.
public final class NotebookViewController: UIViewController, PullToAddObserver, UIGestureRecognizerDelegate, InkPreferencesObserver, CommandStackObserver, PenConfigurationObserver, EraserConfigurationObserver, ToolControllerObserver, SelectionObserver {
  public let session: NotebookSession
  /// The notebook's strokes, by page. The renderer, the file and the sample-content actions share it.
  public let strokes: StrokeStore
  /// What the pages hold (strokes and images), and the images alone.
  public let content: NotebookContent
  public var images: ImageStore { content.images }
  /// Undo and redo (the toolbar's).
  public let commands: CommandStack
  /// The pen in hand (the toolbar's).
  public let penConfiguration: PenConfigurationStore
  /// The eraser in hand (the toolbar's).
  public let eraserConfiguration: EraserConfigurationStore
  public let preferences: InkPreferences
  public let tools: ToolController
  /// What the stylus queue feeds: the tools, with the eraser's "auto deselect" on top (the queue holds its sink weakly).
  private let stylusSink: EraserAutoDeselect
  private let options: InkLaunchOptions
  private let context: InkNotebookContext
  /// The app's own chrome (the SwiftUI navigation, tab and tool rows) sits above this view instead of over it: nothing of the notebook needs to
  /// stay clear of a toolbar, and the page-template button is the chrome's.
  private let embedded: Bool
  /// Called on the main thread after each completed autosave (the library keeps the notebook's page count and paper colour).
  public var onSaved: (() -> Void)?

  /// The cheap latency wins, switchable from the debug menu. Applied at once.
  public var latencyPolicy = LatencyPolicy.lowLatency {
    didSet { applyLatencyPolicy() }
  }
  /// Touch-to-present, samples per frame, pen CPU (the HUD and the readout).
  public let penStatistics = PenPathStatistics()
  /// The eraser's numbers (the HUD and the readout).
  public let eraserStatistics: EraserStatistics
  private let toolCursor: ToolCursor
  /// The lasso's selection: its state (drawn by the renderer, followed by the menu and the HUD) and what it does to the notebook.
  public let selectionController: SelectionController
  private let menuController: SelectionMenuController
  /// The answer's ink (an ask that is not decided yet): drawn over the pages by the renderer, never part of the notebook.
  private let askDraftStore = StrokeStore()
  /// "Ask" on this notebook (the question bar's model, the mark on the page, the drafts).
  public private(set) lazy var ask: AskController = makeAsk()
  /// Pictures onto pages (the photo picker, the pasteboard, a test's generated picture).
  private var insertion: ImageInsertionController?
  /// PDFs into the notebook as pages (the document picker, "open in", a test's generated PDF).
  private var pdfImport: PDFImportController?
  private var pendingPDFURLs: [URL] = []
  /// Scanned pages handed over before the view has loaded (a scan added from the library to a notebook that is still opening).
  private var pendingScans: [(pages: [ScannedPage], done: ((Bool) -> Void)?)] = []
  /// Holding a finger on the page offers "paste" (as ravenh does): recognized beside the page's pan and pinch, never instead of them.
  /// Two fingers tapping twice: undo, in every tool.
  private let undoTap: TwoFingerDoubleTapRecognizer
  /// The camera when each of the last two possible taps began (the first finger landing): where the page was before the two taps of a double tap touched it.
  private var gestureCameras = GestureCameraMemory()
  /// The last double tap's latency: the touch event, the callback, the undo call, the first frame drawn after it (the readout's `undoMs`).
  private var undoTimes: (event: TimeInterval, recognised: TimeInterval, undoMs: Double, drawn: TimeInterval?)?
  private let pasteHold = UILongPressGestureRecognizer()
  private var pasteHoldOrigin: CGPoint?
  private var pictureHoldOrigin: CGPoint?
  /// The X on a selected picture, and the crop's Done and Cancel.
  private let pictureChrome = PictureChromeView()

  private let metalView = MetalNotebookView()
  private let arbiter: TouchArbiter
  private let stylusQueue: StylusInputQueue
  private let gesture: MovementGestureRecognizer
  private let stylusGesture: StylusGestureRecognizer
  private let cameraRecorder: CameraRecorder
  private var autosaver: Autosaver?
  private var newestTouchTime: TimeInterval?
  private let affordance = PullToAddAffordanceView()
  private let hud = DebugHUDView()
  private let picker = TemplatePickerButton()
  private let templatePreferences = TemplatePreferences()
  private let readout = UILabel()
  private var renderer: NotebookRenderer?
  private var coordinator: RenderCoordinator?
  private var hudTimer: Timer?
  private var lastReadout: TimeInterval = 0
  /// When the app began bringing this notebook to the front (a tab tapped: the notebook that was in front saved first), `CACurrentMediaTime`.
  /// The readout's `openMs` runs from then to this notebook's first drawn frame; `closeMs` is the part the previous notebook's save took.
  public var openStartedAt: CFTimeInterval?
  public var previousCloseMs: Double = 0
  private var firstFrameMs: Double?
  /// The block observer of the pasteboard (removed in deinit: the app makes a controller per tab it brings to the front).
  private var pasteboardObserver: NSObjectProtocol?
  private var placedStart = false
  private var idleWork: IdleWork?
  private var pencilAdapter: PencilInteractionAdapter?

  public init(context: InkNotebookContext, embedded: Bool = false) {
    self.context = context
    self.embedded = embedded
    options = context.options
    strokes = context.strokes
    content = context.content
    commands = context.commands
    penConfiguration = context.configuration
    eraserConfiguration = context.eraser
    eraserStatistics = context.eraserStatistics
    toolCursor = context.cursor
    preferences = context.preferences
    let session = NotebookSession(document: context.document)
    let arbiter = TouchArbiter(pencilOnly: context.preferences.drawWithPencilOnly)
    let queue = StylusInputQueue()
    let recorder = CameraRecorder(source: session.movement)
    self.session = session
    self.arbiter = arbiter
    stylusQueue = queue
    gesture = MovementGestureRecognizer(arbiter: arbiter)
    stylusGesture = StylusGestureRecognizer(arbiter: arbiter, queue: queue)
    undoTap = TwoFingerDoubleTapRecognizer(arbiter: arbiter)
    cameraRecorder = recorder
    let selection = SelectionController(content: context.content, commands: context.commands, layout: { session.layout })
    selection.clipboard = SystemClipboard()
    selection.copyQueue = DispatchQueue(label: "ink.clip-archive", qos: .userInitiated)
    selectionController = selection
    menuController = SelectionMenuController(selection: selection)
    var environment = ToolEnvironment(
      store: context.strokes, commands: context.commands, configuration: context.configuration,
      layout: { session.layout }, camera: { time in recorder.camera(at: time) },
      eraser: context.eraser, cursor: context.cursor, eraserStatistics: context.eraserStatistics, selection: selection)
    tools = ToolController(tools: ToolFactory.makeTools(environment), initial: context.options.tool.map { ToolID($0) } ?? .pen)
    stylusSink = EraserAutoDeselect(tools: tools, eraser: context.eraser)
    super.init(nibName: nil, bundle: nil)
    tools.keepLassoInHand(whileSelecting: selection.state)   // a pasted copy is a selection: the lasso takes it
    Self.alive += 1
  }

  /// Notebook screens alive in the process (main thread): the app keeps only the front tab's, so the PDF cache's budget and the strokes in
  /// memory are one notebook's. The readout's `controllers`.
  public private(set) static var alive = 0

  public required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

  // MARK: Lifecycle

  public override func loadView() { view = metalView }

  public override func viewDidLoad() {
    super.viewDidLoad()
    overrideUserInterfaceStyle = .dark
    metalView.backgroundColor = UIColor(red: 0x22 / 255.0, green: 0x22 / 255.0, blue: 0x24 / 255.0, alpha: 1)

    do {
      let context = try MetalContext(unionFetch: options.unionFetch)
      context.configure(metalView.metalLayer)
      renderer = try NotebookRenderer.contentRenderer(
        context: context, content: content, pixels: AssetPixelSource(assets: self.context.assets), pdf: CGPDFPageRasterizer(assets: self.context.assets), draft: askDraftStore)
      renderer?.cursor = toolCursor
      renderer?.selection = selectionController.state
      if let renderer { idleWork = makeIdleWork(renderer: renderer) }
    } catch {
      showFailure("metal unavailable: \(error)")
    }

    let coordinator = RenderCoordinator(movement: session.movement, document: session.document, strokes: strokes, images: images) { [weak self] camera in
      guard let self, let renderer = self.renderer else { return false }
      return self.draw(renderer, camera: camera)
    }
    coordinator.onFrameStart = { [weak self] _ in
      self?.consumePenInput()
      self?.ask.frameStart()
    }
    coordinator.cameraStamp = { [weak self] time in self?.cameraRecorder.stampOverride = time }
    coordinator.onTick = { [weak self] drew, started in self?.frameTicked(drew: drew, frameStart: started) }
    coordinator.onSleep = { [weak self] in
      self?.refreshReadout()
      self?.idleWork?.schedule()
    }
    coordinator.toolCursorDidChange(toolCursor)
    toolCursor.observers.add(coordinator)
    askDraftStore.observers.add(coordinator)
    ask.install(in: metalView)
    selectionController.state.observers.add(coordinator)
    selectionController.state.observers.add(self)
    arbiter.stylusClaim = { [weak self] point, time in self?.tools.claimsTouch(atView: point, time: time) ?? false }
    menuController.host = self
    renderer?.onContentReady = { [weak self] in self?.coordinator?.setNeedsRender() }
    insertion = ImageInsertionController(selection: selectionController, assets: context.assets, options: options, host: self)
    insertion?.pageHandler = { [weak self] data in self?.importImagePage(data) }
    pdfImport = PDFImportController(document: session.document, commands: commands, assets: context.assets, options: options, host: self)
    for url in pendingPDFURLs { pdfImport?.open(url: url) }
    pendingPDFURLs = []
    for scan in pendingScans { importScannedPages(scan.pages, done: scan.done) }
    pendingScans = []
    insertion?.photos.prefetch()
    self.coordinator = coordinator

    applyLaunchContent()
    if let a = options.askArea { DispatchQueue.main.async { [weak self] in self?.ask.beginOnFirstPage(area: Rect(x: a[0], y: a[1], width: a[2], height: a[3])) } }
    startPersistence()
    if let problem = context.openError { showFailure(problem) }

    stylusQueue.sink = stylusSink
    // A new stroke from rest starts a new measurement, as a new finger gesture does.
    stylusQueue.onStrokeBegan = { [weak self] in
      guard let self, self.session.movement.phase == .idle else { return }
      self.coordinator?.gestureBegan()
      self.penStatistics.reset()
    }
    stylusQueue.onPending = { [weak self] in self?.coordinator?.setNeedsRender() }
    preferences.observers.add(self)
    commands.observers.add(self)
    penConfiguration.observers.add(self)
    eraserConfiguration.observers.add(self)
    tools.observers.add(self)
    let adapter = PencilInteractionAdapter(tools: tools)
    adapter.install(on: metalView)
    pencilAdapter = adapter
    applyLatencyPolicy()
    pasteboardObserver = NotificationCenter.default.addObserver(forName: UIPasteboard.changedNotification, object: nil, queue: .main) { [weak self] _ in self?.refreshReadout() }
    NotificationCenter.default.addObserver(self, selector: #selector(applicationWillResignActive), name: UIApplication.willResignActiveNotification, object: nil)

    metalView.onLayout = { [weak self] size in self?.viewportChanged(size) }
    gesture.onBegan = { [weak self] in
      guard let self else { return }
      self.coordinator?.gestureBegan()
    }
    gesture.onSample = { [weak self] sample, time in self?.session.movement.touchesChanged(sample, at: time) }
    gesture.onEnded = { [weak self] time in self?.session.movement.touchesEnded(at: time) }
    gesture.onCancelled = { [weak self] time in self?.session.movement.touchesCancelled(at: time) }
    gesture.delegate = self
    stylusGesture.delegate = self
    stylusGesture.onPencilDown = { [weak self] _ in self?.session.movement.stopMomentum() }
    metalView.addGestureRecognizer(gesture)
    metalView.addGestureRecognizer(stylusGesture)
    undoTap.onDoubleTap = { [weak self] eventTime in self?.undoByDoubleTap(eventTime: eventTime) }
    undoTap.onGroupBegan = { [weak self] in
      guard let self else { return }
      self.gestureCameras.began(camera: self.session.movement.camera, at: ProcessInfo.processInfo.systemUptime)
    }
    undoTap.delegate = self
    metalView.addGestureRecognizer(undoTap)
    pasteHold.addTarget(self, action: #selector(pasteHoldChanged(_:)))
    pasteHold.minimumPressDuration = PasteHold.duration
    pasteHold.allowableMovement = CGFloat(PasteHold.travel)
    pasteHold.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]   // a finger: a Pencil that rests would be drawing
    pasteHold.cancelsTouchesInView = false
    pasteHold.delaysTouchesBegan = false
    pasteHold.delaysTouchesEnded = false
    pasteHold.delegate = self
    metalView.addGestureRecognizer(pasteHold)
    // The hint changes without any frame when a resting finger passes the dwell (the display link sleeps then).
    session.pull.observers.add(self)

    picker.onPick = { [weak self] template in self?.pick(template) }
    metalView.addSubview(picker)
    refreshPicker()

    pictureChrome.frame = metalView.bounds
    pictureChrome.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    pictureChrome.onRemove = { [weak self] in self?.removePicture() }
    pictureChrome.onDone = { [weak self] in self?.finishCrop(commit: true) }
    pictureChrome.onCancel = { [weak self] in self?.finishCrop(commit: false) }
    metalView.addSubview(pictureChrome)
    metalView.addSubview(affordance)
    metalView.addSubview(hud)
    setHUDVisible(options.hud)

    readout.font = .systemFont(ofSize: 6)
    readout.textColor = UIColor(white: 1, alpha: 0.02)
    readout.numberOfLines = 1
    readout.frame = CGRect(x: 0, y: 0, width: 60, height: 8)
    readout.accessibilityIdentifier = "ink-readout"
    readout.isAccessibilityElement = true
    readout.isUserInteractionEnabled = false
    readout.isHidden = !options.uiTest
    metalView.addSubview(readout)
    refreshReadout()
  }

  public func pullToAddDidChange(_ pull: PullToAdd) { updateAffordance() }

  /// The finger recognizer and the Pencil recognizer run side by side: the arbiter decides who owns which touch.
  public func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }

  /// A touch on the template picker is not the movement's or the pen's. (The selection's menu is the system's: its touches never reach
  /// the canvas.)
  public func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
    guard let view = touch.view else { return true }
    return !view.isDescendant(of: picker) && !pictureChrome.owns(view)
  }

  public func inkPreferencesDidChange(_ preferences: InkPreferences) {
    arbiter.pencilOnly = preferences.drawWithPencilOnly
    refreshReadout()
  }

  public func commandStackDidChange(_ stack: CommandStack) { refreshReadout() }

  public func penConfigurationDidChange(_ store: PenConfigurationStore) { refreshReadout() }

  public func eraserConfigurationDidChange(_ store: EraserConfigurationStore) { refreshReadout() }

  public func toolControllerDidSelect(_ controller: ToolController) { refreshReadout() }

  public func selectionDidChange(_ state: SelectionState) {
    menuController.update()
    refreshReadout()
  }

  private var undoTimesText: String {
    guard let t = undoTimes else { return "none" }
    func ms(_ x: Double) -> String { String(format: "%.1f", x * 1000) }
    return "lift:\(ms(t.recognised - t.event)),undo:\(String(format: "%.1f", t.undoMs)),frame:\(t.drawn.map { ms($0 - t.recognised) } ?? "wait")"
  }

  /// Two fingers tapped twice: undo at once, and the page is where it was before the first tap touched it (a tap that jittered must not
  /// leave a zoom or a pan behind). The fingers still down move nothing until they are up.
  private func undoByDoubleTap(eventTime: TimeInterval) {
    let now = ProcessInfo.processInfo.systemUptime
    gesture.suppressMovement(at: now)
    if let camera = gestureCameras.restorable(at: now) { session.movement.jump(to: camera) }
    undo()
    let done = ProcessInfo.processInfo.systemUptime
    undoTimes = (event: eventTime, recognised: now, undoMs: (done - now) * 1000, drawn: nil)
    coordinator?.setNeedsRender()
  }

  /// The tool in hand, by identifier (the toolbar's buttons).
  public func selectTool(_ identifier: ToolID) { tools.select(identifier) }
  public var activeToolIdentifier: ToolID { tools.active.identifier }

  public override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    // Bottom left: the pen toolbar owns the top left and the debug controls the right.
    let insets = view.safeAreaInsets
    picker.isHidden = embedded
    // The HUD (a few numbers, bottom right, never over the tool rows): its corner follows the view.
    hud.anchor(in: view.bounds, insets: insets)
    picker.frame = CGRect(x: 12 + insets.left, y: view.bounds.height - insets.bottom - 34 - 12, width: 40, height: 34)
  }

  public override func viewDidAppear(_ animated: Bool) {
    super.viewDidAppear(animated)
    let fps = view.window?.windowScene?.screen.maximumFramesPerSecond ?? 60
    coordinator?.setMaximumFramesPerSecond(fps)
    coordinator?.setNeedsRender()
  }

  /// Memory is short: the images' textures go (they are decoded again from their files when a frame needs them), the PDF's tiles and the whole
  /// rasters of pages out of view go (the pages in view keep theirs, so none is blank), the ink's buffers stay.
  public override func didReceiveMemoryWarning() {
    super.didReceiveMemoryWarning()
    renderer?.imageResources?.textureCache.purge()
    renderer?.pdfResources?.purge()
    coordinator?.setNeedsRender()
  }

  public override var prefersStatusBarHidden: Bool { true }
  public override var prefersHomeIndicatorAutoHidden: Bool { true }

  deinit {
    Self.alive -= 1
    if let pasteboardObserver { NotificationCenter.default.removeObserver(pasteboardObserver) }
    hudTimer?.invalidate()
    coordinator?.invalidate()
    NotificationCenter.default.removeObserver(self)
  }

  // MARK: Public

  public var isHUDVisible: Bool { !hud.isHidden }

  public func setHUDVisible(_ visible: Bool) {
    hud.isHidden = !visible
    hudTimer?.invalidate()
    hudTimer = nil
    guard visible else { return }
    refreshHUD()
    // Runs only while the HUD is shown; the HUD is a Debug aid, not part of the idle budget.
    hudTimer = Timer.scheduledTimer(withTimeInterval: 0.25, repeats: true) { [weak self] _ in self?.refreshHUD() }
  }

  // MARK: Templates

  /// The picker's choice: the page in the middle of the screen takes it, and so do the pages
  /// pulled in from now on. Remembered for the next launch (never by a UI-test run).
  private func pick(_ template: PageTemplate) {
    session.setTemplate(template)
    if !options.uiTest { templatePreferences.template = template }
    refreshPicker()
    refreshReadout()
  }

  private func refreshPicker() {
    let pages = session.document.pages
    let index = session.currentPageIndex
    picker.setShown(pages.indices.contains(index) ? pages[index].background.template : nil)
  }

  // MARK: The chrome's calls (the page template, the pages)

  /// The template of the page in the middle of the screen (nil for a page that has none: a PDF page).
  public var currentTemplate: PageTemplate? { currentPage.background.template }

  /// The template tool's choice (what the picker did): the page in the middle and the pages added from now on take it.
  public func applyTemplate(_ template: PageTemplate) { pick(template) }

  /// The page in the middle of the screen, 0-based.
  public var currentPageIndex: Int { min(session.currentPageIndex, max(session.document.pages.count - 1, 0)) }

  /// Adds a page after the page in the middle and brings it to the top of the screen; one undo step. Its paper is `template`, or (nil) a copy of the page in the
  /// middle's (a PDF or scanned page's successor gets the notebook's default). A chosen template also becomes the default for pages added next.
  @discardableResult
  public func addPageAfterCurrent(template: PageTemplate? = nil) -> Page? {
    guard !tools.isBusy else { return nil }
    selectionController.flush()
    let document = session.document
    let at = currentPageIndex + 1
    let page = document.makeNewPage(after: currentPageIndex, template: template)
    commands.perform(AddPageCommand(document: document, page: page, at: at))
    if let template { document.setNewPageTemplate(template) }
    scroll(toPage: at)
    return page
  }

  /// The new-page menu's "Image" when there is no photo strip (a test's generated picture): the picture is made the background of a page at once.
  public func presentImagePickerForPage() { insertion?.present(asPage: true) }

  /// A recent photo of the strip made a page.
  public func insertRecentPhotoAsPage(id: String) { insertion?.insertRecent(id: id, asPage: true) }

  /// A picture as a PAGE: its background, not an object on a page (nothing to select, move, crop or erase; ink goes over it). Shrunk to the scans' cap
  /// and made a one-page PDF off the main thread, then imported through the PDF path: a page after the one in view, one undo step, the file kept once by its hash.
  func importImagePage(_ data: Data) {
    DispatchQueue.global(qos: .userInitiated).async { [weak self] in
      do {
        let pdf = try ImagePagePDF.makePDF(imageData: data)
        DispatchQueue.main.async { self?.pdfImport?.importData(pdf) { [weak self] inserted in if inserted { self?.saveNow() } } }
      } catch {
        DispatchQueue.main.async { self?.pdfShowFailure("\(error)") }
      }
    }
  }

  /// The ids of the notebook's pages, in order.
  public var pageIDs: [PageID] { session.document.pages.map { $0.id } }

  /// Copies of these pages right after their originals, with their ink and pictures; one undo step.
  @discardableResult
  public func duplicatePages(ids: Set<PageID>) -> Bool {
    guard !tools.isBusy, let command = DuplicatePagesCommand(document: session.document, ids: ids, content: content) else { return false }
    selectionController.flush()
    commands.perform(command)
    return true
  }

  /// These pages to the end of ANOTHER notebook, with their ink, pictures and assets, and out of this one (one undo step: it takes them out of the other
  /// again). False, and nothing changed, when the other notebook cannot take them.
  @discardableResult
  public func movePages(ids: Set<PageID>, to destination: PageTransferDestination) -> Bool {
    guard !tools.isBusy, let command = MovePagesToNotebookCommand(document: session.document, ids: ids, content: content, assets: context.assets, destination: destination) else { return false }
    selectionController.flush()
    // The saved copy of this notebook first: the pages' ink and pictures are read from memory, but their files (a page this notebook never opened) are on disk.
    saveNow()
    guard (try? command.transfer()) != nil else { return false }
    commands.perform(command)
    return true
  }

  /// Deletes pages (one undo step; at least one page always stays). The selection is put down first, so nothing stays selected on a page that went.
  @discardableResult
  public func deletePages(ids: Set<PageID>) -> Bool {
    guard !tools.isBusy, let command = DeletePagesCommand(document: session.document, ids: ids) else { return false }
    selectionController.flush()
    commands.perform(command)
    return true
  }

  /// Moves a page to a new place in the notebook (one undo step).
  @discardableResult
  public func movePage(from: Int, to: Int) -> Bool {
    guard !tools.isBusy, let command = MovePageCommand(document: session.document, from: from, to: to) else { return false }
    selectionController.flush()
    commands.perform(command)
    return true
  }

  /// Puts the camera on what is written on page `index` (every stroke and picture of it, with a margin): "go to content". An empty page just scrolls to its top.
  /// Returns whether there was anything to frame.
  @discardableResult
  public func jumpToContent(page index: Int) -> Bool {
    guard session.layout.frames.indices.contains(index) else { return false }
    let frame = session.layout.frames[index]
    strokes.ensureLoaded(frame.id)
    images.ensureLoaded(frame.id)
    let strokeList = strokes.strokes(on: frame.id)?.strokes ?? []
    guard let box = ContentFraming.contentBounds(strokes: strokeList, images: images.images(on: frame.id)) else {
      scroll(toPage: index)
      return false
    }
    let inNotebook = Rect(origin: box.origin + frame.rect.origin, size: box.size)
    let movement = session.movement
    movement.jump(to: ContentFraming.camera(framing: inNotebook, current: movement.camera, limits: movement.limits))
    coordinator?.setNeedsRender()
    return true
  }

  /// Set before the view appears: the first layout lands on the first page's content instead of its top (a notebook imported from an infinite canvas).
  public var startsOnContent = false

  /// Glides so the page `index` is at the top of the screen.
  public func scroll(toPage index: Int) {
    guard session.layout.frames.indices.contains(index) else { return }
    session.movement.glide(toTopOf: session.layout.frames[index])
    coordinator?.setNeedsRender()
  }

  /// Everything of the notebook is on disk (a stroke in progress is committed first): before the notebook closes, its pages are drawn
  /// for the overview, or it is sent to the server.
  public func prepareToClose() {
    stylusQueue.drain()
    tools.stylusCancelled(.appResigned)
    selectionController.flush()
    saveNow()
  }

  /// Another notebook comes to the front and this one is dropped (saved first: `prepareToClose`). SwiftUI keeps the screen it took down
  /// until the next switch (measured: two notebook screens alive after every switch, never more), so what this one holds of the GPU goes now:
  /// its PDF rasters (up to the cache's 160 MB) and picture textures. The ink's buffers go with the controller.
  public func releaseForClose() {
    ask.close()
    renderer?.imageResources?.textureCache.purge()
    renderer?.pdfResources?.releaseAll()
  }

  // MARK: Content (sample strokes, calibration, files)

  /// The page nearest the middle of the screen.
  public var currentPage: Page {
    let pages = session.document.pages
    return pages[min(session.layout.nearestPageIndex(toY: session.movement.camera.centre.y), pages.count - 1)]
  }

  /// Replaces the current page's strokes with `strokeCount` generated handwriting strokes.
  public func fillCurrentPage(strokeCount: Int) {
    let page = currentPage
    let index = session.document.pages.firstIndex { $0.id == page.id } ?? 0
    SampleContent.fillWithHandwriting(page: page, count: strokeCount, seed: options.seed + UInt64(index), store: strokes)
  }

  /// Replaces every page's strokes with `strokeCount` generated strokes each (the first page keeps
  /// the room the calibration pattern needs when that is on).
  public func fillAllPages(strokeCount: Int) {
    for (index, page) in session.document.pages.enumerated() {
      SampleContent.fillWithHandwriting(
        page: page, count: strokeCount, seed: options.seed + UInt64(index), store: strokes,
        reservingTop: options.calibration && index == 0 ? CalibrationContent.bottom : 0)
    }
    if options.calibration, let first = session.document.pages.first { SampleContent.addCalibration(to: first, store: strokes) }
  }

  /// The calibration pattern on the current page.
  public func addCalibrationToCurrentPage() { SampleContent.addCalibration(to: currentPage, store: strokes) }

  public func clearAllStrokes() {
    commands.clear()
    // Page by page (a page not read yet is read first), so every page announces its change and is saved.
    for page in session.document.pages {
      strokes.removeAll(on: page.id)
      images.removeAll(on: page.id)
    }
  }

  public static func documentsURL(_ name: String) -> URL { InkNotebookContext.documentsURL(name) }

  public func saveNotebook(named name: String = "notebook.rink") throws {
    try NotebookFile.save(document: session.document, strokes: strokes, images: images, to: Self.documentsURL(name))
  }

  public func loadNotebook(named name: String = "notebook.rink") throws {
    try NotebookFile.load(from: Self.documentsURL(name)).apply(to: session.document, strokes: strokes, images: images)
    commands.clear()
  }

  // MARK: Pen

  /// Undo the last change (not while a stroke is being drawn).
  public func undo() {
    guard !tools.isBusy else { return }
    selectionController.flush()
    // Cropping: the undo takes back the crop in progress (nothing was committed yet), not the step before it.
    if selectionController.state.cropSession != nil {
      selectionController.cancelCrop()
      coordinator?.setNeedsRender()
      return
    }
    commands.undo()
  }

  public func redo() {
    guard !tools.isBusy, selectionController.state.cropSession == nil else { return }
    selectionController.flush()
    commands.redo()
  }

  /// The first thing a frame does: the samples that arrived since the last frame become the live stroke.
  private func consumePenInput() {
    let started = CACurrentMediaTime()
    stylusQueue.drain()
    let frame = stylusQueue.takeFrameStats()
    guard frame.samples > 0 else { return }
    // Frame-start mode spends its time in the drain; arrival mode spent it in the touch callbacks (`frame.cpu`).
    penStatistics.recordFrame(cpu: max(frame.cpu, CACurrentMediaTime() - started), samples: frame.samples, predicted: frame.predicted)
    newestTouchTime = frame.newest
  }

  /// Draws a frame; when it carries samples, the time it reaches the glass is recorded against the newest sample's.
  private func draw(_ renderer: NotebookRenderer, camera: Camera) -> Bool {
    let touch = newestTouchTime
    let statistics = penStatistics
    var presented: ((CFTimeInterval) -> Void)?
    if let touch {
      presented = { time in DispatchQueue.main.async { statistics.recordPresented(touch: touch, presented: time) } }
    }
    let drew = renderer.render(scene: session.scene, camera: camera, into: metalView.metalLayer, presented: presented)
    if drew { newestTouchTime = nil }
    return drew
  }

  private func applyLatencyPolicy() {
    stylusQueue.policy = latencyPolicy
    metalView.maximumDrawableCount = latencyPolicy.maximumDrawableCount
  }

  /// Opens the autosave once the launch content is in place (generated content is not saved unless the page changes).
  private func startPersistence() {
    guard let storage = context.storage else { return }
    let saver = Autosaver(storage: storage, document: session.document, store: strokes, images: images)
    saver.onSaved = { [weak self] in
      self?.refreshReadout()
      self?.onSaved?()
    }
    autosaver = saver
  }

  /// Leaving the foreground: a stroke in progress is committed with what it has, the notebook is saved now.
  @objc private func applicationWillResignActive() {
    stylusQueue.drain()
    tools.stylusCancelled(.appResigned)
    guard let saver = autosaver else { return }
    saver.flush()
    let application = UIApplication.shared
    var task = UIBackgroundTaskIdentifier.invalid
    task = application.beginBackgroundTask { application.endBackgroundTask(task) }
    DispatchQueue.global(qos: .utility).async {
      saver.waitUntilWritten()
      DispatchQueue.main.async { application.endBackgroundTask(task) }
    }
  }

  /// Writes the notebook now and waits for the write (tests and the debug menu).
  public func saveNow() {
    autosaver?.flush()
    autosaver?.waitUntilWritten()
  }

  private func applyLaunchContent() {
    // A notebook that was already on disk is the owner's (or an earlier run's): the fill and calibration flags are for
    // a new one and never touch it.
    let reopened = context.storage.map { !$0.wasCreated } ?? false
    if let name = options.loadName {
      do { try loadNotebook(named: name) } catch { showFailure("could not load \(name): \(error)") }
    } else if reopened {
      // nothing to add
    } else if options.strokesPerPage > 0 {
      fillAllPages(strokeCount: options.strokesPerPage)
    } else if options.calibration, let first = session.document.pages.first {
      SampleContent.addCalibration(to: first, store: strokes)
    }
    if let backdrop = options.backdrop, let page = session.document.pages.first, let data = try? Data(contentsOf: URL(fileURLWithPath: backdrop.path)),
       let prepared = try? ImageImporter.prepare(data), let asset = try? context.assets.put(prepared.data) {
      let item = ImageItem(id: images.makeImageID(), asset: asset, pixelWidth: prepared.pixelWidth, pixelHeight: prepared.pixelHeight, center: Vec2(backdrop.x + backdrop.width / 2, backdrop.y), width: backdrop.width)
      let height = item.height
      images.append([ImageItem(id: item.id, asset: asset, pixelWidth: prepared.pixelWidth, pixelHeight: prepared.pixelHeight, center: Vec2(backdrop.x + backdrop.width / 2, backdrop.y + height / 2), width: backdrop.width)], to: page.id)
    }
    if let name = options.saveName {
      do { try saveNotebook(named: name) } catch { showFailure("could not save \(name): \(error)") }
    }
  }

  // MARK: Frames

  /// After a run of frames, the idle moment's work (neighbour pages, compaction, grids) is scheduled one piece per main-queue turn.
  private func makeIdleWork(renderer: NotebookRenderer) -> IdleWork {
    IdleWork(
      tasks: [SelectionLayerTask(renderer: renderer), NeighbourPrefetchTask(renderer: renderer, session: session), CompactionTask(renderer: renderer, tools: tools), GridBuildTask(strokes: strokes, session: session)],
      isAtRest: { [weak self] in self?.session.movement.phase == .idle })
  }

  private func viewportChanged(_ size: CGSize) {
    session.movement.setViewport(Vec2(Double(size.width), Double(size.height)))
    if !placedStart && size.width > 0 {
      placedStart = true
      if options.startAtBottom { session.movement.jump(to: session.movement.limits.bottomCamera) }
      if startsOnContent { jumpToContent(page: 0) }
      if let page = options.startPage, page >= 1, session.layout.frames.indices.contains(page - 1) {
        var camera = session.movement.camera
        camera.centre.y = session.layout.frames[page - 1].rect.minY - session.layout.metrics.topPadding + camera.viewport.y / (2 * camera.zoom)
        session.movement.jump(to: camera)
      }
      if let c = options.startCamera {
        var camera = session.movement.camera
        camera.centre = Vec2(c[0], c[1])
        camera.zoom = c[2]
        session.movement.jump(to: camera)
      }
    }
  }

  private func frameTicked(drew: Bool, frameStart: CFTimeInterval) {
    updateAffordance()
    if drew, firstFrameMs == nil, let started = openStartedAt {
      firstFrameMs = (CACurrentMediaTime() - started) * 1000
      refreshReadout()
    }
    if let t = undoTimes, t.drawn == nil, drew {
      undoTimes?.drawn = frameStart
      refreshReadout()
    }
    menuController.update()
    ask.frameTicked()
    refreshPicker()
    refreshPictureChrome()
    if drew && options.uiTest && frameStart - lastReadout > 0.1 {
      refreshReadout()
      lastReadout = frameStart
    }
  }

  /// The X at the selected picture's corner and the crop's buttons follow the model and the camera.
  private func refreshPictureChrome() {
    let state = selectionController.state
    var handles: [CGPoint] = []
    if state.cropSession == nil, !state.isLifted, selectionController.singlePicture != nil, let selection = state.selection,
       let frame = selectionController.frame(of: selection.page) {
      // The selection's resize handles on the glass (top-left first): the X sits just outside the top-left one and never takes a touch meant
      // for any of them.
      handles = SelectionGeometry(selection: selection, pageOrigin: frame.rect.origin).viewCorners(session.movement.camera).map { CGPoint(x: $0.x, y: $0.y) }
    }
    pictureChrome.update(handles: handles, cropping: state.cropSession != nil)
  }

  private func removePicture() {
    if selectionController.removeSelectedPicture() { coordinator?.setNeedsRender() }
    refreshPictureChrome()
    refreshReadout()
  }

  private func finishCrop(commit: Bool) {
    if commit { selectionController.commitCrop() } else { selectionController.cancelCrop() }
    coordinator?.setNeedsRender()
    refreshPictureChrome()
    refreshReadout()
  }

  /// Crop mode (the menu's "Crop", a test's entry): the picture shows whole, dimmed, with the window to drag.
  public func beginCropOfSelectedPicture() {
    if selectionController.beginCrop() { coordinator?.setNeedsRender(); refreshPictureChrome() }
  }

  private func updateAffordance() {
    let movement = session.movement
    let progress = session.pull.progress
    guard progress > 0 else { affordance.hide(); return }
    let content = session.layout.content
    let bottom = movement.camera.viewPoint(fromNotebook: Vec2(content.mid.x, content.maxY))
    affordance.show(progress: progress, armed: session.pull.isArmed, below: CGPoint(x: bottom.x, y: bottom.y))
  }

  // MARK: Diagnostics

  private func diagnostics() -> DiagnosticsSnapshot {
    var stats = renderer?.contentStatistics ?? ContentStatistics()
    let files = context.assets.statistics
    stats.assetFiles = files.files
    stats.assetBytes = files.bytes
    stats.imagesInNotebook = images.totalCount
    stats.pdfPagesInNotebook = session.document.pages.filter { $0.background.isPDF }.count
    stats.footprintBytes = ProcessMemory.footprintBytes()
    return session.diagnostics(
      frame: coordinator?.frameSnapshot() ?? FrameStatistics().snapshot(now: 0), content: stats,
      pen: penStatistics.snapshot, eraser: eraserStatistics.snapshot,
      selection: selectionController.statistics.snapshot(of: selectionController.state, layout: session.layout))
  }

  /// What the pen and the toolbar settings are, as `key=value` pairs the UI tests read.
  private func penReadout() -> String {
    let c = penConfiguration.configuration
    func f(_ v: Double) -> String { String(format: "%.2f", v) }
    // Where the notebook's view sits in the window: the app's own rows are above it, and a test turns view points into screen points with it.
    let origin = metalView.convert(CGPoint.zero, to: nil)
    return [
      "origin=\(f(Double(origin.x))),\(f(Double(origin.y)))",
      "pen=\(f(c.thickness))/\(f(c.pressureSensitivity))/\(f(c.tipSharpness))/\(String(format: "%02X%02X%02X", c.color.red, c.color.green, c.color.blue))",
      "pencilOnly=\(preferences.drawWithPencilOnly ? 1 : 0)",
      "touchRadius=\(String(format: "%.1f", arbiter.statistics.largestRadius))",
      "touchPalms=\(arbiter.statistics.palms)",
      "undo=\(commands.undoCount)",
      "redo=\(commands.redoCount)",
      "saves=\(autosaver?.saves ?? 0)",
      "saveError=\(autosaver?.lastError == nil ? 0 : 1)",
      "unsaved=\(autosaver?.hasUnsavedChanges == true ? 1 : 0)",
      "held=\(autosaver?.heldBackPages.count ?? 0)",
      "tool=\(tools.active.identifier.rawValue)",
      "eraser=\(f(eraserConfiguration.configuration.size))/\(eraserConfiguration.configuration.mode.rawValue)",
      "ring=\(toolCursor.ring == nil ? 0 : 1)",
      "loop=\(toolCursor.loop == nil ? 0 : 1)",
      "clip=\(selectionController.hasClip ? 1 : 0)",
      "pasteOffer=\(selectionController.state.pasteOffer == nil ? 0 : 1)",
      "menu=\(menuController.isVisible ? 1 : 0)",
      "shot=\(menuController.lastShot)",
      "cropping=\(selectionController.state.cropSession == nil ? 0 : 1)",
      "crop=\(cropText)",
      "shared=\(menuController.sharedPicture ? 1 : 0)",
      "imported=\(insertion?.imported ?? 0)",
      "importMs=\(f(insertion?.lastImportMs ?? 0))",
      "importFailures=\(insertion?.failures ?? 0)",
      "pdfImported=\(pdfImport?.imported ?? 0)",
      "pdfPagesImported=\(pdfImport?.pagesImported ?? 0)",
      "pdfImportMs=\(f(pdfImport?.lastImportMs ?? 0))",
      "pdfImportFailures=\(pdfImport?.failures ?? 0)",
      "shotMs=\(menuController.lastShotMs)",
      "shotPreview=\(menuController.isPreviewUp ? 1 : 0)",
      "boardImage=\(UIPasteboard.general.hasImages ? 1 : 0)",
      "undoMs=\(undoTimesText)",
      "boardURL=\(UIPasteboard.general.hasURLs ? 1 : 0)",
      "openMs=\(firstFrameMs.map { String(format: "%.1f", $0) } ?? "none")",
      "closeMs=\(String(format: "%.1f", previousCloseMs))",
      "memMB=\(ProcessMemory.footprintBytes() / 1_048_576)",
      "controllers=\(Self.alive)",
      ask.readout,
    ].joined(separator: " ")
  }

  /// The crop of the selected picture (or the one being cropped), "x0:y0:x1:y1" in fractions of the whole picture; "none" when no single picture.
  private var cropText: String {
    let crop = selectionController.state.cropSession?.working ?? selectionController.singlePicture?.crop
    guard let crop else { return "none" }
    return String(format: "%.3f:%.3f:%.3f:%.3f", crop.x0, crop.y0, crop.x1, crop.y1)
  }

  private func refreshReadout() {
    guard options.uiTest else { return }
    let text = diagnostics().readout + " " + penReadout()
    readout.text = text
    readout.accessibilityLabel = text
  }

  private func refreshHUD() {
    let d = diagnostics()
    let page = session.layout.nearestPageIndex(toY: d.camera.centre.y) + 1
    hud.update(d, pageNumber: page, touches: arbiter.statistics, palmRadii: (arbiter.palmRadius, arbiter.pinchPalmRadius))
  }

  /// The toolbar's "image" button: the photo picker (a generated picture in a test run).
  public func presentImagePicker() { insertion?.present() }

  /// The toolbar's "pdf" button: the document picker (a generated PDF in a test run).
  public func presentPDFPicker() { pdfImport?.present() }

  /// A PDF file another app handed over ("open in", the share sheet): its pages go after the page in the middle of the view. (One that arrives
  /// before the view has loaded, a cold launch from "open in", waits for it.)
  /// Scanned pages (the document camera's, or kept ones from the library) become pages after the page in the middle of the view: one PDF of them is built off
  /// the main thread and goes through the PDF import (the file kept once by its hash in the notebook's assets, the pages drawn like PDF pages, one undo step).
  /// `done` runs on the main queue once the pages are in the notebook AND written to its file (true), or when they could not be added (false): the scan
  /// inbox lets go of a scan only then, so a scan is never in neither place.
  public func importScannedPages(_ pages: [ScannedPage], done: ((Bool) -> Void)? = nil) {
    guard !pages.isEmpty else { done?(false); return }
    guard let pdfImport else { pendingScans.append((pages, done)); return }
    DispatchQueue.global(qos: .userInitiated).async { [weak self] in
      do {
        let data = try ScanPDFBuilder.makePDF(pages)
        DispatchQueue.main.async {
          pdfImport.importData(data) { [weak self] inserted in
            guard inserted, let self else { done?(false); return }
            self.saveNow()
            done?(self.autosaver == nil || self.autosaver?.lastError == nil)
          }
        }
      } catch {
        DispatchQueue.main.async { self?.pdfShowFailure("\(error)"); done?(false) }
      }
    }
  }

  public func importPDF(at url: URL) {
    guard let pdfImport else { pendingPDFURLs.append(url); return }
    pdfImport.open(url: url)
  }
  /// The image tool: the newest photos (prefetched when the notebook opened), shown in the toolbar's popover.
  public var recentPhotos: RecentPhotosModel? { insertion?.photos }
  /// The image button opens that popover, except in a run that inserts generated pictures (then it inserts one).
  public var imageButtonOpensTool: Bool { insertion?.opensTool ?? false }
  public func insertRecentPhoto(id: String) { insertion?.insertRecent(id: id) }

  /// A picture on the system pasteboard, at the middle of the view.
  public func pasteImageAtViewCentre() { insertion?.pasteFromPasteboard() }

  /// A finger held on the page (`PasteHold`): "paste" is offered at the held point; it goes away when the finger travels on.
  @objc private func pasteHoldChanged(_ gesture: UILongPressGestureRecognizer) {
    let point = gesture.location(in: metalView)
    switch gesture.state {
    case .began:
      let here = Vec2(Double(point.x), Double(point.y))
      // A picture under the finger (lasso in hand): selected, its menu up (a 0.5 s hold, as on a lasso area).
      if PasteHold.allowsPictureHold(arbiter: arbiter, at: ProcessInfo.processInfo.systemUptime, tool: tools.active.identifier),
         (tools.active as? LassoTool)?.holdPicture(atView: here) == true {
        pictureHoldOrigin = point
        menuController.update()
        return
      }
      let allowed = PasteHold.allows(
        arbiter: arbiter, at: ProcessInfo.processInfo.systemUptime, tool: tools.active.identifier, toolBusy: tools.isBusy,
        selectionUp: selectionController.selection != nil, clipboardHasInk: selectionController.hasClip)
      guard allowed else { return }
      pasteHoldOrigin = point
      selectionController.offerPasteHeld(at: session.movement.camera.notebookPoint(fromView: here))
    case .changed:
      if let origin = pictureHoldOrigin, PasteHold.hasMoved(from: Vec2(Double(origin.x), Double(origin.y)), to: Vec2(Double(point.x), Double(point.y))) { pictureHoldOrigin = nil }
      guard let origin = pasteHoldOrigin, PasteHold.hasMoved(from: Vec2(Double(origin.x), Double(origin.y)), to: Vec2(Double(point.x), Double(point.y))) else { return }
      pasteHoldOrigin = nil
      // The finger has become a drag: with the lasso it is now a loop, and its lift must select what it went round.
      selectionController.endHeldOffer()
      if selectionController.state.selection == nil { selectionController.state.offerPaste(at: nil) }
    default:
      pasteHoldOrigin = nil
      pictureHoldOrigin = nil
    }
  }

  /// Pastes the clipboard at the middle of the view, on the page under it (the Debug menu's, and a keyboard shortcut's, entry).
  public func pasteAtViewCentre() { menuController.pasteAtViewCentre() }

  private func showFailure(_ message: String) {
    let label = UILabel()
    label.text = message
    label.textColor = .white
    label.numberOfLines = 0
    // Constraints, not a frame: this is called from viewDidLoad, before the view has a size.
    label.translatesAutoresizingMaskIntoConstraints = false
    metalView.addSubview(label)
    NSLayoutConstraint.activate([
      label.leadingAnchor.constraint(equalTo: metalView.leadingAnchor, constant: 20),
      label.trailingAnchor.constraint(equalTo: metalView.trailingAnchor, constant: -20),
      label.centerYAnchor.constraint(equalTo: metalView.centerYAnchor),
    ])
  }
}

// MARK: Ask

extension NotebookViewController {
  /// Hands `AskController` what it needs of this screen: the camera and layout, a picture of part of a page, the notebook's file brought up to date, the frame loop.
  fileprivate func makeAsk() -> AskController {
    let controller = AskController(
      store: askDraftStore, context: context, selection: selectionController, pen: penConfiguration,
      layout: { [weak self] in self?.session.layout ?? NotebookLayout(pages: []) },
      camera: { [weak self] in self?.session.movement.camera ?? Camera(centre: .zero, zoom: 1, viewport: .zero) },
      picture: { [weak self] page, rect, perUnit in
        guard let self else { return nil }
        return self.renderer?.submitRegion(scene: self.session.scene, page: page, rect: rect, pixelsPerUnit: perUnit)
      },
      flush: { [weak self] in
        // The notebook's file is written from what is on the screen now; waiting for the write is off the main thread.
        let saver = await MainActor.run { () -> SaverBox? in
          guard let self else { return nil }
          self.selectionController.flush()
          self.autosaver?.flush()
          return self.autosaver.map(SaverBox.init)
        }
        if let saver { await Task.detached { saver.saver.waitUntilWritten() }.value }
      },
      wake: { [weak self] in self?.coordinator?.setNeedsRender() })
    controller.onChange = { [weak self] in self?.refreshReadout() }
    controller.onGoTo = { [weak self] hint in
      guard let self else { return }
      let frames = self.session.layout.frames
      if frames.indices.contains(hint.pageNumber - 1), hint.pageNumber - 1 != self.session.currentPageIndex {
        self.session.movement.glide(toTopOf: frames[hint.pageNumber - 1])
      } else {
        self.session.movement.jump(to: hint.camera(from: self.session.movement.camera))
      }
      self.coordinator?.setNeedsRender()
    }
    return controller
  }
}

private final class SaverBox: @unchecked Sendable {
  let saver: Autosaver
  init(_ saver: Autosaver) { self.saver = saver }
}

// MARK: The selection menu's host

extension NotebookViewController: SelectionMenuController.Host {
  var menuContainer: UIView { metalView }
  var menuCamera: Camera { session.movement.camera }
  var menuToolIsBusy: Bool { tools.isBusy }
  var menuIsStill: Bool { session.movement.phase == .idle && !tools.isBusy }

  func menuPicture(page: PageID, rect: Rect, pixelsPerUnit: Double) -> NotebookRenderer.PendingImage? {
    renderer?.submitRegion(scene: session.scene, page: page, rect: rect, pixelsPerUnit: pixelsPerUnit)
  }

  var menuScreenScale: Double { Double(view.window?.screen.scale ?? view.traitCollection.displayScale) }

  func menuPresent(_ controller: UIViewController, animated: Bool, completion: (() -> Void)?) { present(controller, animated: animated, completion: completion) }

  func menuDidAct() { refreshReadout() }
  func menuAsk() { ask.beginFromSelection() }
  func menuPictureData(for asset: AssetID) -> Data? { try? context.assets.data(for: asset) }

}

// MARK: The image insertion's host

extension NotebookViewController: ImageInsertionController.Host {
  var insertionCentre: Vec2 { session.movement.camera.centre }
  func insertionPresent(_ controller: UIViewController) { present(controller, animated: true) }
  func insertionDidChange() { menuController.update(); refreshReadout() }
  func insertionSelectLasso() { tools.select(.lasso) }
}

// MARK: The PDF import's host

extension NotebookViewController: PDFImportController.Host {
  var pdfInsertionIndex: Int { session.currentPageIndex + 1 }

  func pdfPresent(_ controller: UIViewController) { present(controller, animated: true) }

  func pdfDidInsert(firstPageAt index: Int) {
    // Whatever was selected stays where it is; the notebook grew under it. The first new page comes to the top of the screen.
    if session.layout.frames.indices.contains(index) { session.movement.glide(toTopOf: session.layout.frames[index]) }
    coordinator?.setNeedsRender()
  }

  func pdfDidChange() { refreshReadout() }

  func pdfShowFailure(_ message: String) {
    let alert = UIAlertController(title: "can't open this pdf", message: message, preferredStyle: .alert)
    alert.addAction(UIAlertAction(title: "ok", style: .default))
    alert.view.accessibilityIdentifier = "pdf-failure"
    present(alert, animated: true)
  }
}
#endif
