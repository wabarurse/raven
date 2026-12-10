import Foundation
import simd

/// The lasso: select with a loop or a tap, then move, resize and rotate the selection with a touch that starts on it.
///
/// **Selecting.** A touch that starts outside the selection box (or with no selection) draws a loop on the page under its first
/// sample, in page units, drawn by the renderer dashed and closed through the camera. At lift the loop picks the items it holds
/// (`StrokeSelector`: a stroke is picked when at least half of its length is inside). A touch that hardly moved (under 8 points in
/// under 0.6 s) is a tap: it picks the topmost item under it, or, on empty paper, clears the selection (and offers "paste" where it
/// landed if the clipboard has ink). The Pencil draws the loop; a finger draws it only with "pencil only" off (the arbiter decides
/// what reaches a tool).
///
/// **Manipulating.** A touch that starts on the selection's box or a handle (`SelectionGeometry.hit`) grabs it, with the Pencil or one
/// finger, also in pencil-only mode (`claimsTouch` tells the arbiter): the body moves it, a corner resizes it uniformly about the opposite
/// corner, the handle above the box turns it. Nothing happens for the first 3 points of travel (a finger that turns into a pinch has
/// done nothing and is let go); then the selection is lifted into the selection layer and follows the touch with a transform; at
/// lift the drop is committed as one command (`SelectionController`).
///
/// Two fingers always move the page; one that is already dragging the selection when the second lands lets go where it is (it keeps what
/// it moved). Switching tool drops the selection.
public final class LassoTool: Tool {
  public let identifier = ToolID.lasso
  private let environment: ToolEnvironment

  /// A touch under this far (view points) and this long (seconds) is a tap.
  public static let tapTravel = 8.0
  public static let tapDuration = 0.6
  /// A grabbed selection starts to move after this much travel (view points).
  public static let dragSlop = PenTool.accidentalTravel
  /// Loop points closer than this to the last (view points) are dropped.
  public static let loopSpacing = 2.0
  /// How far from a stroke (view points) a tap still picks it.
  public static let tapReach = 10.0

  private final class Loop {
    let frame: PageFrame?
    var local: [Vec2] = []
    var notebook: [Vec2] = []
    init(frame: PageFrame?) { self.frame = frame }
  }

  private final class Manipulation {
    let gesture: SelectionGesture
    let frame: PageFrame
    var lifted = false
    var latest: Vec2
    init(gesture: SelectionGesture, frame: PageFrame, start: Vec2) {
      self.gesture = gesture
      self.frame = frame
      latest = start
    }
  }

  private enum Mode {
    case loop(Loop)
    case manipulate(Manipulation)
  }

  private final class Session {
    let kind: StylusKind
    let startTime: TimeInterval
    let startNotebook: Vec2
    var lastTime: TimeInterval
    var lastView: Vec2?
    var travel = 0.0
    var zoom: Double
    var mode: Mode
    init(kind: StylusKind, startTime: TimeInterval, startNotebook: Vec2, zoom: Double, mode: Mode) {
      self.kind = kind
      self.startTime = startTime
      lastTime = startTime
      self.startNotebook = startNotebook
      self.zoom = zoom
      self.mode = mode
    }
  }

  private var session: Session?

  public init(_ environment: ToolEnvironment) { self.environment = environment }

  private var controller: SelectionController { environment.selection }

  public var isBusy: Bool { session != nil }

  // MARK: Claiming touches

  public func claimsTouch(atView view: Vec2, time: TimeInterval) -> Bool {
    guard session == nil else { return false }
    controller.flush()   // a drop waiting for its commit: the box is where the drop left it
    guard let selection = controller.selection, let frame = controller.frame(of: selection.page) else { return false }
    let geometry = SelectionGeometry(base: selection.bounds, pageOrigin: frame.rect.origin, topClearance: environment.topClearance())
    return geometry.hit(view, camera: environment.camera(time)) != nil
  }

  // MARK: StylusInputSink

  public func stylusBegan(_ batch: StylusBatch) {
    if session != nil { finish(committing: true) }
    controller.flush()
    guard let first = batch.samples.first else { return }
    let camera = environment.camera(first.time)
    let notebook = camera.notebookPoint(fromView: first.position)
    var mode: Mode?
    if let selection = controller.selection, let frame = controller.frame(of: selection.page) {
      let geometry = SelectionGeometry(base: selection.bounds, pageOrigin: frame.rect.origin, topClearance: environment.topClearance())
      if let handle = geometry.hit(first.position, camera: camera),
         let gesture = SelectionGesture(handle: handle, base: selection.bounds, start: notebook - frame.rect.origin, smallestScale: selection.smallestScale) {
        mode = .manipulate(Manipulation(gesture: gesture, frame: frame, start: notebook))
      }
    }
    let resolved = mode ?? .loop(Loop(frame: page(near: notebook)))
    session = Session(kind: batch.kind, startTime: first.time, startNotebook: notebook, zoom: camera.zoom, mode: resolved)
    process(batch.samples)
  }

  public func stylusMoved(_ batch: StylusBatch) {
    guard session != nil else { return }
    process(batch.samples)
  }

  public func stylusEnded(_ batch: StylusBatch) {
    guard session != nil else { return }
    process(batch.samples)
    finish(committing: true)
  }

  public func stylusCancelled(_ reason: InterruptReason) {
    switch reason {
    case .toolChanged:
      finish(committing: true)
      controller.flush()
      controller.clear()
    case .secondFinger:
      // The first finger of a pinch (or of a drag a second finger joins): a loop is dropped, a drag keeps what it moved.
      finish(committing: false)
    case .appResigned, .systemCancelled:
      finish(committing: false)
      controller.flush()
    }
  }

  public func stylusForceUpdated(estimationIndex: Int, force: Double) {}

  // MARK: Private

  private func process(_ samples: [ViewSample]) {
    guard let s = session else { return }
    let started = ProcessInfo.processInfo.systemUptime
    var newest: Vec2?
    for sample in samples {
      let camera = environment.camera(sample.time)
      let notebook = camera.notebookPoint(fromView: sample.position)
      if let last = s.lastView { s.travel += simd_length(sample.position - last) }
      s.lastView = sample.position
      s.lastTime = sample.time
      s.zoom = camera.zoom
      newest = notebook
      if case .loop(let loop) = s.mode, let frame = loop.frame {
        if let last = loop.notebook.last, simd_length(notebook - last) * camera.zoom < Self.loopSpacing { continue }
        loop.notebook.append(notebook)
        loop.local.append(notebook - frame.rect.origin)
      }
    }
    switch s.mode {
    case .loop(let loop):
      if loop.frame != nil { environment.cursor.showLoop(loop.notebook) }
    case .manipulate(let m):
      if let newest { m.latest = newest }
      follow(m, session: s, since: started)
    }
  }

  /// Moves the selection to where the touch is: lifts it the first time travel passes the slop, then sets its transform.
  private func follow(_ m: Manipulation, session s: Session, since started: TimeInterval) {
    if !m.lifted {
      guard s.travel >= Self.dragSlop else { return }
      controller.beginDrag()
      m.lifted = true
    }
    controller.updateDrag(m.gesture.transform(at: m.latest - m.frame.rect.origin))
    controller.statistics.recordDragStep(ms: (ProcessInfo.processInfo.systemUptime - started) * 1000)
  }

  /// The touch is over. `committing`: it ended normally (a loop selects, a tap picks); otherwise a loop is dropped and a drag that
  /// moved the selection is committed where it is.
  private func finish(committing: Bool) {
    guard let s = session else { return }
    session = nil
    environment.cursor.hideLoop()
    switch s.mode {
    case .manipulate(let m):
      if m.lifted { controller.endDrag(name: m.gesture.commandName) }
    case .loop(let loop):
      guard committing else { return }
      let isTap = s.travel < Self.tapTravel && s.lastTime - s.startTime < Self.tapDuration
      if !isTap, let frame = loop.frame, loop.local.count >= 3 {
        controller.select(loop: loop.local, on: frame)
      } else {
        tap(at: s.startNotebook, zoom: s.zoom)
      }
    }
  }

  private func tap(at notebook: Vec2, zoom: Double) {
    if let frame = page(near: notebook), controller.select(tapAt: notebook - frame.rect.origin, reach: Self.tapReach / zoom, on: frame) { return }
    controller.clear()
    controller.offerPasteIfPossible(at: notebook)
  }

  /// The page a point belongs to: the one it is on, or within a little of (as the pen does).
  private func page(near p: Vec2) -> PageFrame? {
    let layout = environment.layout()
    let reach = PenTool.edgeSlack
    let probe = Rect(x: p.x - reach, y: p.y - reach, width: 2 * reach, height: 2 * reach)
    let candidates = layout.visibleFrames(in: probe)
    if let inside = candidates.first(where: { $0.rect.contains(p) }) { return inside }
    return candidates.first { $0.rect.insetBy(dx: -reach, dy: -reach).contains(p) }
  }
}
