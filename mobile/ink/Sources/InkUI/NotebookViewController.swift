#if canImport(UIKit)
import UIKit
import InkCore
import InkRender

/// Hosts a notebook: the Metal view, the finger recognizer, the pull-to-add hint, the debug HUD
/// and the test readout, and wires them to a `NotebookSession`.
///
/// Only wiring lives here: when and how often frames are drawn is the `RenderCoordinator`'s
/// business (display link, needs-render flag, frame statistics), what moves the camera is the
/// session's `MovementDriver`, and drawing is the `NotebookRenderer`'s.
public final class NotebookViewController: UIViewController, UIGestureRecognizerDelegate {
  public let session: NotebookSession
  /// The notebook's strokes, by page. The renderer, the file and the sample-content actions share it.
  public let strokes: StrokeStore
  private let options: InkLaunchOptions

  private let metalView = MetalNotebookView()
  private let gesture = MovementGestureRecognizer()
  private let affordance = PullToAddAffordanceView()
  private let hud = DebugHUDView()
  private let picker = TemplatePickerButton()
  private let preferences = TemplatePreferences()
  private let readout = UILabel()
  private var renderer: NotebookRenderer?
  private var coordinator: RenderCoordinator?
  private var hudTimer: Timer?
  private var lastReadout: TimeInterval = 0
  private var placedStart = false
  private var prefetching = false

  public init(document: Document, strokes: StrokeStore = StrokeStore(), options: InkLaunchOptions = .current) {
    self.options = options
    self.strokes = strokes
    session = NotebookSession(document: document)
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
    } catch {
      showFailure("metal unavailable: \(error)")
    }

    let coordinator = RenderCoordinator(movement: session.movement, document: session.document, strokes: strokes) { [weak self] camera in
      guard let self, let renderer = self.renderer else { return false }
      return renderer.render(scene: self.session.scene, camera: camera, into: self.metalView.metalLayer)
    }
    coordinator.onTick = { [weak self] drew, started in self?.frameTicked(drew: drew, frameStart: started) }
    coordinator.onSleep = { [weak self] in
      self?.refreshReadout()
      self?.prefetchWhenIdle()
    }
    self.coordinator = coordinator

    applyLaunchContent()

    metalView.onLayout = { [weak self] size in self?.viewportChanged(size) }
    gesture.onBegan = { [weak self] in self?.coordinator?.gestureBegan() }
    gesture.onSample = { [weak self] sample, time in self?.session.movement.touchesChanged(sample, at: time) }
    gesture.onEnded = { [weak self] time in self?.session.movement.touchesEnded(at: time) }
    gesture.onCancelled = { [weak self] time in self?.session.movement.touchesCancelled(at: time) }
    gesture.delegate = self
    metalView.addGestureRecognizer(gesture)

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

  public override func viewDidLayoutSubviews() {
    super.viewDidLayoutSubviews()
    picker.frame = CGRect(x: 12, y: 8, width: 40, height: 34)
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
    if !options.uiTest { preferences.template = template }
    refreshPicker()
    refreshReadout()
  }

  private func refreshPicker() {
    let pages = session.document.pages
    let index = session.currentPageIndex
    picker.setShown(pages.indices.contains(index) ? pages[index].background.template : nil)
  }

  /// A touch on the picker belongs to the picker, not to the movement.
  public func gestureRecognizer(_ recognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
    !(touch.view?.isDescendant(of: picker) ?? false)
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

  public func clearAllStrokes() { strokes.removeAll() }

  public static func documentsURL(_ name: String) -> URL {
    FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent(name)
  }

  public func saveNotebook(named name: String = "notebook.rink") throws {
    try NotebookFile.save(document: session.document, strokes: strokes, to: Self.documentsURL(name))
  }

  public func loadNotebook(named name: String = "notebook.rink") throws {
    try NotebookFile.load(from: Self.documentsURL(name)).apply(to: session.document, strokes: strokes)
  }

  private func applyLaunchContent() {
    if let name = options.loadName {
      do { try loadNotebook(named: name) } catch { showFailure("could not load \(name): \(error)") }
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

  /// After a run of frames, builds the buffers of the pages just outside the view one at a time (each
  /// is a main-queue hop, so a touch is never queued behind more than one), so the next movement
  /// meets them already built. It draws nothing, and an idle notebook stays at 0 frames.
  private func prefetchWhenIdle() {
    guard !prefetching else { return }
    prefetching = true
    DispatchQueue.main.async { [weak self] in self?.prefetchStep() }
  }

  private func prefetchStep() {
    guard let renderer, session.movement.phase == .idle,
          renderer.prepareNeighbours(scene: session.scene, camera: session.movement.camera) else {
      prefetching = false
      return
    }
    DispatchQueue.main.async { [weak self] in self?.prefetchStep() }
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
    session.diagnostics(frame: coordinator?.frameSnapshot() ?? FrameStatistics().snapshot(now: 0), content: renderer?.contentStatistics ?? ContentStatistics())
  }

  private func refreshReadout() {
    guard options.uiTest else { return }
    let text = diagnostics().readout
    readout.text = text
    readout.accessibilityLabel = text
  }

  private func refreshHUD() {
    let d = diagnostics()
    let page = session.layout.nearestPageIndex(toY: d.camera.centre.y) + 1
    hud.update(d, pageNumber: page)
  }

  private func showFailure(_ message: String) {
    let label = UILabel()
    label.text = message
    label.textColor = .white
    label.numberOfLines = 0
    label.frame = metalView.bounds.insetBy(dx: 20, dy: 80)
    label.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    metalView.addSubview(label)
  }
}
#endif
