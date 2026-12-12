import Foundation
import simd

/// The lasso: select an AREA with a loop, then move or resize it with a touch that starts on it, and tap it for its menu.
///
/// **Selecting.** A touch that starts outside the selected area (or with no selection) draws a loop on the page under its first
/// sample, in page units. The loop is closed by a straight line from its last point back to its first when it is not complete; the
/// renderer shows that closed shape dashed, live, and at lift exactly that shape is the area (`LassoMask`; a stroke or other item is
/// selected when at least half of its length is inside: `StrokeSelector`), which then stays as the selection's outline. The Pencil draws
/// the loop; a finger draws it only with "pencil only" off (the arbiter decides what reaches a tool).
///
/// **Pictures.** A touch that lands on a picture (and not on the selection) is the picture's: with the lasso in hand a finger or the Pencil
/// selects it and moves it in ONE gesture (the picture is picked when the touch moves past the slop, or when it lifts as a tap, and does nothing
/// if a second finger makes it a pinch); a tap on it only selects it (no menu: the next tap inside brings it). Ink written over a picture does
/// not change that (a loop picks ink), and a loop must start on empty paper or on ink off the pictures. `claimsTouch` tells the arbiter, so one
/// finger on a picture is the lasso's also in pencil-only mode.
///
/// **Tapping.** A touch that hardly moved (under 8 points in under 0.6 s) is a tap. Inside the selected area it shows the options menu
/// (a second tap hides it). Outside it, or with nothing selected, it clears the selection. A tap never picks a stroke and never offers
/// "paste": that is a hold on the page, in any tool (`PasteHold`, recognised by the view controller).
///
/// **Manipulating.** A touch that starts inside the area (`SelectionGeometry.hit`) or on a corner handle of its bounds grabs it, with
/// the Pencil or one finger, also in pencil-only mode (`claimsTouch` tells the arbiter): the body moves it, a corner resizes it
/// uniformly about the opposite corner. Nothing happens for the first 3 points of travel (a finger that turns into a pinch has done
/// nothing and is let go); then the selection is lifted into the selection layer and follows the touch with a transform; at lift the
/// drop is committed as one command (`SelectionController`). (The transform machinery also turns a selection, `SelectionGesture.rotate`,
/// but no touch asks for it: the rotate handle is gone from the default look.)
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
  /// A touch this far (view points) outside a picture still lands on it.
  public static let imageReach = 6.0
  /// Loop points closer than this to the last (view points) are dropped.
  public static let loopSpacing = 2.0

  private final class Loop {
    let frame: PageFrame?
    var local: [Vec2] = []
    var notebook: [Vec2] = []
    init(frame: PageFrame?) { self.frame = frame }
  }

  private final class Manipulation {
    var gesture: SelectionGesture
    let frame: PageFrame
    /// A touch that landed on a picture that is not selected yet (page units): it selects the picture when it moves (and lifts it at once)
    /// or when it lifts as a tap, and does nothing if a second finger makes it a pinch.
    var pendingImage: Vec2?
    /// The picture was picked by this touch: its tap does not bring the menu up.
    var picked = false
    var lifted = false
    var latest: Vec2
    /// The menu was up when the touch began: a tap inside the area flips that.
    let menuWasVisible: Bool
    init(gesture: SelectionGesture, frame: PageFrame, start: Vec2, menuWasVisible: Bool) {
      self.gesture = gesture
      self.frame = frame
      latest = start
      self.menuWasVisible = menuWasVisible
    }
  }

  /// A touch while a picture is being cropped: on a handle of the crop frame (or inside it) it drags the window, elsewhere it does nothing.
  private final class CropTouch {
    var drag: CropDrag?
    let frame: PageFrame
    init(frame: PageFrame, drag: CropDrag?) {
      self.frame = frame
      self.drag = drag
    }
  }

  private enum Mode {
    case loop(Loop)
    case manipulate(Manipulation)
    case crop(CropTouch)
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
    let camera = environment.camera(time)
    if let crop = controller.state.cropSession {
      // Cropping: a finger on a handle of the frame (or inside it) is the crop's, anywhere else it moves the page.
      guard let frame = controller.frame(of: crop.page) else { return false }
      return CropGeometry(session: crop, pageOrigin: frame.rect.origin).hit(view, camera: camera) != nil
    }
    if let selection = controller.selection, let frame = controller.frame(of: selection.page),
       SelectionGeometry(selection: selection, pageOrigin: frame.rect.origin).hit(view, camera: camera) != nil { return true }
    // A picture under the finger is the lasso's too (select and move it by hand), as is the Pencil's.
    let notebook = camera.notebookPoint(fromView: view)
    guard let frame = page(near: notebook) else { return false }
    return controller.hasImage(at: notebook - frame.rect.origin, reach: Self.imageReach / camera.zoom, on: frame)
  }

  /// A finger held at `view` (`PasteHold`): the picture there is selected with its menu up. False when there is none.
  public func holdPicture(atView view: Vec2) -> Bool {
    let camera = environment.camera(ProcessInfo.processInfo.systemUptime)
    let notebook = camera.notebookPoint(fromView: view)
    guard let frame = page(near: notebook) else { return false }
    return controller.holdPicture(at: notebook - frame.rect.origin, reach: Self.imageReach / camera.zoom, on: frame)
  }

  // MARK: StylusInputSink

  public func stylusBegan(_ batch: StylusBatch) {
    if session != nil { finish(committing: true) }
    controller.endHeldOffer()
    controller.endHeldPicture()
    controller.flush()
    guard let first = batch.samples.first else { return }
    let camera = environment.camera(first.time)
    let notebook = camera.notebookPoint(fromView: first.position)
    if let crop = controller.state.cropSession, let frame = controller.frame(of: crop.page) {
      let geometry = CropGeometry(session: crop, pageOrigin: frame.rect.origin)
      let reach = batch.kind == .pencil ? CropGeometry.pencilReach : CropGeometry.handleReach
      let drag = geometry.hit(first.position, camera: camera, reach: reach).map { CropDrag(handle: $0, geometry: geometry, startPagePoint: notebook - frame.rect.origin) }
      session = Session(kind: batch.kind, startTime: first.time, startNotebook: notebook, zoom: camera.zoom, mode: .crop(CropTouch(frame: frame, drag: drag)))
      process(batch.samples)
      return
    }
    var mode: Mode?
    if let selection = controller.selection, let frame = controller.frame(of: selection.page) {
      let geometry = SelectionGeometry(selection: selection, pageOrigin: frame.rect.origin)
      let reach = batch.kind == .pencil ? SelectionGeometry.pencilHandleReach : SelectionGeometry.handleReach
      if let handle = geometry.hit(first.position, camera: camera, reach: reach),
         let gesture = SelectionGesture(handle: handle, base: selection.area, start: notebook - frame.rect.origin, smallestScale: selection.smallestScale) {
        mode = .manipulate(Manipulation(gesture: gesture, frame: frame, start: notebook, menuWasVisible: controller.state.menuVisible))
      }
    }
    // Not on the selection: a touch that lands on a picture is the picture's (a loop must start on empty paper or on ink).
    if mode == nil, let frame = page(near: notebook) {
      let local = notebook - frame.rect.origin
      if controller.hasImage(at: local, reach: Self.imageReach / camera.zoom, on: frame) {
        let placeholder = SelectionGesture(kind: .move, base: Rect(origin: local, size: .zero), start: local)
        let m = Manipulation(gesture: placeholder, frame: frame, start: notebook, menuWasVisible: false)
        m.pendingImage = local
        mode = .manipulate(m)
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
      controller.cancelCrop()
      controller.clear()
    case .secondFinger:
      // The first finger of a pinch (or of a drag a second finger joins): a loop is dropped, a drag of the selection keeps what it moved,
      // and a picture this touch picked up goes back unselected (the finger drifted past the slop before the second one landed: a pinch).
      finish(committing: false, pinching: true)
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
    case .crop(let touch):
      if let newest, let drag = touch.drag { controller.updateCrop(drag.crop(at: newest - touch.frame.rect.origin)) }
    }
  }

  /// Moves the selection to where the touch is: lifts it the first time travel passes the slop, then sets its transform.
  private func follow(_ m: Manipulation, session s: Session, since started: TimeInterval) {
    if !m.lifted {
      guard s.travel >= Self.dragSlop else { return }
      if !pickImage(m, zoom: s.zoom) { return }
      controller.beginDrag()
      m.lifted = true
    }
    controller.updateDrag(m.gesture.transform(at: m.latest - m.frame.rect.origin))
    controller.statistics.recordDragStep(ms: (ProcessInfo.processInfo.systemUptime - started) * 1000)
  }

  /// The picture a touch landed on becomes the selection (once: a touch that moves, or lifts as a tap) and the gesture moves it. False if
  /// there is none any more.
  private func pickImage(_ m: Manipulation, zoom: Double) -> Bool {
    guard let point = m.pendingImage else { return true }
    m.pendingImage = nil
    guard controller.selectImage(at: point, reach: Self.imageReach / zoom, on: m.frame), let selection = controller.selection,
          let gesture = SelectionGesture(handle: .body, base: selection.area, start: point, smallestScale: selection.smallestScale) else { return false }
    m.gesture = gesture
    m.picked = true
    return true
  }

  /// The touch is over. `committing`: it ended normally (a loop selects, a tap picks); otherwise a loop is dropped and a drag that
  /// moved the selection is committed where it is.
  private func finish(committing: Bool, pinching: Bool = false) {
    guard let s = session else { return }
    session = nil
    environment.cursor.hideLoop()
    switch s.mode {
    case .manipulate(let m) where pinching && m.picked:
      if m.lifted { controller.cancelDrag() }
      controller.clear()
    case .manipulate(let m):
      // A touch that began on a picture and never moved: a tap selects the picture (no menu: that is the next tap's).
      if committing, m.pendingImage != nil, !m.lifted { _ = pickImage(m, zoom: s.zoom) }
      let tapped = committing && isTap(s)
      // A finger's tap jitters a few points, past the slop that lifts a selection: a touch that is a tap as a whole moved nothing.
      if m.lifted { if tapped { controller.cancelDrag() } else { controller.endDrag(name: m.gesture.commandName) } }
      if tapped, !m.picked, !controller.heldPicture, m.gesture.kind == .move { controller.setMenuVisible(!m.menuWasVisible) }   // a tap inside the area
    case .loop(let loop):
      guard committing, !controller.heldOffer else { return }   // a hold that offered "paste" ends here: its lift clears nothing
      if !isTap(s), let frame = loop.frame, loop.local.count >= 3 {
        controller.select(loop: loop.local, on: frame)
      } else {
        tapOutside()
      }
    case .crop:
      break   // a handle drag ends where it is: the window stays, Done or Cancel is the buttons'
    }
  }

  private func isTap(_ s: Session) -> Bool { s.travel < Self.tapTravel && s.lastTime - s.startTime < Self.tapDuration }

  /// A tap outside the selected area, or with nothing selected: the selection (and a paste offer) goes. "Paste" is offered by a hold, not a tap.
  private func tapOutside() { controller.clear() }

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
