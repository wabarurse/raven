#if canImport(UIKit)
import UIKit
import InkCore
import InkRender

/// Hosts a notebook: the Metal view, the finger recognizer, the pull-to-add hint, the debug HUD
/// and the test readout, and wires them to a `NotebookSession`.
///
/// Redraw policy (the rule "nothing is drawn while idle"): the display link sleeps. A camera
/// change or a document change sets `needsRender` and wakes it; each tick advances the movement
/// physics to the frame's target time, draws if needed, and goes back to sleep once nothing moves
/// and nothing is pending.
public final class NotebookViewController: UIViewController, CameraObserver, DocumentObserver, UIGestureRecognizerDelegate {
  public let session: NotebookSession
  private let options: InkLaunchOptions

  private let metalView = MetalNotebookView()
  private let gesture = MovementGestureRecognizer()
  private let affordance = PullToAddAffordanceView()
  private let hud = DebugHUDView()
  private let picker = TemplatePickerButton()
  private let preferences = TemplatePreferences()
  private let readout = UILabel()
  private var renderer: NotebookRenderer?
  private var loop: RenderLoop?
  private var stats = FrameStatistics(slot: 1.0 / 60)
  private var needsRender = true
  private var hudTimer: Timer?
  private var lastReadout: TimeInterval = 0
  private var placedStart = false

  public init(document: Document, options: InkLaunchOptions = .current) {
    self.options = options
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
      renderer = try NotebookRenderer(context: context)
    } catch {
      showFailure("metal unavailable: \(error)")
    }

    loop = RenderLoop { [weak self] link in self?.tick(link) }
    session.movement.cameraObservers.add(self)
    session.document.observers.add(self)

    metalView.onLayout = { [weak self] size in self?.viewportChanged(size) }
    gesture.onBegan = { [weak self] in
      // A new gesture from rest starts a new measurement; one that interrupts motion continues it.
      if self?.session.movement.phase == .idle { self?.stats.reset() }
    }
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
    stats.slot = 1.0 / Double(max(fps, 60))
    wake()
  }

  public override var prefersStatusBarHidden: Bool { true }
  public override var prefersHomeIndicatorAutoHidden: Bool { true }

  deinit {
    hudTimer?.invalidate()
    loop?.invalidate()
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

  // MARK: Observers

  public func cameraDidChange(_ source: CameraSource) { wake() }

  public func document(_ document: Document, didChange change: DocumentChange) { wake() }

  // MARK: Frames

  private func wake() {
    needsRender = true
    loop?.wake()
  }

  private func viewportChanged(_ size: CGSize) {
    session.movement.setViewport(Vec2(Double(size.width), Double(size.height)))
    if !placedStart && size.width > 0 {
      placedStart = true
      if options.startAtBottom { session.movement.jump(to: session.movement.limits.bottomCamera) }
    }
  }

  private func tick(_ link: CADisplayLink) {
    let started = CACurrentMediaTime()
    let movement = session.movement
    movement.step(at: link.targetTimestamp)

    var drew = false
    if needsRender {
      needsRender = false
      if let renderer, movement.camera.viewport.x > 0 {
        drew = renderer.render(scene: session.scene, camera: movement.camera, into: metalView.metalLayer)
        if !drew { needsRender = true }
      }
    }
    updateAffordance()
    refreshPicker()
    if drew {
      stats.record(timestamp: link.timestamp, work: CACurrentMediaTime() - started)
      if options.uiTest && started - lastReadout > 0.1 { refreshReadout(); lastReadout = started }
    }
    if !movement.isAnimating && !needsRender {
      loop?.sleep()
      stats.idle()
      refreshReadout()
    }
  }

  private func updateAffordance() {
    let movement = session.movement
    let progress = movement.pullProgress
    guard progress > 0 else { affordance.hide(); return }
    let content = session.layout.content
    let bottom = movement.camera.viewPoint(fromNotebook: Vec2(content.mid.x, content.maxY))
    affordance.show(progress: progress, armed: movement.isPullArmed, below: CGPoint(x: bottom.x, y: bottom.y))
  }

  // MARK: Diagnostics

  private func diagnostics() -> DiagnosticsSnapshot {
    session.diagnostics(frame: stats.snapshot(now: CACurrentMediaTime()))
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
