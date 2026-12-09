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
public final class NotebookViewController: UIViewController {
  public let session: NotebookSession
  private let options: InkLaunchOptions

  private let metalView = MetalNotebookView()
  private let gesture = MovementGestureRecognizer()
  private let affordance = PullToAddAffordanceView()
  private let hud = DebugHUDView()
  private let readout = UILabel()
  private var renderer: NotebookRenderer?
  private var coordinator: RenderCoordinator?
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
    metalView.backgroundColor = UIColor(red: 0x1A / 255.0, green: 0x1A / 255.0, blue: 0x1C / 255.0, alpha: 1)

    do {
      let context = try MetalContext()
      context.configure(metalView.metalLayer)
      renderer = try NotebookRenderer(context: context)
    } catch {
      showFailure("metal unavailable: \(error)")
    }

    let coordinator = RenderCoordinator(movement: session.movement, document: session.document) { [weak self] camera in
      guard let self, let renderer = self.renderer else { return false }
      return renderer.render(scene: self.session.scene, camera: camera, into: self.metalView.metalLayer)
    }
    coordinator.onTick = { [weak self] drew, started in self?.frameTicked(drew: drew, frameStart: started) }
    coordinator.onSleep = { [weak self] in self?.refreshReadout() }
    self.coordinator = coordinator

    metalView.onLayout = { [weak self] size in self?.viewportChanged(size) }
    gesture.onBegan = { [weak self] in self?.coordinator?.gestureBegan() }
    gesture.onSample = { [weak self] sample, time in self?.session.movement.touchesChanged(sample, at: time) }
    gesture.onEnded = { [weak self] time in self?.session.movement.touchesEnded(at: time) }
    gesture.onCancelled = { [weak self] time in self?.session.movement.touchesCancelled(at: time) }
    metalView.addGestureRecognizer(gesture)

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

  // MARK: Frames

  private func viewportChanged(_ size: CGSize) {
    session.movement.setViewport(Vec2(Double(size.width), Double(size.height)))
    if !placedStart && size.width > 0 {
      placedStart = true
      if options.startAtBottom { session.movement.jump(to: session.movement.limits.bottomCamera) }
    }
  }

  private func frameTicked(drew: Bool, frameStart: CFTimeInterval) {
    updateAffordance()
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
    session.diagnostics(frame: coordinator?.frameSnapshot() ?? FrameStatistics().snapshot(now: 0))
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
