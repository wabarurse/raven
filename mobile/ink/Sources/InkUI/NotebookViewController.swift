#if canImport(UIKit)
import UIKit
import simd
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
  /// Undo and redo (the toolbar's).
  public let commands: CommandStack
  /// The pen in hand (the toolbar's).
  public let penConfiguration: PenConfigurationStore
  /// The eraser in hand (the toolbar's).
  public let eraserConfiguration: EraserConfigurationStore
  public let preferences: InkPreferences
  public let tools: ToolController
  private let options: InkLaunchOptions
  private let context: InkNotebookContext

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
  private let editMenu = SelectionEditMenu()
  /// Holding a finger on the page offers "paste" (as ravenh does): recognized beside the page's pan and pinch, never instead of them.
  /// Two fingers tapping twice: undo, in every tool.
  private let undoTap: TwoFingerDoubleTapRecognizer
  /// The camera when each of the last two possible taps began (the first finger landing): where the page was before the two taps of a double tap touched it.
  private var gestureCameras = GestureCameraMemory()
  /// The last double tap's latency: the touch event, the callback, the undo call, the first frame drawn after it (the readout's `undoMs`).
  private var undoTimes: (event: TimeInterval, recognised: TimeInterval, undoMs: Double, drawn: TimeInterval?)?
  private let pasteHold = UILongPressGestureRecognizer()
  private var pasteHoldOrigin: CGPoint?
  /// The camera when the paste menu came up: a page that moves from there takes it down.
  private var pasteCamera: (centre: Vec2, zoom: Double)?
  private var lastShot = "none"
  /// The screenshot flow's milliseconds (render, preview up, encode, write, sheet made, sheet presented): the readout and the numbers a review prints.
  private var lastShotMs = "none"
  /// The screenshot sheet while it is up.
  private var screenshotSheet: ScreenshotViewController?
  private var screenshotTimes: [String: Double] = [:]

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
  private var placedStart = false
  private var idleWork: IdleWork?
  private var pencilAdapter: PencilInteractionAdapter?

  public init(context: InkNotebookContext) {
    self.context = context
    options = context.options
    strokes = context.strokes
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
    let selection = SelectionController(store: context.strokes, commands: context.commands, layout: { session.layout })
    selection.clipboard = SystemClipboard()
    selectionController = selection
    let environment = ToolEnvironment(
      store: context.strokes, commands: context.commands, configuration: context.configuration,
      layout: { session.layout }, camera: { time in recorder.camera(at: time) },
      eraser: context.eraser, cursor: context.cursor, eraserStatistics: context.eraserStatistics, selection: selection)
    tools = ToolController(tools: ToolFactory.makeTools(environment), initial: context.options.tool.map { ToolID($0) } ?? .pen)
    super.init(nibName: nil, bundle: nil)
  }

  public required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

  // MARK: Lifecycle

  public override func loadView() { view = metalView }

  public override func viewDidLoad() {
    super.viewDidLoad()
    overrideUserInterfaceStyle = .dark
    metalView.backgroundColor = UIColor(red: 0x22 / 255.0, green: 0x22 / 255.0, blue: 0x24 / 255.0, alpha: 1)

    do {
      let context = try MetalContext()
      context.configure(metalView.metalLayer)
      renderer = try NotebookRenderer.inkRenderer(context: context, strokes: strokes)
      renderer?.cursor = toolCursor
      renderer?.selection = selectionController.state
      if let renderer { idleWork = makeIdleWork(renderer: renderer) }
    } catch {
      showFailure("metal unavailable: \(error)")
    }

    let coordinator = RenderCoordinator(movement: session.movement, document: session.document, strokes: strokes) { [weak self] camera in
      guard let self, let renderer = self.renderer else { return false }
      return self.draw(renderer, camera: camera)
    }
    coordinator.onFrameStart = { [weak self] _ in self?.consumePenInput() }
    coordinator.cameraStamp = { [weak self] time in self?.cameraRecorder.stampOverride = time }
    coordinator.onTick = { [weak self] drew, started in self?.frameTicked(drew: drew, frameStart: started) }
    coordinator.onSleep = { [weak self] in
      self?.refreshReadout()
      self?.idleWork?.schedule()
    }
    coordinator.toolCursorDidChange(toolCursor)
    toolCursor.observers.add(coordinator)
    selectionController.state.observers.add(coordinator)
    selectionController.state.observers.add(self)
    selectionController.imageProvider = { [weak self] page, rect in self?.makeImageEncoder(page: page, rect: rect) }
    arbiter.stylusClaim = { [weak self] point, time in self?.tools.claimsTouch(atView: point, time: time) ?? false }
    editMenu.onPick = { [weak self] item in self?.perform(item) }
    editMenu.targetRect = { [weak self] mode in
      guard let self, mode == .selection, let area = self.selectedAreaOnGlass(self.selectionController.state) else { return nil }
      return area.intersection(self.metalView.bounds)
    }
    editMenu.install(on: metalView)
    self.coordinator = coordinator

    applyLaunchContent()
    startPersistence()
    if let problem = context.openError { showFailure(problem) }

    stylusQueue.sink = tools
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
    NotificationCenter.default.addObserver(forName: UIPasteboard.changedNotification, object: nil, queue: .main) { [weak self] _ in self?.refreshReadout() }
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

    metalView.addSubview(affordance)
    metalView.addSubview(hud)
    hud.frame.origin = CGPoint(x: 12, y: 44)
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
    return !view.isDescendant(of: picker)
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
    updateMenu()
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
    picker.frame = CGRect(x: 12 + insets.left, y: view.bounds.height - insets.bottom - 34 - 12, width: 40, height: 34)
  }

  public override func viewDidAppear(_ animated: Bool) {
    super.viewDidAppear(animated)
    let fps = view.window?.windowScene?.screen.maximumFramesPerSecond ?? 60
    coordinator?.setMaximumFramesPerSecond(fps)
    coordinator?.setNeedsRender()
  }

  public override var prefersStatusBarHidden: Bool { true }
  public override var prefersHomeIndicatorAutoHidden: Bool { true }

  deinit {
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
    for page in session.document.pages { strokes.removeAll(on: page.id) }
  }

  public static func documentsURL(_ name: String) -> URL { InkNotebookContext.documentsURL(name) }

  public func saveNotebook(named name: String = "notebook.rink") throws {
    try NotebookFile.save(document: session.document, strokes: strokes, to: Self.documentsURL(name))
  }

  public func loadNotebook(named name: String = "notebook.rink") throws {
    try NotebookFile.load(from: Self.documentsURL(name)).apply(to: session.document, strokes: strokes)
    commands.clear()
  }

  // MARK: Pen

  /// Undo the last change (not while a stroke is being drawn).
  public func undo() {
    guard !tools.isBusy else { return }
    selectionController.flush()
    commands.undo()
  }

  public func redo() {
    guard !tools.isBusy else { return }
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
    let saver = Autosaver(storage: storage, document: session.document, store: strokes)
    saver.onSaved = { [weak self] in self?.refreshReadout() }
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
    }
  }

  private func frameTicked(drew: Bool, frameStart: CFTimeInterval) {
    updateAffordance()
    if let t = undoTimes, t.drawn == nil, drew {
      undoTimes?.drawn = frameStart
      refreshReadout()
    }
    updateMenu()
    refreshPicker()
    if drew && options.uiTest && frameStart - lastReadout > 0.1 {
      refreshReadout()
      lastReadout = frameStart
    }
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
    session.diagnostics(
      frame: coordinator?.frameSnapshot() ?? FrameStatistics().snapshot(now: 0), content: renderer?.contentStatistics ?? ContentStatistics(),
      pen: penStatistics.snapshot, eraser: eraserStatistics.snapshot,
      selection: selectionController.statistics.snapshot(of: selectionController.state, layout: session.layout))
  }

  /// What the pen and the toolbar settings are, as `key=value` pairs the UI tests read.
  private func penReadout() -> String {
    let c = penConfiguration.configuration
    func f(_ v: Double) -> String { String(format: "%.2f", v) }
    return [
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
      "clip=\(selectionController.clipboard.hasInk ? 1 : 0)",
      "pasteOffer=\(selectionController.state.pasteOffer == nil ? 0 : 1)",
      "menu=\(editMenu.isUp ? 1 : 0)",
      "shot=\(lastShot)",
      "shotMs=\(lastShotMs)",
      "shotPreview=\(screenshotSheet == nil ? 0 : 1)",
      "boardImage=\(UIPasteboard.general.hasImages ? 1 : 0)",
      "undoMs=\(undoTimesText)",
      "boardURL=\(UIPasteboard.general.hasURLs ? 1 : 0)",
    ].joined(separator: " ")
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

  // MARK: The selection's menu, the clipboard, the screenshot

  /// A system dismissal (a tap elsewhere) is taken as the user's "away" after this long: the lasso tool reads the same tap and decides for
  /// itself (inside the area it hides the menu, outside it clears the selection), and the model must not be changed under it.
  private static let menuDismissGrace = 0.25

  /// Brings the native menu up or takes it down to match what is wanted (`SelectionMenuItem.wanted`: the selection's menu after a tap inside
  /// its area, "paste" after a hold on empty paper with ink on the clipboard). The selection's menu comes up only when everything is still;
  /// it goes away, and stays away until the next tap, when the page moves (pan, pinch, fling), the selection is lifted or a touch is on the
  /// tool. The paste menu comes up under the finger that holds (the page may be "touched" by it) and goes away when the page moves from
  /// where it was, when the finger travels (`pasteHoldChanged`) or when anything else is tapped.
  private func updateMenu() {
    let state = selectionController.state
    let camera = session.movement.camera
    let still = session.movement.phase == .idle && !tools.isBusy && !state.isLifted && !selectionController.hasPendingDrop
    let wanted = SelectionMenuItem.wanted(state, clipboardHasInk: selectionController.clipboard.hasInk)
    if let shown = editMenu.mode, shown != wanted { editMenu.dismiss() }   // the model moved on: a tap hid it, the selection changed
    if wanted != .paste { pasteCamera = nil }
    guard let wanted else { return }
    var ok = still
    if wanted == .paste {
      let moved = pasteCamera.map { simd_distance($0.centre, camera.centre) * camera.zoom > 2 || abs($0.zoom - camera.zoom) > 1e-6 } ?? false
      ok = !moved && !state.isLifted && !selectionController.hasPendingDrop
    }
    if editMenu.mode == wanted {
      if !ok {
        editMenu.dismiss()
        forgetMenu(wanted)
      } else if !editMenu.isUp, CACurrentMediaTime() - editMenu.dismissedAt > Self.menuDismissGrace {
        editMenu.dismiss()   // the system took it down (a tap on a toolbar button, ...): it does not come back by itself
        forgetMenu(wanted)
      }
      return
    }
    guard ok, let source = menuSource(for: wanted) else { return }
    if wanted == .paste { pasteCamera = (camera.centre, camera.zoom) }
    editMenu.present(wanted, at: source)
  }

  /// A finger held on the page (`PasteHold`): "paste" is offered at the held point; it goes away when the finger travels on.
  @objc private func pasteHoldChanged(_ gesture: UILongPressGestureRecognizer) {
    let point = gesture.location(in: metalView)
    switch gesture.state {
    case .began:
      let here = Vec2(Double(point.x), Double(point.y))
      let allowed = PasteHold.allows(
        arbiter: arbiter, at: ProcessInfo.processInfo.systemUptime, tool: tools.active.identifier, toolBusy: tools.isBusy,
        selectionUp: selectionController.selection != nil, clipboardHasInk: selectionController.clipboard.hasInk)
      guard allowed else { return }
      pasteHoldOrigin = point
      selectionController.offerPasteHeld(at: session.movement.camera.notebookPoint(fromView: here))
    case .changed:
      guard let origin = pasteHoldOrigin, PasteHold.hasMoved(from: Vec2(Double(origin.x), Double(origin.y)), to: Vec2(Double(point.x), Double(point.y))) else { return }
      pasteHoldOrigin = nil
      // The finger has become a drag: with the lasso it is now a loop, and its lift must select what it went round.
      selectionController.endHeldOffer()
      if selectionController.state.selection == nil { selectionController.state.offerPaste(at: nil) }
    default:
      pasteHoldOrigin = nil
    }
  }

  /// The model says the menu is not wanted any more.
  private func forgetMenu(_ mode: SelectionMenuMode) {
    switch mode {
    case .selection: selectionController.hideMenu()
    case .paste: selectionController.state.offerPaste(at: nil)
    }
  }

  /// Where the menu's arrow points, in the canvas's points: the top centre of the selected area (the menu sits above it; the system flips it
  /// below when there is no room), or the place of the hold that offered "paste".
  private func menuSource(for mode: SelectionMenuMode) -> CGPoint? {
    let state = selectionController.state
    let camera = session.movement.camera
    let bounds = metalView.bounds.insetBy(dx: 8, dy: 8)
    var point: CGPoint
    switch mode {
    case .selection:
      guard let rect = selectedAreaOnGlass(state) else { return nil }
      point = CGPoint(x: rect.midX, y: rect.minY)
    case .paste:
      guard let offer = state.pasteOffer else { return nil }
      let view = camera.viewPoint(fromNotebook: offer)
      point = CGPoint(x: view.x, y: view.y)
    }
    point.x = min(max(point.x, bounds.minX), bounds.maxX)
    point.y = min(max(point.y, bounds.minY), bounds.maxY)
    return point
  }

  /// The selected area's bounds on the glass.
  private func selectedAreaOnGlass(_ state: SelectionState) -> CGRect? {
    guard let selection = state.selection, let frame = selectionController.frame(of: selection.page) else { return nil }
    let corners = SelectionGeometry(selection: selection, pageOrigin: frame.rect.origin).viewCorners(session.movement.camera)
    guard let minX = corners.map({ $0.x }).min(), let maxX = corners.map({ $0.x }).max(), let minY = corners.map({ $0.y }).min(), let maxY = corners.map({ $0.y }).max() else { return nil }
    return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
  }

  /// What the user picked in the menu.
  private func perform(_ item: SelectionMenuItem) {
    // Not while a drop is waiting for its commit or a touch is moving the selection (the menu is dismissed then; a late pick is stale).
    guard !tools.isBusy, !selectionController.state.isLifted, !selectionController.hasPendingDrop else { return }
    if item == .screenshot { takeScreenshot() }
    selectionController.perform(item)
    updateMenu()
    refreshReadout()
  }

  /// Pastes the clipboard at the middle of the view, on the page under it (the Debug menu's, and a keyboard shortcut's, entry).
  public func pasteAtViewCentre() {
    selectionController.paste(at: session.movement.camera.centre)
    updateMenu()
    refreshReadout()
  }

  /// Device pixels to a page unit for a picture of a selection: 3, as much as the iPad's 2.8 at the fit zoom, but never a side over 4096 pixels.
  static func imageScale(for box: Rect) -> Double { min(3.0, 4096 / max(box.width, box.height, 1)) }

  /// `rect` of `page` padded a little and clipped to the page: the part a picture of a selected area shows.
  private func screenshotBox(page: PageID, rect: Rect) -> Rect {
    let padded = rect.insetBy(dx: -6, dy: -6)
    let size = selectionController.frame(of: page)?.rect.size ?? Vec2(padded.maxX, padded.maxY)
    let lo = Vec2(max(padded.minX, 0), max(padded.minY, 0)), hi = Vec2(min(padded.maxX, size.x), min(padded.maxY, size.y))
    return Rect(x: lo.x, y: lo.y, width: max(hi.x - lo.x, 0), height: max(hi.y - lo.y, 0))
  }

  /// The GPU part of a picture of `rect` of `page` now (the renderer, the same one the screen uses); the closure encodes the PNG on any queue.
  private func makeImageEncoder(page: PageID, rect: Rect) -> (() -> Data?)? {
    guard let renderer else { return nil }
    // The scale is chosen for the part that is drawn (the box clipped to its page): a selection grown past the page's edge would
    // otherwise get a coarser picture than its visible part needs.
    let box = screenshotBox(page: page, rect: rect)
    guard let image = renderer.renderRegion(scene: session.scene, page: page, rect: box, pixelsPerUnit: Self.imageScale(for: box)) else { return nil }
    lastShot = "\(image.width)x\(image.height)"
    return { PNGEncoder.encode(image) }
  }

  // MARK: The screenshot: a form sheet with Cancel and Share (the flow of Goodnotes)

  /// Take Screenshot: the selected area's bounding box, paper and ruling included, drawn at the pixels the screen shows it with (capped:
  /// `ScreenshotPlan`) and put on a native form sheet AT ONCE (`ScreenshotViewController`); the PNG is encoded and written off the main thread
  /// meanwhile (`ScreenshotJob`). Cancel only takes the sheet down (the selection stays); Share opens the system share sheet from the share
  /// button (it has Copy, Save Image, ...). The sheet saves through the system: this app asks for no Photos permission.
  private func takeScreenshot() {
    guard screenshotSheet == nil, let renderer, let selection = selectionController.selection else { return }
    let t0 = CACurrentMediaTime()
    let box = screenshotBox(page: selection.page, rect: selection.area)
    let screenScale = Double(view.window?.screen.scale ?? view.traitCollection.displayScale)
    let ppu = ScreenshotPlan.pixelsPerUnit(areaSize: Vec2(box.width, box.height), zoom: session.movement.camera.zoom, screenScale: screenScale)
    guard let image = renderer.renderRegion(scene: session.scene, page: selection.page, rect: box, pixelsPerUnit: ppu),
          let cg = PNGEncoder.cgImage(image) else { return }
    lastShot = "\(image.width)x\(image.height)"
    let t1 = CACurrentMediaTime()
    let job = ScreenshotJob(image)
    let sheet = ScreenshotViewController(image: UIImage(cgImage: cg), job: job)
    sheet.onDismissed = { [weak self, weak sheet] in
      guard let self, self.screenshotSheet === sheet else { return }
      self.screenshotSheet = nil
      self.refreshReadout()
    }
    sheet.onSharePresented = { [weak self] ms in
      self?.screenshotTimes["share"] = ms
      self?.refreshShotTimes()
    }
    screenshotSheet = sheet
    screenshotTimes = ["render": (t1 - t0) * 1000]
    present(sheet.inNavigationController(), animated: true) { [weak self] in
      self?.screenshotTimes["shown"] = (CACurrentMediaTime() - t0) * 1000
      self?.refreshShotTimes()
    }
    screenshotTimes["present"] = (CACurrentMediaTime() - t0) * 1000
    refreshShotTimes()
    job.whenReady { [weak self] _ in
      self?.screenshotTimes["encode"] = job.encodeMs
      self?.screenshotTimes["write"] = job.writeMs
      self?.refreshShotTimes()
    }
  }

  private func refreshShotTimes() {
    let order = ["render", "present", "shown", "encode", "write", "share"]
    lastShotMs = order.compactMap { key in screenshotTimes[key].map { "\(key):\(Int($0.rounded()))" } }.joined(separator: ",")
    refreshReadout()
  }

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
#endif
