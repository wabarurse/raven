import PencilKit
import UIKit

/// A `UIPanGestureRecognizer` that only begins for Apple Pencil touches — used by
/// the eraser and lasso overlays so a finger drag (reserved for the Ground-level
/// pinch-zoom/pan camera over the whole document) never triggers either tool.
private class PencilOnlyPanGestureRecognizer: UIPanGestureRecognizer {
  /// True where a finger inks (`.anyInput`: no Pencil around): then a finger
  /// erases / lassos too, as it does with PencilKit's own tools.
  var allowsFingers = false
  var onTouchDown: ((CGPoint) -> Void)?
  var onTouchFinished: (() -> Void)?
  /// A second finger joined before the tip moved: the touch was the start of
  /// a pinch / two-finger pan, not an erase.
  var onTouchAborted: (() -> Void)?
  override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
    guard touches.allSatisfy({ $0.type == .pencil || (allowsFingers && $0.type == .direct) }) else {
      state = .failed
      return
    }
    let down = event.allTouches?.filter { $0.phase != .ended && $0.phase != .cancelled && $0.type == .direct }.count ?? 0
    if allowsFingers, down > 1, state == .possible {
      // Fingers only (no Pencil around): two fingers down is the camera's.
      onTouchAborted?()
      state = .failed
      return
    }
    super.touchesBegan(touches, with: event)
    if let touch = touches.first, let view = view { onTouchDown?(touch.location(in: view)) }
  }
  override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
    super.touchesEnded(touches, with: event)
    onTouchFinished?()
  }
  override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
    super.touchesCancelled(touches, with: event)
    onTouchFinished?()
  }
  /// A recognizer failed or cancelled by another one (a second touch, the
  /// scroll view's pinch) gets no touchesEnded/Cancelled, only a reset: end the
  /// touch-down erase there too, so its snapshot never leaks into the next one.
  override func reset() {
    super.reset()
    onTouchFinished?()
  }
}

/// Whether a finger may ink. Apple Notes' rule, approximated without an API for
/// "is a Pencil paired": a finger draws only while no Apple Pencil has ever
/// been seen by this app AND the system "Only Draw with Apple Pencil" switch
/// (`UIPencilInteraction.prefersPencilOnlyDrawing`) is off. The first Pencil
/// touch or hover flips the app to `.pencilOnly` for good (persisted), so a
/// palm resting on the glass never becomes a stroke — the iPad case, where one
/// finger pans. An iPhone or a Pencil-less iPad keeps PencilKit's own model:
/// one finger draws, two fingers pan / pinch (`TwozeroHnoteGroundView.panTouchCount(for:)`).
enum HnotePencilPresence {
  static let seenKey = "hnote.pencilSeen"
  /// Swappable so the self-test never touches the app's real defaults.
  static var defaults: UserDefaults = .standard

  static var pencilSeen: Bool { defaults.bool(forKey: seenKey) }

  static var prefersPencilOnlyDrawing: Bool { UIPencilInteraction.prefersPencilOnlyDrawing }

  static func drawingPolicy(prefersPencilOnly: Bool, pencilSeen: Bool) -> PKCanvasViewDrawingPolicy {
    prefersPencilOnly || pencilSeen ? .pencilOnly : .anyInput
  }

  static var drawingPolicy: PKCanvasViewDrawingPolicy {
    drawingPolicy(prefersPencilOnly: prefersPencilOnlyDrawing, pencilSeen: pencilSeen)
  }

  /// Records that an Apple Pencil touched or hovered. True the first time.
  @discardableResult
  static func markPencilSeen() -> Bool {
    guard !pencilSeen else { return false }
    defaults.set(true, forKey: seenKey)
    return true
  }
}

/// Opt-in gesture diagnostics: launch the app with `-RAVENH_GESTURE_LOG 1`
/// (either app; the argument lands in `UserDefaults`) or `RAVENH_GESTURE_LOG=1`
/// in the environment, and every touch begin / end with its `UITouch.type`
/// (pencil / direct / pointer), every pan / pinch begin and end, every refused
/// one and every stroke begin / end go to the console as `HNOTE_GESTURE …`
/// lines, each with PencilKit's drawing-recognizer state, the drawing policy
/// and whether a stroke is in progress — what to send back if the canvas
/// still moves while writing. No contact radii: nothing here reads them.
enum HnoteGestureLog {
  static let enabled: Bool =
    UserDefaults.standard.bool(forKey: "RAVENH_GESTURE_LOG")
    || ProcessInfo.processInfo.environment["RAVENH_GESTURE_LOG"] == "1"

  static func log(_ message: @autoclosure () -> String) {
    guard enabled else { return }
    NSLog("HNOTE_GESTURE %@", message())
  }
}

/// The delegate of every held-touch recognizer on the canvas (the one-finger
/// paste long-press, the two-finger page long-press): it lets them recognise
/// ALONGSIDE the document's own pan and pinch instead of excluding them.
///
/// THE "BARRIERS" (canvas feedback round 2, "zoom + pan feels like there are
/// barriers on the page"): a long-press recognises after 0.5 s of a touch
/// moving under 10 pt — which is how a person starts a careful pan or a pinch
/// (fingers down, a beat, then move). UIKit's default arbitration lets only one
/// of two recognizers own a touch, so the long-press won and the scroll view's
/// pan / pinch, still `.possible`, never began: the page sat dead under the
/// finger for the rest of that touch (`GestureMatrixTests`' rest-then-drag /
/// rest-then-pinch cases reproduce it — touch began, 30 moves, no pan). With
/// this delegate the press still recognises (paste menu, page actions) and
/// the document still moves; each press's handler stands down once the
/// document really moves under it. Simultaneity is the only thing changed:
/// no failure requirement, nothing involving PencilKit's drawing recognizer.
final class HeldPressYieldsToDocument: NSObject, UIGestureRecognizerDelegate {
  static let shared = HeldPressYieldsToDocument()

  func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool {
    guard let scroll = other.view as? HnoteCanvasScrollView else { return false }
    return other === scroll.panGestureRecognizer || other === scroll.pinchGestureRecognizer
  }
}

/// `PKCanvasView` with its built-in edit menu suppressed. Long-pressing/tapping
/// the canvas otherwise surfaces PencilKit's own ink menu — "Select All" (all
/// strokes) and "Paste" (paste a drawing) — the stray text-looking menu the
/// user sees near images. We don't use it (our lasso + image handles cover
/// selection), and `canPerformAction` returning false removes every edit action
/// so the menu has nothing to show. Drawing/undo are gesture-driven and
/// unaffected by edit-action validation.
private class MenulessCanvasView: PKCanvasView {
  var eraserTouchDown: ((UITouch) -> Void)?
  /// The latest touch's type (the Debug stroke log's input column).
  private(set) var lastTouchType: UITouch.TouchType?
  var eraserTouchUp: ((UITouch) -> Void)?
  var eraserTouchCancelled: (() -> Void)?
  override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
    super.touchesBegan(touches, with: event)
    lastTouchType = touches.first?.type
    if let touch = touches.first { eraserTouchDown?(touch) }
  }
  override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
    super.touchesEnded(touches, with: event)
    if let touch = touches.first { eraserTouchUp?(touch) }
  }
  override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) {
    super.touchesCancelled(touches, with: event)
    eraserTouchCancelled?()
  }
  override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
    return false
  }

  // PKCanvasView adds its edit-menu interaction lazily (and re-adds it when it
  // becomes first responder), so `canPerformAction → false` alone doesn't kill
  // the iOS 16+ "Select All / Insert Space" menu. Refuse the interaction at the
  // source so it can never register/present. The page-level
  // `UIEditMenuInteraction` owns all context menus here (lasso selection + Paste).
  override func addInteraction(_ interaction: UIInteraction) {
    if interaction is UIEditMenuInteraction { return }
    super.addInteraction(interaction)
  }

  /// How many times this canvas has (re)entered a window. PencilKit drops and
  /// re-renders every tile when its view is re-parented, which reads as the
  /// whole page flashing — writing must never cause one (the flash regression test).
  private(set) var windowAttachCount = 0

  override func didMoveToWindow() {
    super.didMoveToWindow()
    if window != nil { windowAttachCount += 1 }
    for gr in gestureRecognizers ?? [] where gr is UILongPressGestureRecognizer {
      gr.isEnabled = false
    }
  }
}

/// One page's drawing surface — extracted from the original standalone
/// `TwozeroPencilkitView` so `TwozeroHnoteGroundView` can own a whole
/// multi-page document (stacking N of these inside a native `UIScrollView`)
/// instead of the web side rendering one `PencilKitView` per page itself. The
/// pen/eraser/lasso/undo/redo/export/import logic below is unchanged from
/// `TwozeroPencilkitView` — this is an extraction, not a rewrite.
@available(iOS 14.0, *)
internal class HnotePageView: UIView, PKCanvasViewDelegate, UIGestureRecognizerDelegate,
  UIEditMenuInteractionDelegate
{
  let pageId: String

  private let backgroundImageView = UIImageView()
  private let templateBackgroundView = TemplateBackgroundView()
  private var currentTemplate = "blank"
  /// The page's fill + ruling (factory-built from `currentTemplate`).
  private(set) var pageBackground = PageBackground(template: "blank")
  private let canvasView = MenulessCanvasView()
  // Our history stores base-coordinate drawings, so zoom never destroys undo.
  private let history = UndoManager()
  /// The drawing as a PencilKit tool (pen, PencilKit eraser)
  /// touched down — a value copy, no transform: the undo entry converts it to
  /// base coordinates only if the user ever undoes (pen-up stays O(1)).
  private var penBefore: DrawingSnapshot?
  /// PencilKit reported a change while its tool was down.
  private var drawingChangedDuringTool = false
  /// The tool lifted before PencilKit reported the change (the delegate order
  /// is not documented): the undo entry is made when the change arrives.
  private var undoAwaitingChange: DrawingSnapshot?
  private var eraserBefore: DrawingSnapshot?
  /// The eraser in hand (mode, size) — `EraserConfig`.
  private(set) var eraserConfig = EraserConfig()
  /// Scribble-to-erase (D3; Settings → pencil). Checked on pen-up only.
  var scribbleToErase = false
  /// The whole-stroke eraser's sweep in progress (`StrokeEraser`).
  private var strokeEraser: StrokeEraser?
  private var partialEraserTouchDown: CGPoint?
  /// Debug stroke log: the pen width last handed to PencilKit, and the tool
  /// as it stood when the Pencil lifted.
  private var penToolWidthSet: CGFloat = 0
  private var liftToolWidth: CGFloat?
  /// `userDrawingChangeCount` at the partial eraser's touch-down.
  private var partialTapChangeCount = 0
  /// User (not programmatic) drawing changes PencilKit reported.
  private var userDrawingChangeCount = 0
  private var lastErasePoint: CGPoint?
  /// The sweep has hits PencilKit has not been given yet.
  private var eraserPendingApply = false
  private var eraserApplyLink: CADisplayLink?
  /// A loaded drawing PencilKit has not finished drawing yet — the load gate
  /// waits for it (no strokes popping in), bounded by `firstRenderTimeout`.
  private var awaitingFirstRender = false
  static let firstRenderTimeout: TimeInterval = 0.3
  /// Off: measured on the simulator, PencilKit's `canvasViewDidFinishRendering`
  /// often did not arrive for the opening page before the timeout, so the gate
  /// added ~260 ms to every open (65–109 ms → 326–375 ms) for no visible gain.
  /// Kept behind this switch to re-try once the owner's device HUD says
  /// whether strokes pop in on open.
  static let gatesOnFirstRender = false
  /// The page the notebook opens on: its first render gates the open.
  var waitsForFirstRender = false
  /// Hovering Pencil + eraser: the ring where the tip will erase.
  private var hoverRecognizer: UIHoverGestureRecognizer?
  private var imageRecords: [HnoteImageRecord] = []
  private var imagesInitialized = false
  private var restoringImages = false
  var onImagesRestored: (([[String: Any]]) -> Void)?
  var onHistoryChanged: ((Bool, Bool) -> Void)?
  private let eraserOverlay = UIView()
  // Eraser size is `eraserConfig.width` in page points; the tip circle is that
  // × `displayScale` in this view's (screen-at-rest) coordinates, and the
  // overlay eraser hit-tests in page points (plain `width / 2`).
  /// Live document zoom, pushed down by the Ground view on every zoom change, so
  /// the eraser (and anything else that must stay a fixed on-screen size) can
  /// counter-scale against the content transform.
  private var pageZoomScale: CGFloat = 1
  /// Transient ring rendered beneath the eraser tip while erasing, so the user
  /// can see exactly what the drag will destroy. Sized to the eraser's width.
  private let eraserCursorLayer = CAShapeLayer()
  private let lassoOverlay = UIView()
  private let lassoShapeLayer = CAShapeLayer()
  private var lassoPoints: [CGPoint] = []

  /// Horizontal floating menu (Cut/Copy/Delete/Duplicate/Resize/Color/Screenshot)
  /// shown above a completed lasso selection — GoodNotes-style, replacing the old
  /// vertical action sheet.
  private lazy var editMenuInteraction = UIEditMenuInteraction(delegate: self)
  /// Bottom-right scale grip on the selection box, revealed by the menu's
  /// "Resize" action; drag it to scale the selected strokes about the box origin.
  private let selectionResizeHandle = UIView()
  private var selectionBoxPan: UIPanGestureRecognizer!
  private var resizeModeActive = false
  private var resizeBeforeDrawing: PKDrawing?
  private var resizeStartBox: CGRect = .zero
  /// The closed freeform lasso outline (page coords) kept on screen as the
  /// selection after the loop closes, so the selection shows the shape the user
  /// actually drew — not its bounding rectangle. Transformed on move/resize.
  private var selectionPolygon: [CGPoint] = []
  /// Snapshot of `selectionPolygon` at the start of a resize drag, so each frame
  /// scales from the original shape rather than compounding.
  private var resizeStartPolygon: [CGPoint] = []

  /// Indices (into `canvasView.drawing.strokes`) of the strokes currently
  /// captured by the lasso tool, or empty when nothing is selected.
  private var selectedStrokeIndices: Set<Int> = []
  /// The area the last lasso loop enclosed (its path bounding box). Drives the
  /// selection box + screenshot when the loop captured NO strokes, so any blank
  /// region can still be screenshotted. `.zero` when there's no active lasso.
  private var lassoRegion: CGRect = .zero
  private let selectionBoxView = UIView()
  private let selectionPreviewImageView = UIImageView()
  private var selectionDragStartCenter: CGPoint = .zero
  private var selectionDragBeforeDrawing: PKDrawing?

  private var currentTool: String = "pen"
  /// The pen the next stroke is drawn with (stroke layer: `Pen`/`PenFactory`).
  private(set) var pen = Pen(nib: .fountain, colorHex: "#000000", width: 4)

  private var currentBackgroundUrl: String = ""
  private var backgroundLoadTask: URLSessionDataTask?
  private var backgroundLoading = false
  private var backgroundLoadFailed = false

  /// The drawing-file URL last handed to `setDrawingUrl`, so a repeated `setPages`
  /// (the web side re-renders the prop array constantly) doesn't reload the same file.
  private var currentDrawingUrl: String = ""
  /// A drawing (page coordinates) decoded off disk but not yet applied because the
  /// page had no real bounds yet — PencilKit won't render a `.drawing` set before
  /// the canvas is laid out. Applied as it is on the first
  /// non-empty `layoutSubviews`. Cleared once applied so it never clobbers edits.
  private var pendingDrawing: PKDrawing?
  private var drawingInitialized = false
  private var drawingLoading = false
  private var drawingLoadFailed = false
  private var previewPending = false
  /// The last `loadState` handed to `onLoadStateChanged`, so the host hears
  /// each transition once. See `loadState`.
  private var reportedLoadState: String?
  /// When this page last started loading something (first prop push, or a
  /// later drawing/background/media change) — the time-to-ready log's origin.
  private var loadStartedAt: CFAbsoluteTime?

  /// The page's zoom: this view's bounds are the page (or window) × `displayScale`
  /// (the ground view enlarges the layout on a pinch release), and the page's
  /// `PKCanvasView` OWNS that zoom — its own `zoomScale` is `displayScale` and its
  /// `contentOffset` the window origin × `displayScale` (`applyCanvasGeometry`).
  /// The `PKDrawing` is therefore always in page (canvas-space) coordinates, so
  /// PencilKit records every stroke at the same page width at any zoom, and a zoom
  /// change never re-sets the drawing. Driven by `TwozeroHnoteGroundView`'s baked
  /// document zoom. Files are stored and loaded as they are (nothing to convert).
  private var displayScale: CGFloat = 1
  /// Set while we replace `canvasView.drawing` ourselves (a load, an erase apply,
  /// an undo), so the resulting `canvasViewDrawingDidChange` isn't mistaken for
  /// a user edit.
  private var suppressDrawingChange = false
  private var imageLayerViews: [String: ImageLayerView] = [:]
  private var lastKnownBoundsSize: CGSize = .zero

  /// Fired on every stroke add/erase — `TwozeroHnoteGroundView` forwards this
  /// up to the web side as `onDrawingChanged({ pageId })` to drive debounced auto-save.
  var onDrawingChanged: (() -> Void)?

  /// Fired whenever the content's extent may have changed — a user stroke
  /// ending, a loaded drawing, an image placed or dragged — so an infinite
  /// canvas (`TwozeroHnoteGroundView.syncInfiniteWindow`) can re-sync its
  /// window and reachable area.
  var onContentExtentChanged: (() -> Void)?

  /// On an infinite canvas image geometry is normalised against a square of
  /// `canvasUnitWidth` anchored at the CANVAS origin (x, y, width, height all
  /// in unit widths) instead of the page bounds, so the window sliding over
  /// the canvas never moves or stretches an image. Paged notebooks keep the
  /// Letter-page normalisation the server already stores.
  var imageUnitIsSquare = false {
    didSet {
      guard imageUnitIsSquare != oldValue else { return }
      for layerView in imageLayerViews.values { layerView.reapplyForBoundsChange(pageBounds: imageReferenceBounds) }
      // An infinite canvas's grid is relative to its unit width; a page's to its own width.
      syncTemplateGeometry()
      reanchorIfNeeded()
    }
  }
  /// The rect image fractions are projected against — see `imageUnitIsSquare`.
  var imageReferenceBounds: CGRect {
    guard imageUnitIsSquare else { return bounds }
    let side = (canvasUnitWidth > 0 ? canvasUnitWidth : bounds.width / max(displayScale, 0.0001)) * displayScale
    return CGRect(origin: CGPoint(x: -canvasOrigin.x * displayScale, y: -canvasOrigin.y * displayScale), size: CGSize(width: side, height: side))
  }

  // MARK: - Canvas space (infinite layout)
  //
  // The persisted drawing lives in ONE coordinate system, "canvas space":
  // natural (1×) points with the origin wherever the note was first opened,
  // negative coordinates allowed — PKDrawing is happy with them and sync /
  // the desktop preview only ever see the file, so nothing about the origin
  // needs persisting (no table, no migration): the reachable area is derived
  // from the drawing's own bounds. This view is a WINDOW onto that canvas
  // (`TwozeroHnoteGroundView` slides it as the user pans): its top-left sits at
  // `canvasOrigin`. The PKCanvasView shows it by its own `zoomScale` and
  // `contentOffset` (`applyCanvasGeometry`); a window slide is a `contentOffset`
  // change. A point of this view is the canvas point
  // `p / displayScale + canvasOrigin` (`naturalPoint(fromPage:)`, the stored
  // "base" coordinates). PencilKit's content area starts at (0, 0) and neither
  // draws nor takes ink left of or above it, so the drawing lives in the canvas
  // in CONTENT coordinates: base + `canvasAnchor` (a translation, never a scale —
  // recorded widths do not change), with the anchor chosen so the window's
  // top-left stays well inside the positive quadrant. Everything stored, synced,
  // exported, snapshotted for undo or logged is base; every tool crosses with
  // `contentPoint(fromPage:)` / `contentTransform(forPage:)`. For a paged
  // notebook the origin and the anchor are zero.

  /// Canvas-space (natural) point at this view's top-left. Zero for pages.
  private(set) var canvasOrigin: CGPoint = .zero
  /// The translation between the stored (base) drawing and the canvas's content:
  /// content = base + `canvasAnchor`. Zero for a paged page. On an infinite
  /// canvas it is chosen so the window's top-left in content coordinates,
  /// `canvasOrigin + canvasAnchor`, stays between `anchorMin` and `anchorMax`
  /// (target `anchorTarget`) points — inside PencilKit's positive content area
  /// with a generous margin, so a window slide is a `contentOffset` change and
  /// the anchor moves rarely (`reanchorIfNeeded`).
  private(set) var canvasAnchor: CGPoint = .zero
  /// Wide on the low side: a re-anchor waits for the notebook to be at rest, and a
  /// fling at the zoom floor (0.5×) carries the window ~2 canvas points per screen
  /// point, so the margin must outlast the deceleration (and the 0.3 s settle).
  static let anchorMin: CGFloat = 8192
  static let anchorTarget: CGFloat = 20480
  static let anchorMax: CGFloat = 32768
  /// If the visible canvas would need content nearer 0 than this, the re-anchor is
  /// URGENT: it does not wait for rest (see `anchorIsUrgent`).
  static let anchorUrgentMargin: CGFloat = 256
  /// How many times the anchor moved (each is one drawing re-set of a page that
  /// has ink; test readout) and whether one is waiting for a stroke to be over.
  private(set) var reanchorCount = 0
  private var reanchorPending = false
  private var reanchorRetryScheduled = false
  /// Whether the notebook is at rest enough for a re-anchor (the ground view: no
  /// finger on the document, no deceleration, no pinch, no settle, no bake, no
  /// stroke). Nil = always. While it says no, a re-anchor waits (polled every
  /// `reanchorRetrySeconds`).
  var reanchorGate: (() -> Bool)?
  static let reanchorRetrySeconds: CFTimeInterval = 0.12
  /// Called just BEFORE a re-anchor re-sets a page that has ink, with whether the
  /// notebook is at rest: the ground view freezes the screen under a cover (the
  /// re-set blanks the ink for two frames and PencilKit re-tiles it in over ~140 ms
  /// at 3000 strokes) and lifts it on `onRescaleRendered`.
  var onWillReanchor: ((Bool) -> Void)?
  /// How long after a Pencil/eraser/lasso gesture ends a re-anchor still waits:
  /// PencilKit may report a stroke's change after the tool lifts, and replacing
  /// the drawing before it lands would drop that stroke.
  static var reanchorSettleSeconds: CFTimeInterval = 0.3
  private var lastInkingEnd: CFTimeInterval = 0
  /// Natural width of the image unit square on an infinite canvas (the ground
  /// view's stable viewport width); 0 → fall back to the page width.
  var canvasUnitWidth: CGFloat = 0 {
    didSet {
      guard canvasUnitWidth != oldValue else { return }
      for layerView in imageLayerViews.values { layerView.reapplyForBoundsChange(pageBounds: imageReferenceBounds) }
      syncTemplateGeometry()
    }
  }

  /// Moves the window to `origin` (natural canvas coordinates): the canvas's
  /// `contentOffset` follows and every image layer shifts by the opposite
  /// amount, so canvas content stays put on the canvas. Programmatic — not an
  /// edit (no save, no undo entry; the drawing is not touched).
  /// Any lasso selection is dropped because its box is in old page coordinates.
  func setCanvasOrigin(_ origin: CGPoint) {
    setViewport(origin: origin, displayScale: displayScale)
  }

  /// True between a Pencil touching down and lifting — PencilKit's own tool,
  /// or one of our eraser / lasso pans, which also read and write the drawing
  /// across the gesture — so the ground view never slides the window (moves the
  /// canvas under PencilKit's recogniser) under an interaction in progress, and never
  /// lets a finger or palm pan, pinch, bake a zoom or settle the document
  /// while it is (`TwozeroHnoteGroundView.strokeStateDidChange`).
  private(set) var isInkingInProgress = false {
    didSet {
      guard isInkingInProgress != oldValue else { return }
      onInkingStateChanged?(isInkingInProgress)
      // A canvas re-frame deferred while the stroke was down lands now.
      if !isInkingInProgress {
        lastInkingEnd = CACurrentMediaTime()
        refreshCanvasViewport()
        if reanchorPending { reanchorIfNeeded() }
      }
    }
  }
  /// Fired synchronously on every `isInkingInProgress` transition — `true` the
  /// moment the Pencil touches down (PencilKit's `canvasViewDidBeginUsingTool`,
  /// or an eraser / lasso pan beginning), `false` when it lifts, BEFORE the
  /// end-of-stroke bookkeeping (undo registration, the deferred window slide).
  var onInkingStateChanged: ((Bool) -> Void)?

  /// Re-reads the Pencil-presence decision (`HnotePencilPresence.drawingPolicy`)
  /// into the canvas. The ground view calls it on every page the first time it
  /// sees an Apple Pencil, so a finger stops inking from that touch on.
  func applyDrawingPolicy() {
    let policy = HnotePencilPresence.drawingPolicy
    if canvasView.drawingPolicy != policy { canvasView.drawingPolicy = policy }
    applyOverlayInputTypes()
  }

  /// The eraser / lasso overlays follow the canvas: Pencil only once a Pencil
  /// is around, a finger too where a finger inks (`.anyInput`).
  private func applyOverlayInputTypes() {
    let fingers = canvasView.drawingPolicy == .anyInput
    for overlay in [eraserOverlay, lassoOverlay] {
      for gr in overlay.gestureRecognizers ?? [] {
        if let pan = gr as? PencilOnlyPanGestureRecognizer { pan.allowsFingers = fingers }
      }
    }
  }

  /// What the canvas does with a finger right now (test readout).
  var drawingPolicy: PKCanvasViewDrawingPolicy { canvasView.drawingPolicy }

  /// PencilKit's own stroke recognizer for this page. While the page is in the
  /// document the ground view's pan and pinch require it to fail (answered to
  /// UIKit per attempt, `TwozeroHnoteGroundView.isLiveDrawingRecognizer`), so
  /// the document never moves while PencilKit is recognising a stroke.
  var drawingGestureRecognizer: UIGestureRecognizer { canvasView.drawingGestureRecognizer }

  /// The image layers' frames in this view's coordinates (UI-test readout:
  /// where a placed image or scan sits on screen).
  var imageLayerFrames: [CGRect] { imageLayerViews.values.map(\.frame) }
  /// Strokes on the canvas right now (UI-test readout).
  var strokeCount: Int { canvasView.drawing.strokes.count }
  /// The pen tool's width in canvas points (test readout; nil: not inking).
  var inkingToolWidth: CGFloat? { (canvasView.tool as? PKInkingTool)?.width }
  /// The newest stroke's median point width in canvas points (UI-test readout).
  var lastInkWidth: CGFloat? {
    guard let stroke = canvasView.drawing.strokes.last, stroke.path.count > 0 else { return nil }
    let t = stroke.transform
    let widths = stroke.path.map(\.size.width).sorted()
    return widths[widths.count / 2] * sqrt(abs(t.a * t.d - t.b * t.c))
  }
  /// Where the newest stroke starts, in stored (base, canvas-space) coordinates
  /// (UI-test readout: a line drawn left of or above the canvas origin must read
  /// negative here whatever the anchor).
  var lastInkStartNatural: CGPoint? {
    guard let stroke = canvasView.drawing.strokes.last, let first = stroke.path.first else { return nil }
    let p = first.location.applying(stroke.transform)
    return CGPoint(x: p.x - canvasAnchor.x, y: p.y - canvasAnchor.y)
  }
  /// Highlighter strokes on the canvas (UI-test readout; old notes keep theirs).
  var markerCount: Int { canvasView.drawing.strokes.reduce(0) { $0 + ($1.ink.inkType == .marker ? 1 : 0) } }
  /// Strokes PencilKit's bitmap eraser has partly erased (they carry a mask).
  var maskedCount: Int { canvasView.drawing.strokes.reduce(0) { $0 + ($1.mask != nil ? 1 : 0) } }
  /// The PencilKit tool / overlay in hand (UI-test readout): pen, marker,
  /// stroke (ravenh's sized whole-stroke eraser), bitmap (PencilKit's partial), lasso.
  var toolReadout: String {
    switch currentTool {
    case "eraser":
      return eraserConfig.usesPencilKit ? "bitmap" : "stroke"
    case "lasso", "lassoRect": return "lasso"
    default: return "pen"
    }
  }
  /// Wholesale programmatic `canvasView.drawing` replacements that re-render
  /// the entire page (a load, an undo). Each one is a full PencilKit re-tile,
  /// the visible "flash"; writing, saving, a zoom change and a window slide
  /// must never add one (`reloads` in the gesture readout).
  private(set) var drawingReloadCount = 0
  var canvasWindowAttachCount: Int { canvasView.windowAttachCount }

  // MARK: Viewport-sized canvas (write glitch fix: infinite #108, zoomed pages)
  //
  // PencilKit renders a stroke in progress through a CAMetalLayer the size of
  // the PKCanvasView's FRAME, and while the Pencil is down that layer shows the
  // page's existing ink too. An infinite canvas's window is several screens on
  // a side (`TwozeroHnoteGroundView.infiniteWindowSide`: 4128pt = 8256px square
  // at 1×, 20 640pt at a baked 5× — past Metal's 16 384px texture limit), so
  // PencilKit could not get a drawable ("PKMetalRendererController: No drawable
  // available; skipping frame") and the page's ink vanished for the length of
  // the stroke, coming back when the Pencil lifted. So on an infinite canvas the
  // PKCanvasView is only as big as the part of the window on screen (plus a
  // margin) and scrolls its own CONTENT to match: frame.origin == contentOffset
  // and contentSize == the page's bounds, so drawing coordinates (content
  // coordinates) are still page coordinates and nothing on screen moves. A
  // paged page does the same (round 5): it is one screen at the fit zoom, but
  // page × baked zoom × screen scale passes the limit at ≈3.2× on a 13" iPad
  // (5000 × 6470 pt at the 5× ceiling), where the ink on screen vanished or
  // jumped mid-stroke and came back on lift ("the content moves when I write").

  /// The page rect the canvas covers when viewport-sized; nil = fills the page.
  private(set) var canvasViewportFrame: CGRect?
  private var canvasEdgeConstraints: [NSLayoutConstraint] = []
  /// A visible rect that arrived mid-stroke (moving the canvas then would drop
  /// the stroke); applied when the Pencil lifts.
  private var pendingCanvasVisibleRect: CGRect?
  /// How many times the canvas was re-framed (test readout).
  private(set) var canvasReframeCount = 0
  /// Extra canvas around the visible rect on each side, as a fraction of its
  /// size, so ordinary panning re-frames only every quarter screen or so.
  static let canvasViewportMargin: CGFloat = 0.25
  /// The largest canvas side, in pixels, the canvas is ever given. PencilKit's
  /// stroke drawable failed between 8036 px (fine) and 9676 px (no drawable) on
  /// the iPad Pro 13" simulator, and Metal's texture limit is 8192 px on older
  /// GPUs; the viewport plus margins is ≈ 4100 px on a 13" iPad.
  static let maxCanvasDrawablePixels: CGFloat = 7680

  /// The PKCanvasView's on-screen size in points (test readout: a stroke's
  /// Metal drawable is this × the screen scale).
  var canvasFrameSize: CGSize { canvasView.frame.size }

  /// True when the canvas covers all of `visible` (page coordinates) that lies
  /// on the page — i.e. no ink in view can be outside PencilKit's surface.
  func canvasCovers(_ visible: CGRect) -> Bool {
    let needed = visible.intersection(bounds)
    if needed.isNull || needed.isEmpty { return true }
    return canvasView.frame.insetBy(dx: -0.5, dy: -0.5).contains(needed)
  }

  /// Sizes the canvas to `visible` (the viewport in page coordinates) plus a
  /// margin, or back to the whole page for nil. A no-op while the current frame
  /// still covers `visible` and is not far larger than it.
  func setCanvasVisibleRect(_ visible: CGRect?) {
    guard let visible else {
      pendingCanvasVisibleRect = nil
      guard canvasViewportFrame != nil else { return }
      canvasViewportFrame = nil
      UIView.performWithoutAnimation {
        canvasView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate(canvasEdgeConstraints)
        canvasView.frame = bounds
      }
      applyCanvasGeometry()
      return
    }
    guard bounds.width > 0, bounds.height > 0 else { pendingCanvasVisibleRect = visible; return }
    let needed = visible.intersection(bounds)
    guard !needed.isNull, needed.width > 0, needed.height > 0 else { return }
    if let current = canvasViewportFrame {
      let covers = current.insetBy(dx: -0.5, dy: -0.5).contains(needed)
      let padded = needed.insetBy(dx: -needed.width * Self.canvasViewportMargin * 2, dy: -needed.height * Self.canvasViewportMargin * 2)
      let oversized = current.width * current.height > padded.width * padded.height * 1.05
      if covers && !oversized && bounds.contains(current) { return }
    }
    if isInkingInProgress { pendingCanvasVisibleRect = visible; return }
    pendingCanvasVisibleRect = nil
    var frame = needed
      .insetBy(dx: -needed.width * Self.canvasViewportMargin, dy: -needed.height * Self.canvasViewportMargin)
    // Never a surface PencilKit cannot get a drawable for. At rest the
    // viewport plus margins is far below it; only a live pinch far out from a
    // deep baked zoom (the visible rect in page points is then several
    // viewports) asks for more, and a stroke cannot begin mid-pinch.
    let maxSide = Self.maxCanvasDrawablePixels / max(1, canvasView.contentScaleFactor)
    if frame.width > maxSide { frame = frame.insetBy(dx: (frame.width - maxSide) / 2, dy: 0) }
    if frame.height > maxSide { frame = frame.insetBy(dx: 0, dy: (frame.height - maxSide) / 2) }
    frame = frame.intersection(bounds).integral.intersection(bounds)
    applyCanvasViewportFrame(frame)
  }

  private func applyCanvasViewportFrame(_ frame: CGRect) {
    canvasViewportFrame = frame
    canvasReframeCount += 1
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    UIView.performWithoutAnimation {
      if !canvasView.translatesAutoresizingMaskIntoConstraints {
        NSLayoutConstraint.deactivate(canvasEdgeConstraints)
        canvasView.translatesAutoresizingMaskIntoConstraints = true
      }
      canvasView.frame = frame
    }
    CATransaction.commit()
    applyCanvasGeometry()
  }

  /// The canvas's zoom, content and scroll position for the current state — the
  /// one place the zoom lives (the canvas owns it; the drawing never changes
  /// with it). Content coordinates are the canvas-space page points plus the
  /// anchor, so with `zoomScale = displayScale` the canvas's scaled content is
  /// this view's bounds shifted by the window's top-left in content coordinates:
  ///  - `contentOffset` = the visible frame's origin (this view's coordinates)
  ///    + `(canvasOrigin + canvasAnchor) × displayScale` (0 on a paged page);
  ///  - `contentSize` (in scaled points, like the offset) spans the window's
  ///    far edge.
  /// A window slide on an infinite canvas is therefore a `contentOffset` change.
  private func canvasGeometry() -> (zoom: CGFloat, size: CGSize, offset: CGPoint) {
    let s = max(displayScale, 0.0001)
    let kx = max(0, canvasOrigin.x + canvasAnchor.x) * s, ky = max(0, canvasOrigin.y + canvasAnchor.y) * s
    let frame = canvasViewportFrame ?? bounds
    return (
      zoom: s,
      size: CGSize(width: kx + bounds.width, height: ky + bounds.height),
      offset: CGPoint(x: frame.minX + (canvasOrigin.x + canvasAnchor.x) * s, y: frame.minY + (canvasOrigin.y + canvasAnchor.y) * s)
    )
  }

  /// Brings the canvas's own zoom, content size and offset to
  /// `canvasGeometry()`; changes only what differs (a layout pass with nothing
  /// new does nothing).
  private func applyCanvasGeometry() {
    let g = canvasGeometry()
    func differs(_ a: CGFloat, _ b: CGFloat) -> Bool { abs(a - b) > 0.01 }
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    UIView.performWithoutAnimation {
      canvasView.minimumZoomScale = min(canvasView.minimumZoomScale, g.zoom)
      canvasView.maximumZoomScale = max(canvasView.maximumZoomScale, g.zoom)
      if abs(canvasView.zoomScale - g.zoom) > 0.0005 { canvasView.zoomScale = g.zoom }
      if canvasView.contentInset != .zero { canvasView.contentInset = .zero }
      // UIScrollView scales its content size with the zoom; this is the size at
      // the zoom just set.
      if differs(canvasView.contentSize.width, g.size.width) || differs(canvasView.contentSize.height, g.size.height) {
        canvasView.contentSize = g.size
      }
      if differs(canvasView.contentOffset.x, g.offset.x) || differs(canvasView.contentOffset.y, g.offset.y) {
        canvasView.contentOffset = g.offset
      }
    }
    CATransaction.commit()
  }

  /// UI-test readouts: the canvas's own zoom, content size and offset.
  var canvasZoomScale: CGFloat { canvasView.zoomScale }
  var canvasContentSize: CGSize { canvasView.contentSize }
  var canvasContentOffset: CGPoint { canvasView.contentOffset }
  /// The canvas's drawing in CONTENT coordinates (base + `canvasAnchor`), as
  /// PencilKit holds it (test readout).
  var canvasContentDrawing: PKDrawing { canvasView.drawing }
  /// The same drawing in stored (BASE, canvas-space) coordinates: what a save
  /// writes, what an undo snapshot converts back to (test readout).
  var canvasBaseDrawing: PKDrawing { snapshot().base }

  /// Re-applies a deferred visible rect once the stroke is over, and keeps the
  /// canvas's zoom and content in step with a page resize (a zoom bake).
  private func refreshCanvasViewport() {
    if let pending = pendingCanvasVisibleRect, !isInkingInProgress {
      setCanvasVisibleRect(pending)
      return
    }
    if let frame = canvasViewportFrame, !bounds.contains(frame) {
      let clamped = frame.intersection(bounds)
      if clamped.isNull || clamped.isEmpty { canvasViewportFrame = nil; setCanvasVisibleRect(bounds); return }
      applyCanvasViewportFrame(clamped)
      return
    }
    applyCanvasGeometry()
  }

  /// UI-test hook: plays PencilKit's "the Pencil is down" (`canvasViewDidBeginUsingTool`)
  /// for `seconds`, then its lift — the simulator has no Pencil, so this is
  /// how the gesture matrix checks that fingers cannot move the document
  /// mid-stroke and can again the moment it ends. Same delegate path a real
  /// stroke takes, with no ink.
  func holdStrokeForTest(seconds: TimeInterval) {
    canvasViewDidBeginUsingTool(canvasView)
    DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in
      guard let self else { return }
      self.canvasViewDidEndUsingTool(self.canvasView)
    }
  }

  /// A recognizer state by name, for the gesture log and readouts.
  static func describe(_ state: UIGestureRecognizer.State) -> String {
    switch state {
    case .possible: return "possible"
    case .began: return "began"
    case .changed: return "changed"
    case .ended: return "ended"
    case .cancelled: return "cancelled"
    case .failed: return "failed"
    @unknown default: return "unknown(\(state.rawValue))"
    }
  }

  /// Ends a custom-gesture interaction and runs the window slide the ground
  /// view may have deferred while it was in progress.
  private func finishGestureInteraction() {
    isInkingInProgress = false
    onContentExtentChanged?()
  }

  /// Bounding box of all ink and images in NATURAL canvas coordinates, or nil
  /// for an empty page. The drawing is in those coordinates already; the image
  /// layers (this view's) have the zoom and window origin divided back out, so
  /// the ground view can frame an infinite canvas and the exporters can crop to it.
  var contentExtentNatural: CGRect? {
    var extent: CGRect?
    func include(_ rect: CGRect) { extent = extent.map { $0.union(rect) } ?? rect }
    if !canvasView.drawing.strokes.isEmpty {
      include(canvasView.drawing.bounds.offsetBy(dx: -canvasAnchor.x, dy: -canvasAnchor.y))
    }
    for layerView in imageLayerViews.values { include(naturalRect(fromPage: layerView.frame)) }
    return extent
  }

  /// The bottom edge of the lowest ink or image on the page, in NATURAL (1×)
  /// page points. 0 for an empty page. (Paged-notebook callers.)
  var contentExtentNaturalMaxY: CGFloat { contentExtentNatural?.maxY ?? 0 }

  /// Page (display) → natural canvas coordinates and back.
  func naturalRect(fromPage rect: CGRect) -> CGRect {
    let s = max(displayScale, 0.0001)
    return CGRect(x: rect.minX / s + canvasOrigin.x, y: rect.minY / s + canvasOrigin.y, width: rect.width / s, height: rect.height / s)
  }
  func pageRect(fromNatural rect: CGRect) -> CGRect {
    CGRect(x: (rect.minX - canvasOrigin.x) * displayScale, y: (rect.minY - canvasOrigin.y) * displayScale,
           width: rect.width * displayScale, height: rect.height * displayScale)
  }
  /// A point in this view's coordinates (screen points at rest) ↔ the canvas's
  /// own (page, canvas-space) coordinates — what every touch must cross before
  /// it meets a stroke, and every stroke before it is drawn as chrome.
  func naturalPoint(fromPage point: CGPoint) -> CGPoint {
    let s = max(displayScale, 0.0001)
    return CGPoint(x: point.x / s + canvasOrigin.x, y: point.y / s + canvasOrigin.y)
  }
  func pagePoint(fromNatural point: CGPoint) -> CGPoint {
    CGPoint(x: (point.x - canvasOrigin.x) * displayScale, y: (point.y - canvasOrigin.y) * displayScale)
  }
  // The same crossings for the drawing as the canvas holds it: CONTENT
  // coordinates (base + `canvasAnchor`). Every read or write of a stroke's
  // position on `canvasView.drawing` goes through these.
  func contentRect(fromPage rect: CGRect) -> CGRect { naturalRect(fromPage: rect).offsetBy(dx: canvasAnchor.x, dy: canvasAnchor.y) }
  func pageRect(fromContent rect: CGRect) -> CGRect { pageRect(fromNatural: rect.offsetBy(dx: -canvasAnchor.x, dy: -canvasAnchor.y)) }
  func contentPoint(fromPage point: CGPoint) -> CGPoint {
    let n = naturalPoint(fromPage: point)
    return CGPoint(x: n.x + canvasAnchor.x, y: n.y + canvasAnchor.y)
  }
  func pagePoint(fromContent point: CGPoint) -> CGPoint {
    pagePoint(fromNatural: CGPoint(x: point.x - canvasAnchor.x, y: point.y - canvasAnchor.y))
  }
  /// The content → this-view transform (translate by −(origin + anchor), then scale).
  private var pageFromContent: CGAffineTransform {
    CGAffineTransform(translationX: -(canvasOrigin.x + canvasAnchor.x), y: -(canvasOrigin.y + canvasAnchor.y))
      .concatenating(CGAffineTransform(scaleX: displayScale, y: displayScale))
  }
  /// `transform` (in this view's coordinates) as the equivalent transform on
  /// content coordinates, for moving or scaling strokes by a gesture drawn on screen.
  private func contentTransform(forPage transform: CGAffineTransform) -> CGAffineTransform {
    let toPage = pageFromContent
    return toPage.concatenating(transform).concatenating(toPage.inverted())
  }

  /// Appends a pen stroke through `points` (natural canvas points) as if the
  /// user drew it: same delegate path, so autosave and canvas framing both see
  /// it. Used by the native self-test, which cannot touch the screen.
  func appendStroke(naturalPoints: [CGPoint]) {
    guard naturalPoints.count >= 2 else { return }
    let ink = PKInk(.pen, color: .black)
    let strokePoints = naturalPoints.enumerated().map { index, point in
      PKStrokePoint(
        location: CGPoint(x: point.x + canvasAnchor.x, y: point.y + canvasAnchor.y),
        timeOffset: TimeInterval(index) * 0.01,
        size: CGSize(width: 4, height: 4),
        opacity: 1, force: 1, azimuth: 0, altitude: .pi / 2
      )
    }
    let path = PKStrokePath(controlPoints: strokePoints, creationDate: Date())
    let before = snapshot()
    canvasView.drawing.strokes.append(PKStroke(ink: ink, path: path))
    // Same history entry a Pencil stroke gets (`canvasViewDidEndUsingTool`),
    // so undo works on it and the UI smoke test can tell ink reached PencilKit.
    registerSnapshotUndo(from: before, to: snapshot())
    // Assigning `.drawing` programmatically does not call the delegate on every iOS; do it ourselves.
    onDrawingChanged?()
    onContentExtentChanged?()
  }

  /// Fired when a finger drag/pinch/rotation on an image layer ends — forwarded
  /// up to the web side as `onImageTransformChanged({ pageId, imageId, x, y, width, height,
  /// rotation })` to drive debounced auto-save of that layer's geometry.
  var onImageTransformChanged: ((String, Double, Double, Double, Double, Double) -> Void)?

  /// Fired with a temp PNG file path after the lasso menu's "Screenshot" action —
  /// forwarded up to the web side, which presents the OS share sheet for it.
  var onSelectionScreenshot: ((String) -> Void)?

  /// Fired with an imageId when its red X handle is tapped — forwarded up to
  /// The web side, which deletes the image from the local store.
  var onImageDelete: ((String) -> Void)?

  /// Fired when a one-off tool use ends — an eraser stroke or tap lifts, or a
  /// lasso selection is dismissed. The host returns to the previous tool only
  /// when auto-return is on (Settings → pencil, off by default: D2).
  var onEraserStrokeEnded: (() -> Void)?

  /// Fired when a long-press Paste inserts a clipboard IMAGE — forwarded up to
  /// The web side as `onPasteImage({pageId, path, aspectRatio, x, y})` so the web side can add it as
  /// an image layer via `addPageImage`. Pasted PencilKit strokes are appended
  /// directly here (no the web side round trip). `aspectRatio` = height/width; `x`/`y` are
  /// normalized 0..1 page fractions at the tap point (the layer's center).
  var onPasteImage: ((String, Double, Double, Double) -> Void)?

  private var pageTapGesture: UITapGestureRecognizer?

  // Edit-menu mode: the shared `editMenuInteraction` presents either the lasso
  // selection menu or the Paste menu, distinguished by this flag set just
  // before `presentEditMenu`.
  private enum EditMenuMode { case selection, paste }
  private var editMenuMode: EditMenuMode = .selection
  /// Page-space point of the finger long-press that opened the Paste menu — the
  /// pasted strokes' bbox top-left / image center lands there.
  private var lastPastePoint: CGPoint = .zero

  private var lassoStartPoint: CGPoint = .zero

  init(pageId: String) {
    self.pageId = pageId
    super.init(frame: .zero)
    backgroundColor = .white
    history.groupsByEvent = false
    history.levelsOfUndo = 100
    setupTemplateBackground()
    setupBackgroundImageView()
    setupCanvas()
    setupEraserOverlay()
    setupLassoOverlay()
    setupSelectionBox()
    setupPageTapGesture()
    setupPasteGesture()
    setupUndoGesture()
    addInteraction(editMenuInteraction)
    applyOverlayInputTypes()
    applyTool()
  }

  required init?(coder: NSCoder) {
    fatalError("HnotePageView does not support storyboard/XIB instantiation")
  }

  /// GoodNotes-style shortcut: two fingers, two taps anywhere on the canvas undoes
  /// the last action, regardless of which tool is active.
  private(set) var undoTap: UITapGestureRecognizer!
  private func setupUndoGesture() {
    undoTap = UITapGestureRecognizer(target: self, action: #selector(handleUndoGesture))
    undoTap.numberOfTouchesRequired = 2
    undoTap.numberOfTapsRequired = 2
    // Finger-only, like every other recognizer on this page. Without this the
    // undo tap accepts Apple Pencil touches, so with a palm resting on the glass
    // the canvas's drawing recognizer can be arbitrated against this multi-touch
    // tap and stall or drop the first stroke — the "strokes sometimes don't
    // register" bug. Gating to `.direct` keeps the pencil out of it entirely, so
    // natural routing delivers the stroke straight to the canvas.
    undoTap.allowedTouchTypes = [UITouch.TouchType.direct.rawValue as NSNumber]
    addGestureRecognizer(undoTap)
  }

  @objc private func handleUndoGesture() {
    performUndo()
  }

  /// Promise-free undo for gesture-driven callers (the Ground view's
  /// finger double-tap) — same effect as `undoDrawing(promise:)`.
  func performUndo() {
    commitAndClearSelection()
    history.undo()
    onHistoryChanged?(history.canUndo, history.canRedo)
  }

  func performRedo() {
    commitAndClearSelection()
    history.redo()
    onHistoryChanged?(history.canUndo, history.canRedo)
  }

  private func recordUndo(_ action: @escaping (HnotePageView) -> Void) {
    let grouping = !history.isUndoing && !history.isRedoing
    if grouping { history.beginUndoGrouping() }
    history.registerUndo(withTarget: self, handler: action)
    if grouping { history.endUndoGrouping() }
    onHistoryChanged?(history.canUndo, history.canRedo)
  }

  /// The procedural page template (grid/lined/blank/dark) — the bottom-most
  /// layer, below the PDF-import backdrop and the canvas. Never interactive.
  /// With crisp-zoom's `bakeZoomIntoLayout` enlarging the page on zoom-release,
  /// this view's `draw(_:)` re-rasters at the larger size → lines stay crisp
  /// (no `setRenderScale` needed). A PDF `backgroundUrl` covers it entirely.
  private func setupTemplateBackground() {
    templateBackgroundView.translatesAutoresizingMaskIntoConstraints = false
    addSubview(templateBackgroundView)
    NSLayoutConstraint.activate([
      templateBackgroundView.topAnchor.constraint(equalTo: topAnchor),
      templateBackgroundView.leadingAnchor.constraint(equalTo: leadingAnchor),
      templateBackgroundView.trailingAnchor.constraint(equalTo: trailingAnchor),
      templateBackgroundView.bottomAnchor.constraint(equalTo: bottomAnchor),
    ])
  }

  /// Sets the procedural page template and the page's base fill color. The
  /// value is (pattern) × (fill): "blank" / "grid" / "lined" on white, "dark"
  /// (blank) or any "-dark" suffix ("grid-dark") on a dark page — pick a light
  /// pen to write on those. Mirrors `the deleted Capacitor app's src/hnotes/constants.ts`.
  func setTemplate(_ template: String) {
    let t = template.isEmpty ? "blank" : template
    guard t != currentTemplate else { return }
    currentTemplate = t
    pageBackground = PageBackground(template: t, palette: CanvasPalette.current)
    backgroundColor = pageBackground.fill
    templateBackgroundView.background = pageBackground
  }

  /// The grid's reference width: the page's own width, or (infinite canvas)
  /// the canvas unit at the current zoom. Nil = the page's bounds.
  private var templateUnitWidth: CGFloat? {
    guard imageUnitIsSquare else { return nil }
    return (canvasUnitWidth > 0 ? canvasUnitWidth : bounds.width / max(displayScale, 0.0001)) * displayScale
  }

  private func syncTemplateGeometry() {
    templateBackgroundView.canvasOffset = imageUnitIsSquare ? CGPoint(x: -canvasOrigin.x * displayScale, y: -canvasOrigin.y * displayScale) : .zero
    templateBackgroundView.unitWidth = templateUnitWidth
  }

  /// Test/diagnostic hook: the on-screen grid pitch this page draws.
  var gridPitch: CGFloat? {
    switch pageBackground.ruling {
    case .none: return nil
    case .grid(let grid), .lined(let grid): return grid.pitch(pageWidth: templateUnitWidth ?? bounds.width)
    }
  }

  /// The PDF-import backdrop, when present — sits behind the canvas and is
  /// never interactive (`isUserInteractionEnabled = false`), so it never
  /// intercepts pencil or finger touches.
  private func setupBackgroundImageView() {
    backgroundImageView.contentMode = .scaleAspectFit
    backgroundImageView.isUserInteractionEnabled = false
    backgroundImageView.translatesAutoresizingMaskIntoConstraints = false
    addSubview(backgroundImageView)
    NSLayoutConstraint.activate([
      backgroundImageView.topAnchor.constraint(equalTo: topAnchor),
      backgroundImageView.leadingAnchor.constraint(equalTo: leadingAnchor),
      backgroundImageView.trailingAnchor.constraint(equalTo: trailingAnchor),
      backgroundImageView.bottomAnchor.constraint(equalTo: bottomAnchor),
    ])
  }

  private func setupCanvas() {
    // `.pencilOnly` once an Apple Pencil is around (or the system "Only Draw
    // with Apple Pencil" switch is on): finger touches on the canvas are
    // ignored rather than drawing, so a resting palm can never ink. Without a
    // Pencil (iPhone, a Pencil-less iPad) a finger draws — see
    // `HnotePencilPresence`. isScrollEnabled=false and disabling the canvas's
    // own pinch recognizer mean a finger touch isn't claimed by this view for
    // scrolling at all, so it bubbles up to the Ground-level scroll view that
    // owns zooming/panning the whole document (one finger with a Pencil around,
    // two where a finger inks; never while inking, never from a palm).
    canvasView.drawingPolicy = HnotePencilPresence.drawingPolicy
    canvasView.isScrollEnabled = false
    canvasView.pinchGestureRecognizer?.isEnabled = false
    // The canvas owns the page's zoom (`applyCanvasGeometry`): programmatic only,
    // never by its own pinch or scroll, so the range just has to be wide enough.
    canvasView.minimumZoomScale = 0.01
    canvasView.maximumZoomScale = 100
    canvasView.bouncesZoom = false
    // .clear, not .white: an opaque canvas would paint over `backgroundImageView`
    // (PDF-import backdrop), which sits behind it. This view's own
    // `backgroundColor = .white` (set in `init`) already provides the white
    // page backdrop for pages with no background image.
    canvasView.backgroundColor = .clear
    canvasView.isOpaque = false
    // PencilKit dynamically re-renders near-black/near-white ink between light
    // and dark appearance (it assumes you're drawing on an adaptive system
    // background) — black strokes turn mostly-white-on-black and vanish
    // against this view's always-white page backdrop when the iPad is in
    // Dark Mode. Pinning to `.light` disables that adaptation since our page
    // background never actually changes with system appearance.
    canvasView.overrideUserInterfaceStyle = .light
    canvasView.delegate = self
    canvasView.translatesAutoresizingMaskIntoConstraints = false
    addSubview(canvasView)

    // Never let safe areas shift the canvas's content (see `setCanvasVisibleRect`).
    canvasView.contentInsetAdjustmentBehavior = .never
    canvasEdgeConstraints = [
      canvasView.topAnchor.constraint(equalTo: topAnchor),
      canvasView.leadingAnchor.constraint(equalTo: leadingAnchor),
      canvasView.trailingAnchor.constraint(equalTo: trailingAnchor),
      canvasView.bottomAnchor.constraint(equalTo: bottomAnchor),
    ]
    NSLayoutConstraint.activate(canvasEdgeConstraints)
  }

  private func setupEraserOverlay() {
    eraserOverlay.backgroundColor = .clear
    eraserOverlay.translatesAutoresizingMaskIntoConstraints = false
    eraserOverlay.isHidden = true
    addSubview(eraserOverlay)

    NSLayoutConstraint.activate([
      eraserOverlay.topAnchor.constraint(equalTo: topAnchor),
      eraserOverlay.leadingAnchor.constraint(equalTo: leadingAnchor),
      eraserOverlay.trailingAnchor.constraint(equalTo: trailingAnchor),
      eraserOverlay.bottomAnchor.constraint(equalTo: bottomAnchor),
    ])

    // Semi-transparent boundary ring, hidden until the eraser is actually
    // dragging. Positioned every move in `handleEraserPan`.
    eraserCursorLayer.fillColor = UIColor(white: 0.5, alpha: 0.25).cgColor
    eraserCursorLayer.strokeColor = UIColor(white: 0.3, alpha: 0.9).cgColor
    eraserCursorLayer.lineWidth = 1.5
    eraserCursorLayer.isHidden = true
    // On the page itself (above every subview), not the overlay: PencilKit's
    // own eraser runs with the overlay hidden and still shows the ring on hover.
    eraserCursorLayer.zPosition = 1000
    layer.addSublayer(eraserCursorLayer)

    let pan = PencilOnlyPanGestureRecognizer(target: self, action: #selector(handleEraserPan(_:)))
    pan.maximumNumberOfTouches = 1
    pan.onTouchDown = { [weak self] point in
      // One erase per gesture: a later touch of the same gesture never
      // re-snapshots (that would split the undo step).
      guard let self, self.eraserBefore == nil else { return }
      self.isInkingInProgress = true
      self.showEraserCursor(at: point)
      self.beginFilteredErase(at: point)
      self.continueFilteredErase(to: point)
      self.applyFilteredErase()
    }
    pan.onTouchFinished = { [weak self] in self?.finishOverlayTouchDownErase() }
    pan.onTouchAborted = { [weak self] in self?.abortOverlayTouchDownErase() }
    eraserOverlay.addGestureRecognizer(pan)

    // A hovering Pencil shows where the eraser will land (Pencil 2 / Pro on
    // iPads that report hover). Never claims a touch.
    let hover = UIHoverGestureRecognizer(target: self, action: #selector(handleEraserHover(_:)))
    hover.allowedTouchTypes = [UITouch.TouchType.pencil.rawValue as NSNumber]
    hover.cancelsTouchesInView = false
    addGestureRecognizer(hover)
    hoverRecognizer = hover
    // PencilKit's own (partial) eraser: the same ring follows the tip while it
    // erases. An extra target only reads the location; it never claims a touch.
    canvasView.drawingGestureRecognizer.addTarget(self, action: #selector(handleCanvasDrawing(_:)))
    canvasView.eraserTouchDown = { [weak self] touch in
      guard let self, self.currentTool == "eraser", self.eraserConfig.usesPencilKit,
            touch.type == .pencil || (touch.type == .direct && self.canvasView.drawingPolicy == .anyInput) else { return }
      let point = touch.location(in: self)
      self.partialEraserTouchDown = point
      self.partialTapChangeCount = self.userDrawingChangeCount
      self.showEraserCursor(at: point)
    }
    canvasView.eraserTouchCancelled = { [weak self] in
      guard let self, self.partialEraserTouchDown != nil else { return }
      self.partialEraserTouchDown = nil
      self.hideEraserCursor()
    }
    canvasView.eraserTouchUp = { [weak self] touch in
      guard let self, self.currentTool == "eraser", self.eraserConfig.usesPencilKit,
            let start = self.partialEraserTouchDown else { return }
      self.partialEraserTouchDown = nil
      let point = touch.location(in: self)
      // PencilKit erased this touch itself: never erase it a second time.
      guard self.userDrawingChangeCount == self.partialTapChangeCount else { self.hideEraserCursor(); return }
      if hypot(point.x - start.x, point.y - start.y) <= 2 {
        self.erasePartialTap(at: start)
      }
      self.hideEraserCursor()
    }
  }

  /// `point` is in this view's coordinates; the eraser works in the canvas's (content).
  private func erasePartialTap(at point: CGPoint) {
    // PencilKit's tool use for this tap ended with no change and left its
    // pending undo; this erase is that tap's one undo step.
    let before = undoAwaitingChange ?? snapshot()
    undoAwaitingChange = nil
    let eraser = StrokeEraser(strokes: canvasView.drawing.strokes, mode: .partial,
                              radius: eraserPageRadius)
    let natural = contentPoint(fromPage: point)
    guard eraser.erase(from: natural, to: natural) else { return }
    suppressDrawingChange = true
    canvasView.drawing = PKDrawing(strokes: eraser.strokes)
    suppressDrawingChange = false
    registerSnapshotUndo(from: before, to: snapshot())
    logErase(kind: "partialTap", changed: true)
    onDrawingChanged?()
    onContentExtentChanged?()
    onEraserStrokeEnded?()
  }

  /// Shows the true erased area under the Pencil while PencilKit's partial
  /// eraser is down (its width is the ring's diameter: page width × zoom, in
  /// screen points at rest); hidden on lift.
  @objc private func handleCanvasDrawing(_ recognizer: UIGestureRecognizer) {
    guard currentTool == "eraser", eraserConfig.usesPencilKit else { return }
    switch recognizer.state {
    case .began, .changed:
      showEraserCursor(at: recognizer.location(in: self))
    default: hideEraserCursor()
    }
  }

  /// The eraser ring's diameter on screen right now (UI-test readout; 0 = hidden).
  var eraserRingDiameter: CGFloat {
    guard !eraserCursorLayer.isHidden, let path = eraserCursorLayer.path else { return 0 }
    return path.boundingBox.width * pageZoomScale
  }

  @objc private func handleEraserHover(_ recognizer: UIHoverGestureRecognizer) {
    guard currentTool == "eraser", !isInkingInProgress else { hideEraserCursor(); return }
    switch recognizer.state {
    case .began, .changed: showEraserCursor(at: recognizer.location(in: self))
    default: hideEraserCursor()
    }
  }

  /// Centers the eraser cursor ring at `point` (this view's coordinates; the
  /// overlay fills `bounds`). Its radius is the page radius × the zoom. Implicit
  /// CALayer position/path animations are disabled so the ring tracks the tip
  /// with zero lag instead of easing behind it.
  private func showEraserCursor(at point: CGPoint) {
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    let radius = eraserViewRadius
    let rect = CGRect(x: point.x - radius, y: point.y - radius,
                      width: radius * 2, height: radius * 2)
    eraserCursorLayer.path = UIBezierPath(ovalIn: rect).cgPath
    // Counter-scale the outline stroke too, so the ring's border stays a
    // constant ~1.5 screen points instead of thickening with the zoom transform.
    eraserCursorLayer.lineWidth = 1.5 / max(pageZoomScale, 0.0001)
    eraserCursorLayer.isHidden = false
    CATransaction.commit()
  }

  private func hideEraserCursor() {
    eraserCursorLayer.isHidden = true
  }

  /// `PKLassoTool` has no public API to read back what it selected — Apple never
  /// exposed selection introspection — so a "screenshot the captured area" feature
  /// needs its own gesture-driven lasso instead of the native tool.
  private func setupLassoOverlay() {
    lassoOverlay.backgroundColor = .clear
    lassoOverlay.translatesAutoresizingMaskIntoConstraints = false
    lassoOverlay.isHidden = true
    addSubview(lassoOverlay)

    NSLayoutConstraint.activate([
      lassoOverlay.topAnchor.constraint(equalTo: topAnchor),
      lassoOverlay.leadingAnchor.constraint(equalTo: leadingAnchor),
      lassoOverlay.trailingAnchor.constraint(equalTo: trailingAnchor),
      lassoOverlay.bottomAnchor.constraint(equalTo: bottomAnchor),
    ])

    lassoShapeLayer.strokeColor = CanvasPalette.current.accent.cgColor
    // Transparent fill: the selection is a dashed border ONLY, so the notes
    // being selected stay fully visible underneath (GoodNotes-style). A tinted
    // fill obscured exactly the ink the user is trying to see while selecting.
    lassoShapeLayer.fillColor = UIColor.clear.cgColor
    lassoShapeLayer.lineWidth = 1.5
    lassoShapeLayer.lineDashPattern = [4, 3]
    lassoOverlay.layer.addSublayer(lassoShapeLayer)

    let pan = PencilOnlyPanGestureRecognizer(target: self, action: #selector(handleLassoPan(_:)))
    pan.maximumNumberOfTouches = 1
    lassoOverlay.addGestureRecognizer(pan)

    // A pencil TAP (no drag) never triggers the pan above, so tapping outside a
    // completed selection previously left it stuck. This clears it. Taps ON the
    // selection box hit `selectionBoxView` instead (it sits above the overlay and
    // re-presents the menu), so this only ever receives outside taps.
    let tap = UITapGestureRecognizer(target: self, action: #selector(handleLassoOverlayTap))
    tap.allowedTouchTypes = [UITouch.TouchType.pencil.rawValue as NSNumber]
    lassoOverlay.addGestureRecognizer(tap)
  }

  /// Pencil tap on empty lasso-overlay space (i.e. outside the selection box):
  /// deselect the current lasso selection, GoodNotes-style "tap away to clear".
  @objc private func handleLassoOverlayTap() {
    guard !selectionBoxView.isHidden else { return }
    commitAndClearSelection()
    // Done with the selection: the host may return to the previous tool (auto-return).
    onEraserStrokeEnded?()
  }

  /// The persistent selection box shown once a lasso loop completes — replaces
  /// the dashed in-progress lasso path. Drag to move the selected strokes as a
  /// group; tap to bring up the Copy/Delete/Deselect menu.
  private func setupSelectionBox() {
    // Invisible: the selection is drawn as the actual freeform lasso outline
    // (`lassoShapeLayer`, kept on screen after the loop closes) — this box is
    // only the interactive hit frame (tap → menu, drag → move) + resize-grip
    // host, so it must NOT paint a rectangle over the polygon.
    selectionBoxView.backgroundColor = .clear
    selectionBoxView.layer.borderWidth = 0
    selectionBoxView.isHidden = true
    addSubview(selectionBoxView)

    // Shows a rasterized copy of just the selected strokes while dragging, so
    // the ink visibly moves with the box instead of staying put until release.
    selectionPreviewImageView.contentMode = .scaleToFill
    selectionPreviewImageView.isUserInteractionEnabled = false
    selectionPreviewImageView.isHidden = true
    selectionBoxView.addSubview(selectionPreviewImageView)

    let pan = PencilOnlyPanGestureRecognizer(target: self, action: #selector(handleSelectionBoxPan(_:)))
    pan.delegate = self
    selectionBoxView.addGestureRecognizer(pan)
    selectionBoxPan = pan
    let tap = UITapGestureRecognizer(target: self, action: #selector(handleSelectionBoxTap))
    tap.allowedTouchTypes = [UITouch.TouchType.pencil.rawValue as NSNumber]
    selectionBoxView.addGestureRecognizer(tap)

    // Bottom-right scale grip, hidden until the "Resize" menu action reveals it.
    selectionResizeHandle.backgroundColor = .white
    selectionResizeHandle.layer.borderColor = CanvasPalette.current.accent.cgColor
    selectionResizeHandle.layer.borderWidth = 2
    selectionResizeHandle.frame = CGRect(x: 0, y: 0, width: 24, height: 24)
    selectionResizeHandle.layer.cornerRadius = 12
    selectionResizeHandle.isHidden = true
    selectionBoxView.addSubview(selectionResizeHandle)
    let resizePan = PencilOnlyPanGestureRecognizer(target: self, action: #selector(handleSelectionResizePan(_:)))
    selectionResizeHandle.addGestureRecognizer(resizePan)
  }

  /// Deselects the active image layer on a blank-area finger tap.
  ///
  /// This is a plain finger-only gesture recognizer on the page itself — NOT a
  /// top-of-stack overlay view. An overlay that tried to pass pencil through by
  /// inspecting `event.allTouches` in `hitTest` was silently swallowing every
  /// pencil stroke: `hitTest` runs *before* `touchesBegan`, so the event's
  /// touch set is empty/unreliable there and the overlay always misclassified
  /// the pencil as a finger, returning itself and starving the canvas. Touch
  /// *type* is only reliable once touches are being delivered — which is
  /// exactly what `allowedTouchTypes` on a recognizer uses. So the pencil never
  /// triggers this, and natural hit-testing routes it straight to the canvas.
  private func setupPageTapGesture() {
    let tap = UITapGestureRecognizer(target: self, action: #selector(handlePageTap(_:)))
    tap.allowedTouchTypes = [UITouch.TouchType.direct.rawValue as NSNumber]
    // Never consume the touch — a finger tap that isn't a select/deselect must
    // still reach the scroll view (pan) underneath.
    tap.cancelsTouchesInView = false
    tap.delegate = self
    addGestureRecognizer(tap)
    pageTapGesture = tap
  }

  /// Finger tap on the page: unselected images sit BELOW the canvas (so ink
  /// renders on top), so they can't receive their own tap — the page drives
  /// selection instead. Tapping an image selects+lifts it above the canvas;
  /// tapping blank space deselects everything.
  @objc private func handlePageTap(_ gesture: UITapGestureRecognizer) {
    let point = gesture.location(in: self)
    if let hit = frontmostImage(at: point) {
      selectImage(hit)
    } else {
      deselectAllImages()
      // A blank-area finger tap also clears an active lasso selection, so
      // deselect behaves the same whether tapped with finger or pencil — and
      // does so gracefully (any mid-drag stroke swap is restored first).
      commitAndClearSelection()
    }
  }

  /// Frontmost image layer whose frame contains `point`, searching front-to-back.
  private func frontmostImage(at point: CGPoint) -> ImageLayerView? {
    for view in subviews.reversed() {
      if let layer = view as? ImageLayerView, layer.frame.contains(point) {
        return layer
      }
    }
    return nil
  }

  /// Lifts one image above the canvas (so its own handles/gestures work and it
  /// shows above the ink while being edited) and pushes every other image back
  /// below the canvas.
  private func selectImage(_ target: ImageLayerView) {
    for layerView in imageLayerViews.values {
      if layerView === target {
        bringSubviewToFront(layerView)
        layerView.setSelected(true)
      } else {
        layerView.setSelected(false)
        insertSubview(layerView, belowSubview: canvasView)
      }
    }
  }

  private func deselectAllImages() {
    for layerView in imageLayerViews.values {
      layerView.setSelected(false)
      // Back below the canvas so ink renders on top again.
      insertSubview(layerView, belowSubview: canvasView)
    }
  }

  /// Don't let the page tap intercept a touch on a currently-SELECTED image —
  /// that image is above the canvas and handles its own tap/drag/resize.
  /// Unselected images sit below the canvas and are selected via the page tap.
  func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
    // In resize mode, a touch that lands on the scale grip drives the resize
    // pan, not a box move — reject it for the box pan so the two don't fight.
    if gestureRecognizer === selectionBoxPan, resizeModeActive, !selectionResizeHandle.isHidden {
      let handlePoint = touch.location(in: selectionBoxView)
      if selectionResizeHandle.frame.insetBy(dx: -12, dy: -12).contains(handlePoint) {
        return false
      }
    }
    let point = touch.location(in: self)
    return !imageLayerViews.values.contains { $0.selected && $0.frame.contains(point) }
  }

  public override func layoutSubviews() {
    super.layoutSubviews()
    eraserOverlay.frame = bounds
    lassoOverlay.frame = bounds
    refreshCanvasViewport()

    // Apply a drawing that was decoded before the page had a size — now that it
    // does, PencilKit will actually render it. Only into an empty canvas, so a
    // late layout pass can't wipe out strokes drawn in the meantime.
    if let drawing = pendingDrawing, bounds.width > 0, bounds.height > 0 {
      pendingDrawing = nil
      if canvasView.drawing.strokes.isEmpty {
        applyBaseDrawing(drawing)
        awaitFirstRender(of: drawing)
      }
      applyTool()
      contentDidLoad()
    }

    // Image geometry is normalized to this view's bounds, so a bounds-size
    // change (e.g. device rotation) needs every non-interacting layer
    // re-positioned — `setImages` only re-runs when the web side's `images` prop changes.
    if bounds.size != lastKnownBoundsSize {
      lastKnownBoundsSize = bounds.size
      for layerView in imageLayerViews.values {
        layerView.reapplyForBoundsChange(pageBounds: imageReferenceBounds)
      }
      // "Laid out" is part of ready: a page without bounds has rendered nothing yet.
      reportLoadStateIfChanged()
    }
  }

  // MARK: - Tool application

  /// The eraser is PencilKit's own `PKEraserTool` whenever it can be:
  /// `.vector` removes WHOLE strokes on contact (GoodNotes' stroke eraser — an
  /// older comment here claimed Apple's eraser only trims, which is wrong) and
  /// `.fixedWidthBitmap` erases just the path under the tip. PencilKit then
  /// does the hit-testing, coalesced touches and incremental re-render itself.
  /// `.vector` has no size, so whole-stroke erase is ravenh's own overlay
  /// (`StrokeEraser`, the tip's radius), with PencilKit's drawing turned off.
  private func applyTool() {
    guard !drawingLoading, !drawingLoadFailed, pendingDrawing == nil else {
      canvasView.isUserInteractionEnabled = false
      eraserOverlay.isHidden = true
      lassoOverlay.isHidden = true
      return
    }
    switch currentTool {
    case "eraser":
      lassoOverlay.isHidden = true
      if eraserConfig.usesPencilKit {
        canvasView.isUserInteractionEnabled = true
        eraserOverlay.isHidden = true
        canvasView.tool = eraserConfig.pencilKitTool(toolWidth: clampedEraserWidth)
      } else {
        canvasView.isUserInteractionEnabled = false
        eraserOverlay.isHidden = false
      }
    case "lasso", "lassoRect":
      canvasView.isUserInteractionEnabled = false
      eraserOverlay.isHidden = true
      lassoOverlay.isHidden = false
    default: // "pen"
      canvasView.isUserInteractionEnabled = true
      eraserOverlay.isHidden = true
      lassoOverlay.isHidden = true
      // The factory maps the selected page-unit width onto PencilKit (see
      // `PenNib` for why GoodNotes' fountain pen is PencilKit's `.pen`); the zoom
      // is the canvas's own, so the tool carries no zoom factor.
      let tool = PenFactory.tool(for: pen)
      penToolWidthSet = tool.width
      canvasView.tool = tool
    }
  }

  // MARK: - Background image

  /// `""` is the "no background" sentinel — see `HnotePageRecord`.
  func setBackgroundUrl(_ urlString: String) {
    guard urlString != currentBackgroundUrl else { return }
    currentBackgroundUrl = urlString
    backgroundLoadTask?.cancel()
    backgroundLoadTask = nil
    backgroundLoadFailed = false

    guard !urlString.isEmpty else {
      backgroundImageView.image = nil
      backgroundLoading = false
      reportLoadStateIfChanged()
      return
    }

    backgroundImageView.image = nil
    backgroundLoading = true
    noteLoadStarted()
    reportLoadStateIfChanged()
    backgroundLoadTask = BlobLoader.load(urlString) { [weak self] data in
      // Decoded here, off the main thread — a PDF page backdrop is a large
      // bitmap, and a lazily decoded UIImage would otherwise do that work on
      // the first frame the page is shown (the pop-in the load gate exists to hide).
      let image = data.flatMap(UIImage.init(data:)).map(HnotePageView.decodedForDisplay)
      DispatchQueue.main.async {
        // The page may have moved on to a different background by the time this
        // completes (fast scroll through a freshly-imported PDF) — only apply if
        // this load is still the one currently requested.
        guard let self, self.currentBackgroundUrl == urlString else { return }
        self.backgroundLoading = false
        if let image {
          self.backgroundImageView.image = image
        } else {
          // Missing/corrupt blob (still downloading on a first launch): clear the
          // cached url so the next `setPages` re-attempts rather than giving up.
          self.backgroundLoadFailed = true
          self.currentBackgroundUrl = ""
        }
        self.contentDidLoad()
      }
    }
  }

  /// Forces the bitmap decode now (on the calling queue) so the main thread
  /// only composites. Falls back to the lazy image on older systems.
  static func decodedForDisplay(_ image: UIImage) -> UIImage {
    if #available(iOS 15, *) { return image.preparingForDisplay() ?? image }
    return image
  }

  // MARK: - Drawing preload

  /// Loads this page's saved drawing off disk as part of the `pages` prop, so the
  /// strokes are on screen the instant the page paints — NOT after a later
  /// imperative the web side call (the old path raced page-view creation and only landed
  /// after some relayout, often the first touch). `""` = never-saved page.
  ///
  /// Decoding is done off the main thread; the decoded drawing is applied
  /// immediately if the canvas already has real bounds, otherwise it's parked in
  /// `pendingDrawing` and applied on the first sized `layoutSubviews` (PencilKit
  /// won't render a `.drawing` set before the view is laid out).
  func setDrawingUrl(_ path: String) {
    guard path != currentDrawingUrl else { return }
    currentDrawingUrl = path
    guard !drawingInitialized, !path.isEmpty else { reportLoadStateIfChanged(); return }
    drawingLoading = true
    drawingLoadFailed = false
    noteLoadStarted()
    applyTool()
    reportLoadStateIfChanged()
    let url = BlobLoader.fileURL(fromPathOrUri: path)
    DispatchQueue.global(qos: .userInitiated).async { [weak self] in
      guard let data = try? Data(contentsOf: url), let drawing = try? PKDrawing(data: data) else {
        // Transient read/decode failure: clear the cached url so a later
        // `setPages` re-attempts the preload rather than giving up forever.
        DispatchQueue.main.async {
          guard let self, self.currentDrawingUrl == path else { return }
          self.currentDrawingUrl = ""; self.drawingLoading = false; self.drawingLoadFailed = true
          self.reportLoadStateIfChanged()
        }
        return
      }
      DispatchQueue.main.async {
        guard let self, self.currentDrawingUrl == path else { return }
        self.drawingLoading = false
        guard !self.drawingInitialized else { self.reportLoadStateIfChanged(); return }
        self.drawingInitialized = true
        // Only preload into an EMPTY canvas — never stomp strokes the user has
        // already drawn/loaded for this same url.
        guard self.canvasView.drawing.strokes.isEmpty else { self.reportLoadStateIfChanged(); return }
        if self.bounds.width > 0, self.bounds.height > 0 {
          self.applyBaseDrawing(drawing)
          self.awaitFirstRender(of: drawing)
        } else {
          self.pendingDrawing = drawing
        }
        self.applyTool()
        self.contentDidLoad()
      }
    }
  }

  // MARK: - Image layers

  /// Diffs the incoming image-layer records against the live `ImageLayerView`s,
  /// adding/removing as needed and pushing updated geometry to any layer that
  /// isn't currently mid-gesture (so we never fight the user's own drag).
  func setImages(_ images: [HnoteImageRecord]) {
    if imagesInitialized && imageRecords != images && !restoringImages {
      registerImageUndo(from: imageRecords, to: images)
    }
    imagesInitialized = true
    imageRecords = images
    let incomingIds = Set(images.map(\.id))

    for (id, layerView) in imageLayerViews where !incomingIds.contains(id) {
      layerView.removeFromSuperview()
      imageLayerViews.removeValue(forKey: id)
    }

    for record in images {
      if let existing = imageLayerViews[record.id] {
        existing.apply(record, pageBounds: imageReferenceBounds)
      } else {
        let layerView = ImageLayerView(record: record)
        layerView.onContentLoaded = { [weak self] in self?.contentDidLoad() }
        noteLoadStarted()
        layerView.onTransformChanged = { [weak self] imageId, x, y, width, height, rotation in
          self?.onImageTransformChanged?(imageId, x, y, width, height, rotation)
          self?.onContentExtentChanged?()
        }
        layerView.onRequestSelect = { [weak self] in
          guard let self else { return }
          for (otherId, otherView) in self.imageLayerViews where otherId != record.id {
            otherView.setSelected(false)
          }
        }
        layerView.onRequestDelete = { [weak self] in
          self?.onImageDelete?(record.id)
        }
        // Below the canvas so ink renders ON TOP of the image (annotation
        // model). A layer is lifted above the canvas only while selected — see
        // `selectImage`/`deselectAllImages`.
        insertSubview(layerView, belowSubview: canvasView)
        layerView.apply(record, pageBounds: imageReferenceBounds)
        imageLayerViews[record.id] = layerView
      }
    }
    onContentExtentChanged?()
    reportLoadStateIfChanged()
  }

  private func registerImageUndo(from before: [HnoteImageRecord], to after: [HnoteImageRecord]) {
    recordUndo { target in
      target.restoringImages = true
      target.setImages(before)
      target.restoringImages = false
      target.onImagesRestored?(before.map(\.json))
      target.registerImageUndo(from: after, to: before)
    }
  }

  // MARK: - Prop handlers

  func setTool(_ tool: String) {
    guard currentTool != tool else { return }
    commitAndClearSelection()
    currentTool = tool
    applyTool()
    deselectAllImages()
    clearLassoSelection()
  }

  func setColor(_ hex: String) {
    guard pen.colorHex != hex else { return }
    pen.colorHex = hex
    applyTool()
  }

  /// The eraser in hand (mode / size / filter); re-applied only on a change.
  func setEraser(_ config: EraserConfig) {
    guard config != eraserConfig else { return }
    eraserConfig = config
    if currentTool == "eraser" { applyTool() }
  }

  func setStrokeWidth(_ width: Double) {
    guard pen.width != CGFloat(width) else { return }
    pen.width = CGFloat(width)
    applyTool()
  }

  func setNib(_ nib: PenNib) {
    guard pen.nib != nib else { return }
    pen.nib = nib
    applyTool()
  }

  // NOTE: the old `setRenderScale` (bumping `contentScaleFactor`/`contentsScale`
  // to sharpen zoomed ink) was removed — Apple Dev Forums confirm it does NOT
  // make PencilKit re-tile. Crisp zoom is handled by the Ground view baking the
  // zoom into layout on release (`TwozeroHnoteGroundView.bakeZoomIntoLayout`),
  // which enlarges each page, PLUS `setDisplayScale` below setting the page
  // canvas's OWN `zoomScale` to the same factor, so PencilKit re-renders the ink
  // at native resolution = crisp, with the drawing left in page coordinates.

  /// The baked zoom this page's canvas is displayed at (see `setDisplayScale`).
  var currentDisplayScale: CGFloat { displayScale }

  /// Zooms the page's canvas to fill the (zoom-enlarged) page. `scale` is the
  /// Ground view's baked document zoom: the canvas's own `zoomScale`. The
  /// drawing is not touched (it stays in page coordinates), so a zoom change is
  /// not an edit and costs no re-set of the `PKDrawing`.
  func setDisplayScale(_ scale: CGFloat) {
    setViewport(origin: canvasOrigin, displayScale: scale)
  }

  /// Sets the window origin (canvas space) and display scale together: the
  /// canvas's `zoomScale` and `contentOffset` (`applyCanvasGeometry`). Called per
  /// zoom bake and per window slide on an infinite canvas; a no-op when nothing
  /// changes. The drawing is NOT re-set (it is in canvas-space coordinates for
  /// good), and neither is our undo history (it holds the same coordinates). A
  /// lasso selection is committed and dropped: its box is in the old view
  /// coordinates.
  func setViewport(origin: CGPoint, displayScale scale: CGFloat) {
    guard scale > 0 else { return }
    let scaleChanged = abs(scale - displayScale) > 0.0001
    guard scaleChanged || origin != canvasOrigin else { return }
    let originChanged = origin != canvasOrigin
    displayScale = scale
    canvasOrigin = origin
    if originChanged { commitAndClearSelection() } else { clearLassoSelection() }
    applyCanvasGeometry()
    // The window's top-left may have left the anchor's comfortable range: move
    // the anchor (a drawing re-set; rare, never mid-gesture).
    if originChanged { reanchorIfNeeded() }
    if scaleChanged {
      // PencilKit never reports a finished render after a canvas zoom change, so a
      // zoom does NOT set `isRescaleRenderPending` (the ground view would wait out
      // its whole `sharpenTimeout`); it holds its cover for `zoomOnlyCoverHold` only.
      // PencilKit's partial eraser width is in screen points (see `eraserToolWidth`).
      if currentTool == "eraser", eraserConfig.usesPencilKit { applyTool() }
    }
    if originChanged || imageUnitIsSquare {
      for layerView in imageLayerViews.values { layerView.reapplyForBoundsChange(pageBounds: imageReferenceBounds) }
    }
    syncTemplateGeometry()
  }

  /// The anchor the window wants right now: zero on a paged page; on an infinite
  /// canvas the current one while the window's top-left in content coordinates is
  /// within `anchorMin…anchorMax`, else the one that puts it at `anchorTarget`
  /// (whole points, so a translation never accumulates rounding).
  private func desiredAnchor() -> CGPoint {
    guard imageUnitIsSquare else { return .zero }
    func axis(_ origin: CGFloat, _ anchor: CGFloat) -> CGFloat {
      let k = origin + anchor
      return k < Self.anchorMin || k > Self.anchorMax ? (Self.anchorTarget - origin).rounded() : anchor
    }
    return CGPoint(x: axis(canvasOrigin.x, canvasAnchor.x), y: axis(canvasOrigin.y, canvasAnchor.y))
  }

  /// Moves the anchor when the window has drifted out of its range, translating
  /// the canvas's drawing by the difference — ONE drawing re-set (a full PencilKit
  /// re-tile, as costly as a load) for a page that has ink, none for an empty one.
  /// It happens only when the window's top-left comes within `anchorMin` points of
  /// the content edge or goes past `anchorMax` — a pan of about
  /// `anchorTarget − anchorMin` ≈ 12 000 canvas points one way from where the
  /// anchor was last set (and at a note's first window placement, where the
  /// anchor is first set). It waits, polling, until
  ///  - no stroke, erase, lasso drag or resize is in progress (nor for
  ///    `reanchorSettleSeconds` after one: PencilKit may still be reporting that
  ///    stroke), and
  ///  - the notebook is at rest (`reanchorGate`): the ground view covers the re-set
  ///    with its frozen snapshot, which would ghost over a pan.
  /// Exception: when the visible canvas would need content nearer 0 than
  /// `anchorUrgentMargin` (a long fling outran the wait; PencilKit takes and draws
  /// no ink there), it goes ahead mid-motion without a cover — ink must never be
  /// lost or hidden — but still never inside a stroke, a gesture or the settle.
  /// The undo history is untouched: each snapshot knows the anchor it was taken under.
  private func reanchorIfNeeded() {
    let wanted = desiredAnchor()
    guard wanted != canvasAnchor else { reanchorPending = false; return }
    reanchorPending = true
    if isInkingInProgress || selectionDragBeforeDrawing != nil || resizeBeforeDrawing != nil { return }
    let wait = lastInkingEnd + Self.reanchorSettleSeconds - CACurrentMediaTime()
    if wait > 0 { scheduleReanchorRetry(after: wait + 0.01); return }
    let atRest = reanchorGate?() ?? true
    if !atRest && !anchorIsUrgent { scheduleReanchorRetry(after: Self.reanchorRetrySeconds); return }
    reanchorPending = false
    // A lasso selection is KEPT: no drag or resize is in progress (guarded above), its
    // box and outline are in this view's coordinates, which a re-anchor does not move,
    // and its stroke indices survive the translation. (Clearing it here dropped a
    // selection made while the re-anchor waited for rest, 0.3 s after it was drawn.)
    let delta = CGPoint(x: wanted.x - canvasAnchor.x, y: wanted.y - canvasAnchor.y)
    canvasAnchor = wanted
    if !canvasView.drawing.strokes.isEmpty {
      // The cover goes up BEFORE the drawing is replaced (it is a snapshot of what
      // is on screen now).
      onWillReanchor?(atRest)
      suppressDrawingChange = true
      canvasView.drawing = canvasView.drawing.transformed(using: CGAffineTransform(translationX: delta.x, y: delta.y))
      suppressDrawingChange = false
      drawingReloadCount += 1
      reanchorCount += 1
      // A real drawing re-set: PencilKit reports a finished render for it, and the
      // ground view's frozen cover waits for that (capped by `sharpenTimeout`).
      isRescaleRenderPending = true
    }
    applyCanvasGeometry()
    onContentExtentChanged?()
  }

  /// The visible canvas (the viewport frame, or the whole window) would need
  /// content coordinates nearer 0 than `anchorUrgentMargin` on an axis.
  private var anchorIsUrgent: Bool {
    guard imageUnitIsSquare else { return false }
    let frame = canvasViewportFrame ?? bounds
    let s = max(displayScale, 0.0001)
    return canvasOrigin.x + canvasAnchor.x + frame.minX / s < Self.anchorUrgentMargin
      || canvasOrigin.y + canvasAnchor.y + frame.minY / s < Self.anchorUrgentMargin
  }

  private func scheduleReanchorRetry(after delay: CFTimeInterval) {
    guard !reanchorRetryScheduled else { return }
    reanchorRetryScheduled = true
    DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
      guard let self else { return }
      self.reanchorRetryScheduled = false
      if self.reanchorPending { self.reanchorIfNeeded() }
    }
  }

  /// Sets `canvasView.drawing` from a stored (base, canvas-space) drawing: its
  /// strokes translated by the anchor, which is first brought to what the window
  /// wants (the drawing is being replaced, so a new anchor costs nothing extra).
  /// The programmatic set isn't a user edit, so it's suppressed from
  /// `canvasViewDrawingDidChange`.
  /// Puts back a drawing an undo or redo kept, as a NEW drawing built from its
  /// strokes. The kept value is an earlier version of the live drawing, and
  /// PencilKit merges the next stroke into that drawing's history: without a
  /// fresh drawing, the first stroke after an undo brought the undone stroke
  /// back (measured: line, line, undo, line → 3 strokes). The zoom bake used to
  /// hide this, since `transformed` always made a new drawing.
  private func applyHistoryDrawing(_ kept: PKDrawing) {
    applyBaseDrawing(PKDrawing(strokes: kept.strokes))
  }

  private func applyBaseDrawing(_ base: PKDrawing) {
    undoAwaitingChange = nil
    if !isInkingInProgress {
      let wanted = desiredAnchor()
      if wanted != canvasAnchor { canvasAnchor = wanted; applyCanvasGeometry() }
    }
    suppressDrawingChange = true
    canvasView.drawing = canvasAnchor == .zero
      ? base : base.transformed(using: CGAffineTransform(translationX: canvasAnchor.x, y: canvasAnchor.y))
    suppressDrawingChange = false
    drawingReloadCount += 1
    onContentExtentChanged?()
  }

  /// The load gate also waits for PencilKit to have DRAWN a loaded drawing
  /// (`canvasViewDidFinishRendering`), so a notebook never opens with tiles
  /// filling in; `firstRenderTimeout` bounds it (an off-window canvas may
  /// never report).
  private func awaitFirstRender(of drawing: PKDrawing) {
    // Only the page the notebook opens on (`waitsForFirstRender`, set by the
    // ground view): PencilKit may never report for a canvas scrolled out of
    // view, and waiting on those would only delay the open.
    guard Self.gatesOnFirstRender, waitsForFirstRender, window != nil, !drawing.strokes.isEmpty else { return }
    awaitingFirstRender = true
    DispatchQueue.main.asyncAfter(deadline: .now() + Self.firstRenderTimeout) { [weak self] in
      guard let self, self.awaitingFirstRender else { return }
      self.awaitingFirstRender = false
      self.reportLoadStateIfChanged()
    }
  }

  /// Live document zoom, pushed down by the Ground view whenever it changes, so
  /// the eraser ring's border can counter-scale to a constant on-screen width.
  /// Cheap — just stores the value. This is the LIVE (in-flight pinch) zoom only —
  /// the baked zoom is the canvas's own `zoomScale` (see `setDisplayScale`), so at
  /// rest this is 1.
  func setZoomScale(_ scale: CGFloat) {
    pageZoomScale = scale
  }

  // MARK: - Whole-stroke eraser gesture (sized)
  //
  // The partial eraser is PencilKit's (see `applyTool`). This one reads the
  // strokes once per sweep, erases incrementally (`StrokeEraser`) and hands
  // PencilKit the result at most once per display-link frame instead of
  // re-setting the whole drawing
  // on every touch event that hit something (15–37 ms a hit on a dense page).

  /// Whether PencilKit measures the partial eraser's `width` in SCREEN points
  /// (the canvas's own scrolled-and-zoomed space) rather than the content's page
  /// points like an inking tool's. Measured (simulator, large tip = 48): with
  /// the page width as the tool width the cut was 47.7 screen points at both
  /// 0.71× and 1.59× (the ring 33.9 and 76.4) — screen points, so the tool gets
  /// the page width × the zoom, as before the canvas owned the zoom.
  static let partialEraserWidthIsScreen = true

  /// The partial eraser's tool width in PencilKit's units, clamped to its range.
  private var clampedEraserWidth: CGFloat {
    let range = PKEraserTool.EraserType.fixedWidthBitmap.validWidthRange
    let wanted = Self.partialEraserWidthIsScreen ? eraserConfig.width * displayScale : eraserConfig.width
    return min(max(wanted, range.lowerBound), range.upperBound)
  }

  /// The tip's radius in PAGE points (the canvas's coordinates): the overlay
  /// eraser's hit radius, plain `width / 2` and the same at every zoom; the
  /// partial eraser's clamped tool width / 2 in page points.
  private var eraserPageRadius: CGFloat {
    guard eraserConfig.usesPencilKit else { return eraserConfig.pageRadius }
    return clampedEraserWidth / (Self.partialEraserWidthIsScreen ? max(displayScale, 0.0001) : 1) / 2
  }

  /// The tip's radius in this view's coordinates (screen points at rest): the
  /// ring. Page radius × the zoom.
  private var eraserViewRadius: CGFloat { eraserPageRadius * displayScale }

  /// `point` is in this view's coordinates; the sweep runs in the canvas's
  /// (content) coordinates with a page radius, so it erases the same page area
  /// at every zoom.
  private func beginFilteredErase(at point: CGPoint) {
    eraserBefore = snapshot()
    strokeEraser = StrokeEraser(strokes: canvasView.drawing.strokes, mode: eraserConfig.mode, radius: eraserPageRadius)
    lastErasePoint = contentPoint(fromPage: point)
  }

  private func continueFilteredErase(to viewPoint: CGPoint) {
    guard let eraser = strokeEraser else { return }
    let point = contentPoint(fromPage: viewPoint)
    let from = lastErasePoint ?? point
    lastErasePoint = point
    if eraser.erase(from: from, to: point) {
      eraserPendingApply = true
      startEraserApplyLink()
    }
  }

  /// Applies the sweep to PencilKit now (end of a sweep, or a frame tick).
  private func applyFilteredErase() {
    guard eraserPendingApply, let eraser = strokeEraser else { return }
    eraserPendingApply = false
    suppressDrawingChange = true
    canvasView.drawing = PKDrawing(strokes: eraser.strokes)
    suppressDrawingChange = false
  }

  private func startEraserApplyLink() {
    guard eraserApplyLink == nil else { return }
    let link = CADisplayLink(target: self, selector: #selector(eraserApplyTick))
    link.add(to: .main, forMode: .common)
    eraserApplyLink = link
  }

  @objc private func eraserApplyTick() {
    guard eraserPendingApply else { return }
    // At most once per display frame. Never wait for PencilKit's
    // render-finished callback: during a sweep it often never comes, and the
    // hits then stayed on the page until the lift (owner, 2026-12-09).
    applyFilteredErase()
  }

  private func stopEraserApplyLink() {
    eraserApplyLink?.invalidate()
    eraserApplyLink = nil
  }

  private func finishFilteredErase() {
    applyFilteredErase()
    stopEraserApplyLink()
    defer { strokeEraser = nil; lastErasePoint = nil }
    guard let before = eraserBefore else { return }
    eraserBefore = nil
    if strokeEraser?.changed == true {
      registerSnapshotUndo(from: before, to: snapshot())
      onDrawingChanged?()
      onContentExtentChanged?()
    }
  }

  /// Puts back what a touch-down erased when the touch turned out to be the
  /// start of a two-finger pinch / pan: no change, no undo step.
  private func abortOverlayTouchDownErase() {
    guard let before = eraserBefore else { return }
    stopEraserApplyLink()
    if strokeEraser?.changed == true {
      suppressDrawingChange = true
      canvasView.drawing = before.drawing
      suppressDrawingChange = false
    }
    eraserBefore = nil
    strokeEraser = nil
    lastErasePoint = nil
    eraserPendingApply = false
    hideEraserCursor()
    finishGestureInteraction()
  }

  private func finishOverlayTouchDownErase() {
    guard eraserBefore != nil else { return }
    logErase(kind: "overlay", changed: strokeEraser?.changed == true)
    finishFilteredErase()
    hideEraserCursor()
    isInkingInProgress = false
    finishGestureInteraction()
    onEraserStrokeEnded?()
  }

  @objc private func handleEraserPan(_ gesture: UIPanGestureRecognizer) {
    let point = gesture.location(in: self)
    switch gesture.state {
    case .began:
      isInkingInProgress = true
      showEraserCursor(at: point)
      if eraserBefore == nil { beginFilteredErase(at: point) }
      continueFilteredErase(to: point)
    case .changed:
      showEraserCursor(at: point)
      continueFilteredErase(to: point)
    case .ended, .cancelled, .failed:
      // Commit the single touch-down snapshot on every termination path.
      finishOverlayTouchDownErase()
    default: break
    }
  }

  // MARK: - Undo snapshots

  /// The live drawing (a value copy; page coordinates, nothing to convert).
  private func snapshot() -> DrawingSnapshot {
    DrawingSnapshot(drawing: canvasView.drawing, anchor: canvasAnchor)
  }

  /// One undo entry from two snapshots.
  private func registerSnapshotUndo(from before: DrawingSnapshot, to after: DrawingSnapshot) {
    drawingInitialized = true
    recordUndo { target in
      let beforeBase = before.base, afterBase = after.base
      target.applyHistoryDrawing(beforeBase)
      target.clearLassoSelection()
      target.onDrawingChanged?()
      target.registerBaseDrawingUndo(from: afterBase, to: beforeBase)
    }
  }

  /// `before` / `after` are canvas (content) drawings under the current anchor.
  private func registerDrawingUndo(from before: PKDrawing, to after: PKDrawing) {
    registerSnapshotUndo(from: DrawingSnapshot(drawing: before, anchor: canvasAnchor),
                         to: DrawingSnapshot(drawing: after, anchor: canvasAnchor))
  }

  private func registerBaseDrawingUndo(from before: PKDrawing, to after: PKDrawing) {
    drawingInitialized = true
    recordUndo { target in
      target.applyHistoryDrawing(before)
      target.clearLassoSelection()
      target.onDrawingChanged?()
      target.registerBaseDrawingUndo(from: after, to: before)
    }
  }

  // MARK: - Lasso selection gesture

  @objc private func handleLassoPan(_ gesture: UIPanGestureRecognizer) {
    let point = gesture.location(in: lassoOverlay)
    switch gesture.state {
    case .began:
      isInkingInProgress = true
      commitAndClearSelection()
      lassoStartPoint = point
      lassoPoints = [point]
      updateLassoPath()
    case .changed:
      if currentTool == "lassoRect" {
        // Rectangular mode: the selection polygon is always the axis-aligned
        // rect between the gesture's start point and the current point —
        // downstream (path drawing, stroke hit-test) is polygon-agnostic.
        lassoPoints = rectCorners(from: lassoStartPoint, to: point)
      } else {
        lassoPoints.append(point)
      }
      updateLassoPath()
    case .ended:
      finishLassoLoop()
      finishGestureInteraction()
    default: // .cancelled, .failed
      lassoPoints = []
      updateLassoPath()
      finishGestureInteraction()
    }
  }

  private func rectCorners(from start: CGPoint, to end: CGPoint) -> [CGPoint] {
    let rect = CGRect(
      x: min(start.x, end.x), y: min(start.y, end.y),
      width: abs(end.x - start.x), height: abs(end.y - start.y)
    )
    return [
      CGPoint(x: rect.minX, y: rect.minY),
      CGPoint(x: rect.maxX, y: rect.minY),
      CGPoint(x: rect.maxX, y: rect.maxY),
      CGPoint(x: rect.minX, y: rect.maxY),
    ]
  }

  private func updateLassoPath() {
    renderLassoOutline(lassoPoints)
  }

  /// Draws a closed polygon through `points` into `lassoShapeLayer`. Used both
  /// for the in-progress lasso (`lassoPoints`) and the persistent selection
  /// outline (`selectionPolygon`), so the selection always shows the exact
  /// freeform shape the user drew rather than a bounding rectangle.
  private func renderLassoOutline(_ points: [CGPoint]) {
    guard points.count > 1 else {
      lassoShapeLayer.path = nil
      return
    }
    let path = UIBezierPath()
    path.move(to: points[0])
    for point in points.dropFirst() { path.addLine(to: point) }
    path.close()
    lassoShapeLayer.path = path.cgPath
  }

  /// Closes the just-drawn loop, selects every stroke any of whose points fall
  /// inside it (the polygon is in this view's coordinates, the strokes in the
  /// canvas's: each point crosses over, `pageFromContent`), and KEEPS the freeform
  /// outline on screen as the selection (the invisible `selectionBoxView` is
  /// just the hit frame).
  private func finishLassoLoop() {
    guard lassoPoints.count > 2 else {
      lassoPoints = []
      updateLassoPath()
      return
    }
    let closedPoints = lassoPoints
    let path = UIBezierPath()
    path.move(to: closedPoints[0])
    for point in closedPoints.dropFirst() { path.addLine(to: point) }
    path.close()

    // The lassoed area itself — used as the selection/screenshot region even
    // when the loop encloses no strokes, so an arbitrary blank area can be
    // captured (not just handwriting).
    lassoRegion = path.bounds

    let strokes = canvasView.drawing.strokes
    let toPage = pageFromContent
    var indices: Set<Int> = []
    for (index, stroke) in strokes.enumerated() {
      // Apply `stroke.transform` to each path point — path locations are in the
      // stroke's local space and don't include the transform a move / resize /
      // duplicate / paste carries (`StrokeEraser.displayPoints` does the same) —
      // then cross into this view's coordinates.
      let transform = stroke.transform.concatenating(toPage)
      if stroke.path.contains(where: { path.contains($0.location.applying(transform)) }) {
        indices.insert(index)
      }
    }
    selectedStrokeIndices = indices
    // Keep the selection for a real stroke selection OR a bare region big enough
    // to screenshot; drop a degenerate tiny loop that grabbed nothing.
    guard !indices.isEmpty || lassoRegion.width > 4 || lassoRegion.height > 4 else {
      lassoPoints = []
      updateLassoPath()
      return
    }
    // Persist the freeform outline (NOT a rectangle) as the visible selection.
    selectionPolygon = closedPoints
    lassoPoints = []
    renderLassoOutline(selectionPolygon)
    showSelectionBox()
    // GoodNotes-style: the floating menu pops up the instant the loop closes,
    // above the selection — no extra tap required (a tap re-presents it).
    presentSelectionEditMenu()
  }

  /// Runs `body` (a detached `PKDrawing`/`canvasView.drawing` rasterization) with
  /// the light interface style forced current, so PencilKit doesn't apply its
  /// light/dark ink adaptation (which turns black ink near-white in Dark Mode).
  /// The live canvas dodges this via `overrideUserInterfaceStyle = .light`, but a
  /// standalone `PKDrawing.image(...)` reads the ambient trait collection instead.
  private static func lightRendered(_ body: () -> UIImage) -> UIImage {
    var image: UIImage!
    UITraitCollection(userInterfaceStyle: .light).performAsCurrent { image = body() }
    return image
  }

  /// Safely tears down the current lasso selection on a deselect (tap outside,
  /// tool switch, or the start of a fresh loop): if a move/resize drag left the
  /// selected strokes swapped out of `canvasView.drawing` (the transient hide in
  /// `beginSelectionDrag`/`handleSelectionResizePan`), restore the original
  /// drawing FIRST so a stray tap can never strand those strokes off-canvas, then
  /// clear the selection chrome. UIKit always delivers a pan's `.ended`/`.cancelled`
  /// (which restore on their own), so this is belt-and-suspenders — but it also
  /// makes finger-tap deselect (`handlePageTap`) and pencil re-lasso consistent.
  private func commitAndClearSelection() {
    if let before = selectionDragBeforeDrawing {
      canvasView.drawing = before
      selectionDragBeforeDrawing = nil
      selectionPreviewImageView.isHidden = true
    }
    if let before = resizeBeforeDrawing {
      canvasView.drawing = before
      resizeBeforeDrawing = nil
    }
    clearLassoSelection()
  }

  /// Clears any active selection (e.g. when switching tools) without altering
  /// the drawing itself.
  private func clearLassoSelection() {
    selectedStrokeIndices = []
    lassoRegion = .zero
    selectionBoxView.isHidden = true
    resizeModeActive = false
    selectionResizeHandle.isHidden = true
    selectionPolygon = []
    lassoShapeLayer.path = nil
  }

  /// The rect the selection box occupies and the screenshot captures: the EXACT
  /// area the user lassoed (the drawn polygon's bounds), so the capture is the
  /// screen space they drew rather than snapping to wherever the ink happens to
  /// be. Falls back to the stroke bounding box only after a move clears
  /// `lassoRegion` (so the box then tracks the relocated strokes).
  private func currentSelectionRect() -> CGRect? {
    if !lassoRegion.isEmpty { return lassoRegion }
    return selectionBoundingBox()
  }

  /// The selected strokes' bounds in this view's coordinates.
  private func selectionBoundingBox() -> CGRect? {
    selectionContentBounds().map { pageRect(fromContent: $0) }
  }

  /// The selected strokes' bounds in the canvas's own (content) coordinates.
  private func selectionContentBounds() -> CGRect? {
    guard !selectedStrokeIndices.isEmpty else { return nil }
    let strokes = canvasView.drawing.strokes
    var box: CGRect?
    for index in selectedStrokeIndices where strokes.indices.contains(index) {
      box = box?.union(strokes[index].renderBounds) ?? strokes[index].renderBounds
    }
    return box
  }

  private let selectionBoxPadding: CGFloat = 6

  private func showSelectionBox() {
    guard let box = currentSelectionRect() else {
      selectionBoxView.isHidden = true
      return
    }
    selectionBoxView.frame = box.insetBy(dx: -selectionBoxPadding, dy: -selectionBoxPadding)
    // The drag preview image is positioned in `beginSelectionDrag` (it's only
    // visible mid-drag), where the true stroke bounds are known — not here,
    // since `box` may be the looser lassoed region, not the stroke bounds.
    selectionBoxView.isHidden = false
    selectionResizeHandle.isHidden = !resizeModeActive
    if resizeModeActive { repositionResizeHandle() }
  }

  private func repositionResizeHandle() {
    selectionResizeHandle.center = CGPoint(
      x: selectionBoxView.bounds.maxX, y: selectionBoxView.bounds.maxY
    )
  }

  @objc private func handleSelectionBoxPan(_ gesture: UIPanGestureRecognizer) {
    // A region-only selection (no strokes) has nothing to move — leave the box
    // fixed so it can still be tapped for a screenshot.
    // A selection drag is an interaction in progress like a stroke: it swaps the
    // canvas's drawing for the length of the gesture, so the ground view must not
    // move the window under it and a re-anchor must wait (`isInkingInProgress`).
    // The flag is cleared on every end, even when the selection was dropped meanwhile.
    defer { if gesture.state == .ended || gesture.state == .cancelled || gesture.state == .failed { isInkingInProgress = false } }
    guard !selectedStrokeIndices.isEmpty else { return }
    switch gesture.state {
    case .began:
      isInkingInProgress = true
      beginSelectionDrag()
    case .changed:
      let translation = gesture.translation(in: self)
      selectionBoxView.center = CGPoint(
        x: selectionDragStartCenter.x + translation.x, y: selectionDragStartCenter.y + translation.y
      )
      renderLassoOutline(selectionPolygon.map {
        CGPoint(x: $0.x + translation.x, y: $0.y + translation.y)
      })
    case .ended:
      let translation = gesture.translation(in: self)
      endSelectionDrag(translation: translation)
    default: // .cancelled, .failed
      endSelectionDrag(translation: .zero)
    }
  }

  /// Hides the selected strokes from the live `canvasView.drawing` (without
  /// registering an undo step — this is a transient visual swap) and shows a
  /// rasterized copy of just those strokes in `selectionPreviewImageView`
  /// instead, so dragging the box visibly drags the ink instead of leaving it
  /// in place until the gesture ends.
  private func beginSelectionDrag() {
    selectionDragStartCenter = selectionBoxView.center
    selectionDragBeforeDrawing = canvasView.drawing
    guard let box = selectionBoundingBox(), let contentBox = selectionContentBounds() else { return }

    let strokes = canvasView.drawing.strokes
    let selected = strokes.enumerated().filter { selectedStrokeIndices.contains($0.offset) }.map(\.element)
    let remaining = strokes.enumerated().filter { !selectedStrokeIndices.contains($0.offset) }.map(\.element)

    // Force light traits when rasterizing: a standalone `PKDrawing.image(...)`
    // renders under the CURRENT trait collection and, in Dark Mode, applies
    // PencilKit's light/dark ink adaptation (black → near-white) — the exact
    // gotcha `canvasView.overrideUserInterfaceStyle = .light` avoids for the
    // live canvas but which a detached render does NOT inherit. Without this the
    // dragged strokes flip to white while moving.
    // The strokes are in page coordinates, the box in this view's: render the
    // page rect at screen scale × the zoom so the raster fills `box` 1:1.
    selectionPreviewImageView.image = Self.lightRendered {
      PKDrawing(strokes: selected).image(from: contentBox, scale: UIScreen.main.scale * max(displayScale, 0.0001))
    }
    // Place the rasterized strokes at their true position inside the selection
    // box (which may be the looser lassoed region), so the ink doesn't stretch
    // to fill the box or jump when the drag starts.
    selectionPreviewImageView.frame = selectionBoxView.convert(box, from: self)
    selectionPreviewImageView.isHidden = false
    canvasView.drawing = PKDrawing(strokes: remaining)
  }

  /// Restores the original (pre-drag) drawing, then — for a real drag, not a
  /// cancelled one — rewrites each selected stroke's `transform` with the
  /// translation appended, so the move becomes a single undo-able step rather
  /// than the transient mid-gesture drawing swap from `beginSelectionDrag`.
  private func endSelectionDrag(translation: CGPoint) {
    guard let before = selectionDragBeforeDrawing else { return }
    canvasView.drawing = before
    selectionDragBeforeDrawing = nil
    selectionPreviewImageView.isHidden = true

    guard translation != .zero else {
      renderLassoOutline(selectionPolygon)
      showSelectionBox()
      return
    }
    // The drag is on screen; the strokes move by the same amount on the page.
    let delta = contentTransform(forPage: CGAffineTransform(translationX: translation.x, y: translation.y))
    var strokes = before.strokes
    for index in selectedStrokeIndices where strokes.indices.contains(index) {
      var stroke = strokes[index]
      stroke.transform = stroke.transform.concatenating(delta)
      strokes[index] = stroke
    }
    let after = PKDrawing(strokes: strokes)
    canvasView.drawing = after
    registerDrawingUndo(from: before, to: after)
    // The strokes AND the freeform outline both move by the same delta, so the
    // outline keeps hugging the relocated strokes. `lassoRegion` is cleared so
    // the (invisible) hit box now tracks the stroke bbox.
    selectionPolygon = selectionPolygon.map {
      CGPoint(x: $0.x + translation.x, y: $0.y + translation.y)
    }
    lassoRegion = .zero
    renderLassoOutline(selectionPolygon)
    showSelectionBox()
  }

  @objc private func handleSelectionBoxTap() {
    presentSelectionEditMenu()
  }

  /// Pops the horizontal floating menu above the selection box's top-center.
  private func presentSelectionEditMenu() {
    guard !selectedStrokeIndices.isEmpty || !lassoRegion.isEmpty else { return }
    editMenuMode = .selection
    let source = CGPoint(x: selectionBoxView.frame.midX, y: selectionBoxView.frame.minY)
    let config = UIEditMenuConfiguration(identifier: nil, sourcePoint: source)
    editMenuInteraction.presentEditMenu(with: config)
  }

  // MARK: - UIEditMenuInteractionDelegate

  func editMenuInteraction(
    _ interaction: UIEditMenuInteraction,
    menuFor configuration: UIEditMenuConfiguration,
    suggestedActions: [UIMenuElement]
  ) -> UIMenu? {
    switch editMenuMode {
    case .paste: return pasteMenu()
    case .selection: return selectionMenu()
    }
  }

  /// Cut/Copy/Delete/Duplicate/Resize/Color operate on captured strokes — only
  /// offered when the lasso actually enclosed some. A bare region still offers
  /// Take Screenshot + Deselect.
  private func selectionMenu() -> UIMenu {
    let hasStrokes = !selectedStrokeIndices.isEmpty
    var items: [UIMenuElement] = []
    if hasStrokes {
      items.append(UIAction(title: "Cut") { [weak self] _ in
        self?.copySelection(); self?.deleteSelection()
      })
      items.append(UIAction(title: "Copy") { [weak self] _ in self?.copySelection() })
      items.append(UIAction(title: "Delete", attributes: .destructive) { [weak self] _ in
        self?.deleteSelection()
      })
      items.append(UIAction(title: "Duplicate") { [weak self] _ in self?.duplicateSelection() })
      items.append(UIAction(title: "Resize") { [weak self] _ in self?.enterResizeMode() })
      items.append(colorSubmenu())
    }
    items.append(UIAction(title: "Take Screenshot") { [weak self] _ in self?.screenshotSelection() })
    items.append(UIAction(title: "Deselect") { [weak self] _ in self?.clearLassoSelection() })
    // A single flat, inline menu → the horizontal bar (with an automatic "›"
    // overflow when it can't fit every item).
    return UIMenu(options: .displayInline, children: items)
  }

  private func pasteMenu() -> UIMenu {
    guard pasteboardHasContent() else {
      return UIMenu(options: .displayInline, children: [])
    }
    return UIMenu(options: .displayInline, children: [
      UIAction(title: "Paste") { [weak self] _ in self?.pasteFromClipboard() }
    ])
  }

  private func colorSubmenu() -> UIMenu {
    let swatches: [(String, UIColor)] = [
      ("Black", .black), ("Red", .systemRed), ("Blue", .systemBlue),
      ("Green", .systemGreen), ("Orange", .systemOrange), ("Purple", .systemPurple),
    ]
    let actions = swatches.map { name, color in
      UIAction(title: name) { [weak self] _ in self?.recolorSelection(color) }
    }
    return UIMenu(title: "Color", children: actions)
  }

  // MARK: - Selection edit actions

  /// Clones every selected stroke offset by (+20,+20) and moves the selection
  /// onto the copies, as one undo-able step.
  private func duplicateSelection() {
    guard !selectedStrokeIndices.isEmpty else { return }
    let before = canvasView.drawing
    var strokes = before.strokes
    // 20 screen points at the current zoom, as page points.
    let offset = contentTransform(forPage: CGAffineTransform(translationX: 20, y: 20))
    var newIndices: Set<Int> = []
    for index in selectedStrokeIndices where strokes.indices.contains(index) {
      var copy = strokes[index]
      copy.transform = copy.transform.concatenating(offset)
      strokes.append(copy)
      newIndices.insert(strokes.count - 1)
    }
    guard !newIndices.isEmpty else { return }
    let after = PKDrawing(strokes: strokes)
    canvasView.drawing = after
    registerDrawingUndo(from: before, to: after)
    selectedStrokeIndices = newIndices
    lassoRegion = .zero // box now hugs the copies, not the original lassoed area
    showSelectionBox()
  }

  /// Recolors every selected stroke's ink (keeping its ink type/width), as one
  /// undo-able step. `PKStroke.ink` is settable, so this rebuilds each stroke's
  /// `PKInk` with the new color.
  private func recolorSelection(_ color: UIColor) {
    guard !selectedStrokeIndices.isEmpty else { return }
    let before = canvasView.drawing
    var strokes = before.strokes
    for index in selectedStrokeIndices where strokes.indices.contains(index) {
      var stroke = strokes[index]
      stroke.ink = PKInk(stroke.ink.inkType, color: color)
      strokes[index] = stroke
    }
    let after = PKDrawing(strokes: strokes)
    canvasView.drawing = after
    registerDrawingUndo(from: before, to: after)
    showSelectionBox()
  }

  /// Reveals the bottom-right scale grip; the actual scaling happens in
  /// `handleSelectionResizePan`.
  private func enterResizeMode() {
    guard !selectedStrokeIndices.isEmpty else { return }
    resizeModeActive = true
    showSelectionBox()
  }

  /// Uniformly scales the selected strokes about the selection box's top-left
  /// origin while the grip is dragged. Works on a copy of the pre-drag drawing
  /// each frame (selection sets are small), committing a single undo step on end.
  @objc private func handleSelectionResizePan(_ gesture: UIPanGestureRecognizer) {
    // Like the drag: an interaction in progress (see `handleSelectionBoxPan`).
    defer { if gesture.state == .ended || gesture.state == .cancelled || gesture.state == .failed { isInkingInProgress = false } }
    switch gesture.state {
    case .began:
      isInkingInProgress = true
      resizeBeforeDrawing = canvasView.drawing
      resizeStartBox = selectionBoxView.frame
      resizeStartPolygon = selectionPolygon
    case .changed:
      guard let before = resizeBeforeDrawing, resizeStartBox.width > 1 else { return }
      let scale = resizeTransform(for: gesture)
      canvasView.drawing = drawingByTransforming(before, indices: selectedStrokeIndices, by: contentTransform(forPage: scale))
      renderLassoOutline(resizeStartPolygon.map { $0.applying(scale) })
      let factor = resizeFactor(for: gesture)
      selectionBoxView.frame = CGRect(
        origin: resizeStartBox.origin,
        size: CGSize(width: resizeStartBox.width * factor, height: resizeStartBox.height * factor)
      )
      repositionResizeHandle()
    case .ended:
      guard let before = resizeBeforeDrawing else { return }
      selectionPolygon = resizeStartPolygon.map { $0.applying(resizeTransform(for: gesture)) }
      registerDrawingUndo(from: before, to: canvasView.drawing)
      resizeBeforeDrawing = nil
      lassoRegion = .zero // box now tracks the scaled strokes' bounds
      renderLassoOutline(selectionPolygon)
      showSelectionBox()
    default: // .cancelled, .failed
      if let before = resizeBeforeDrawing { canvasView.drawing = before }
      resizeBeforeDrawing = nil
      renderLassoOutline(selectionPolygon)
      showSelectionBox()
    }
  }

  private func resizeFactor(for gesture: UIPanGestureRecognizer) -> CGFloat {
    guard resizeStartBox.width > 1 else { return 1 }
    let translation = gesture.translation(in: self)
    return max((resizeStartBox.width + translation.x) / resizeStartBox.width, 0.1)
  }

  /// Uniform scale about the selection box's top-left origin (this view's
  /// coordinates) — the same anchor for the strokes and the freeform outline, so
  /// they stay registered; the strokes get it through `contentTransform(forPage:)`.
  private func resizeTransform(for gesture: UIPanGestureRecognizer) -> CGAffineTransform {
    let factor = resizeFactor(for: gesture)
    let anchor = resizeStartBox.origin
    return CGAffineTransform(translationX: anchor.x, y: anchor.y)
      .scaledBy(x: factor, y: factor)
      .translatedBy(x: -anchor.x, y: -anchor.y)
  }

  private func drawingByTransforming(
    _ drawing: PKDrawing, indices: Set<Int>, by transform: CGAffineTransform
  ) -> PKDrawing {
    var strokes = drawing.strokes
    for index in indices where strokes.indices.contains(index) {
      var stroke = strokes[index]
      stroke.transform = stroke.transform.concatenating(transform)
      strokes[index] = stroke
    }
    return PKDrawing(strokes: strokes)
  }

  /// Copies the selected strokes to the pasteboard as BOTH a PencilKit drawing
  /// (UTI `com.apple.pencilkit.drawing` — pastes back here as editable strokes)
  /// and a rasterized PNG (`public.png` — pastes into other apps, or as an image
  /// layer here). One pasteboard item, two representations: a Paste right after
  /// Copy prefers the strokes; an external image-only paste becomes a layer.
  private func copySelection() {
    guard let contentBox = selectionContentBounds() else { return }
    let strokes = canvasView.drawing.strokes
    let selected = strokes.enumerated()
      .filter { selectedStrokeIndices.contains($0.offset) }
      .map(\.element)
    let selectedDrawing = PKDrawing(strokes: selected)
    // Light traits so copied ink keeps its real color in Dark Mode (see
    // `beginSelectionDrag` for the standalone-render adaptation gotcha). The
    // raster is at screen resolution for the current zoom.
    let image = Self.lightRendered {
      selectedDrawing.image(from: contentBox, scale: UIScreen.main.scale * max(displayScale, 0.0001))
    }
    guard let pngData = image.pngData() else { return }
    // The clipboard drawing is in BASE coordinates (what a save would write), so a
    // paste does not depend on the anchor of the page it came from.
    let drawingData = DrawingSnapshot(drawing: selectedDrawing, anchor: canvasAnchor).base.dataRepresentation()
    UIPasteboard.general.setItems(
      [["com.apple.pencilkit.drawing": drawingData, "public.png": pngData]],
      options: [:]
    )
  }

  // MARK: - Paste (finger long-press)

  /// Single-finger long-press anywhere on the page → Paste menu. Finger-only
  /// (pencil long-press would draw); the page tap (image select/deselect)
  /// requires this long-press to fail, so a quick tap still selects an image
  /// while a held press brings up Paste instead.
  private func setupPasteGesture() {
    let lp = UILongPressGestureRecognizer(target: self, action: #selector(handlePasteLongPress(_:)))
    lp.allowedTouchTypes = [UITouch.TouchType.direct.rawValue as NSNumber]
    // Recognises alongside the document pan / pinch — never blocks them.
    lp.delegate = HeldPressYieldsToDocument.shared
    addGestureRecognizer(lp)
    pasteLongPress = lp
    pageTapGesture?.require(toFail: lp)
  }
  private(set) var pasteLongPress: UILongPressGestureRecognizer?
  private var pastePressOrigin: CGPoint?

  @objc private func handlePasteLongPress(_ gesture: UILongPressGestureRecognizer) {
    // The held finger turned into a pan (the press recognises alongside the
    // document's pan, `HeldPressYieldsToDocument`): the paste menu goes away.
    if gesture.state == .changed, let origin = pastePressOrigin {
      let p = gesture.location(in: window)
      if hypot(p.x - origin.x, p.y - origin.y) > 10 {
        pastePressOrigin = nil
        if editMenuMode == .paste { editMenuInteraction.dismissMenu() }
      }
      return
    }
    if gesture.state != .began { pastePressOrigin = nil }
    // A palm resting beside a stroke in progress is not a request to paste.
    guard gesture.state == .began, !isInkingInProgress, pasteboardHasContent() else { return }
    pastePressOrigin = gesture.location(in: window)
    let point = gesture.location(in: self)
    lastPastePoint = point
    editMenuMode = .paste
    editMenuInteraction.presentEditMenu(with: UIEditMenuConfiguration(identifier: nil, sourcePoint: point))
  }

  /// `contains(pasteboardTypes:)` does NOT trigger the iOS paste permission
  /// prompt (direct `.image`/`.data` access does), so gate the menu on this.
  private func pasteboardHasContent() -> Bool {
    let pb = UIPasteboard.general
    let imageTypes = ["public.png", "public.jpeg", "com.apple.uikit.image"]
    return pb.contains(pasteboardTypes: ["com.apple.pencilkit.drawing"])
      || pb.contains(pasteboardTypes: imageTypes)
  }

  private func pasteFromClipboard() {
    let pb = UIPasteboard.general
    let point = lastPastePoint
    if let data = pb.data(forPasteboardType: "com.apple.pencilkit.drawing"),
       let drawing = try? PKDrawing(data: data) {
      pasteDrawing(drawing, at: point)
      return
    }
    if let image = pb.image {
      pasteImage(image, at: point)
    }
  }

  /// Appends the pasted drawing's strokes, translated so the bbox top-left
  /// lands at the tap point — GoodNotes-style "paste at cursor". One undo step.
  /// The pasted strokes are in page coordinates (like the live canvas), so they
  /// keep their size on the page whatever the zoom they were copied at; `point`
  /// is in this view's coordinates.
  private func pasteDrawing(_ drawing: PKDrawing, at point: CGPoint) {
    let before = canvasView.drawing
    // The clipboard drawing is in base coordinates; its top-left goes to the tap
    // point, in this canvas's content coordinates.
    let box = drawing.bounds
    let target = contentPoint(fromPage: point)
    let delta = CGAffineTransform(translationX: target.x - box.minX, y: target.y - box.minY)
    let pasted = drawing.transformed(using: delta)
    let after = PKDrawing(strokes: before.strokes + pasted.strokes)
    canvasView.drawing = after
    registerDrawingUndo(from: before, to: after)
  }

  /// Writes the clipboard image to a temp PNG and asks the web side to add it as an image
  /// layer centered at the tap point (reuses the existing addPageImage path).
  private func pasteImage(_ image: UIImage, at point: CGPoint) {
    guard bounds.width > 0, bounds.height > 0, let pngData = image.pngData() else { return }
    let fileUrl = URL(fileURLWithPath: NSTemporaryDirectory())
      .appendingPathComponent("hnote_paste_\(UUID().uuidString).png")
    do {
      try pngData.write(to: fileUrl, options: .atomic)
    } catch {
      return
    }
    let aspectRatio = image.size.height / max(image.size.width, 1)
    let reference = imageReferenceBounds
    let nx = Double((point.x - reference.minX) / reference.width)
    let ny = Double((point.y - reference.minY) / reference.height)
    onPasteImage?(fileUrl.absoluteString, Double(aspectRatio), nx, ny)
  }

  /// The live screenshot preview, if one is showing. Held so a second capture
  /// or a Cancel/Copy/Share tap can tear the previous one down.
  private var screenshotPreviewOverlay: UIView?

  /// Rectangular capture of the selection area — the FULL page content inside the
  /// selection's bounding box (white page, background backdrop, image layers, then
  /// ink on top; all selection chrome omitted).
  ///
  /// Composited directly over `captureRect` rather than the old
  /// `drawHierarchy(in: bounds, afterScreenUpdates: true)` over the whole page.
  /// That path was the lag: `afterScreenUpdates: true` forces a synchronous
  /// off-screen re-commit of the ENTIRE view tree, and rendering `bounds` (not
  /// `captureRect`) rasterized the whole page every time — and it also captured
  /// the blue lasso outline. Here each source is drawn straight into the cropped
  /// context (`PKDrawing.image(from:)` is GPU-backed and needs no tree commit;
  /// the image layers use `afterScreenUpdates: false` since they're already on
  /// screen and unchanged), so it's fast and chrome is simply never drawn. The
  /// result is previewed before the user copies or shares it.
  private func screenshotSelection() {
    guard let box = currentSelectionRect() else { return }
    let captureRect = box
      .insetBy(dx: -selectionBoxPadding, dy: -selectionBoxPadding)
      .intersection(bounds)
    guard !captureRect.isEmpty else { return }

    let format = UIGraphicsImageRendererFormat()
    format.scale = UIScreen.main.scale
    format.opaque = true
    let renderer = UIGraphicsImageRenderer(bounds: captureRect, format: format)
    let image = renderer.image { _ in
      UIColor.white.setFill()
      UIRectFill(captureRect)
      // Background backdrop (fills bounds, clipped to the render), then image
      // layers below the canvas in their existing back-to-front z-order.
      if backgroundImageView.image != nil {
        backgroundImageView.drawHierarchy(in: backgroundImageView.frame, afterScreenUpdates: false)
      }
      for view in subviews {
        guard let layer = view as? ImageLayerView else { continue }
        layer.drawHierarchy(in: layer.frame, afterScreenUpdates: false)
      }
      // Ink last, so it sits on top (annotation model). GPU-backed, no tree
      // commit. Light traits so the ink isn't dark-mode-adapted to white (see
      // `beginSelectionDrag`).
      Self.lightRendered {
        canvasView.drawing.image(from: contentRect(fromPage: captureRect), scale: format.scale * max(displayScale, 0.0001))
      }.draw(in: captureRect)
    }

    presentScreenshotPreview(image)
  }

  /// Screenshot preview in screen space, outside the zoomed page. Copy puts the
  /// rendered PNG on the pasteboard; Share sends a temp PNG to the web share
  /// handler. Cancel dismisses while preserving the lasso selection.
  private func presentScreenshotPreview(_ image: UIImage, pasteboard: UIPasteboard = .general) {
    guard let host = window ?? superview else {
      // No host to attach to — fall back to sharing directly rather than losing
      // the capture entirely.
      finalizeScreenshot(image)
      return
    }
    dismissScreenshotPreview()

    let overlay = UIView(frame: host.bounds)
    overlay.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    overlay.backgroundColor = UIColor.black.withAlphaComponent(0.55)

    let card = UIView()
    card.translatesAutoresizingMaskIntoConstraints = false
    card.backgroundColor = .secondarySystemBackground
    card.layer.cornerRadius = 16
    card.layer.masksToBounds = true
    overlay.addSubview(card)

    let imageView = UIImageView(image: image)
    imageView.translatesAutoresizingMaskIntoConstraints = false
    imageView.contentMode = .scaleAspectFit
    imageView.backgroundColor = .white
    imageView.layer.cornerRadius = 8
    imageView.layer.masksToBounds = true
    card.addSubview(imageView)

    let cancelButton = UIButton(
      type: .system,
      primaryAction: UIAction(title: "Cancel") { [weak self] _ in self?.dismissScreenshotPreview() }
    )
    cancelButton.translatesAutoresizingMaskIntoConstraints = false

    var copyConfig = UIButton.Configuration.tinted()
    copyConfig.title = "Copy"
    let copyButton = UIButton(
      configuration: copyConfig,
      primaryAction: UIAction { [weak self] _ in
        guard let png = image.pngData() else { return }
        pasteboard.setItems([["public.png": png]], options: [:])
        self?.dismissScreenshotPreview()
        UIAccessibility.post(notification: .announcement, argument: "Image copied")
      }
    )
    copyButton.accessibilityIdentifier = "hnote-screenshot-copy"
    copyButton.translatesAutoresizingMaskIntoConstraints = false

    var shareConfig = UIButton.Configuration.filled()
    shareConfig.title = "Share"
    let shareButton = UIButton(
      configuration: shareConfig,
      primaryAction: UIAction { [weak self] _ in self?.finalizeScreenshot(image) }
    )
    shareButton.accessibilityIdentifier = "hnote-screenshot-share"
    shareButton.translatesAutoresizingMaskIntoConstraints = false

    card.addSubview(cancelButton)
    card.addSubview(copyButton)
    card.addSubview(shareButton)

    // Fixed 328pt-wide preview; height derived from the capture's aspect ratio
    // and clamped so a tall/thin selection can't make the card enormous. Doing
    // the math here keeps the Auto Layout constraints non-conflicting.
    let displayWidth: CGFloat = 328
    let ratio = image.size.height / max(image.size.width, 1)
    let displayHeight = min(max(displayWidth * ratio, 60), 380)

    NSLayoutConstraint.activate([
      card.centerXAnchor.constraint(equalTo: overlay.centerXAnchor),
      card.centerYAnchor.constraint(equalTo: overlay.centerYAnchor),
      card.widthAnchor.constraint(equalToConstant: displayWidth + 32),

      imageView.topAnchor.constraint(equalTo: card.topAnchor, constant: 16),
      imageView.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 16),
      imageView.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -16),
      imageView.heightAnchor.constraint(equalToConstant: displayHeight),

      cancelButton.leadingAnchor.constraint(equalTo: card.leadingAnchor, constant: 16),
      cancelButton.topAnchor.constraint(equalTo: imageView.bottomAnchor, constant: 16),
      cancelButton.bottomAnchor.constraint(equalTo: card.bottomAnchor, constant: -16),

      copyButton.leadingAnchor.constraint(greaterThanOrEqualTo: cancelButton.trailingAnchor, constant: 12),
      copyButton.trailingAnchor.constraint(equalTo: shareButton.leadingAnchor, constant: -12),
      copyButton.centerYAnchor.constraint(equalTo: cancelButton.centerYAnchor),
      copyButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
      shareButton.trailingAnchor.constraint(equalTo: card.trailingAnchor, constant: -16),
      shareButton.centerYAnchor.constraint(equalTo: cancelButton.centerYAnchor),
      shareButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
      cancelButton.heightAnchor.constraint(greaterThanOrEqualToConstant: 44),
    ])

    host.addSubview(overlay)
    screenshotPreviewOverlay = overlay
  }

  private func dismissScreenshotPreview() {
    screenshotPreviewOverlay?.removeFromSuperview()
    screenshotPreviewOverlay = nil
  }

  /// Commits the previewed screenshot: temp PNG → `onSelectionScreenshot` (the web side
  /// presents the OS share sheet).
  private func finalizeScreenshot(_ image: UIImage) {
    dismissScreenshotPreview()
    guard let png = image.pngData() else { return }
    let fileUrl = URL(fileURLWithPath: NSTemporaryDirectory())
      .appendingPathComponent("hnote_selection_\(UUID().uuidString).png")
    do {
      try png.write(to: fileUrl, options: .atomic)
      onSelectionScreenshot?(fileUrl.absoluteString)
    } catch {
      // Non-fatal: sharing simply won't start.
    }
  }

  private func deleteSelection() {
    let before = canvasView.drawing
    let remaining = before.strokes.enumerated()
      .filter { !selectedStrokeIndices.contains($0.offset) }
      .map(\.element)
    let after = PKDrawing(strokes: remaining)
    canvasView.drawing = after
    registerDrawingUndo(from: before, to: after)
    clearLassoSelection()
  }

  // MARK: - PKCanvasViewDelegate

  public func canvasViewDidBeginUsingTool(_ canvasView: PKCanvasView) {
    drawingInitialized = true
    isInkingInProgress = true
    hideEraserCursor()
    // A value copy (copy-on-write): no transform, no serialisation here.
    penBefore = snapshot()
    drawingChangedDuringTool = false
    undoAwaitingChange = nil
  }

  /// Pen-up (also PencilKit's eraser lifting). Main-thread work here is O(1)
  /// in the page's stroke count unless scribble-to-erase is on: the undo entry
  /// keeps the two display snapshots and converts them only on undo. Before,
  /// this serialised the whole page twice to see whether anything changed.
  public func canvasViewDidEndUsingTool(_ canvasView: PKCanvasView) {
    liftToolWidth = (canvasView.tool as? PKInkingTool)?.width ?? (canvasView.tool as? PKEraserTool)?.width
    isInkingInProgress = false
    defer {
      // The ground view may have deferred a window slide while the Pencil was
      // down (see `TwozeroHnoteGroundView.recenterInfiniteWindowIfNeeded`).
      onContentExtentChanged?()
    }
    guard let before = penBefore else { return }
    penBefore = nil
    if drawingChangedDuringTool {
      commitToolChange(from: before)
    } else {
      // PencilKit may report the drawing change after the tool lifts.
      undoAwaitingChange = before
    }
    if currentTool == "eraser" {
      logErase(kind: "pencilkit", changed: drawingChangedDuringTool)
      onEraserStrokeEnded?()
    }
  }

  /// One finished PencilKit tool use changed the drawing: run scribble-to-erase
  /// on a new pen stroke, record the undo, schedule the save.
  private func commitToolChange(from before: DrawingSnapshot) {
    if scribbleToErase, currentTool == "pen", eraseScribbleIfAny() {
      // The scribble and what it covered are gone; undo brings both back.
    } else if currentTool == "pen", StrokeLog.enabled, let recorded = canvasView.drawing.strokes.last {
      logPenStroke(recorded)
    }
    registerSnapshotUndo(from: before, to: snapshot())
    onDrawingChanged?()
  }

  /// The newest stroke, if it is a scribble over ink (`ScribbleDetector`),
  /// is removed together with the strokes it covers. True when it erased.
  private func eraseScribbleIfAny() -> Bool {
    var strokes = canvasView.drawing.strokes
    guard let scribble = strokes.last else { return false }
    // The detector works on screen points at rest (its thresholds are fingertip
    // sizes), so every point crosses from the canvas's coordinates to this view's.
    func screenPoints(_ stroke: PKStroke) -> [CGPoint] {
      StrokeEraser.displayPoints(stroke).map { pagePoint(fromContent: $0.0) }
    }
    let points = screenPoints(scribble)
    let duration = scribble.path.last?.timeOffset ?? 0
    let box = ScribbleDetector.bounds(points).insetBy(dx: -ScribbleDetector.boxSlack, dy: -ScribbleDetector.boxSlack)
    // Only strokes near the scribble are converted to point lists.
    let candidates = strokes.indices.dropLast().filter { pageRect(fromContent: strokes[$0].renderBounds).intersects(box) }
    let hits = ScribbleDetector.targets(scribble: points, duration: duration,
                                        strokes: candidates.map { screenPoints(strokes[$0]) })
    guard !hits.isEmpty else { return false }
    let doomed = Set(hits.map { candidates[$0] }).union([strokes.count - 1])
    strokes = strokes.enumerated().filter { !doomed.contains($0.offset) }.map(\.element)
    suppressDrawingChange = true
    canvasView.drawing = PKDrawing(strokes: strokes)
    suppressDrawingChange = false
    scribbleEraseCount += 1
    HnoteGestureLog.log("scribble erased \(doomed.count - 1) strokes")
    return true
  }

  // MARK: - Debug stroke log (`StrokeLog`, Debug builds only)

  private var inputReadout: String {
    switch canvasView.lastTouchType {
    case .pencil: return "pencil"
    case .direct: return "finger"
    case .none: return "unknown"
    default: return "other"
    }
  }

  /// One committed pen stroke: what was asked of PencilKit and what it recorded.
  /// `sizePage` is the recorded size in page points; `sizeCanvas` what it is on
  /// screen at rest (× `displayScale`), as both columns always meant.
  private func logPenStroke(_ stroke: PKStroke) {
    let m = StrokeLog.measure(stroke)
    let scale = max(displayScale, 0.0001)
    StrokeLog.write([
      ("event", "pen"), ("page", String(pageId.prefix(8))), ("input", inputReadout),
      ("displayScale", StrokeLog.f(displayScale)), ("liveZoom", StrokeLog.f(pageZoomScale)),
      ("nominal", StrokeLog.f(pen.width)), ("ink", stroke.ink.inkType.rawValue.replacingOccurrences(of: "com.apple.ink.", with: "")),
      ("toolSet", StrokeLog.f(penToolWidthSet)), ("toolAtLift", liftToolWidth.map(StrokeLog.f) ?? "-"),
      ("targetPage", StrokeLog.f(pen.nib.pencilKitWidth(nominal: pen.width))),
      ("sizeCanvas", StrokeLog.f3((m.widths.min * scale, m.widths.median * scale, m.widths.max * scale))),
      ("sizePage", StrokeLog.f3(m.widths)),
      ("force", StrokeLog.f3(m.forces)), ("points", "\(stroke.path.count)"),
    ])
  }

  /// One finished erase gesture: the tip as the canvas, the page and the screen see it.
  private func logErase(kind: String, changed: Bool) {
    guard StrokeLog.enabled else { return }
    StrokeLog.write([
      ("event", "erase"), ("kind", kind), ("page", String(pageId.prefix(8))), ("input", inputReadout),
      ("mode", eraserConfig.mode.rawValue), ("size", eraserConfig.size.rawValue),
      ("displayScale", StrokeLog.f(displayScale)), ("liveZoom", StrokeLog.f(pageZoomScale)),
      ("radiusCanvas", StrokeLog.f(eraserViewRadius)), ("radiusPage", StrokeLog.f(eraserPageRadius)),
      ("ringScreen", StrokeLog.f(eraserViewRadius * 2 * pageZoomScale)),
      ("pkWidth", liftToolWidth.map(StrokeLog.f) ?? "-"), ("changed", changed ? "1" : "0"),
    ])
  }

  /// How many scribbles erased something (UI-test readout).
  private(set) var scribbleEraseCount = 0

  public func canvasViewDrawingDidChange(_ canvasView: PKCanvasView) {
    // Ignore our own programmatic drawing replacements (loads, erase applies) —
    // only real user edits should schedule a save.
    guard !suppressDrawingChange else { return }
    userDrawingChangeCount += 1
    if penBefore != nil {
      drawingChangedDuringTool = true
    } else if let before = undoAwaitingChange {
      undoAwaitingChange = nil
      commitToolChange(from: before)
      onContentExtentChanged?()
      return
    }
    onDrawingChanged?()
    onContentExtentChanged?()
  }

  /// A zoom change was applied to the canvas and PencilKit has not yet finished
  /// re-rendering at the new zoom (see `setViewport`).
  private(set) var isRescaleRenderPending = false
  /// PencilKit finished rendering a rescaled drawing (the ground view's cue to
  /// drop the frozen zoom cover: crisp ink is now underneath it).
  var onRescaleRendered: (() -> Void)?

  /// How often PencilKit reported a finished render (test readout).
  private(set) var renderFinishCount = 0

  public func canvasViewDidFinishRendering(_ canvasView: PKCanvasView) {
    renderFinishCount += 1
    if isRescaleRenderPending {
      isRescaleRenderPending = false
      onRescaleRendered?()
    }
    if awaitingFirstRender {
      awaitingFirstRender = false
      reportLoadStateIfChanged()
    }
    if eraserPendingApply { applyFilteredErase() }
  }

  // MARK: - Async functions

  func exportDrawing(promise: Promise) {
    DispatchQueue.main.async { [weak self] in
      guard let self else { promise.reject("ERR_NIL", "View deallocated"); return }
      // Stored coordinates (base), whatever the zoom or the anchor.
      let data = DrawingSnapshot(drawing: self.exportDrawing, anchor: self.canvasAnchor).base.dataRepresentation()
      let base64 = data.base64EncodedString()
      promise.resolve(base64)
    }
  }

  /// Renders the *whole page* — background backdrop, image layers, and drawing
  /// strokes together — not just `canvasView.drawing` in isolation. This is
  /// what backs both the hnote's cover thumbnail and each page's own preview,
  /// so it needs to show everything actually on the page.
  private func drawComposite(in context: CGContext, scale: CGFloat) {
    drawComposite(in: context, scale: scale, crop: bounds)
  }

  /// The page rect a preview/PDF export renders. A paged notebook renders its
  /// whole page. An infinite canvas renders its content's bounding box with a
  /// margin — the window itself is an arbitrary slice of a boundless canvas —
  /// never smaller than a unit square, and a Letter-shaped unit rect at the
  /// canvas origin when it's empty. Natural canvas units, then → page coords.
  var exportCrop: CGRect {
    guard imageUnitIsSquare else { return bounds }
    let unit = canvasUnitWidth > 0 ? canvasUnitWidth : bounds.width / max(displayScale, 0.0001)
    let margin = unit * 0.06
    var natural: CGRect
    if let extent = contentExtentNatural {
      natural = extent.insetBy(dx: -margin, dy: -margin)
      if natural.width < unit { natural = natural.insetBy(dx: -(unit - natural.width) / 2, dy: 0) }
      if natural.height < unit { natural = natural.insetBy(dx: 0, dy: -(unit - natural.height) / 2) }
    } else {
      natural = CGRect(x: 0, y: 0, width: unit, height: unit * 11 / 8.5)
    }
    return pageRect(fromNatural: natural.integral)
  }

  /// `crop` is in page coordinates (which may extend past `bounds` on an
  /// infinite canvas — the template and ink are defined everywhere; images and
  /// a PDF backdrop are simply absent out there). The context's origin is
  /// expected at `crop.origin` (see the renderers below).
  private func drawComposite(in context: CGContext, scale: CGFloat, crop: CGRect) {
    drawUnderInk(in: context, crop: crop)
    // Stable, light-trait ink, independent of the visible canvas/selection.
    Self.drawInk(exportDrawing, from: contentRect(fromPage: crop), into: crop, scale: scale)
  }

  /// The drawing an export renders: the pre-gesture drawing while a lasso
  /// drag/resize is mid-flight, else the live one.
  private var exportDrawing: PKDrawing { selectionDragBeforeDrawing ?? resizeBeforeDrawing ?? canvasView.drawing }

  /// Light traits so PencilKit doesn't dark-mode-adapt the ink. Safe off the
  /// main thread (Apple's PencilKit sample renders its thumbnails on a
  /// background queue the same way): `PKDrawing` is a value type.
  /// `natural` is the part of the page-coordinate drawing to render, drawn into
  /// `crop` (this view's coordinates; the same area at the zoom `scale` is for:
  /// pixels per natural point).
  nonisolated private static func drawInk(_ drawing: PKDrawing, from natural: CGRect, into crop: CGRect, scale: CGFloat) {
    UITraitCollection(userInterfaceStyle: .light).performAsCurrent {
      drawing.image(from: natural, scale: scale).draw(in: crop)
    }
  }

  /// Everything below the ink: page fill, template, PDF backdrop, image layers
  /// (main-thread UIKit state; no PencilKit rendering).
  private func drawUnderInk(in context: CGContext, crop: CGRect) {
    (backgroundColor ?? .white).setFill()
    context.fill(crop)
    pageBackground.drawRuling(
      in: crop, context: context, pageWidth: templateUnitWidth ?? bounds.width,
      phase: imageUnitIsSquare ? CGPoint(x: -canvasOrigin.x * displayScale, y: -canvasOrigin.y * displayScale) : .zero)
    if backgroundImageView.image != nil { backgroundImageView.layer.render(in: context) }
    for record in imageRecords {
      guard let view = imageLayerViews[record.id] else { continue }
      context.saveGState()
      context.translateBy(x: view.center.x, y: view.center.y)
      context.concatenate(view.transform)
      context.translateBy(x: -view.bounds.width / 2, y: -view.bounds.height / 2)
      view.drawImageContent()
      context.restoreGState()
    }
  }

  /// Renders `exportCrop` at `scale` pixels per NATURAL point. The crop is in
  /// page coordinates = natural × `displayScale` (zoom is baked into layout),
  /// so divide it back out to keep the preview a consistent natural-size image
  /// — pixels = (naturalSize × displayScale) × (scale / displayScale) =
  /// naturalSize × scale, regardless of the current zoom.
  ///
  /// An infinite canvas's crop is its content bounding box, which has no upper
  /// bound, so the raster's longer side is clamped to `maxExportSide` pixels
  /// (the scale drops instead); a paged export never reaches the clamp.
  static let maxExportSide: CGFloat = 4096
  private func renderExport(scale: CGFloat) -> UIImage {
    let (crop, format, effectiveScale) = exportGeometry(scale: scale)
    // `bounds:` with a non-zero origin makes the context's origin `crop.origin`,
    // so page coordinates can be drawn as-is.
    let renderer = UIGraphicsImageRenderer(bounds: crop, format: format)
    return renderer.image { context in self.drawComposite(in: context.cgContext, scale: effectiveScale, crop: crop) }
  }

  /// The preview path used while writing (flash fix): only the cheap,
  /// PencilKit-free layers are drawn on the main thread; the ink is rasterized
  /// from a copy of the drawing on a background queue. Rasterizing a PKDrawing
  /// on the main thread next to the live PKCanvasView stalls the frame right
  /// after a stroke lands — on device that reads as the page "flashing".
  private func renderExportOffMain(scale: CGFloat, completion: @escaping (UIImage) -> Void) {
    let (crop, format, effectiveScale) = exportGeometry(scale: scale)
    // Everything is captured as values on the main thread (cheap); the page
    // fill, ruling, backdrop, image layers and ink are all drawn off it. The
    // under-ink layers used to be rasterised on the main thread at preview
    // scale on every autosave (a 33–70 ms frame on a dense page).
    let under = underInkSnapshot()
    let drawing = exportDrawing
    let contentCrop = contentRect(fromPage: crop)
    DispatchQueue.global(qos: .utility).async {
      let image = UIGraphicsImageRenderer(bounds: crop, format: format).image { context in
        under.draw(in: context.cgContext, crop: crop)
        Self.drawInk(drawing, from: contentCrop, into: crop, scale: effectiveScale)
      }
      completion(image)
    }
  }

  /// The layers under the ink as plain values (images are immutable), drawable on any thread.
  struct UnderInk {
    var fill: CGColor
    var background: PageBackground
    var rulingWidth: CGFloat
    var phase: CGPoint
    var backdrop: UIImage?
    var backdropRect: CGRect
    var images: [(image: UIImage, center: CGPoint, transform: CGAffineTransform, size: CGSize)]

    func draw(in context: CGContext, crop: CGRect) {
      context.setFillColor(fill)
      context.fill(crop)
      background.drawRuling(in: crop, context: context, pageWidth: rulingWidth, phase: phase)
      backdrop?.draw(in: backdropRect)
      for layer in images {
        context.saveGState()
        context.translateBy(x: layer.center.x, y: layer.center.y)
        context.concatenate(layer.transform)
        layer.image.draw(in: CGRect(x: -layer.size.width / 2, y: -layer.size.height / 2, width: layer.size.width, height: layer.size.height))
        context.restoreGState()
      }
    }
  }

  private func underInkSnapshot() -> UnderInk {
    var backdropRect = backgroundImageView.frame
    if let image = backgroundImageView.image, image.size.width > 0, image.size.height > 0 {
      // `.scaleAspectFit`, as the image view lays it out.
      let frame = backgroundImageView.frame
      let s = min(frame.width / image.size.width, frame.height / image.size.height)
      let size = CGSize(width: image.size.width * s, height: image.size.height * s)
      backdropRect = CGRect(x: frame.midX - size.width / 2, y: frame.midY - size.height / 2, width: size.width, height: size.height)
    }
    let images: [(image: UIImage, center: CGPoint, transform: CGAffineTransform, size: CGSize)] = imageRecords.compactMap { record in
      guard let view = imageLayerViews[record.id], let image = view.imageContent else { return nil }
      return (image, view.center, view.transform, view.bounds.size)
    }
    return UnderInk(
      fill: (backgroundColor ?? .white).cgColor, background: pageBackground,
      rulingWidth: templateUnitWidth ?? bounds.width,
      phase: imageUnitIsSquare ? CGPoint(x: -canvasOrigin.x * displayScale, y: -canvasOrigin.y * displayScale) : .zero,
      backdrop: backgroundImageView.image, backdropRect: backdropRect, images: images)
  }

  private func exportGeometry(scale: CGFloat) -> (CGRect, UIGraphicsImageRendererFormat, CGFloat) {
    let crop = exportCrop
    var pixelsPerPagePoint = scale / displayScale
    let longest = max(crop.width, crop.height)
    if longest > 0 { pixelsPerPagePoint = min(pixelsPerPagePoint, Self.maxExportSide / longest) }
    let effectiveScale = pixelsPerPagePoint * displayScale
    let format = UIGraphicsImageRendererFormat()
    format.scale = pixelsPerPagePoint
    format.opaque = true
    return (crop, format, effectiveScale)
  }

  func exportPreview(scale: Double, promise: Promise) {
    DispatchQueue.main.async { [weak self] in
      guard let self else { promise.reject("ERR_NIL", "View deallocated"); return }
      guard self.bounds.width > 0, self.bounds.height > 0 else {
        promise.reject("ERR_EMPTY_BOUNDS", "Page has no size yet")
        return
      }
      let image = self.renderExport(scale: CGFloat(scale))
      // Encode off the main thread (see `exportPreviewToFile`) so a dense-page
      // preview never hitches active writing.
      DispatchQueue.global(qos: .userInitiated).async {
        guard let pngData = image.pngData() else {
          promise.reject("ERR_PNG", "Failed to encode PNG")
          return
        }
        promise.resolve(pngData.base64EncodedString())
      }
    }
  }

  func loadDrawing(base64: String, promise: Promise) {
    DispatchQueue.main.async { [weak self] in
      guard let self else { promise.reject("ERR_NIL", "View deallocated"); return }
      guard let data = Data(base64Encoded: base64) else {
        promise.reject("ERR_BASE64", "Invalid base64 string")
        return
      }
      do {
        let drawing = try PKDrawing(data: data)
        self.applyBaseDrawing(drawing)
        promise.resolve(nil)
      } catch {
        promise.reject("ERR_LOAD", error.localizedDescription)
      }
    }
  }

  func clearDrawing(promise: Promise) {
    DispatchQueue.main.async { [weak self] in
      guard let self else { promise.reject("ERR_NIL", "View deallocated"); return }
      self.canvasView.drawing = PKDrawing()
      promise.resolve(nil)
    }
  }

  func undoDrawing(promise: Promise) {
    DispatchQueue.main.async { [weak self] in
      guard let self else { promise.reject("ERR_NIL", "View deallocated"); return }
      self.performUndo()
      promise.resolve(nil)
    }
  }

  func redoDrawing(promise: Promise) {
    DispatchQueue.main.async { [weak self] in
      guard let self else { promise.reject("ERR_NIL", "View deallocated"); return }
      self.performRedo()
      promise.resolve(nil)
    }
  }

  #if DEBUG
  /// Hooks for the hosted XCTest bundle (ravenhTests/CanvasTests.swift).
  enum TestGesture { case eraser, lasso, selectionDrag, selectionResize }
  /// Drives the eraser / lasso pan handler through `state` without a touch.
  func simulateGesture(_ gesture: TestGesture, state: UIGestureRecognizer.State, at point: CGPoint = CGPoint(x: 40, y: 40)) {
    final class FakePan: UIPanGestureRecognizer {
      var fakeState: UIGestureRecognizer.State = .possible
      var fakeLocation = CGPoint(x: 40, y: 40)
      override var state: UIGestureRecognizer.State { get { fakeState } set { fakeState = newValue } }
      override func location(in view: UIView?) -> CGPoint { fakeLocation }
    }
    let pan = FakePan()
    pan.fakeState = state
    pan.fakeLocation = point
    switch gesture {
    case .eraser: handleEraserPan(pan)
    case .lasso: handleLassoPan(pan)
    case .selectionDrag: handleSelectionBoxPan(pan)
    case .selectionResize: handleSelectionResizePan(pan)
    }
  }
  /// `appendStroke` under the name the tests use, so a rename there is loud.
  func appendTestStroke(points: [CGPoint]) { appendStroke(naturalPoints: points) }
  /// A Pencil touching down / lifting, through the same PencilKit delegate
  /// calls the real one makes (the ground view's pencil-guard self-test).
  func beginTestStroke() { canvasViewDidBeginUsingTool(canvasView) }
  func endTestStroke() { canvasViewDidEndUsingTool(canvasView) }
  /// PencilKit reporting that the tool in progress changed the drawing.
  func markTestDrawingChanged() { canvasViewDrawingDidChange(canvasView) }
  /// Applies a filtered sweep's pending result now (the probe's frame step).
  func flushTestErase() { applyFilteredErase() }
  /// One display-link tick of a sweep in progress, with no
  /// `canvasViewDidFinishRendering` in between (what a coalescing PencilKit does).
  func tickTestErase() { eraserApplyTick() }
  /// Loads a stored (base) drawing as a notebook's load does.
  func loadBaseDrawingForTest(_ drawing: PKDrawing) { applyBaseDrawing(drawing) }
  /// The eraser's hit radius in PAGE points (the canvas's own coordinates).
  var eraserRadiusForTest: CGFloat { eraserPageRadius }
  /// The tip ring's radius in this view's coordinates (screen points at rest).
  var eraserViewRadiusForTest: CGFloat { eraserViewRadius }
  /// The PencilKit partial eraser's tool width (nil: not the tool in hand).
  var pencilKitEraserWidthForTest: CGFloat? { (canvasView.tool as? PKEraserTool)?.width }
  /// Strokes the lasso holds, and the selection box's frame (this view's coordinates).
  var selectedStrokeCountForTest: Int { selectedStrokeIndices.count }
  var selectionBoxFrameForTest: CGRect? { selectionBoxView.isHidden ? nil : selectionBoxView.frame }
  /// Turns this standalone page into an infinite-canvas window (what the
  /// ground view does when `layout == "infinite"`).
  func setLayoutMode(_ layout: String) {
    imageUnitIsSquare = layout == "infinite"
    canvasUnitWidth = layout == "infinite" ? bounds.width : 0
  }
  func renderExportForTesting(scale: CGFloat) -> UIImage { renderExport(scale: scale) }

  /// Deterministic native regression checks use real PKDrawing/UndoManager and
  /// rendering. Physical Pencil latency and touch recognition remain device QA.
  static func coreSelfTest(in host: UIView) throws -> [String] {
    let page = HnotePageView(pageId: "self-test-core")
    page.frame = CGRect(x: 0, y: 0, width: 320, height: 414)
    host.addSubview(page)
    let settle = reanchorSettleSeconds
    reanchorSettleSeconds = 0
    defer { reanchorSettleSeconds = settle; page.dismissScreenshotPreview(); page.removeFromSuperview() }
    page.layoutIfNeeded()
    var checks: [String] = []
    func check(_ value: Bool, _ name: String) throws {
      guard value else { throw NSError(domain: "HnoteSelfTest", code: 1, userInfo: [NSLocalizedDescriptionKey: name]) }
      checks.append(name)
    }
    func stroke(_ y: CGFloat) -> PKStroke {
      let points = [CGPoint(x: 30, y: y), CGPoint(x: 230, y: y)].enumerated().map { index, point in
        PKStrokePoint(location: point, timeOffset: Double(index) * 0.1, size: CGSize(width: 4, height: 4), opacity: 1, force: 1, azimuth: 0, altitude: .pi / 2)
      }
      return PKStroke(ink: PKInk(.pen, color: .black), path: PKStrokePath(controlPoints: points, creationDate: Date()))
    }
    let fixture = PKDrawing(strokes: [stroke(60), stroke(120)])
    page.applyBaseDrawing(fixture)
    page.setImages([])
    try check(page.undoTap.numberOfTouchesRequired == 2 && page.undoTap.numberOfTapsRequired == 2 && page.undoTap.allowedTouchTypes == [UITouch.TouchType.direct.rawValue as NSNumber], "two-finger double-tap is finger-only")
    // A tap is the overlay pan's own touch-down erase: no separate tap recognizer.
    let erasePans = page.eraserOverlay.gestureRecognizers?.compactMap { $0 as? PencilOnlyPanGestureRecognizer } ?? []
    let fingersInk = page.canvasView.drawingPolicy == .anyInput
    try check(erasePans.count == 1 && erasePans[0].allowsFingers == fingersInk
              && page.eraserOverlay.gestureRecognizers?.contains(where: { $0 is UITapGestureRecognizer }) == false,
              "the stroke eraser takes the Pencil, and a finger only where a finger inks (\(page.canvasView.drawingPolicy.rawValue))")
    // Partial = PencilKit's fixed-width bitmap eraser; whole stroke = ravenh's sized overlay.
    page.setTool("eraser")
    page.setEraser(EraserConfig(mode: .partial, size: .large))
    try check((page.canvasView.tool as? PKEraserTool)?.eraserType == .fixedWidthBitmap && page.eraserOverlay.isHidden && page.canvasView.isUserInteractionEnabled, "the partial eraser is PencilKit's fixed-width bitmap eraser")
    try check(abs(((page.canvasView.tool as? PKEraserTool)?.width ?? 0) - EraserSize.large.width) < 0.01, "the partial eraser's width is the chosen size (no clamp)")
    page.setEraser(EraserConfig(mode: .stroke, size: .medium))
    try check(!page.eraserOverlay.isHidden && !page.canvasView.isUserInteractionEnabled, "the whole-stroke eraser is ravenh's sized overlay")
    // One sweep across two sparse strokes is ONE action, not two partial undos;
    // the segment between two samples erases (nothing skipped on a fast sweep).
    page.beginFilteredErase(at: CGPoint(x: 120, y: 30))
    page.continueFilteredErase(to: CGPoint(x: 120, y: 150))
    page.finishFilteredErase()
    page.setEraser(EraserConfig())
    page.setTool("pen")
    try check(page.canvasView.drawing.strokes.isEmpty, "object eraser hits between sampled points")
    page.performUndo()
    try check(page.canvasView.drawing.strokes.count == 2 && !page.history.canUndo, "one undo restores the whole eraser gesture")
    page.performRedo()
    try check(page.canvasView.drawing.strokes.isEmpty, "eraser redo")
    page.performUndo()
    page.setDisplayScale(2)
    page.performRedo()
    page.performUndo()
    try check(abs(page.canvasView.drawing.strokes[0].renderBounds.midX - fixture.strokes[0].renderBounds.midX) < 1, "undo survives zoom: the drawing stays in page coordinates")
    // A real PencilKit stroke, captured through the same delegate as the Pencil.
    page.canvasViewDidBeginUsingTool(page.canvasView)
    page.canvasView.drawing = PKDrawing(strokes: page.canvasView.drawing.strokes + [stroke(180)])
    page.canvasViewDidEndUsingTool(page.canvasView)
    page.performUndo()
    try check(page.canvasView.drawing.strokes.count == 2, "pencil stroke undo")
    page.performRedo()
    try check(page.canvasView.drawing.strokes.count == 3, "pencil stroke redo")
    try check(page.inkingToolWidth == PenFactory.tool(for: page.pen).width, "the pen tool carries no zoom factor (the canvas owns the zoom)")
    try check(EraserConfig(mode: .stroke).pageRadius == EraserConfig(mode: .stroke).width / 2
              && EraserConfig(mode: .stroke).viewRadius(displayScale: 3) / 3 == EraserConfig(mode: .stroke).width / 2,
              "the eraser's page radius is the same at every zoom")
    page.selectedStrokeIndices = [0]
    page.deleteSelection()
    page.performUndo()
    try check(page.canvasView.drawing.strokes.count == 3, "lasso delete undo")
    let media = HnoteImageRecord(id: "image", url: "", x: 0.1, y: 0.2, width: 0.3, height: 0.2, rotation: 0)
    var restored: [[String: Any]] = []
    page.onImagesRestored = { restored = $0 }
    page.setImages([media])
    page.setImages([])
    page.performUndo()
    try check(page.imageRecords == [media] && restored.count == 1, "media deletion undo restores geometry and persistence event")
    page.performUndo()
    try check(page.imageRecords.isEmpty, "media insertion undo")
    let renderer = UIGraphicsImageRenderer(bounds: page.bounds)
    let clean = renderer.image { page.drawComposite(in: $0.cgContext, scale: 1) }.pngData()
    page.lassoOverlay.isHidden = false
    page.selectionBoxView.isHidden = false
    page.eraserOverlay.isHidden = false
    let selected = renderer.image { page.drawComposite(in: $0.cgContext, scale: 1) }.pngData()
    try check(clean != nil && clean == selected, "preview excludes selection and eraser chrome")
    let serialized = page.canvasBaseDrawing.dataRepresentation()
    let reopened = try PKDrawing(data: serialized)
    try check(reopened.strokes.count == 3, "nonempty drawing roundtrip")

    // Infinite canvas: the page is a window onto canvas space. The canvas holds
    // the drawing translated into positive content space by an anchor (set once,
    // one re-set); sliding the window (negative origin included) moves the
    // canvas's contentOffset to (origin + anchor) × zoom and leaves the drawing
    // alone (no re-set); the stored (base) drawing never changes, our undo stack
    // stays usable, and the template/export crop is anchored to the canvas.
    let baseDrawingBefore = page.canvasBaseDrawing
    let baseBefore = baseDrawingBefore.bounds
    page.imageUnitIsSquare = true
    page.canvasUnitWidth = 320
    let reloadsBefore = page.drawingReloadCount
    page.setViewport(origin: CGPoint(x: -150, y: -75), displayScale: 2)
    let wantX = (-150 + page.canvasAnchor.x) * 2, wantY = (-75 + page.canvasAnchor.y) * 2
    try check(abs(page.canvasContentOffset.x - wantX) < 0.5 && abs(page.canvasContentOffset.y - wantY) < 0.5 && abs(page.canvasZoomScale - 2) < 0.001, "window slide moves the canvas's contentOffset to (origin + anchor) × scale")
    let baseAfter = page.canvasBaseDrawing.bounds
    try check(abs(baseAfter.minX - baseBefore.minX) < 0.5 && abs(baseAfter.minY - baseBefore.minY) < 0.5 && page.drawingReloadCount == reloadsBefore, "window slide leaves the drawing untouched (no re-set) and the stored coordinates unchanged")
    try check(page.canvasContentDrawing.bounds.minX > 0 && page.canvasContentDrawing.bounds.minY > 0, "the canvas holds the drawing in positive content space")
    // The extent is the drawing's bounds in canvas space.
    let extent = page.contentExtentNatural!
    try check(abs(extent.minX - baseBefore.minX) < 4 && abs(extent.minY - baseBefore.minY) < 4, "content extent is reported in canvas space (extent \(extent.minX), \(extent.minY) vs base \(baseBefore.minX), \(baseBefore.minY))")
    page.performUndo()
    // Undo drops the third (pencil) stroke; the two left keep their canvas-space place.
    let undone = page.canvasBaseDrawing.bounds
    let firstTwoBefore = PKDrawing(strokes: Array(baseDrawingBefore.strokes.prefix(2))).bounds
    try check(page.canvasView.drawing.strokes.count == 2 && abs(undone.minX - firstTwoBefore.minX) < 0.5 && abs(undone.minY - firstTwoBefore.minY) < 0.5, "undo after a window slide restores canvas-space ink (\(page.canvasView.drawing.strokes.count) strokes, base origin \(undone.origin) vs \(firstTwoBefore.origin))")
    page.performRedo()
    let naturalCrop = page.naturalRect(fromPage: page.exportCrop)
    try check(naturalCrop.contains(baseAfter) && naturalCrop.width >= 320 && naturalCrop.minY < baseAfter.minY, "infinite export crop is the content bounding box with a margin")
    page.setViewport(origin: CGPoint(x: -1000, y: -1000), displayScale: 1)
    try check(abs(page.naturalRect(fromPage: page.exportCrop).minX - naturalCrop.minX) < 0.5, "export crop is independent of the window")
    page.setViewport(origin: .zero, displayScale: 2)
    page.imageUnitIsSquare = false
    page.canvasUnitWidth = 0

    // Exercise the actual preview buttons with a private pasteboard so the
    // simulator test never overwrites the user's clipboard via Universal Clipboard.
    let pasteboard = UIPasteboard.withUniqueName()
    defer { UIPasteboard.remove(withName: pasteboard.name) }
    pasteboard.setItems([["com.apple.pencilkit.drawing": fixture.dataRepresentation()]], options: [:])
    let capture = UIImage(data: clean!)!
    var sharedPath: String?
    page.onSelectionScreenshot = { sharedPath = $0 }
    defer { if let sharedPath, let url = URL(string: sharedPath) { try? FileManager.default.removeItem(at: url) } }
    func previewButton(_ identifier: String) -> UIButton? {
      page.screenshotPreviewOverlay?.subviews.first?.subviews.compactMap { $0 as? UIButton }
        .first { $0.accessibilityIdentifier == identifier }
    }
    page.presentScreenshotPreview(capture, pasteboard: pasteboard)
    let copy = previewButton("hnote-screenshot-copy")
    try check(copy != nil && previewButton("hnote-screenshot-share") != nil, "lasso screenshot preview offers Copy and Share")
    copy?.sendActions(for: .primaryActionTriggered)
    try check(pasteboard.hasImages && pasteboard.data(forPasteboardType: "public.png") == capture.pngData(), "screenshot Copy places the full PNG image on the clipboard")
    try check(pasteboard.data(forPasteboardType: "com.apple.pencilkit.drawing") == nil, "screenshot Copy replaces earlier editable-stroke clipboard content")
    try check(page.screenshotPreviewOverlay == nil && sharedPath == nil && page.canvasView.drawing.strokes.count == 3, "screenshot Copy dismisses without sharing or changing ink")
    page.presentScreenshotPreview(capture, pasteboard: pasteboard)
    previewButton("hnote-screenshot-share")?.sendActions(for: .primaryActionTriggered)
    let sharedData = sharedPath.flatMap { URL(string: $0) }.flatMap { try? Data(contentsOf: $0) }
    try check(sharedData == capture.pngData() && page.screenshotPreviewOverlay == nil, "screenshot Share still exports the same PNG")
    return checks
  }
  #endif

  // MARK: - File-based drawing I/O
  //
  // Local-first variants of loadDrawing/exportDrawing/exportPreview: drawings
  // live in the app's own document directory now, so shuttling multi-MB blobs
  // across the the web side bridge as base64 is pure overhead — read/write the files
  // directly on this side instead.

  func loadDrawingFromFile(path: String, promise: Promise) {
    let url = BlobLoader.fileURL(fromPathOrUri: path)
    DispatchQueue.global(qos: .userInitiated).async { [weak self] in
      guard let data = try? Data(contentsOf: url) else {
        promise.reject("ERR_READ", "Could not read drawing at \(url.path)")
        return
      }
      do {
        let drawing = try PKDrawing(data: data)
        DispatchQueue.main.async {
          guard let self else { promise.reject("ERR_NIL", "View deallocated"); return }
          self.applyBaseDrawing(drawing)
          promise.resolve(nil)
        }
      } catch {
        promise.reject("ERR_LOAD", error.localizedDescription)
      }
    }
  }

  func exportDrawingToFile(path: String, promise: Promise) {
    DispatchQueue.main.async { [weak self] in
      guard let self else { promise.reject("ERR_NIL", "View deallocated"); return }
      guard !self.drawingLoading, !self.drawingLoadFailed, self.pendingDrawing == nil else { promise.reject("ERR_LOADING", "Drawing is still loading"); return }
      // Stored in base coordinates, whatever the zoom or the anchor. Only the value
      // copy is taken here; the translation back to base and the serialisation
      // (milliseconds on a full page) run off the main thread — autosave must
      // never cost a frame while the user writes.
      let snapshot = DrawingSnapshot(drawing: self.exportDrawing, anchor: self.canvasAnchor)
      let url = BlobLoader.fileURL(fromPathOrUri: path)
      DispatchQueue.global(qos: .utility).async {
        let data = snapshot.base.dataRepresentation()
        do {
          try data.write(to: url, options: .atomic)
          promise.resolve(url.absoluteString)
        } catch {
          promise.reject("ERR_WRITE", error.localizedDescription)
        }
      }
    }
  }

  private var contentReady: Bool {
    !drawingLoading && !drawingLoadFailed && pendingDrawing == nil &&
      (currentBackgroundUrl.isEmpty || backgroundImageView.image != nil) &&
      imageLayerViews.values.allSatisfy { $0.hasImageContent }
  }

  // MARK: - Load state (the notebook screen's gate)

  /// Whether something this page needs is still being read/decoded: the saved
  /// drawing, the PDF/background bitmap or any image layer.
  private var contentLoading: Bool {
    drawingLoading || pendingDrawing != nil || awaitingFirstRender || backgroundLoading || imageLayerViews.values.contains { $0.isLoading }
  }

  /// Something this page needs could not be read (blob missing — typically still
  /// downloading on a first launch — or corrupt) and nothing else is in flight.
  private var contentFailed: Bool {
    drawingLoadFailed || backgroundLoadFailed || imageLayerViews.values.contains { $0.loadFailed }
  }

  /// What the notebook screen gates on: "ready" once the drawing is applied to
  /// a laid-out canvas, the background is decoded and every image layer has its
  /// bitmap; "loading" while any of those is in flight; "failed" when nothing is
  /// in flight but something could not be read (the host decides whether to
  /// wait for sync or show the page as it is). The template is procedural and
  /// never loads.
  var loadState: String {
    if contentLoading || bounds.width <= 0 || bounds.height <= 0 { return "loading" }
    return contentFailed ? "failed" : "ready"
  }
  var isContentReady: Bool { loadState == "ready" }

  /// Fired on the main thread with the new `loadState` each time it changes.
  var onLoadStateChanged: ((String) -> Void)?

  private func noteLoadStarted() {
    if loadStartedAt == nil { loadStartedAt = CFAbsoluteTimeGetCurrent() }
  }

  private func reportLoadStateIfChanged() {
    let state = loadState
    guard state != reportedLoadState else { return }
    reportedLoadState = state
    if state != "loading", let started = loadStartedAt {
      // Time-to-ready for this page: how long its drawing/background/media took
      // from the first request to the frame the gate can open on.
      let ms = (CFAbsoluteTimeGetCurrent() - started) * 1000
      NSLog("[hnote-canvas] page %@ %@ in %.0f ms — %d strokes, %d images, background %@", pageId, state, ms,
            canvasView.drawing.strokes.count, imageLayerViews.count, currentBackgroundUrl.isEmpty ? "none" : "yes")
      loadStartedAt = nil
    }
    onLoadStateChanged?(state)
  }

  private func contentDidLoad() {
    // Reopening a notebook is a read, not an edit. Retry only if a save actually
    // encountered an unfinished load; new media already schedules its own save.
    if previewPending && contentReady {
      previewPending = false
      onDrawingChanged?()
    }
    reportLoadStateIfChanged()
  }

  func exportPreviewToFile(scale: Double, path: String, promise: Promise) {
    DispatchQueue.main.async { [weak self] in
      guard let self else { promise.reject("ERR_NIL", "View deallocated"); return }
      guard self.contentReady else {
        self.previewPending = true
        promise.reject("ERR_LOADING", "Page content is still loading")
        return
      }
      guard self.bounds.width > 0, self.bounds.height > 0 else {
        promise.reject("ERR_EMPTY_BOUNDS", "Page has no size yet")
        return
      }
      // Composite document layers directly, so exports never depend on live
      // selection chrome or a synchronous screen commit. Ink + PNG encoding run
      // off the main thread (see `renderExportOffMain`).
      let url = BlobLoader.fileURL(fromPathOrUri: path)
      self.renderExportOffMain(scale: CGFloat(scale)) { image in
        guard let pngData = image.pngData() else {
          promise.reject("ERR_PNG", "Failed to encode PNG")
          return
        }
        do {
          try pngData.write(to: url, options: .atomic)
          promise.resolve(url.absoluteString)
        } catch {
          promise.reject("ERR_WRITE", error.localizedDescription)
        }
      }
    }
  }
}

/// Procedural page ruling drawn behind the canvas (no PNG asset). Backed by a
/// CATiledLayer so a large page (zoom-baked, or an infinite canvas window)
/// costs a few 512pt tiles instead of a full-size backing store, and each tile
/// re-rasters crisp at the page's current size (`bakeZoomIntoLayout` enlarges
/// the page; the tiles follow). What to draw is a `PageBackground` (fill +
/// ruling); the fill itself is the page view's `backgroundColor`. A PDF
/// `backgroundUrl` sits above this view and covers it when present.
///
/// The grid is PAGE-RELATIVE (`PageGrid`): a fixed number of cells across
/// `referenceWidth`, so it zooms with the page and every zoom shows the same
/// cells. A page's reference is its own (zoom-baked) width; an infinite canvas
/// passes its unit width at the current zoom (`unitWidth`) and anchors the
/// lattice to CANVAS space through `canvasOffset` (where the canvas origin sits
/// in this view), so sliding the window keeps every line on the same canvas point.
private class TemplateBackgroundView: UIView {
  var background = PageBackground(template: "blank") { didSet { if background != oldValue { redraw() } } }
  var canvasOffset: CGPoint = .zero { didSet { if canvasOffset != oldValue { redraw() } } }
  /// Infinite canvas: the grid's reference width (canvas unit × zoom). Nil on a
  /// page, which uses its own bounds width.
  var unitWidth: CGFloat? { didSet { if unitWidth != oldValue { redraw() } } }

  var referenceWidth: CGFloat { unitWidth ?? bounds.width }

  /// What a tile needs to draw itself, copied under a lock for the tile threads.
  struct Pattern: Equatable {
    var background = PageBackground(template: "blank")
    var canvasOffset = CGPoint.zero
    var referenceWidth: CGFloat = 0
  }

  /// Tiles draw HERE, on CATiledLayer's own threads, from a snapshot of the
  /// pattern — never through `UIView.draw(_:)`. Routing tiles through the
  /// view's `drawLayer(_:in:)` lets several tile threads record trait usage on
  /// the same view at once (iOS 17's `_UITraitChangeRegistry` is not
  /// thread-safe), which showed up as heap corruption and a crash after a
  /// full-window redraw (a long pan or a viewport restore on an infinite canvas).
  private class TemplateTiledLayer: CATiledLayer {
    private let lock = NSLock()
    private var current = Pattern()
    var pattern: Pattern {
      get { lock.lock(); defer { lock.unlock() }; return current }
      set { lock.lock(); current = newValue; lock.unlock() }
    }
    // No per-tile fade: a freshly exposed region of the grid should simply be there.
    override class func fadeDuration() -> CFTimeInterval { 0 }
    override func draw(in ctx: CGContext) {
      let snapshot = pattern
      guard snapshot.referenceWidth > 0 else { return }
      snapshot.background.drawRuling(in: ctx.boundingBoxOfClipPath, context: ctx, pageWidth: snapshot.referenceWidth, phase: snapshot.canvasOffset)
    }
  }
  override class var layerClass: AnyClass { TemplateTiledLayer.self }

  override init(frame: CGRect) {
    super.init(frame: frame)
    backgroundColor = .clear
    isUserInteractionEnabled = false
    isOpaque = false
    let scale = UIScreen.main.scale
    contentScaleFactor = scale
    if let tiled = layer as? CATiledLayer {
      tiled.contentsScale = scale
      tiled.tileSize = CGSize(width: 512 * scale, height: 512 * scale)
      tiled.levelsOfDetail = 1
      tiled.levelsOfDetailBias = 0
    }
  }
  required init?(coder: NSCoder) { fatalError("TemplateBackgroundView does not support storyboard/XIB instantiation") }

  private var laidOutWidth: CGFloat = 0
  override func layoutSubviews() {
    super.layoutSubviews()
    // A page's grid is relative to its width: a zoom bake (new width) redraws it.
    if unitWidth == nil, bounds.width != laidOutWidth { laidOutWidth = bounds.width; redraw() }
  }

  private func redraw() {
    (layer as? TemplateTiledLayer)?.pattern = Pattern(background: background, canvasOffset: canvasOffset, referenceWidth: referenceWidth)
    layer.setNeedsDisplay()
  }
}

/// Handle roles on a selected `ImageLayerView`.
/// - `close`: top-left red X — tap to DELETE the image (deselect = tap elsewhere).
/// - `resizeCorner`: bottom-right — pan to scale uniformly (aspect preserved).
/// - `resizeTop`: top edge center — pan to resize height only (vertical stretch).
/// - `resizeLeft`: left edge center — pan to resize width only (horizontal stretch).
private enum ImageHandle: CaseIterable {
  case close, resizeCorner, resizeTop, resizeLeft

  /// Position as a unit fraction of the view's (unrotated) bounds — used to
  /// center each handle view at the right spot in `layoutSubviews`.
  var unitPoint: CGPoint {
    switch self {
    case .close:        return CGPoint(x: 0,   y: 0)
    case .resizeCorner: return CGPoint(x: 1,   y: 1)
    case .resizeTop:    return CGPoint(x: 0.5, y: 0)
    case .resizeLeft:   return CGPoint(x: 0,   y: 0.5)
    }
  }
}

private class HandleView: UIView {
  let handle: ImageHandle
  init(handle: ImageHandle) {
    self.handle = handle
    super.init(frame: .zero)
  }
  required init?(coder: NSCoder) {
    fatalError("HandleView does not support storyboard/XIB instantiation")
  }

  /// Finger-sized hit target: the visible 28pt dot is small, but grabbing it
  /// shouldn't demand pixel accuracy — this pads it to a ~72pt touch zone.
  override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
    bounds.insetBy(dx: -22, dy: -22).contains(point)
  }
}

/// A movable, resizable image on a page — GoodNotes-style: tap to select
/// (shows a border + handles), drag the body to move, drag a resize handle to
/// resize. Handles: top-left = X (deselect), bottom-right = resize corner,
/// top center = resize from top, left center = resize from left.
/// Positioned with manual `center`/`bounds.size`/`transform` (not Auto Layout)
/// so `center` and `bounds.size` track the unrotated geometry while `transform`
/// carries only the rotation angle.
///
/// Sits above `canvasView` in z-order; `hitTest` passes pencil touches straight
/// through — but `HnotePageView.hitTest` also explicitly routes pencil to the
/// canvas, so drawing is guaranteed even in edge cases.
@available(iOS 14.0, *)
private class ImageLayerView: UIView, UIGestureRecognizerDelegate {
  let imageId: String
  private let imageView = UIImageView()
  private var loadTask: URLSessionDataTask?
  private var loadedUrl: String = ""
  private var currentRotation: CGFloat = 0
  private var isInteracting = false
  private var lastAppliedRecord: HnoteImageRecord?

  /// (imageId, x, y, width, height, rotation) — normalized 0..1 page fractions,
  /// rotation in radians. Fired once per gesture, on `.ended`.
  var onContentLoaded: (() -> Void)?
  var hasImageContent: Bool { imageView.image != nil }
  private(set) var isLoading = false
  /// The blob could not be read (missing or corrupt); `loadedUrl` is cleared so
  /// the next `apply` retries.
  private(set) var loadFailed = false
  var onTransformChanged: ((String, Double, Double, Double, Double, Double) -> Void)?

  /// Fired the moment this layer transitions from unselected to selected, so
  /// the owning `HnotePageView` can deselect every other image — only one
  /// image is selected at a time.
  var onRequestSelect: (() -> Void)?

  /// Fired when the red X handle is tapped — the user is asking to remove
  /// this image from the page (routed up to the web side, which owns the data).
  var onRequestDelete: (() -> Void)?

  private var isSelected = false
  /// Read-only selection state, so the owning `HnotePageView` can decide
  /// whether a tap should be routed to this image or treated as a deselect.
  var selected: Bool { isSelected }
  private var handleViews: [ImageHandle: HandleView] = [:]
  private let handleSize: CGFloat = 28
  private var bodyPan: UIPanGestureRecognizer!
  /// Dashed selection outline, matching the lasso's dashed border
  /// (`lassoShapeLayer`) rather than a solid `layer.border`. Sized in
  /// `layoutSubviews`, shown/hidden in `setSelected`.
  private let selectionBorderLayer = CAShapeLayer()

  init(record: HnoteImageRecord) {
    self.imageId = record.id
    super.init(frame: .zero)
    imageView.contentMode = .scaleToFill
    imageView.clipsToBounds = true
    imageView.translatesAutoresizingMaskIntoConstraints = false
    addSubview(imageView)
    NSLayoutConstraint.activate([
      imageView.topAnchor.constraint(equalTo: topAnchor),
      imageView.leadingAnchor.constraint(equalTo: leadingAnchor),
      imageView.trailingAnchor.constraint(equalTo: trailingAnchor),
      imageView.bottomAnchor.constraint(equalTo: bottomAnchor),
    ])
    selectionBorderLayer.fillColor = UIColor.clear.cgColor
    selectionBorderLayer.strokeColor = CanvasPalette.current.accent.cgColor
    selectionBorderLayer.lineWidth = 1.5
    selectionBorderLayer.lineDashPattern = [4, 3]
    selectionBorderLayer.isHidden = true
    layer.addSublayer(selectionBorderLayer)
    setupGestures()
    setupSelectionHandles()
  }

  required init?(coder: NSCoder) {
    fatalError("ImageLayerView does not support storyboard/XIB instantiation")
  }

  /// Lets Apple Pencil touches pass through to whatever's behind this view
  /// (the page's `PKCanvasView`) instead of being swallowed here — image
  /// dragging is finger-only, drawing-over-images stays pencil-only.
  override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
    if let touches = event?.allTouches, touches.contains(where: { $0.type == .pencil }) {
      return nil
    }
    // The corner/edge handles are centered ON the image's edges, so their padded
    // grab area spills OUTSIDE our bounds. `super.hitTest` rejects out-of-bounds
    // points, so without this the whole outer half of each handle is dead —
    // which is exactly why they felt impossible to grab. Claim near-handle
    // touches explicitly first (the parent still routes points inside the page
    // to us even when they're just outside our frame).
    if isSelected {
      for handle in handleViews.values where !handle.isHidden {
        let local = convert(point, to: handle)
        if handle.point(inside: local, with: event) { return handle }
      }
    }
    return super.hitTest(point, with: event)
  }

  private func setupGestures() {
    let fingerOnly: [NSNumber] = [UITouch.TouchType.direct.rawValue as NSNumber]
    let tap = UITapGestureRecognizer(target: self, action: #selector(handleTap(_:)))
    tap.allowedTouchTypes = fingerOnly
    tap.delegate = self
    addGestureRecognizer(tap)
    let pan = UIPanGestureRecognizer(target: self, action: #selector(handlePan(_:)))
    pan.allowedTouchTypes = fingerOnly
    pan.delegate = self
    addGestureRecognizer(pan)
    bodyPan = pan
    // Two-finger pinch on the image scales it uniformly — much easier to
    // grasp than the corner handle alone (which still works).
    let pinch = UIPinchGestureRecognizer(target: self, action: #selector(handlePinch(_:)))
    pinch.allowedTouchTypes = fingerOnly
    pinch.delegate = self
    addGestureRecognizer(pinch)
  }

  private func setupSelectionHandles() {
    let fingerOnly: [NSNumber] = [UITouch.TouchType.direct.rawValue as NSNumber]
    for kind in ImageHandle.allCases {
      let view = HandleView(handle: kind)
      view.backgroundColor = (kind == .close) ? UIColor.systemRed : .white
      view.layer.borderColor = CanvasPalette.current.accent.cgColor
      view.layer.borderWidth = 2
      view.layer.cornerRadius = handleSize / 2
      view.isHidden = true
      view.frame = CGRect(x: 0, y: 0, width: handleSize, height: handleSize)

      if kind == .close {
        let label = UILabel(frame: CGRect(x: 0, y: 0, width: handleSize, height: handleSize))
        label.text = "×"
        label.textColor = .white
        label.font = .systemFont(ofSize: 16, weight: .bold)
        label.textAlignment = .center
        label.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(label)
        let tap = UITapGestureRecognizer(target: self, action: #selector(handleCloseTap))
        tap.allowedTouchTypes = fingerOnly
        view.addGestureRecognizer(tap)
      } else {
        let pan = UIPanGestureRecognizer(target: self, action: #selector(handleResizePan(_:)))
        pan.allowedTouchTypes = fingerOnly
        view.addGestureRecognizer(pan)
      }

      addSubview(view)
      handleViews[kind] = view
    }
  }

  override func layoutSubviews() {
    super.layoutSubviews()
    // No implicit position/path animation so the dashed outline tracks a live
    // resize tightly instead of easing behind the bounds change.
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    selectionBorderLayer.frame = bounds
    selectionBorderLayer.path = UIBezierPath(rect: bounds).cgPath
    CATransaction.commit()
    for (kind, view) in handleViews {
      view.center = CGPoint(x: bounds.width * kind.unitPoint.x, y: bounds.height * kind.unitPoint.y)
    }
  }

  func gestureRecognizer(
    _ gestureRecognizer: UIGestureRecognizer,
    shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
  ) -> Bool {
    // Our own pan + pinch may run together (drag while scaling, GoodNotes-
    // style); nothing of ours runs alongside the scroll view's recognizers.
    gestureRecognizer.view === self && otherGestureRecognizer.view === self
      && !(gestureRecognizer is UITapGestureRecognizer)
      && !(otherGestureRecognizer is UITapGestureRecognizer)
  }

  func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
    // Body pan must not claim touches that start on a resize/close handle.
    guard gestureRecognizer === bodyPan else { return true }
    let point = touch.location(in: self)
    return !handleViews.values.contains { !$0.isHidden && $0.frame.contains(point) }
  }

  /// Tap-to-select, GoodNotes-style: an unselected image only shows its
  /// border/handles (and becomes movable/resizable/rotatable) after a tap.
  /// Tapping an already-selected image is a no-op — deselecting happens by
  /// tapping elsewhere on the page (`HnotePageView`'s deselect tap) or
  /// selecting a different image.
  @objc private func handleTap(_ gesture: UITapGestureRecognizer) {
    guard !isSelected else { return }
    onRequestSelect?()
    setSelected(true)
  }

  func drawImageContent() { imageView.image?.draw(in: bounds) }
  /// The decoded bitmap (immutable; safe to draw off the main thread).
  var imageContent: UIImage? { imageView.image }

  func setSelected(_ selected: Bool) {
    guard isSelected != selected else { return }
    isSelected = selected
    // Dashed outline (matches the lasso selection), not a solid CALayer border.
    selectionBorderLayer.isHidden = !selected
    for handle in handleViews.values { handle.isHidden = !selected }
  }

  /// Move/resize/rotate all require selection first — an unselected image
  /// only responds to the tap above.
  @objc private func handlePan(_ gesture: UIPanGestureRecognizer) {
    guard isSelected, let superview else { return }
    beginInteractionIfNeeded(gesture)
    let translation = gesture.translation(in: superview)
    center = CGPoint(x: center.x + translation.x, y: center.y + translation.y)
    gesture.setTranslation(.zero, in: superview)
    endInteractionIfNeeded(gesture)
  }

  @objc private func handleCloseTap() {
    onRequestDelete?()
  }

  /// Uniform pinch-to-scale about the image's own center.
  @objc private func handlePinch(_ gesture: UIPinchGestureRecognizer) {
    guard isSelected, let superview else { return }
    beginInteractionIfNeeded(gesture)
    let minSide: CGFloat = 24
    let maxSide = max(superview.bounds.width, superview.bounds.height)
    // Clamp the factor so neither side leaves [minSide, maxSide], keeping the
    // aspect ratio intact even at the limits. For extreme aspect ratios the
    // two limits can cross — never build an inverted ClosedRange.
    let lowerFactor = minSide / min(bounds.width, bounds.height)
    let upperFactor = max(lowerFactor, maxSide / max(bounds.width, bounds.height))
    let factor = gesture.scale.clamped(to: lowerFactor...upperFactor)
    bounds = CGRect(
      origin: .zero,
      size: CGSize(width: bounds.width * factor, height: bounds.height * factor)
    )
    gesture.scale = 1
    endInteractionIfNeeded(gesture)
  }

  /// Resizes by dragging one of the resize handles. `translation(in: self)` is
  /// already in this view's own (rotated) local coordinate space, so the
  /// width/height delta math never needs to account for `currentRotation` —
  /// only the center shift does, since `center` lives in the superview's space.
  @objc private func handleResizePan(_ gesture: UIPanGestureRecognizer) {
    guard isSelected, let handleView = gesture.view as? HandleView, let superview else { return }
    beginInteractionIfNeeded(gesture)
    let delta = gesture.translation(in: self)
    gesture.setTranslation(.zero, in: self)

    let minSide: CGFloat = 24
    let maxSide = max(superview.bounds.width, superview.bounds.height)
    var newWidth = bounds.width
    var newHeight = bounds.height
    var localShift = CGPoint.zero

    switch handleView.handle {
    case .close:
      break
    case .resizeCorner:
      // Diagonal drag scales UNIFORMLY (aspect preserved) — warping/stretching
      // is what the edge handles are for. Width leads; height follows the
      // aspect ratio.
      newWidth = (bounds.width + delta.x).clamped(to: minSide...maxSide)
      newHeight = newWidth * (bounds.height / bounds.width)
      localShift = CGPoint(x: (newWidth - bounds.width) / 2, y: (newHeight - bounds.height) / 2)
    case .resizeTop: // top edge: drag up to grow, down to shrink (vertical only)
      newHeight -= delta.y
      localShift = CGPoint(x: 0, y: delta.y / 2)
    case .resizeLeft: // left edge: drag left to grow, right to shrink (horizontal only)
      newWidth -= delta.x
      localShift = CGPoint(x: delta.x / 2, y: 0)
    }

    newWidth = newWidth.clamped(to: minSide...maxSide)
    newHeight = newHeight.clamped(to: minSide...maxSide)
    let rotatedShift = localShift.applying(CGAffineTransform(rotationAngle: currentRotation))

    bounds = CGRect(origin: .zero, size: CGSize(width: newWidth, height: newHeight))
    center = CGPoint(x: center.x + rotatedShift.x, y: center.y + rotatedShift.y)
    endInteractionIfNeeded(gesture)
  }

  private func beginInteractionIfNeeded(_ gesture: UIGestureRecognizer) {
    if gesture.state == .began { isInteracting = true }
  }

  /// Reports the final geometry once *every* active recognizer (body pan/pinch/
  /// rotation, or a corner handle's own pan) has settled — `state == .ended` can
  /// fire for one recognizer while another is still mid-gesture in a combined
  /// two-finger move, so this only reports (and clears `isInteracting`) once
  /// none remain active.
  private func endInteractionIfNeeded(_ gesture: UIGestureRecognizer) {
    guard gesture.state == .ended || gesture.state == .cancelled || gesture.state == .failed else { return }
    guard let superview else { return }
    let ownActive = gestureRecognizers?.contains { $0.state == .began || $0.state == .changed } ?? false
    let handlesActive = handleViews.values.contains { handle in
      handle.gestureRecognizers?.contains { $0.state == .began || $0.state == .changed } ?? false
    }
    guard !ownActive, !handlesActive else { return }
    isInteracting = false
    reportTransform(pageBounds: (superview as? HnotePageView)?.imageReferenceBounds ?? superview.bounds)
  }

  private func reportTransform(pageBounds: CGRect) {
    guard pageBounds.width > 0, pageBounds.height > 0 else { return }
    let width = bounds.width / pageBounds.width
    let height = bounds.height / pageBounds.height
    let x = ((center.x - pageBounds.minX) / pageBounds.width) - width / 2
    let y = ((center.y - pageBounds.minY) / pageBounds.height) - height / 2

    // Keep our own record of "where this is" current immediately, rather than
    // waiting on the round-trip through the web side's debounced PATCH — a device
    // rotation landing in that window would otherwise reproject from stale
    // (pre-gesture) geometry in `reapplyForBoundsChange`.
    lastAppliedRecord = HnoteImageRecord(
      id: imageId, url: loadedUrl, x: Double(x), y: Double(y),
      width: Double(width), height: Double(height), rotation: Double(currentRotation)
    )
    onTransformChanged?(imageId, Double(x), Double(y), Double(width), Double(height), Double(currentRotation))
  }

  /// Positions/sizes/rotates this layer from a record's normalized geometry,
  /// projected against the given page bounds.
  private func project(_ record: HnoteImageRecord, pageBounds: CGRect) {
    let width = pageBounds.width * record.width
    let height = pageBounds.height * record.height
    bounds = CGRect(origin: .zero, size: CGSize(width: width, height: height))
    center = CGPoint(
      x: pageBounds.minX + pageBounds.width * (record.x + record.width / 2),
      y: pageBounds.minY + pageBounds.height * (record.y + record.height / 2)
    )
    currentRotation = CGFloat(record.rotation)
    transform = CGAffineTransform(rotationAngle: currentRotation)
  }

  /// Applies an incoming record's geometry/url, skipping the geometry write
  /// entirely while the user has their finger on this layer — an the web side prop
  /// update racing a live drag would otherwise yank the image back mid-gesture.
  func apply(_ record: HnoteImageRecord, pageBounds: CGRect) {
    if !isInteracting {
      project(record, pageBounds: pageBounds)
      lastAppliedRecord = record
    }
    loadImage(from: record.url)
  }

  /// Re-derives this layer's on-screen frame from its last-known normalized
  /// geometry after the page's bounds change (e.g. device rotation) — `setImages`
  /// only re-runs when the web side's `images` prop actually changes, so a bounds-only
  /// change needs its own re-projection path.
  func reapplyForBoundsChange(pageBounds: CGRect) {
    guard !isInteracting, let record = lastAppliedRecord else { return }
    project(record, pageBounds: pageBounds)
  }

  private func loadImage(from urlString: String) {
    guard urlString != loadedUrl else { return }
    loadedUrl = urlString
    loadTask?.cancel()
    imageView.image = nil
    isLoading = true
    loadFailed = false
    loadTask = BlobLoader.load(urlString) { [weak self] data in
      // Decoded off the main thread (see `setBackgroundUrl`).
      let image = data.flatMap(UIImage.init(data:)).map(HnotePageView.decodedForDisplay)
      DispatchQueue.main.async {
        guard let self, self.loadedUrl == urlString else { return }
        self.isLoading = false
        if let image {
          self.imageView.image = image
        } else {
          self.loadFailed = true
          self.loadedUrl = ""
        }
        self.onContentLoaded?()
      }
    }
  }
}

/// Fetches blob bytes for either scheme the JS side hands us: local-first
/// file:// URIs (read straight off disk — a ?v= cache-buster query may be
/// appended for change detection and is not part of the on-disk path) or
/// http(s) URLs (legacy/server blobs) via URLSession.
enum BlobLoader {
  /// `completion` may be called on any queue. Returns the URLSessionDataTask
  /// for network loads (so callers can cancel), nil for file loads.
  @discardableResult
  static func load(_ urlString: String, completion: @escaping (Data?) -> Void) -> URLSessionDataTask? {
    guard let url = URL(string: urlString) else {
      completion(nil)
      return nil
    }
    if url.isFileURL {
      DispatchQueue.global(qos: .userInitiated).async {
        completion(try? Data(contentsOf: Self.strippingQuery(url)))
      }
      return nil
    }
    NetworkGuard.check(url)
    let task = URLSession.shared.dataTask(with: url) { data, _, _ in completion(data) }
    task.resume()
    return task
  }

  static func strippingQuery(_ url: URL) -> URL {
    guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
    components.query = nil
    return components.url ?? url
  }

  /// Accepts both "file:///…" URIs and plain absolute paths from JS.
  static func fileURL(fromPathOrUri value: String) -> URL {
    if let url = URL(string: value), url.isFileURL {
      return strippingQuery(url)
    }
    return URL(fileURLWithPath: value)
  }
}

private extension CGFloat {
  // Explicit `Swift.min`/`Swift.max`: bare `min`/`max` inside a `CGFloat`
  // extension resolve to the type's own static `min`/`max` properties (the
  // representable-value bounds), not the global comparison functions.
  func clamped(to range: ClosedRange<CGFloat>) -> CGFloat {
    Swift.min(Swift.max(self, range.lowerBound), range.upperBound)
  }
}

extension UIColor {
  /// Parses "#RRGGBB" or "#RRGGBBAA" hex strings.
  convenience init?(hexString: String) {
    var hex = hexString.trimmingCharacters(in: .whitespacesAndNewlines)
    hex = hex.replacingOccurrences(of: "#", with: "")
    guard hex.count == 6 || hex.count == 8, let value = UInt64(hex, radix: 16) else {
      return nil
    }
    let r, g, b, a: UInt64
    if hex.count == 8 {
      r = (value >> 24) & 0xFF
      g = (value >> 16) & 0xFF
      b = (value >> 8) & 0xFF
      a = value & 0xFF
    } else {
      r = (value >> 16) & 0xFF
      g = (value >> 8) & 0xFF
      b = value & 0xFF
      a = 0xFF
    }
    self.init(
      red: CGFloat(r) / 255, green: CGFloat(g) / 255, blue: CGFloat(b) / 255,
      alpha: CGFloat(a) / 255
    )
  }
}
