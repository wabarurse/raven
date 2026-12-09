import PencilKit
import UIKit

/// The document scroll view. Its own pan and pinch recognizers are UIKit's (the
/// scroll view is their delegate and that cannot be reassigned), so the two
/// hooks for "defer to PencilKit" are the delegate methods UIKit asks the
/// scroll view itself, both answered by the ground view with PencilKit's own
/// state and nothing else — no contact radii, no landing-time windows:
///
/// - `gestureRecognizer(_:shouldRequireFailureOf:)` — UIKit asks it once per
///   recognition attempt, for every other recognizer the touches reached. The
///   pan and pinch answer "yes" for the `PKCanvasView.drawingGestureRecognizer`
///   of a page currently in the document (`requiresFailureOf`, backed by the
///   ground view's live page set), so neither can begin while PencilKit is
///   still deciding whether the touches are a stroke, and both fail outright
///   when it recognises one. Answered lazily like this, rather than with a
///   static `require(toFail:)`, the requirement follows the page set: a
///   deleted page's recognizer is simply no longer a live one, and nothing
///   retains it (`require(toFail:)` is permanent and would have kept every
///   deleted page's canvas alive until the notebook closed).
/// - `gestureRecognizerShouldBegin` — asked before either leaves `.possible`;
///   `strokeActive` (PencilKit's `canvasViewDidBeginUsingTool` …
///   `DidEndUsingTool`, or an eraser / lasso pan) refuses the pan / pinch for
///   the stroke itself, which the failure requirement alone does not cover
///   once the drawing recognizer has recognised.
class HnoteCanvasScrollView: UIScrollView {
  var strokeActive: () -> Bool = { false }
  var motionRefused: ((UIGestureRecognizer) -> Void)?
  /// Is `other` the drawing recognizer of a page currently in the document?
  var requiresFailureOf: (UIGestureRecognizer) -> Bool = { _ in false }
  /// How many times UIKit asked and was told "yes, wait for PencilKit"
  /// (`gestureReadout` shows it as `rqf=`; the `.anyInput` matrix case asserts
  /// it moves, which proves the lazy requirement is really consulted).
  private(set) var failureRequirementsAnswered = 0

  override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
    if gestureRecognizer === panGestureRecognizer || gestureRecognizer === pinchGestureRecognizer, strokeActive() {
      motionRefused?(gestureRecognizer)
      return false
    }
    return super.gestureRecognizerShouldBegin(gestureRecognizer)
  }

  /// `UIGestureRecognizerDelegate.gestureRecognizer(_:shouldRequireFailureOf:)`
  /// for the scroll view's own pan and pinch (UIKit made the scroll view their
  /// delegate; `UIScrollView` declares no implementation of this method in
  /// its interface, so this is declared by selector rather than `override`).
  /// Any pair that is not "our pan / pinch vs a live drawing recognizer" keeps
  /// UIKit's default answer: no requirement.
  @objc(gestureRecognizer:shouldRequireFailureOfGestureRecognizer:)
  func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRequireFailureOf other: UIGestureRecognizer) -> Bool {
    guard gestureRecognizer === panGestureRecognizer || gestureRecognizer === pinchGestureRecognizer else { return false }
    guard requiresFailureOf(other) else { return false }
    failureRequirementsAnswered += 1
    HnoteGestureLog.log("\(gestureRecognizer === panGestureRecognizer ? "pan" : "pinch") waits for PencilKit's drawing recognizer (\(HnotePageView.describe(other.state)))")
    return true
  }
}

/// A recognizer that never recognizes and never takes part in UIKit's
/// arbitration, attached to the ground view so it is told about every touch
/// under it (the PencilKit canvas included). It reads exactly one thing from
/// each touch — `UITouch.type` — and does two things with it: tells the ground
/// view the first time an Apple Pencil touches (`HnotePencilPresence`), and,
/// under `-RAVENH_GESTURE_LOG 1`, logs each touch's type next to the drawing
/// recognizer's state (plus, per touch sequence, how many move events UIKit
/// delivered and how far apart the fingers ended — what a pinch or pan was
/// really made of, so a short zoom can be told apart from a short gesture).
/// It decides nothing about panning or zooming.
final class HnoteTouchTypeWatcher: UIGestureRecognizer {
  var onPencilTouch: (() -> Void)?
  var describeState: () -> String = { "" }
  /// Move events seen since the first finger of the current sequence landed
  /// (gesture log only).
  private var movesInSequence = 0
  private var touchesDown = 0

  init() {
    super.init(target: nil, action: nil)
    cancelsTouchesInView = false
    delaysTouchesBegan = false
    delaysTouchesEnded = false
  }

  static func name(_ type: UITouch.TouchType) -> String {
    switch type {
    case .pencil: return "pencil"
    case .direct: return "direct"
    case .indirect: return "indirect"
    case .indirectPointer: return "pointer"
    @unknown default: return "other(\(type.rawValue))"
    }
  }

  private func log(_ phase: String, _ touches: Set<UITouch>, _ event: UIEvent, detail: String = "") {
    guard HnoteGestureLog.enabled else { return }
    let kinds = touches.map { Self.name($0.type) }.sorted().joined(separator: ",")
    HnoteGestureLog.log("touch \(phase) [\(kinds)]\(detail) \(describeState())")
  }

  /// How far apart the two outermost touches of `event` are, in the window
  /// (the pinch's own measure of the gesture), or nil with one finger.
  private func spread(_ event: UIEvent) -> CGFloat? {
    let points = (event.allTouches ?? []).filter { $0.phase != .cancelled }.map { $0.location(in: nil) }
    guard points.count >= 2 else { return nil }
    var best: CGFloat = 0
    for a in points { for b in points { best = max(best, hypot(a.x - b.x, a.y - b.y)) } }
    return best
  }

  override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
    if touches.contains(where: { $0.type == .pencil }) { onPencilTouch?() }
    if touchesDown == 0 { movesInSequence = 0 }
    touchesDown += touches.count
    log("began", touches, event, detail: spread(event).map { String(format: " spread=%.0f", $0) } ?? "")
  }
  override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) { movesInSequence += 1 }
  override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
    touchesDown = max(0, touchesDown - touches.count)
    log("ended", touches, event, detail: " moves=\(movesInSequence)" + (spread(event).map { String(format: " spread=%.0f", $0) } ?? ""))
  }
  override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) {
    touchesDown = max(0, touchesDown - touches.count)
    log("cancelled", touches, event, detail: " moves=\(movesInSequence)")
  }
  override func canBePrevented(by preventingGestureRecognizer: UIGestureRecognizer) -> Bool { false }
  override func canPrevent(_ preventedGestureRecognizer: UIGestureRecognizer) -> Bool { false }
}

/// Owns the whole multi-page hnote document: a native `UIScrollView` provides
/// pinch-zoom with focal-point anchoring and paging/panning with momentum and
/// positional rubber-band bounce, with one `HnotePageView` per page stacked
/// vertically inside it. the web side keeps owning data (queries, autosave,
/// drawing downloads) and only talks to this view via the `pages` prop and the
/// page-keyed async functions/events below — see the plan doc for the full split.
///
/// Layout is 100% Auto Layout, with no manual `.frame`/`.center` mutation
/// anywhere. Mixing manual frame/center writes with Auto Layout constraints on
/// the same view (`contentView` here) is a classic UIKit footgun: the
/// `translatesAutoresizingMaskIntoConstraints` implicit-constraint machinery
/// can end up fighting later manual geometry writes, each "fix" triggering
/// another layout pass — an unbounded layout loop that pegs the main thread
/// (this is what caused the app to hang and get killed by the watchdog).
/// Pinning `contentView` to `scrollView.contentLayoutGuide`/`frameLayoutGuide`
/// instead lets `scrollView.contentSize` fall out of the constraint solve
/// automatically, with no manual bookkeeping required.
@available(iOS 14.0, *)
public class TwozeroHnoteGroundView: ExpoView, UIScrollViewDelegate {
  let onImagesRestored = EventDispatcher()
  let onHistoryChanged = EventDispatcher()
  private let scrollView: HnoteCanvasScrollView
  private let contentView = UIView()
  /// Reads `UITouch.type` off every touch under the document: the first Pencil
  /// touch flips the drawing policy, and the gesture log names touch types.
  private let touchWatcher = HnoteTouchTypeWatcher()
  /// A Pencil stroke (or eraser / lasso pan) is in progress on some page.
  var isStrokeActive: Bool { pageViews.values.contains { $0.isInkingInProgress } }
  /// A live pinch that ended (or was cancelled) while a stroke was in progress:
  /// its zoom bake re-sets every page's drawing, so it waits for the Pencil to
  /// lift (`runDeferredMotionWork`). The scale UIKit reported at the end.
  private var deferredBakeScale: CGFloat?
  /// `settleWhenIdle` found a stroke in progress; retried when it ends.
  private var settleDeferredByStroke = false

  private(set) var pageViews: [String: HnotePageView] = [:]
  private var orderedPageIds: [String] = []
  private var pageConstraints: [NSLayoutConstraint] = []

  private var currentTool = "pen"
  private var currentColorHex = "#000000"
  private var currentStrokeWidth = 4.0
  private var currentNib = PenNib.fountain

  // Geometry, mirrored from the web side props — the web side's TS constants remain the single
  // source of truth; these are just the Swift-side copies forwarded down so
  // page layout here matches the toolbar/screen exactly.
  var pageAspectRatio: CGFloat = 8.5 / 11 { didSet { rebuildPageConstraints() } }
  var pageMargin: CGFloat = 16 { didSet { rebuildPageConstraints() } }
  var pageGap: CGFloat = 24 { didSet { rebuildPageConstraints() } }
  var minZoom: CGFloat = 0.5 {
    didSet {
      updateZoomBounds()
      // An infinite window is sized by how far one pinch can zoom out (see
      // `infiniteWindowSide`), so a new floor re-lays it out.
      if isInfinite, minZoom != oldValue { rebuildPageConstraints(); syncInfiniteWindow() }
    }
  }
  var maxZoom: CGFloat = 5.0 { didSet { updateZoomBounds() } }

  /// "pages" (default) stacks US-Letter pages; "infinite" is a Freeform-style
  /// boundless canvas (see "Infinite canvas" below). Fixed per notebook at
  /// creation — the web side never flips it on a mounted view.
  var layout: String = "pages" {
    didSet {
      guard layout != oldValue else { return }
      for pageView in pageViews.values { configureLayoutMode(pageView) }
      rebuildPageConstraints()
      syncInfiniteWindow()
    }
  }
  var isInfinite: Bool { layout == "infinite" }
  /// Page height ÷ page width for the current layout (an infinite window is square).
  private var pageHeightMultiplier: CGFloat { isInfinite ? 1 : 1 / pageAspectRatio }

  // MARK: Infinite canvas
  //
  // Apple Freeform model: the drawing lives in one boundless canvas space
  // (`HnotePageView.canvasOrigin` — natural points, negative allowed, persisted
  // as-is), and the single page view is a square WINDOW onto it, `infiniteWindowSide`
  // laid-out points on a side (three screens at 1×, more at a deeper baked zoom, so
  // the viewport fits through any one pinch with room to spare) with zero margins/gaps and no page chrome — it fills the note
  // area edge to edge in every direction. The window never grows; instead it
  // SLIDES: whenever the viewport drifts more than a sixth of the window from its
  // centre (`recenterInfiniteWindowIfNeeded`, per scroll frame), the window's
  // canvas origin moves by that drift and `contentOffset` moves back by the same
  // amount, so nothing on screen moves and there is never a reachable edge. A zoom
  // bake re-places the window around the focal point the same way. The page's
  // template and image layers are anchored to canvas space, so they stay put too.

  /// Laid-out side of the window, constant across rotation: three screens at
  /// 1× (the natural area it covers is side ÷ `committedZoom`), growing with the
  /// baked zoom so that ONE live pinch all the way down to `minZoom` (live scale
  /// `minZoom ÷ committedZoom`) still leaves the window at least 1.5 screens on
  /// a side. A fixed three screens shrank to a third of the viewport when the
  /// user pinched out from a baked 5× — UIScrollView then pins content smaller
  /// than its bounds to the top-left corner, so the canvas jumped away from
  /// the fingers and could not be panned until the release re-placed it.
  private var infiniteWindowSide: CGFloat {
    let s = UIScreen.main.bounds
    let pinchOutReach = committedZoom / max(minZoom, 0.01)
    return max(3, 1.5 * pinchOutReach) * max(s.width, s.height)
  }
  /// Canvas-space (natural) point at the window's top-left.
  private var infiniteOrigin: CGPoint = .zero
  /// Union of every window position so far plus the content: the canvas area
  /// made reachable, in natural points. What `canvasRect()` reports (self-test).
  private var infiniteReach: CGRect = .null
  /// Reentrancy guard for the window slide's own `contentOffset` write.
  private var isSlidingWindow = false
  /// Set once the window has been placed for the first time (so a later layout
  /// pass before any user motion can re-place it, e.g. on rotation, but a
  /// content load never yanks the viewport).
  private var infiniteWindowPlaced = false
  private var infinitePage: HnotePageView? { orderedPageIds.first.flatMap { pageViews[$0] } }
  /// The natural width an infinite canvas normalises image geometry against —
  /// the Letter-page width #80 shipped (screen min − 2 × its 16pt page margin),
  /// so images on existing infinite notes keep their size and place. A fixed
  /// constant, NOT `pageMargin`: the web side now sends 0 margins for an
  /// infinite canvas because there is no page chrome to inset.
  private var infiniteUnitWidth: CGFloat { stableContentWidth - 2 * 16 }

  /// Fixed base content width = the screen's SMALLER dimension, so the page is
  /// the SAME width in portrait and landscape. The page must NOT resize on
  /// rotation: PencilKit strokes are absolute coordinates, so a page that
  /// narrows on landscape→portrait clips ink beyond the new right/bottom edge.
  /// `committedZoom` (crisp-zoom bake) multiplies this on top, so zoom still
  /// enlarges the layout — only the rotation base is stable. (min is stable
  /// across rotations; the live `bounds.width` is NOT.)
  private var stableContentWidth: CGFloat {
    let s = UIScreen.main.bounds
    return min(s.width, s.height)
  }

  /// A paged notebook's page width at zoom 1 (natural points, the drawing's
  /// base coordinates): rotation-invariant, like `stableContentWidth`.
  private var pageNaturalWidth: CGFloat { stableContentWidth - pageMargin * 2 }
  /// The paged resting fit for the current viewport (`PageFit`): the page is
  /// `minimumPageWidthFraction` of the viewport's width, centred, its top flush
  /// under the tool bar.
  private var fitZoom: CGFloat { PageFit.zoom(viewportWidth: bounds.width, pageWidth: pageNaturalWidth) }
  /// The bottom of the zoom range: the fit for a paged notebook (a pinch past it
  /// rubber-bands back), `minZoom` for the infinite canvas.
  private var zoomFloor: CGFloat { isInfinite || bounds.width <= 0 ? minZoom : fitZoom }
  /// The top of the zoom range (never below the floor, even on a huge viewport).
  private var zoomCeiling: CGFloat { max(maxZoom, zoomFloor) }
  /// The viewport width the paged fit was last applied for (`refitIfNeeded`);
  /// nil until the first layout with a real size.
  private var fittedViewportWidth: CGFloat?
  /// A resize arrived during a gesture or stroke: re-fit once it is over.
  private var refitDeferred = false

  private var activePageIndex = -1
  private var didTriggerOverscrollCreate = false
  // Set while the pull is past the threshold AND the finger is still down;
  // page creation only fires on finger-lift (`scrollViewDidEndDragging`), so
  // pulling past then swiping back up before releasing cancels it — GoodNotes
  // "release to add" semantics, not "cross the line to add".
  private var pullArmedForCreate = false
  // Rubber-band pull distance (screen points) past the last page's bottom that
  // arms page creation. 260 was effectively unreachable — a bottom-edge
  // rubber-band tops out well before that even on a hard drag — so a page never
  // got created. 120 is a firm-but-reachable pull.
  private let overscrollCreatePageThreshold: CGFloat = 120
  private var hasUserScrolledOrZoomed = false

  // Pull-to-add-page affordance, revealed in the dark area exposed when the user
  // rubber-band-pulls past the last page. Sits BEHIND the (transparent) scroll
  // view so the pulled-away pages uncover it. `didArmPullToAdd` mirrors
  // `didTriggerOverscrollCreate` for the visual phase 1 → phase 2 flip.
  private let pullToAddContainer = UIView()
  private let pullToAddIcon = UIImageView()
  private let pullToAddLabel = UILabel()
  private var didArmPullToAdd = false

  // Crisp zoom is achieved by BAKING the zoom into layout on gesture release
  // rather than leaving the scroll view's CALayer transform to bitmap-scale the
  // 1× PencilKit render (confirmed on Apple Dev Forums — bumping
  // contentScaleFactor/contentsScale does NOT make PencilKit re-tile). On release
  // `committedZoom` folds the pinch into (a) the page LAYOUT (pages grow) and
  // (b) each page canvas's OWN zoom (`HnotePageView.setDisplayScale` sets the
  // `PKCanvasView`'s `zoomScale`, so the ink grows WITH the page and re-renders at
  // native resolution while the `PKDrawing` stays in page coordinates, never
  // re-set). `scrollView.zoomScale` carries only the LIVE in-flight pinch
  // (a fast, blurry transform) on top, reset to 1 in `scrollViewDidEndZooming`.
  private var committedZoom: CGFloat = 1
  /// True only while `bakeZoomIntoLayout` is mutating zoom/constraints/offset.
  /// Resetting `zoomScale` and `contentOffset` fires reentrant
  /// `scrollViewDidZoom`/`scrollViewDidScroll` callbacks mid-bake; letting them
  /// run their centering/active-page/overscroll work against the half-updated
  /// state is what made the release visibly stutter, so they early-return while
  /// this is set (the bake reasserts the final state itself).
  private var isBakingZoom = false
  /// The post-bake settle spring, driven per-frame by a `CADisplayLink` rather than
  /// `UIView.animate`. THIS DISTINCTION IS THE WHOLE FIX and must not be "simplified"
  /// back into a UIView animation: `UIView.animate` on `contentOffset` is a Core
  /// Animation, i.e. it runs on the RENDER SERVER — and PencilKit draws its ink into
  /// a `CAMetalLayer` that presents out-of-band with CA transactions
  /// (`presentsWithTransaction == false`), so the ink lands a frame behind the page
  /// for the whole animation. That is the "strokes lag behind the page on the
  /// snap-back" glitch, confirmed on device: the instant-clamp build had no glitch
  /// but yanked the focal point; the `UIView.animate` build felt right but glitched.
  /// Writing `contentOffset` per frame on the MAIN THREAD is the same mechanism as
  /// finger tracking and UIKit's own rubber-band — both confirmed lag-free — so this
  /// gives the identical spring motion with no render-server involvement.
  private var settleLink: CADisplayLink?
  /// Does the content follow the finger during a drag? (`PanFollow`, the
  /// gesture matrix's "no barriers" measurement, read back as `follow=`.)
  private(set) var panFollow = PanFollow()
  private var panFollowNeedsRebase = false
  private var settleFrom: CGPoint = .zero
  private var settleTo: CGPoint = .zero
  private var settleStart: CFTimeInterval = 0
  /// Settle duration in seconds — matches the old 0.25s `.curveEaseOut`. Tunable:
  /// lower = snappier, higher = floatier.
  private let settleDuration: CFTimeInterval = 0.25
  /// Single source of truth for "a settle is in flight".
  private var isSettlingOffset: Bool { settleLink != nil }
  /// A frozen snapshot of the page laid OVER the scroll view during a zoom bake,
  /// cross-faded out once PencilKit has re-rendered the rescaled drawing — hides
  /// the 1–2 frame blank flash that a `PKDrawing` swap causes (PencilKit discards
  /// its tiles and re-renders asynchronously). Because the bake is visually
  /// seamless (same size/position), the snapshot stays aligned with the crisp
  /// result underneath, so fading it reads as "sharpening", never a blink.
  private var zoomCoverView: UIView?
  /// The `contentOffset` at which `zoomCoverView` is pixel-aligned with the page
  /// underneath (i.e. the offset the bake settles it to). A snapshot cover is a
  /// FROZEN copy of the page, so if the content moves while it sits still it reads
  /// as a ghost trailing the page — the pan+zoom symptom. Rather than delete the
  /// cover on motion (which re-exposes the PencilKit re-render flash the cover
  /// exists to hide), `scrollViewDidScroll` translates it by the offset delta from
  /// this anchor, keeping it locked to the page for the whole fade.
  private var coverAnchorOffset: CGPoint = .zero
  /// The `contentView` width = viewport × `committedZoom`, rebuilt whenever the
  /// baked zoom changes so the whole document's laid-out size scales uniformly.
  private var contentWidthConstraint: NSLayoutConstraint?

  let onDrawingChanged = EventDispatcher()
  let onActivePageChange = EventDispatcher()
  let onRequestCreatePage = EventDispatcher()
  let onPageLongPress = EventDispatcher()
  let onImageTransformChanged = EventDispatcher()
  let onSelectionScreenshot = EventDispatcher()
  let onImageDeleteRequested = EventDispatcher()
  let onRequestPenTool = EventDispatcher()
  let onPasteImage = EventDispatcher()
  /// `{ pageId, state: "loading" | "ready" | "failed", ready: Bool, elapsedMs,
  /// pagesReady, pagesTotal }` for the WHOLE notebook (`notebookLoadProgress()`;
  /// `pageId` is the page under the viewport) — the notebook screen's load
  /// gate and progress bar. Fired whenever any page's `HnotePageView.loadState`
  /// changes, after the layout pass that produced the change (so a "ready" is
  /// never heard before the strokes could be drawn).
  let onReadyChanged = EventDispatcher()
  /// The last `(pageId, state)` reported through `onReadyChanged`.
  private var reportedReadyState: (pageId: String, state: String, ready: Int, total: Int)?
  private var readyReportScheduled = false
  private let openedAt = CFAbsoluteTimeGetCurrent()

  public required init(appContext: AppContext? = nil) {
    scrollView = HnoteCanvasScrollView()
    super.init(appContext: appContext)
    backgroundColor = CanvasPalette.current.ground
    setupScrollView()
  }

  #if DEBUG
  private init(testScrollView: HnoteCanvasScrollView) {
    scrollView = testScrollView
    super.init(appContext: nil)
    setupScrollView()
  }

  /// Runs against the real scroll view, layout, snapshot fade and display link.
  /// Flags stand in for touches so timing regressions are reproducible headlessly.
  /// A scroll view whose touch-state flags can be set by a test, so the
  /// gesture-dependent paths (`hasNativeMotion`) run without real touches.
  final class MotionScrollView: HnoteCanvasScrollView {
    var simulatedPinch = false
    var simulatedDrag = false
    var simulatedTracking = false
    var simulatedDeceleration = false
    override var isZooming: Bool { simulatedPinch || super.isZooming }
    override var isDragging: Bool { simulatedDrag || super.isDragging }
    override var isTracking: Bool { simulatedTracking || super.isTracking }
    override var isDecelerating: Bool { simulatedDeceleration || super.isDecelerating }
  }
  /// Stands in as the delegate while a test sets `zoomScale`, so the programmatic
  /// set's own delegate callbacks don't run the ground view's release path.
  final class ZoomStagingDelegate: NSObject, UIScrollViewDelegate {
    let zoomView: UIView
    init(_ view: UIView) { zoomView = view }
    func viewForZooming(in scrollView: UIScrollView) -> UIView? { zoomView }
  }

  @MainActor static func motionSelfTest(in host: UIView) async throws -> [String] {
    let scroll = MotionScrollView()
    let ground = TwozeroHnoteGroundView(testScrollView: scroll)
    ground.frame = CGRect(x: 0, y: 0, width: 834, height: 1050)
    host.addSubview(ground)
    defer { ground.stopSettle(); ground.removeZoomCover(); ground.removeFromSuperview() }
    ground.setPages([HnotePageRecord(json: ["id": "motion-test", "template": "lined"])])
    ground.layoutIfNeeded()
    var checks: [String] = []
    func check(_ condition: Bool, _ name: String) throws {
      guard condition else { throw NSError(domain: "HnoteMotionSelfTest", code: 1, userInfo: [NSLocalizedDescriptionKey: name]) }
      checks.append(name)
    }
    func near(_ a: CGPoint, _ b: CGPoint) -> Bool { hypot(a.x - b.x, a.y - b.y) < 0.5 }
    func zoom(_ scale: CGFloat, rubberBand: Bool = true) {
      // Programmatic setZoomScale sends delegate notifications of its own;
      // exercise the user-release path explicitly after staging the live scale.
      let stagingDelegate = ZoomStagingDelegate(ground.contentView)
      scroll.delegate = stagingDelegate
      // A live pinch overshoots the floor (`bouncesZoom`, the rubber band); a
      // programmatic set would clamp, so stage the overshoot explicitly.
      if rubberBand { scroll.minimumZoomScale = min(scroll.minimumZoomScale, scale) }
      scroll.zoomScale = scale
      scroll.contentOffset = CGPoint(x: 70, y: 90)
      scroll.delegate = ground
    }

    ground.scrollViewWillBeginZooming(scroll, with: ground.contentView)
    scroll.simulatedPinch = true
    let insetBefore = scroll.contentInset
    zoom(0.6)
    try check(abs(scroll.zoomScale - 0.6) < 0.001, "motion test stages a real UIScrollView zoom transform")
    let offsetBefore = scroll.contentOffset
    ground.setNeedsLayout()
    ground.layoutIfNeeded()
    try check(scroll.contentInset == insetBefore && near(scroll.contentOffset, offsetBefore), "layout during a pinch preserves insets and finger position")
    scroll.simulatedPinch = false

    scroll.simulatedDeceleration = true
    ground.scrollViewDidEndZooming(scroll, with: ground.contentView, atScale: scroll.zoomScale)
    let nativeOffset = scroll.contentOffset
    try await Task.sleep(nanoseconds: 220_000_000)
    try check(!ground.isSettlingOffset && near(scroll.contentOffset, nativeOffset), "zoom release never starts a second spring during native deceleration")
    scroll.simulatedDeceleration = false
    ground.scrollViewDidEndDecelerating(scroll)
    try await Task.sleep(nanoseconds: 360_000_000)
    try check(near(scroll.contentOffset, ground.clampedOffset(scroll.contentOffset)), "document settles to its current centered bounds after native motion")

    zoom(0.85)
    ground.scrollViewDidEndZooming(scroll, with: ground.contentView, atScale: scroll.zoomScale)
    let from = scroll.contentOffset
    try await Task.sleep(nanoseconds: 70_000_000)
    try check(!near(scroll.contentOffset, from), "recentering starts promptly without waiting for the snapshot fade")
    scroll.simulatedTracking = true
    scroll.simulatedDrag = true
    ground.scrollViewWillBeginDragging(scroll)
    scroll.contentOffset = CGPoint(x: -65, y: 85)
    let held = scroll.contentOffset
    try await Task.sleep(nanoseconds: 300_000_000)
    try check(!ground.isSettlingOffset && near(scroll.contentOffset, held), "a new drag cancels recentering without a delayed fade callback pulling it back")
    scroll.simulatedTracking = false
    scroll.simulatedDrag = false
    ground.scrollViewDidEndDragging(scroll, willDecelerate: false)
    try await Task.sleep(nanoseconds: 360_000_000)
    try check(near(scroll.contentOffset, ground.clampedOffset(scroll.contentOffset)), "interrupted zoom settles cleanly after finger release")

    zoom(1.1)
    ground.scrollViewDidEndZooming(scroll, with: ground.contentView, atScale: scroll.zoomScale)
    try await Task.sleep(nanoseconds: 60_000_000)
    scroll.simulatedTracking = true
    let touched = scroll.contentOffset
    try await Task.sleep(nanoseconds: 80_000_000)
    try check(near(scroll.contentOffset, touched), "a touch pauses recentering before it becomes a drag")
    scroll.simulatedTracking = false
    try await Task.sleep(nanoseconds: 360_000_000)
    try check(near(scroll.contentOffset, ground.clampedOffset(scroll.contentOffset)), "releasing a touch without dragging still finishes recentering")

    // A second pinch can begin while the first page snapshot is fading.
    zoom(1.2)
    ground.scrollViewDidEndZooming(scroll, with: ground.contentView, atScale: scroll.zoomScale)
    scroll.simulatedPinch = true
    ground.scrollViewWillBeginZooming(scroll, with: ground.contentView)
    scroll.contentOffset = CGPoint(x: 40, y: 60)
    let pinched = scroll.contentOffset
    try await Task.sleep(nanoseconds: 300_000_000)
    try check(!ground.isSettlingOffset && near(scroll.contentOffset, pinched), "an interrupted snapshot cannot restart recentering during the next pinch")
    scroll.simulatedPinch = false

    // A deep zoom-out must keep the same visible page size through the crisp
    // bake and recenter, including after an earlier zoom has been baked in.
    func visibleWidth() -> CGFloat { ground.contentView.convert(ground.contentView.bounds, to: ground).width }
    for startingScale: CGFloat in [1, 3, 1] {
      ground.scrollViewWillBeginZooming(scroll, with: ground.contentView)
      zoom(startingScale)
      ground.scrollViewDidEndZooming(scroll, with: ground.contentView, atScale: scroll.zoomScale)
      try await Task.sleep(nanoseconds: 360_000_000)
      ground.scrollViewWillBeginZooming(scroll, with: ground.contentView)
      scroll.simulatedPinch = true
      zoom(0.01, rubberBand: false)
      // Round 4: the paged floor is the fit — the page is
      // `PageFit.minimumPageWidthFraction` of the viewport, centred.
      let minimumWidth = ground.fitZoom * ground.pageNaturalWidth
      try check(abs(minimumWidth - ground.bounds.width * PageFit.minimumPageWidthFraction) < 0.5, "the paged minimum zoom is the fit: the page is the minimum fraction of the viewport's width")
      try check(abs(visibleWidth() - minimumWidth) < 0.5, "deep zoom-out reaches the minimum page size from live scale \(startingScale)")
      scroll.simulatedPinch = false
      ground.scrollViewDidEndZooming(scroll, with: ground.contentView, atScale: scroll.zoomScale)
      try check(abs(visibleWidth() - minimumWidth) < 0.5, "minimum zoom bake preserves visible page size from live scale \(startingScale)")
      try await Task.sleep(nanoseconds: 70_000_000)
      try check(abs(visibleWidth() - minimumWidth) < 0.5, "page does not grow back while recentering from live scale \(startingScale)")
      try await Task.sleep(nanoseconds: 300_000_000)
      try check(abs(visibleWidth() - minimumWidth) < 0.5 && near(scroll.contentOffset, ground.clampedOffset(scroll.contentOffset)), "deep zoom-out finishes centered at the minimum size from live scale \(startingScale)")
    }
    return checks
  }

  /// The zoom-out contract (round 3): a paged document's floor is the FIT — it
  /// opens spanning the viewport's width with its top flush under the bar; a
  /// pinch past it is a rubber band (centred across, hanging from the top on
  /// every frame, with and without a two-finger pan inside the pinch) that
  /// releases back to the fit; a drag away springs back; a rotation re-fits.
  /// Above fit nothing changed: a drag inside the content stays where the
  /// finger left it, and a rotation keeps the zoom. The infinite canvas has
  /// no centre: its window always covers the viewport, pans move the canvas 1:1
  /// (sliding the window underneath past the threshold), and one pinch from a
  /// baked 3×/5× reaches the floor with the window still covering the viewport.
  @MainActor static func zoomOutPanSelfTest(in host: UIView) async throws -> [String] {
    var checks: [String] = []
    func check(_ condition: Bool, _ name: String) throws {
      guard condition else { throw NSError(domain: "HnoteZoomOutPanSelfTest", code: 1, userInfo: [NSLocalizedDescriptionKey: name]) }
      checks.append(name)
    }
    func near(_ a: CGFloat, _ b: CGFloat, _ tolerance: CGFloat = 0.75) -> Bool { abs(a - b) < tolerance }
    func near(_ a: CGPoint, _ b: CGPoint) -> Bool { near(a.x, b.x) && near(a.y, b.y) }

    for layout in ["pages", "infinite"] {
      let scroll = MotionScrollView()
      let ground = TwozeroHnoteGroundView(testScrollView: scroll)
      // As wide as the page itself (`stableContentWidth` = the screen's short
      // side, so this holds on every device, not just an 834pt iPad) and taller
      // than a 0.6× page, so the zoomed-out page has room on both axes.
      ground.frame = CGRect(x: 0, y: 0, width: ground.stableContentWidth, height: ground.stableContentWidth * (layout == "pages" ? 1.6 : 1.26))
      host.addSubview(ground)
      defer { ground.stopSettle(); ground.removeZoomCover(); ground.removeFromSuperview() }
      ground.layout = layout
      ground.setPages([HnotePageRecord(json: ["id": "zoom-out-pan-\(layout)", "template": "blank"])])
      ground.layoutIfNeeded()
      let staging = ZoomStagingDelegate(ground.contentView)

      /// The document's on-screen margins (viewport edge → document edge) on
      /// each axis, from the live geometry: the document's origin is at
      /// `-contentOffset` in the viewport and it is `expectedContentSize` big.
      func margins() -> (left: CGFloat, right: CGFloat, top: CGFloat, bottom: CGFloat) {
        let size = ground.expectedContentSize()
        let offset = scroll.contentOffset
        return (-offset.x, scroll.bounds.width - size.width + offset.x, -offset.y, scroll.bounds.height - size.height + offset.y)
      }
      /// Stages `scale` as the live pinch transform the way UIKit's focal maths
      /// would — leaving the offset wherever `offset` says (off-centre) — then
      /// delivers the pinch frame to the ground view.
      func pinchFrame(to scale: CGFloat, offset: CGPoint) {
        scroll.delegate = staging
        scroll.zoomScale = scale
        scroll.contentOffset = offset
        scroll.delegate = ground
        ground.scrollViewDidZoom(scroll)
      }
      /// One finger drag by (dx, dy) that ends without momentum, then a wait for
      /// any settle the release could start.
      func drag(_ dx: CGFloat, _ dy: CGFloat) async throws {
        scroll.simulatedTracking = true
        scroll.simulatedDrag = true
        ground.scrollViewWillBeginDragging(scroll)
        scroll.contentOffset = CGPoint(x: scroll.contentOffset.x + dx, y: scroll.contentOffset.y + dy)
        scroll.simulatedTracking = false
        scroll.simulatedDrag = false
        ground.scrollViewDidEndDragging(scroll, willDecelerate: false)
        try await Task.sleep(nanoseconds: 320_000_000)
      }

      let target: CGFloat = 0.6
      if layout == "pages" {
        // Round 4: the paged floor is the FIT — the page is
        // `PageFit.minimumPageWidthFraction` of the viewport's width, centred
        // with equal side margins, its top flush under the tool bar (offset 0,
        // no inset above), a short document's slack below it. A pinch past it
        // is a rubber band.
        func fitDescription() -> String? {
          let m = margins()
          let fit = ground.fitZoom
          let side = scroll.bounds.width * (1 - PageFit.minimumPageWidthFraction) / 2
          if !near(ground.committedZoom, fit, 0.001) { return "committed \(ground.committedZoom) ≠ fit \(fit)" }
          if !near(ground.expectedContentSize().width, scroll.bounds.width * PageFit.minimumPageWidthFraction, 0.5) { return "page \(ground.expectedContentSize().width)pt ≠ \(PageFit.minimumPageWidthFraction) × viewport \(scroll.bounds.width)pt" }
          if !near(m.left, side, 0.5) || !near(m.right, side, 0.5) || !near(m.top, 0, 0.5) || scroll.contentInset.top != 0 { return "margins left \(m.left) right \(m.right) (want \(side)) top \(m.top) inset top \(scroll.contentInset.top)" }
          return nil
        }
        /// Mid-pinch below fit: centred across, hanging from the top.
        func hangingDescription() -> String? {
          let size = ground.expectedContentSize()
          let m = margins()
          if size.width <= scroll.bounds.width + 0.5, !near(m.left, m.right, 0.501) { return "left \(m.left) ≠ right \(m.right)" }
          if size.height <= scroll.bounds.height + 0.5, !near(m.top, 0, 0.501) || scroll.contentInset.top != 0 { return "top margin \(m.top) (inset \(scroll.contentInset.top))" }
          return nil
        }
        func rubberPinchFrame(to scale: CGFloat, offset: CGPoint) {
          scroll.minimumZoomScale = min(scroll.minimumZoomScale, scale)
          pinchFrame(to: scale, offset: offset)
        }
        try check(scroll.alwaysBounceVertical && !scroll.alwaysBounceHorizontal && scroll.bouncesZoom, "\(layout): a fitting page is elastic vertically, inert horizontally, zoom rubber-bands past its limits")
        try check(fitDescription() == nil, "\(layout): the page opens at the fit — centred, top flush under the bar (\(fitDescription() ?? ""))")
        try check(near(scroll.minimumZoomScale, 1, 0.001), "\(layout): at the fit the live pinch floor is the fit itself")
        let rest = scroll.contentOffset

        // Pinching past the fit (the rubber band): on every frame the shrinking
        // page stays centred across and hangs from the top, whatever the focal
        // maths and a two-finger pan inside the pinch do.
        ground.scrollViewWillBeginZooming(scroll, with: ground.contentView)
        scroll.simulatedPinch = true
        for (scale, stray) in [(CGFloat(0.9), CGPoint(x: 0, y: -10)), (0.75, CGPoint(x: -80, y: 40)), (0.6, CGPoint(x: 30, y: -200)), (0.5, CGPoint(x: -150, y: -150))] {
          rubberPinchFrame(to: scale, offset: stray)
          try check(hangingDescription() == nil, "\(layout): mid-pinch at \(scale)× of the fit the page is centred across and hangs from the top (\(hangingDescription() ?? ""))")
          scroll.contentOffset = CGPoint(x: scroll.contentOffset.x + 60, y: scroll.contentOffset.y - 45)
          ground.scrollViewDidScroll(scroll)
          try check(hangingDescription() == nil, "\(layout): a two-finger pan inside the pinch at \(scale)× leaves it there (\(hangingDescription() ?? ""))")
        }
        rubberPinchFrame(to: target, offset: CGPoint(x: -20, y: -20))
        scroll.simulatedPinch = false
        // The fingers lift below the floor: UIKit's zoom bounce (`bouncesZoom`)
        // springs the live scale back to the minimum frame by frame (each one a
        // `scrollViewDidZoom`) and only then reports the end, at that scale.
        let floorScale = ground.zoomFloor / ground.committedZoom
        for step in stride(from: target, to: floorScale, by: 0.1) { pinchFrame(to: step, offset: scroll.contentOffset) }
        scroll.minimumZoomScale = floorScale
        pinchFrame(to: floorScale, offset: scroll.contentOffset)
        try check(hangingDescription() == nil, "\(layout): the zoom bounce back to the fit keeps the page hanging from the top (\(hangingDescription() ?? ""))")
        ground.scrollViewDidEndZooming(scroll, with: ground.contentView, atScale: scroll.zoomScale)
        try await Task.sleep(nanoseconds: 360_000_000)
        try check(!ground.isSettlingOffset && near(scroll.zoomScale, 1, 0.001), "\(layout): the zoom-out release has settled")
        try check(fitDescription() == nil && near(scroll.contentOffset, rest), "\(layout): released below the fit, the page rubber-bands back to the fit (\(fitDescription() ?? ""))")

        // Drag away in every direction: a rubber band that springs back to the fit.
        for (name, dx, dy) in [("right", CGFloat(-120), CGFloat(0)), ("left", 120, 0), ("down", 0, -160), ("up", 0, 160), ("diagonally", -120, 160)] as [(String, CGFloat, CGFloat)] {
          scroll.simulatedTracking = true
          scroll.simulatedDrag = true
          ground.scrollViewWillBeginDragging(scroll)
          scroll.contentOffset = CGPoint(x: rest.x + dx, y: rest.y + dy)
          ground.setNeedsLayout()
          ground.layoutIfNeeded()
          try check(near(scroll.contentOffset, CGPoint(x: rest.x + dx, y: rest.y + dy)), "\(layout): dragging \(name) at the fit moves the page under the finger")
          scroll.simulatedTracking = false
          scroll.simulatedDrag = false
          ground.scrollViewDidEndDragging(scroll, willDecelerate: false)
          try await Task.sleep(nanoseconds: 320_000_000)
          try check(near(scroll.contentOffset, rest) && fitDescription() == nil, "\(layout): after a drag \(name) the page springs back to the fit (\(fitDescription() ?? ""))")
        }

        // Rotation / Stage Manager: the page re-fits the new width, top flush.
        let portrait = ground.frame
        ground.frame = CGRect(x: 0, y: 0, width: portrait.height, height: portrait.width)
        ground.layoutIfNeeded()
        try check(fitDescription() == nil, "\(layout): rotating to landscape re-fits the page to the new width, top under the bar (\(fitDescription() ?? ""))")
        ground.frame = portrait
        ground.layoutIfNeeded()
        try check(fitDescription() == nil && near(scroll.contentOffset, rest), "\(layout): rotating back restores the portrait fit (\(fitDescription() ?? ""))")

        // Above fit nothing changed: pinch in to 3× the fit (overflowing both
        // axes even at the 0.65 fit) and a drag inside the content stays where the finger left it.
        let twice = 3 * ground.fitZoom
        ground.scrollViewWillBeginZooming(scroll, with: ground.contentView)
        scroll.simulatedPinch = true
        pinchFrame(to: twice / ground.committedZoom, offset: CGPoint(x: 100, y: 120))
        try check(near(scroll.contentOffset, CGPoint(x: 100, y: 120)), "\(layout): above fit the pinch's own focal position is left alone")
        scroll.simulatedPinch = false
        ground.scrollViewDidEndZooming(scroll, with: ground.contentView, atScale: scroll.zoomScale)
        try await Task.sleep(nanoseconds: 360_000_000)
        try check(near(ground.committedZoom, twice, 0.001) && scroll.contentInset == .zero, "\(layout): baked 3× the fit with no insets")
        for (name, dx, dy) in [("right", CGFloat(-90), CGFloat(0)), ("down", 0, -110), ("left", 90, 0), ("up", 0, 110)] {
          let before = scroll.contentOffset
          try await drag(dx, dy)
          let expected = CGPoint(x: before.x + dx, y: before.y + dy)
          try check(near(ground.clampedOffset(expected), expected), "\(layout): a pan \(name) by \(Int(abs(dx + dy))) points lands inside the content at 3× the fit")
          try check(near(scroll.contentOffset, expected), "\(layout): the pan \(name) stays where the finger left it at 3× the fit")
        }
        // Zoomed in, a rotation keeps the zoom (it is above the new fit too).
        let zoomed = ground.committedZoom
        ground.frame = CGRect(x: 0, y: 0, width: portrait.height, height: portrait.width)
        ground.layoutIfNeeded()
        try check(near(ground.committedZoom, max(zoomed, ground.fitZoom), 0.001), "\(layout): a zoomed-in page keeps its zoom across a rotation")
        ground.frame = portrait
        ground.layoutIfNeeded()
        continue
      }

      // Infinite: pinch out to 0.6× about the viewport centre (where the window
      // was placed) and release.
      let centreBefore = scroll.convert(CGPoint(x: scroll.bounds.midX, y: scroll.bounds.midY), to: ground.contentView)
      ground.scrollViewWillBeginZooming(scroll, with: ground.contentView)
      scroll.simulatedPinch = true
      pinchFrame(to: target, offset: CGPoint(x: centreBefore.x * target - scroll.bounds.width / 2, y: centreBefore.y * target - scroll.bounds.height / 2))
      scroll.simulatedPinch = false
      ground.scrollViewDidEndZooming(scroll, with: ground.contentView, atScale: scroll.zoomScale)
      try await Task.sleep(nanoseconds: 360_000_000)
      try check(near(ground.committedZoom, target, 0.001) && near(scroll.zoomScale, 1, 0.001), "\(layout): pinching to 0.6× bakes a 0.6× document")
      try check(!ground.isSettlingOffset, "\(layout): the zoom-out release has settled")
      let size = ground.expectedContentSize()
      try check(scroll.contentInset == .zero && size.width > scroll.bounds.width * 1.4 && size.height > scroll.bounds.height * 1.4, "\(layout): the 0.6× window still covers the viewport with room to spare")
      let travel = ground.infiniteWindowSide / 6 - 2

      for (name, dx, dy) in [("right", -travel, 0), ("left", travel, 0), ("down", 0, -travel), ("up", 0, travel)] as [(String, CGFloat, CGFloat)] {
        let before = scroll.contentOffset
        let centreBefore = ground.currentInfiniteViewport()?.center
        try await drag(dx, dy)
        let expected = CGPoint(x: before.x + dx, y: before.y + dy)
        try check(near(ground.clampedOffset(expected), expected), "\(layout): a pan \(name) by \(Int(abs(dx + dy))) points lands inside the valid range at 0.6×")
        try check(near(scroll.contentOffset, expected), "\(layout): the pan \(name) stays where the finger left it at 0.6×")
        if let centreBefore, let centreAfter = ground.currentInfiniteViewport()?.center {
          try check(near(centreAfter.x - centreBefore.x, dx / target) && near(centreAfter.y - centreBefore.y, dy / target), "\(layout): the canvas point under the centre moved by the pan \(name) ÷ zoom")
        }
        // Back to where it started so each direction is measured from the centre.
        try await drag(-dx, -dy)
        try check(near(scroll.contentOffset, before), "\(layout): panning back from \(name) returns exactly")
      }

      // Beyond the slide threshold the window moves under the viewport instead
      // of the offset running out: the offset returns near the window centre,
      // and the canvas point under the screen centre still travelled the pan.
      let centreBeforeFar = ground.currentInfiniteViewport()!.center
      let far = ground.infiniteWindowSide / 3
      try await drag(-far, -far)
      let centreAfterFar = ground.currentInfiniteViewport()!.center
      try check(near(centreAfterFar.x - centreBeforeFar.x, -far / target) && near(centreAfterFar.y - centreBeforeFar.y, -far / target), "\(layout): a pan past the slide threshold still moves the canvas by the dragged distance ÷ zoom")
      let drift = CGPoint(x: scroll.contentOffset.x + scroll.bounds.width / 2 - ground.infiniteWindowSide / 2, y: scroll.contentOffset.y + scroll.bounds.height / 2 - ground.infiniteWindowSide / 2)
      try check(abs(drift.x) <= ground.infiniteWindowSide / 6 + 1 && abs(drift.y) <= ground.infiniteWindowSide / 6 + 1, "\(layout): the window slid back under the viewport after the long pan")

      // Zoom IN first (bake 3×), then one pinch all the way out to the floor:
      // the window must still cover the viewport mid-pinch, or UIScrollView
      // pins it to the top-left corner and the fingers lose the canvas.
      for bakeTo in [CGFloat(3), CGFloat(5)] {
        ground.scrollViewWillBeginZooming(scroll, with: ground.contentView)
        scroll.delegate = staging; scroll.zoomScale = bakeTo / ground.committedZoom; scroll.delegate = ground
        ground.scrollViewDidEndZooming(scroll, with: ground.contentView, atScale: scroll.zoomScale)
        try await Task.sleep(nanoseconds: 360_000_000)
        try check(near(ground.committedZoom, bakeTo, 0.001), "\(layout): baked \(Int(bakeTo))× before pinching out")
        ground.scrollViewWillBeginZooming(scroll, with: ground.contentView)
        scroll.simulatedPinch = true
        scroll.delegate = staging; scroll.zoomScale = scroll.minimumZoomScale; scroll.delegate = ground
        let live = ground.expectedContentSize()
        try check(near(ground.committedZoom * scroll.zoomScale, ground.minZoom, 0.001), "\(layout): one pinch from \(Int(bakeTo))× reaches the minimum zoom")
        try check(live.width >= scroll.bounds.width * 1.4 && live.height >= scroll.bounds.height * 1.4, "\(layout): the window still covers the viewport at the bottom of a pinch from \(Int(bakeTo))× (\(Int(live.width))×\(Int(live.height)))")
        scroll.simulatedPinch = false
        ground.scrollViewDidEndZooming(scroll, with: ground.contentView, atScale: scroll.zoomScale)
        try await Task.sleep(nanoseconds: 360_000_000)
        try check(near(ground.committedZoom, ground.minZoom, 0.001) && ground.expectedContentSize().width >= scroll.bounds.width * 1.4, "\(layout): the release bakes the minimum zoom with a full window")
      }
    }
    return checks
  }

  /// The pencil guard, end to end against the real recognizers and delegate
  /// path: the scroll view's pan and pinch are finger-only and require every
  /// live page's PencilKit drawing recognizer to fail (answered to UIKit per
  /// attempt, so a deleted page is released with its canvas and leaves no
  /// requirement behind); while a stroke is in progress
  /// (PencilKit's own `canvasViewDidBeginUsingTool`) a pan or pinch is refused
  /// before it begins and the offset / zoom / infinite window do not move, a
  /// zoom bake and settle wait for the Pencil to lift and then run; once the
  /// stroke ends a one- or two-finger pan moves the document again at once; a
  /// stroke beginning mid-pan stops the pan where it is. Also the
  /// Pencil-presence drawing policy (and the pan finger count that follows
  /// it), against a throwaway `UserDefaults` suite. Nothing here (or in the
  /// code it exercises) reads a contact radius or a landing time.
  @MainActor static func pencilGuardSelfTest(in host: UIView) async throws -> [String] {
    var checks: [String] = []
    func check(_ condition: Bool, _ name: String) throws {
      guard condition else { throw NSError(domain: "HnotePencilGuardSelfTest", code: 1, userInfo: [NSLocalizedDescriptionKey: name]) }
      checks.append(name)
    }
    func near(_ a: CGFloat, _ b: CGFloat, _ tolerance: CGFloat = 0.75) -> Bool { abs(a - b) < tolerance }
    func near(_ a: CGPoint, _ b: CGPoint) -> Bool { near(a.x, b.x) && near(a.y, b.y) }

    // Drawing policy: the system toggle or a Pencil ever seen → pencil-only.
    try check(HnotePencilPresence.drawingPolicy(prefersPencilOnly: false, pencilSeen: false) == .anyInput, "no Pencil ever seen and the system toggle off: a finger draws")
    try check(HnotePencilPresence.drawingPolicy(prefersPencilOnly: true, pencilSeen: false) == .pencilOnly, "the system 'only draw with Apple Pencil' toggle wins on its own")
    try check(HnotePencilPresence.drawingPolicy(prefersPencilOnly: false, pencilSeen: true) == .pencilOnly, "a Pencil seen once makes the canvas pencil-only")
    // …and the pan's finger count follows it: one finger pans with a Pencil
    // around; where a finger inks, PencilKit's two-finger scroll is ours.
    try check(panTouchCount(for: .pencilOnly) == 1 && panTouchCount(for: .anyInput) == 2, "pencil-only: one finger pans; finger inks: two fingers pan")
    let realDefaults = HnotePencilPresence.defaults
    let suiteName = "hnote.pencilGuardSelfTest.\(UUID().uuidString)"
    let testDefaults = UserDefaults(suiteName: suiteName)!
    HnotePencilPresence.defaults = testDefaults
    defer {
      HnotePencilPresence.defaults = realDefaults
      testDefaults.removePersistentDomain(forName: suiteName)
    }
    try check(!HnotePencilPresence.pencilSeen, "the test defaults start with no Pencil seen")
    try check(HnotePencilPresence.markPencilSeen() && HnotePencilPresence.pencilSeen && !HnotePencilPresence.markPencilSeen(), "the first Pencil touch is recorded once and persists")
    testDefaults.removeObject(forKey: HnotePencilPresence.seenKey)

    for layout in ["pages", "infinite"] {
      let scroll = MotionScrollView()
      let ground = TwozeroHnoteGroundView(testScrollView: scroll)
      ground.frame = CGRect(x: 0, y: 0, width: ground.stableContentWidth, height: ground.stableContentWidth * 1.26)
      host.addSubview(ground)
      defer { ground.stopSettle(); ground.removeZoomCover(); ground.removeFromSuperview() }
      ground.layout = layout
      let pageId = "pencil-guard-\(layout)"
      ground.setPages([HnotePageRecord(json: ["id": pageId, "template": "blank"])])
      ground.layoutIfNeeded()
      guard let page = ground.pageViews[pageId] else { throw NSError(domain: "HnotePencilGuardSelfTest", code: 2, userInfo: [NSLocalizedDescriptionKey: "\(layout): page view missing"]) }
      let pan = scroll.panGestureRecognizer
      guard let pinch = scroll.pinchGestureRecognizer else { throw NSError(domain: "HnotePencilGuardSelfTest", code: 2, userInfo: [NSLocalizedDescriptionKey: "\(layout): no pinch recognizer"]) }
      let direct = [UITouch.TouchType.direct.rawValue as NSNumber]
      func panMayBegin() -> Bool { scroll.gestureRecognizerShouldBegin(pan) }
      func pinchMayBegin() -> Bool { scroll.gestureRecognizerShouldBegin(pinch) }
      func windowCentre() -> CGPoint? { ground.currentInfiniteViewport()?.center }
      func drag(_ dx: CGFloat, _ dy: CGFloat) async throws {
        scroll.simulatedTracking = true
        scroll.simulatedDrag = true
        ground.scrollViewWillBeginDragging(scroll)
        scroll.contentOffset = CGPoint(x: scroll.contentOffset.x + dx, y: scroll.contentOffset.y + dy)
        scroll.simulatedTracking = false
        scroll.simulatedDrag = false
        ground.scrollViewDidEndDragging(scroll, willDecelerate: false)
        try await Task.sleep(nanoseconds: 320_000_000)
      }

      try check(pan.allowedTouchTypes == direct && pinch.allowedTouchTypes == direct, "\(layout): the pan and pinch only ever listen to fingers, never the Pencil")
      let drawingHost = page.drawingGestureRecognizer.view
      try check(drawingHost == nil || drawingHost!.isDescendant(of: page), "\(layout): PencilKit exposes the page's drawing recognizer (PKCanvasView.drawingGestureRecognizer, on \(drawingHost.map { String(describing: type(of: $0)) } ?? "no view yet"))")
      try check(ground.isCoordinatedWithPencilKit(page), "\(layout): the pan and pinch require PencilKit's drawing recognizer to fail (asked of the scroll view per attempt, from the page's creation)")
      try check(!scroll.gestureRecognizer(pan, shouldRequireFailureOf: pinch) && !scroll.gestureRecognizer(pinch, shouldRequireFailureOf: pan) && !scroll.gestureRecognizer(ground.touchWatcher, shouldRequireFailureOf: page.drawingGestureRecognizer), "\(layout): no other pair is given a failure requirement (pan and pinch still recognise together)")
      try check(class_getInstanceMethod(UIScrollView.self, #selector(HnoteCanvasScrollView.gestureRecognizer(_:shouldRequireFailureOf:))) == nil && pan.delegate === scroll && pinch.delegate === scroll, "\(layout): UIScrollView has no implementation of shouldRequireFailureOf of its own to shadow, and the pan and pinch ask the scroll view")
      try check(page.drawingPolicy == .anyInput || HnotePencilPresence.prefersPencilOnlyDrawing, "\(layout): before any Pencil is seen a finger may draw unless the system toggle says otherwise")
      try check(pan.minimumNumberOfTouches == panTouchCount(for: page.drawingPolicy), "\(layout): the pan's finger count follows the drawing policy from the start (\(page.drawingPolicy == .anyInput ? "finger inks: two-finger pan" : "pencil-only: one-finger pan"))")

      // The first Pencil touch (`HnoteTouchTypeWatcher` reads `UITouch.type`)
      // flips every page to pencil-only, for good, and the pan to one finger.
      ground.notePencilSeen("touch")
      try check(HnotePencilPresence.pencilSeen && page.drawingPolicy == .pencilOnly, "\(layout): the first Apple Pencil touch makes every page pencil-only (a palm can no longer ink)")
      try check(pan.minimumNumberOfTouches == 1, "\(layout): with a Pencil around one finger pans the document (and pulls to add a page)")
      try check(!ground.isStrokeActive && panMayBegin() && pinchMayBegin(), "\(layout): with no stroke in progress a pan or pinch may begin")

      // A second page added later is wired too (paged notebooks).
      if layout == "pages" {
        ground.setPages([HnotePageRecord(json: ["id": pageId, "template": "blank"]), HnotePageRecord(json: ["id": pageId + "-2", "template": "blank"])])
        ground.layoutIfNeeded()
        guard let second = ground.pageViews[pageId + "-2"] else { throw NSError(domain: "HnotePencilGuardSelfTest", code: 2, userInfo: [NSLocalizedDescriptionKey: "second page view missing"]) }
        try check(ground.isCoordinatedWithPencilKit(second) && second.drawingPolicy == .pencilOnly, "\(layout): a page added later is coordinated with PencilKit and pencil-only too")
        ground.setPages([HnotePageRecord(json: ["id": pageId, "template": "blank"])])
        ground.layoutIfNeeded()
        try check(!ground.isCoordinatedWithPencilKit(second) && ground.isCoordinatedWithPencilKit(page), "\(layout): a deleted page's drawing recognizer is no longer required to fail; the remaining page's still is")

        // Pages added and deleted over a session (review of #99: a static
        // `require(toFail:)` retained each one's PKCanvasView until the
        // notebook closed): every deleted page and its drawing recognizer is
        // released once UIKit has let go of the removed subtree.
        var deleted: [(page: () -> HnotePageView?, recognizer: () -> UIGestureRecognizer?)] = []
        for i in 0..<40 {
          let id = "\(pageId)-cycle-\(i)"
          ground.setPages([HnotePageRecord(json: ["id": pageId, "template": "blank"]), HnotePageRecord(json: ["id": id, "template": "blank"])])
          ground.layoutIfNeeded()
          guard let added = ground.pageViews[id] else { throw NSError(domain: "HnotePencilGuardSelfTest", code: 2, userInfo: [NSLocalizedDescriptionKey: "cycle page \(i) missing"]) }
          guard ground.isCoordinatedWithPencilKit(added) else { throw NSError(domain: "HnotePencilGuardSelfTest", code: 2, userInfo: [NSLocalizedDescriptionKey: "cycle page \(i) is not coordinated with PencilKit"]) }
          weak var weakPage = added
          weak var weakRecognizer = added.drawingGestureRecognizer
          deleted.append((page: { weakPage }, recognizer: { weakRecognizer }))
          ground.setPages([HnotePageRecord(json: ["id": pageId, "template": "blank"])])
          ground.layoutIfNeeded()
        }
        try await Task.sleep(nanoseconds: 300_000_000)
        let livePages = deleted.filter { $0.page() != nil }.count
        let liveRecognizers = deleted.filter { $0.recognizer() != nil }.count
        try check(livePages == 0 && liveRecognizers == 0, "\(layout): 40 pages added and deleted: every deleted page and its drawing recognizer were released (nothing holds a failure requirement on them)")
        try check(ground.pageViews.count == 1 && ground.isCoordinatedWithPencilKit(page), "\(layout): after the churn the one remaining page is still coordinated with PencilKit")
      }

      // PencilKit reports a stroke: nothing may move the document until it ends.
      let offsetBefore = scroll.contentOffset
      let zoomBefore = scroll.zoomScale
      let committedBefore = ground.committedZoom
      let centreBefore = windowCentre()
      page.beginTestStroke()
      try check(ground.isStrokeActive, "\(layout): PencilKit's canvasViewDidBeginUsingTool marks a stroke in progress")
      try check(!panMayBegin() && !pinchMayBegin(), "\(layout): a finger pan or pinch is refused while the stroke is in progress")
      // What UIKit would do if the recognizers had begun anyway: the delegate
      // path must not slide the window or recentre under the Pencil.
      scroll.simulatedTracking = true
      let far = ground.infiniteWindowSide / 3
      scroll.contentOffset = CGPoint(x: offsetBefore.x + (layout == "infinite" ? far : 0), y: offsetBefore.y + far)
      ground.scrollViewDidScroll(scroll)
      scroll.simulatedTracking = false
      if layout == "infinite", let centreBefore, let centreNow = windowCentre() {
        try check(near(centreNow.x - centreBefore.x, far / committedBefore) && near(centreNow.y - centreBefore.y, far / committedBefore), "\(layout): the infinite window does not slide under a stroke in progress (the offset moved, the window did not)")
      }
      scroll.contentOffset = offsetBefore
      try check(near(scroll.contentOffset, offsetBefore) && near(scroll.zoomScale, zoomBefore, 0.001) && near(ground.committedZoom, committedBefore, 0.001), "\(layout): offset and zoom are what they were when the Pencil touched down")
      // A pinch that was ending as the Pencil came down: its bake waits.
      let staging = ZoomStagingDelegate(ground.contentView)
      scroll.delegate = staging; scroll.zoomScale = 2; scroll.delegate = ground
      ground.scrollViewDidEndZooming(scroll, with: ground.contentView, atScale: scroll.zoomScale)
      try check(ground.deferredBakeScale == 2 && near(ground.committedZoom, committedBefore, 0.001) && !ground.isSettlingOffset, "\(layout): a zoom bake and settle are deferred while the stroke is in progress")
      try check(ground.gestureStateSummary.contains("stroke=true") && ground.gestureStateSummary.contains("policy=pencilOnly"), "\(layout): the gesture log names the drawing policy and PencilKit's stroke state, not radii")

      page.endTestStroke()
      try check(!ground.isStrokeActive, "\(layout): canvasViewDidEndUsingTool ends the stroke")
      try check(panMayBegin() && pinchMayBegin(), "\(layout): the moment the stroke ends a pan or pinch may begin again")
      try await Task.sleep(nanoseconds: 400_000_000)
      try check(ground.deferredBakeScale == nil && near(ground.committedZoom, committedBefore * 2, 0.001) && near(scroll.zoomScale, 1, 0.001), "\(layout): the deferred zoom bake runs once the Pencil lifts")
      try check(!ground.isSettlingOffset, "\(layout): the document is at rest after the deferred bake")

      // One finger, no stroke: a pan, and it moves the document.
      let rest = scroll.contentOffset
      // Up, not down: the deferred bake anchored where the refused stroke-time
      // scroll left the offset, which on a short paged document is its bottom.
      let expected = CGPoint(x: rest.x, y: rest.y - 60)
      try check(near(ground.clampedOffset(expected), expected), "\(layout): a 60pt pan up lands inside the valid range at 2× (rest \(rest), content \(ground.expectedContentSize()))")
      try await drag(0, -60)
      try check(near(scroll.contentOffset, expected), "\(layout): a one-finger pan with no stroke active moves the document and it stays where the finger left it")

      // Two fingers still pan.
      let expected2 = CGPoint(x: scroll.contentOffset.x, y: scroll.contentOffset.y - 30)
      try await drag(0, -30)
      try check(near(scroll.contentOffset, expected2), "\(layout): a two-finger pan still moves the document")

      // A stroke starting during a live pan cancels it where it is.
      scroll.simulatedTracking = true
      scroll.simulatedDrag = true
      ground.scrollViewWillBeginDragging(scroll)
      let mid = scroll.contentOffset
      page.beginTestStroke()
      try check(pan.isEnabled && near(scroll.contentOffset, mid), "\(layout): a stroke beginning mid-pan stops the pan where it is (recognizer re-armed)")
      scroll.simulatedTracking = false
      scroll.simulatedDrag = false
      page.endTestStroke()
      try await Task.sleep(nanoseconds: 50_000_000)
      testDefaults.removeObject(forKey: HnotePencilPresence.seenKey)
    }
    return checks
  }
  #endif

  public required init?(coder: NSCoder) {
    fatalError("TwozeroHnoteGroundView does not support storyboard/XIB instantiation")
  }

  /// A `CADisplayLink` retains its target, so an un-invalidated link would keep this
  /// view alive. Every start path pairs with `stopSettle()` (completion or cancel);
  /// this is the belt-and-suspenders for teardown mid-settle.
  deinit {
    settleLink?.invalidate()
  }

  public override func willMove(toSuperview newSuperview: UIView?) {
    if newSuperview == nil { stopSettle(); removeZoomCover(); displayScaleDrain?.invalidate(); displayScaleDrain = nil }
    super.willMove(toSuperview: newSuperview)
  }

  private func setupScrollView() {
    scrollView.delegate = self
    scrollView.bounces = true
    // Elastic zoom (GoodNotes feel): past `minZoom`/`maxZoom` the pinch keeps
    // following the fingers with rubber-band resistance and springs back to the
    // limit on release. Inside the range the page rests wherever the pinch ends.
    // A paged notebook's floor is the FIT (`PageFit`, round 3): released below
    // it, the page springs back to span the viewport, top under the bar. UIKit
    // calls `scrollViewDidEndZooming` only after that bounce has finished, so
    // the zoom bake always sees an in-range scale. Position rubber-bands
    // through `bounces` above.
    scrollView.bouncesZoom = true
    // Let even a single page (shorter than the viewport) be rubber-band-pulled
    // past its bottom, so pull-to-add-page works from the very first page — not
    // only once the document overflows the screen. On an axis the page does not
    // fill, the valid offset range is the single centred position (see
    // `centeringInsets`), so this is also the vertical "drag away → springs back
    // to the middle" of a zoomed-out page: UIKit's own rubber band and bounce.
    scrollView.alwaysBounceVertical = true
    // Horizontally a page that fits is INERT (the default): no horizontal
    // rubber band at fit-width, where a slightly diagonal vertical scroll would
    // otherwise wiggle the page sideways. Zoomed in past the viewport's width
    // the page pans freely as before.
    scrollView.alwaysBounceHorizontal = false
    scrollView.showsVerticalScrollIndicator = false
    scrollView.showsHorizontalScrollIndicator = false
    updateZoomBounds()
    // Without this, UIKit silently folds the safe-area insets into
    // `adjustedContentInset` (the value that actually governs the
    // bounce/rest position), while our centering math below only knows
    // about the plain `contentInset` we set — the mismatch is what was
    // skewing the "centered" rest position off to one corner.
    scrollView.contentInsetAdjustmentBehavior = .never
    // A scroll view delays delivering touchesBegan to its content while it
    // decides whether the touch is a scroll — this can starve PencilKit's
    // drawing recognizer of the initial touch. Content (the canvas) must get
    // pencil touches immediately.
    scrollView.delaysContentTouches = false
    scrollView.translatesAutoresizingMaskIntoConstraints = false
    addSubview(scrollView)
    NSLayoutConstraint.activate([
      scrollView.topAnchor.constraint(equalTo: topAnchor),
      scrollView.leadingAnchor.constraint(equalTo: leadingAnchor),
      scrollView.trailingAnchor.constraint(equalTo: trailingAnchor),
      scrollView.bottomAnchor.constraint(equalTo: bottomAnchor),
    ])

    contentView.translatesAutoresizingMaskIntoConstraints = false
    scrollView.addSubview(contentView)
    NSLayoutConstraint.activate([
      contentView.topAnchor.constraint(equalTo: scrollView.contentLayoutGuide.topAnchor),
      contentView.leadingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.leadingAnchor),
      contentView.trailingAnchor.constraint(equalTo: scrollView.contentLayoutGuide.trailingAnchor),
      contentView.bottomAnchor.constraint(equalTo: scrollView.contentLayoutGuide.bottomAnchor),
    ])
    // `contentView` width = viewport × committedZoom. Managed here (not in the
    // static block above) so it can be rebuilt as the baked zoom changes —
    // pinning contentView to `contentLayoutGuide` leading/trailing then makes
    // `scrollView.contentSize.width` track it automatically.
    rebuildContentWidthConstraint()

    // Pencil touches must never be claimed by document pan/zoom — they belong
    // to whichever HnotePageView's drawing/eraser/lasso logic is underneath.
    // Unlike `PKCanvasView.drawingPolicy = .pencilOnly`, UIScrollView's own
    // recognizers have no built-in pencil-awareness, so this needs an explicit
    // restriction — via `allowedTouchTypes`, NOT a custom `delegate`.
    // `scrollView.panGestureRecognizer`/`pinchGestureRecognizer` are UIKit's own
    // internal recognizer instances (the scroll view is already their delegate);
    // assigning a different `.delegate` to them throws at runtime
    // ("-[UIScrollViewPanGestureRecognizer setDelegate:]") and crashes the app.
    scrollView.panGestureRecognizer.allowedTouchTypes = [UITouch.TouchType.direct.rawValue as NSNumber]
    scrollView.pinchGestureRecognizer?.allowedTouchTypes = [UITouch.TouchType.direct.rawValue as NSNumber]
    // One finger pans and pulls to add a page (`applyPanTouchCount`: two where
    // a finger inks instead, see `HnotePencilPresence`). What keeps the side of
    // a writing hand from moving the document — with `.pencilOnly` the canvas
    // ignores that palm, so it falls straight through to this pan, which once
    // slid the page under the stroke ("it moves somewhere else while I write")
    // — is PencilKit's own arbitration: the pan and pinch require every live
    // page's `drawingGestureRecognizer` to fail (`isLiveDrawingRecognizer`,
    // answered to UIKit per attempt by `HnoteCanvasScrollView`), and may not
    // begin while a stroke is in progress (`HnoteCanvasScrollView.strokeActive`).
    // Nothing here reads contact sizes or timings.
    applyPanTouchCount()
    scrollView.requiresFailureOf = { [weak self] other in self?.isLiveDrawingRecognizer(other) ?? false }
    scrollView.strokeActive = { [weak self] in self?.isStrokeActive ?? false }
    scrollView.motionRefused = { [weak self] recognizer in
      guard let self else { return }
      HnoteGestureLog.log("\(recognizer === self.scrollView.pinchGestureRecognizer ? "pinch" : "pan") refused (stroke in progress) \(self.gestureStateSummary)")
    }
    touchWatcher.onPencilTouch = { [weak self] in self?.notePencilSeen("touch") }
    touchWatcher.describeState = { [weak self] in self?.gestureStateSummary ?? "" }
    addGestureRecognizer(touchWatcher)
    // A hovering Pencil (2nd generation / Pro on iPads that report it) counts
    // as seen before it even touches, so the first palm of a session cannot ink.
    let hover = UIHoverGestureRecognizer(target: self, action: #selector(handlePencilHover(_:)))
    hover.allowedTouchTypes = [UITouch.TouchType.pencil.rawValue as NSNumber]
    addGestureRecognizer(hover)

    // Undo is a TWO-finger double-tap only (handled per-page in
    // `HnotePageView.setupUndoGesture`). A single-finger double-tap is
    // deliberately NOT wired to undo — it was too easy to trigger accidentally
    // while resting a hand / tapping the page during writing.

    setupPullToAddAffordance()
    rebuildPageConstraints()
  }

  /// Builds the "Pull to Add Page" affordance and pins it to the bottom-center
  /// of the viewport, behind the scroll view. The scroll view's own background
  /// is transparent, so when the last page is pulled up past the bottom edge
  /// this becomes visible against the Ground view's dark backdrop.
  private func setupPullToAddAffordance() {
    // Build marker: if this line is ABSENT from the Xcode console after you run
    // on the iPad, the device is running a STALE binary — the Swift edits were
    // not recompiled. Fix: Product → Clean Build Folder (⇧⌘K), rebuild, reinstall.
    NSLog("HNOTE_DBG bounded zoom recenter build loaded (2026-10-19)")
    pullToAddContainer.translatesAutoresizingMaskIntoConstraints = false
    pullToAddContainer.alpha = 0
    pullToAddContainer.isUserInteractionEnabled = false
    insertSubview(pullToAddContainer, belowSubview: scrollView)

    pullToAddIcon.contentMode = .scaleAspectFit
    pullToAddIcon.tintColor = CanvasPalette.current.hint
    pullToAddIcon.translatesAutoresizingMaskIntoConstraints = false

    pullToAddLabel.text = "Pull to Add Page"
    pullToAddLabel.textColor = CanvasPalette.current.hint
    pullToAddLabel.font = .systemFont(ofSize: 15, weight: .medium)
    pullToAddLabel.translatesAutoresizingMaskIntoConstraints = false

    pullToAddContainer.addSubview(pullToAddIcon)
    pullToAddContainer.addSubview(pullToAddLabel)

    NSLayoutConstraint.activate([
      pullToAddContainer.centerXAnchor.constraint(equalTo: centerXAnchor),
      pullToAddContainer.bottomAnchor.constraint(equalTo: safeAreaLayoutGuide.bottomAnchor, constant: -28),

      pullToAddIcon.topAnchor.constraint(equalTo: pullToAddContainer.topAnchor),
      pullToAddIcon.centerXAnchor.constraint(equalTo: pullToAddContainer.centerXAnchor),
      pullToAddIcon.widthAnchor.constraint(equalToConstant: 30),
      pullToAddIcon.heightAnchor.constraint(equalToConstant: 30),

      pullToAddLabel.topAnchor.constraint(equalTo: pullToAddIcon.bottomAnchor, constant: 6),
      pullToAddLabel.centerXAnchor.constraint(equalTo: pullToAddContainer.centerXAnchor),
      pullToAddLabel.leadingAnchor.constraint(equalTo: pullToAddContainer.leadingAnchor),
      pullToAddLabel.trailingAnchor.constraint(equalTo: pullToAddContainer.trailingAnchor),
      pullToAddLabel.bottomAnchor.constraint(equalTo: pullToAddContainer.bottomAnchor),
    ])
  }

  /// Drives the two visual phases from the overscroll pull distance:
  /// - `pull <= 0`: hidden.
  /// - `0 < pull < threshold`: muted gray, outline up-arrow, "Pull to Add Page",
  ///   fading in with the pull.
  /// - `pull >= threshold`: bright blue, filled +-circle, "Release to Add Page",
  ///   with a one-shot scale/haptic flash on crossing.
  private func updatePullToAddAffordance(pull: CGFloat) {
    guard pull > 0 else {
      pullToAddContainer.alpha = 0
      didArmPullToAdd = false
      return
    }
    let armed = pull >= overscrollCreatePageThreshold
    let progress = min(pull / overscrollCreatePageThreshold, 1)
    pullToAddContainer.alpha = armed ? 1 : progress

    if armed {
      pullToAddIcon.image = UIImage(systemName: "plus.circle.fill")
      pullToAddIcon.tintColor = CanvasPalette.current.accent
      pullToAddLabel.text = "Release to Add Page"
      pullToAddLabel.textColor = CanvasPalette.current.accent
      if !didArmPullToAdd {
        didArmPullToAdd = true
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        pullToAddIcon.transform = CGAffineTransform(scaleX: 0.6, y: 0.6)
        UIView.animate(withDuration: 0.28, delay: 0, usingSpringWithDamping: 0.5,
                       initialSpringVelocity: 0.8, options: []) {
          self.pullToAddIcon.transform = .identity
        }
      }
    } else {
      pullToAddIcon.image = UIImage(systemName: "arrow.up.circle")
      pullToAddIcon.tintColor = CanvasPalette.current.hint
      pullToAddIcon.transform = .identity
      pullToAddLabel.text = "Pull to Add Page"
      pullToAddLabel.textColor = CanvasPalette.current.hint
      didArmPullToAdd = false
    }
  }

  public override func layoutSubviews() {
    // A new viewport width (first layout, rotation, Stage Manager) re-fits the
    // paged document BEFORE Auto Layout resolves, so the pass lays out the new size.
    let refit = prepareRefit()
    super.layoutSubviews()
    if let refit { finishRefit(refit) }
    updateContentInsetForCentering()
    syncCanvasViewports()
  }

  /// Paged: if the viewport width changed since the last fit, re-bakes the zoom
  /// (`PageFit.zoomAfterResize`: a page at rest at the fit re-fits, a zoomed-in
  /// one keeps its zoom unless that is now below the fit) and rebuilds the
  /// constraints. Returns the zoom factor applied and the old offset, for
  /// `finishRefit` after the layout pass; nil when nothing changed. Never under
  /// a gesture, a bake or the Pencil — it waits for them (`refitDeferred`).
  private func prepareRefit() -> (factor: CGFloat, offset: CGPoint)? {
    guard !isInfinite, bounds.width > 0, !isBakingZoom else { return nil }
    if let fitted = fittedViewportWidth, abs(fitted - bounds.width) < 0.5 { return nil }
    if hasNativeMotion || isStrokeActive || isSettlingOffset || abs(scrollView.zoomScale - 1) > 0.0001 {
      refitDeferred = true
      return nil
    }
    refitDeferred = false
    let previousFit = fittedViewportWidth.map { PageFit.zoom(viewportWidth: $0, pageWidth: pageNaturalWidth) }
    fittedViewportWidth = bounds.width
    let target = PageFit.zoomAfterResize(committed: committedZoom, previousFit: previousFit, newFit: fitZoom, maxZoom: maxZoom)
    let factor = target / committedZoom
    let offset = scrollView.contentOffset
    HnoteGestureLog.log("refit to \(bounds.width)pt: zoom \(committedZoom) → \(target)")
    committedZoom = target
    updateZoomBounds()
    guard abs(factor - 1) > 0.0001 else { return nil }
    rebuildPageConstraints()
    return (factor, offset)
  }

  /// The second half of a re-fit, once the new size is laid out: the page that
  /// was at the top of the viewport stays there (the offset scales with the
  /// zoom; a fitting width centres), and every page's ink takes the new scale.
  private func finishRefit(_ refit: (factor: CGFloat, offset: CGPoint)) {
    scrollView.layoutIfNeeded()
    applyCenteringInsets()
    let scaled = CGPoint(x: refit.offset.x * refit.factor, y: refit.offset.y * refit.factor)
    scrollView.contentOffset = clampedOffset(centringFittingAxes(scaled, size: expectedContentSize()))
    pushDisplayScaleToPages()
    pushLiveZoomToPages()
  }

  /// Retries a re-fit a gesture or stroke held back.
  private func runDeferredRefit() {
    guard refitDeferred else { return }
    setNeedsLayout()
    layoutIfNeeded()
  }

  /// Rebuilds the Auto Layout constraint chain that stacks pages inside
  /// `contentView`, plus the constraint that ties `contentView`'s bottom (and
  /// therefore `scrollView.contentSize`, via `contentLayoutGuide`) to either
  /// the last page's bottom, or — with zero pages — to the viewport height,
  /// so the document never collapses to zero size.
  private func rebuildPageConstraints() {
    NSLayoutConstraint.deactivate(pageConstraints)
    pageConstraints = []

    // Margins and gaps scale with the baked zoom too, so the WHOLE document is a
    // uniform `committedZoom`× of its natural layout (pages, margins, gaps all
    // multiplied together). Uniformity is what makes zoom-focal preservation in
    // `bakeZoomIntoLayout` exact — a fixed gap while pages grew would break it.
    // An infinite window has no margins or gaps at all: it IS the note area.
    // Paged (round 3): no side margins and no gap above the first page — at the
    // fit the page's top is flush under the tool bar and its side margins are
    // the centring insets (`PageFit`, round 4); `pageMargin` now only sets the
    // page's natural width.
    let margin: CGFloat = 0
    var previousBottomAnchor = contentView.topAnchor
    var topGap: CGFloat = 0

    for id in orderedPageIds {
      guard let pageView = pageViews[id] else { continue }
      let leading = pageView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: margin)
      let trailing = pageView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -margin)
      let top = pageView.topAnchor.constraint(equalTo: previousBottomAnchor, constant: topGap)
      let height = pageView.heightAnchor.constraint(equalTo: pageView.widthAnchor, multiplier: pageHeightMultiplier)
      pageConstraints.append(contentsOf: [leading, trailing, top, height])
      previousBottomAnchor = pageView.bottomAnchor
      topGap = isInfinite ? 0 : pageGap * committedZoom
    }

    if let lastId = orderedPageIds.last, let lastPageView = pageViews[lastId] {
      pageConstraints.append(
        contentView.bottomAnchor.constraint(equalTo: lastPageView.bottomAnchor, constant: isInfinite ? 0 : pageGap * committedZoom)
      )
    } else {
      pageConstraints.append(
        contentView.heightAnchor.constraint(equalTo: scrollView.frameLayoutGuide.heightAnchor)
      )
    }

    NSLayoutConstraint.activate(pageConstraints)
    rebuildContentWidthConstraint()
    updateContentInsetForCentering()
  }

  /// (Re)installs `contentView.width == viewport × committedZoom`. Pages pin
  /// their leading/trailing to `contentView` (with `committedZoom`-scaled
  /// margins), so this single multiplier scales the whole document's laid-out
  /// width; page heights follow via their aspect-ratio constraint. A multiplier
  /// is immutable on an `NSLayoutConstraint`, so a zoom change means swapping the
  /// constraint, not editing it.
  private func rebuildContentWidthConstraint() {
    contentWidthConstraint?.isActive = false
    // Stable base (screen min, rotation-invariant) × baked zoom — NOT the live
    // `bounds.width`, which swaps on rotation and would clip absolute-coord ink.
    // An infinite window keeps a constant laid-out side; zoom changes the
    // natural area it covers instead (see "Infinite canvas").
    let constraint = contentView.widthAnchor.constraint(
      equalToConstant: isInfinite ? infiniteWindowSide : pageNaturalWidth * committedZoom
    )
    constraint.isActive = true
    contentWidthConstraint = constraint
  }

  /// The live pinch range allowed on top of the baked zoom, so the composed
  /// `effectiveZoom` (committedZoom × zoomScale) always stays within
  /// [zoomFloor, zoomCeiling] (paged: [fit, maxZoom]; infinite: [minZoom,
  /// maxZoom]) regardless of how much is already baked in.
  private func updateZoomBounds() {
    scrollView.minimumZoomScale = zoomFloor / committedZoom
    scrollView.maximumZoomScale = zoomCeiling / committedZoom
  }

  /// Pushes the LIVE (in-flight pinch) zoom to every page so the eraser ring can
  /// counter-scale and stay a constant on-screen size. NOT `effectiveZoom`: the
  /// baked zoom now lives in each page's drawing coordinates (`setDisplayScale`),
  /// so only the live transform on top needs countering — at rest this is 1.
  private func pushLiveZoomToPages() {
    for pageView in pageViews.values { pageView.setZoomScale(scrollView.zoomScale) }
  }

  /// Gives every page canvas the current document zoom as its OWN `zoomScale`, so
  /// the ink grows with the enlarged page and re-renders crisp (rather than
  /// staying fixed-size and shrinking relative to the page) while each page's
  /// `PKDrawing` stays in page coordinates and is never re-set. Called only when
  /// `committedZoom` actually changes (bake) or a page is (re)created — the
  /// per-page zoom is not something to run every pinch frame.
  ///
  /// Paged notebooks zoom only the pages within one viewport of the screen
  /// now; the rest wait in `pagesAwaitingDisplayScale` and are zoomed as
  /// they come near (`applyAwaitedDisplayScales`, per scroll / zoom frame).
  /// PencilKit re-tiles a canvas at its new zoom, so doing every page on each
  /// pinch release is still work worth spreading out (plan finding 3, when
  /// each one also re-set the drawing: 20–36 ms and 2–4 dropped frames).
  private func pushDisplayScaleToPages() {
    if isInfinite {
      for pageView in pageViews.values { pageView.setViewport(origin: infiniteOrigin, displayScale: committedZoom) }
      return
    }
    let near = nearViewportRect()
    for (id, pageView) in pageViews {
      if abs(pageView.currentDisplayScale - committedZoom) < 0.0001 { pagesAwaitingDisplayScale.remove(id); continue }
      if let near, !pageView.frame.isEmpty, !pageView.frame.intersects(near) {
        pagesAwaitingDisplayScale.insert(id)
      } else {
        pageView.setDisplayScale(committedZoom)
        pagesAwaitingDisplayScale.remove(id)
      }
    }
    if !pagesAwaitingDisplayScale.isEmpty { startDisplayScaleDrain() }
  }

  /// Re-scales the waiting pages in the background of the UI: one page per
  /// frame, nearest first, only while nothing moves and no stroke is down, so
  /// by the time the user scrolls there is usually nothing left to do.
  private var displayScaleDrain: CADisplayLink?

  private func startDisplayScaleDrain() {
    guard displayScaleDrain == nil else { return }
    let link = CADisplayLink(target: self, selector: #selector(drainOneDisplayScale))
    link.preferredFrameRateRange = CAFrameRateRange(minimum: 10, maximum: 30, preferred: 20)
    link.add(to: .main, forMode: .default)
    displayScaleDrain = link
  }

  @objc private func drainOneDisplayScale() {
    guard !pagesAwaitingDisplayScale.isEmpty, superview != nil else {
      displayScaleDrain?.invalidate(); displayScaleDrain = nil; return
    }
    guard !hasNativeMotion, !isStrokeActive, !isBakingZoom, zoomCoverView == nil else { return }
    let centre = scrollView.convert(CGPoint(x: scrollView.bounds.midX, y: scrollView.bounds.midY), to: contentView)
    let nearest = pagesAwaitingDisplayScale.compactMap { id in pageViews[id].map { (id, $0) } }
      .min { hypot($0.1.frame.midX - centre.x, $0.1.frame.midY - centre.y) < hypot($1.1.frame.midX - centre.x, $1.1.frame.midY - centre.y) }
    guard let (id, pageView) = nearest else { pagesAwaitingDisplayScale.removeAll(); return }
    pageView.setDisplayScale(committedZoom)
    pagesAwaitingDisplayScale.remove(id)
  }

  /// Pages whose drawing is still at an older baked zoom (off screen).
  private var pagesAwaitingDisplayScale = Set<String>()

  /// The viewport plus one viewport on every side, in `contentView` (page
  /// frame) coordinates, live zoom included. Nil before the first layout.
  private func nearViewportRect() -> CGRect? {
    guard scrollView.bounds.width > 0, scrollView.bounds.height > 0 else { return nil }
    let visible = scrollView.convert(scrollView.bounds, to: contentView)
    return visible.insetBy(dx: -visible.width, dy: -visible.height)
  }

  /// Re-scales any waiting page that has come within a viewport of the screen.
  private func applyAwaitedDisplayScales() {
    guard !pagesAwaitingDisplayScale.isEmpty, !isBakingZoom, let near = nearViewportRect() else { return }
    for id in pagesAwaitingDisplayScale {
      guard let pageView = pageViews[id] else { pagesAwaitingDisplayScale.remove(id); continue }
      guard !pageView.isInkingInProgress, pageView.frame.intersects(near) else { continue }
      pageView.setDisplayScale(committedZoom)
      pagesAwaitingDisplayScale.remove(id)
    }
  }

  /// UI-test / probe readout: pages still waiting for the baked zoom.
  var pagesAwaitingDisplayScaleCount: Int { pagesAwaitingDisplayScale.count }

  /// Per-page layout-mode flags (set on creation and when `layout` arrives).
  private func configureLayoutMode(_ pageView: HnotePageView) {
    pageView.canvasUnitWidth = isInfinite ? infiniteUnitWidth : 0
    pageView.imageUnitIsSquare = isInfinite
  }

  /// The document's content size *as Auto Layout will eventually resolve it*,
  /// computed analytically instead of read from `scrollView.contentSize`.
  /// `scrollView.contentSize` is only accurate once a real layout pass has
  /// run; `rebuildPageConstraints()` calls into centering immediately after
  /// `NSLayoutConstraint.activate(...)`, which only registers constraints —
  /// it does not synchronously resolve geometry — so reading `contentSize`
  /// at that point (or from the first `layoutSubviews` of a fresh mount) can
  /// see a stale or zeroed-out value and center against the wrong size.
  /// `bounds.width`/`pageMargin`/`pageAspectRatio`/`pageGap` are always
  /// current, so deriving the size directly from them (same formula as
  /// `updateActivePageIfNeeded`/`scrollToPage` below) sidesteps the race
  /// entirely. The whole layout is scaled by `committedZoom` (baked into the
  /// constraints), and the live pinch transform multiplies by
  /// `scrollView.zoomScale` on top — i.e. by `effectiveZoom` overall.
  private func expectedContentSize() -> CGSize {
    guard bounds.width > 0 else { return .zero }
    let liveZoom = scrollView.zoomScale
    guard !orderedPageIds.isEmpty else {
      return CGSize(width: pageNaturalWidth * committedZoom * liveZoom, height: bounds.height * liveZoom)
    }
    if isInfinite { return CGSize(width: infiniteWindowSide * liveZoom, height: infiniteWindowSide * liveZoom) }
    let pageWidth = pageNaturalWidth * committedZoom
    let pageHeight = pageWidth * pageHeightMultiplier
    // Pages from 0, a gap after each (between them and below the last).
    let totalHeight = PageFit.pageTop(index: orderedPageIds.count, pageHeight: pageHeight, gap: pageGap * committedZoom)
    return CGSize(width: pageWidth * liveZoom, height: totalHeight * liveZoom)
  }

  /// Centers the document within the viewport when it's smaller than the
  /// viewport on a given axis (zoomed out, or a short document), GoodNotes-
  /// style — via `contentInset`, which is purely a `UIScrollView` property and
  /// can never conflict with `contentView`'s Auto Layout constraints the way
  /// directly mutating `contentView.center` did before (see the type doc above).
  ///
  /// The rule (the user's acceptance test, amended in round 3): across, a page
  /// narrower than the viewport is centred with EQUAL margins on EVERY frame;
  /// down, a document shorter than the viewport hangs from its top (flush under
  /// the tool bar, the slack below) — mid-pinch
  /// (`scrollViewDidZoom` → `recentreDuringPinch`), after a drag (the inset
  /// makes the centred position the only valid offset, so UIKit's own bounce
  /// returns there), after a bake (`settleWhenIdle`) and after a rotation /
  /// Stage Manager resize (this, from `layoutSubviews`). On an axis the page
  /// overflows, the offset is the user's: free panning, untouched here.
  private func updateContentInsetForCentering() {
    guard bounds.width > 0 else { return }
    // UIKit owns offset/insets throughout a pinch, drag and its native bounce.
    // A bridge-driven layout pass must not recenter underneath that movement.
    // (A pinch frame recentres itself from `scrollViewDidZoom`.)
    if !isBakingZoom && (hasNativeMotion || isSettlingOffset) { return }
    if isInfinite {
      // The window is always larger than the viewport: no centering insets.
      // Until the user moves, place the window so the viewport's top-left is the
      // canvas origin (where #80 notes started their ink); after that the user's
      // gesture owns the offset and the window follows it by sliding.
      if scrollView.contentInset != .zero { scrollView.contentInset = .zero }
      // A remembered viewport (set before this first layout) wins over the origin.
      if pendingInfiniteViewport != nil { applyPendingInfiniteViewportIfPossible() }
      if !hasUserScrolledOrZoomed || !infiniteWindowPlaced {
        placeInfiniteWindow(viewportCenterNatural: CGPoint(
          x: scrollView.bounds.width / 2 / committedZoom, y: scrollView.bounds.height / 2 / committedZoom
        ))
      }
      return
    }
    let size = applyCenteringInsets()
    // `contentInset` only defines the offset range the scroll view springs
    // back into after a user-driven pan/zoom — it has no effect on the
    // `contentOffset` itself, which defaults to (0, 0) (top-left) and is
    // whatever the last gesture left it after a resize. Put every fitting axis
    // at its centred position now: on first appearance (otherwise the document
    // renders pinned to the top-left until some unrelated relayout nudges the
    // scroll view) and after every rotation / Stage Manager resize, where a
    // page that just became narrower than the viewport would otherwise sit
    // left-aligned. An overflowing axis keeps the user's offset (UIKit clamps
    // it into the new range itself on a bounds change). A bake positions the
    // offset itself (focal point first, then `settleWhenIdle` springs the rest
    // of the way), so it only needs the insets from here.
    if !isBakingZoom { centreFittingAxes(size: size) }
  }

  /// The viewport–document gap on each axis the document does not fill (zero
  /// on an axis it overflows) as insets — half each side across, all of it
  /// below (`PageFit.insets`): with these, the scroll view's valid offset range
  /// on a fitting axis is the single resting position (centred across, top
  /// down), so every UIKit motion — rubber band, bounce, momentum — ends there,
  /// and `clampedOffset` is that offset.
  private func centeringInsets(for size: CGSize) -> UIEdgeInsets {
    // Centred across, top-aligned down (round 3: the page hangs from the bar).
    let i = PageFit.insets(content: size, viewport: scrollView.bounds.size)
    return UIEdgeInsets(top: i.top, left: i.left, bottom: i.bottom, right: i.right)
  }

  /// Sets the centering insets for the document's current (live) size and
  /// returns that size. Paged layout only.
  @discardableResult
  private func applyCenteringInsets() -> CGSize {
    let size = expectedContentSize()
    let inset = centeringInsets(for: size)
    if scrollView.contentInset != inset { scrollView.contentInset = inset }
    return size
  }

  /// `offset` with every axis the document does not fill moved to its centred
  /// position (`-inset`, the only valid offset there); an overflowing axis is
  /// returned as given.
  private func centringFittingAxes(_ offset: CGPoint, size: CGSize) -> CGPoint {
    let inset = scrollView.contentInset
    return CGPoint(
      x: size.width <= scrollView.bounds.width ? -inset.left : offset.x,
      y: size.height <= scrollView.bounds.height ? -inset.top : offset.y
    )
  }

  /// Writes the centred offset on every fitting axis (no-op when already there).
  private func centreFittingAxes(size: CGSize) {
    let centred = centringFittingAxes(scrollView.contentOffset, size: size)
    if centred != scrollView.contentOffset { scrollView.contentOffset = centred }
  }

  /// One frame of a live pinch (and of the two-finger pan inside it): the
  /// document just changed size under the fingers, so recompute the centering
  /// insets for the live size and put every fitting axis back at the centre.
  /// UIKit zooms about the fingers and places the content accordingly each
  /// frame; on an axis the page overflows that is exactly right and left
  /// alone, on an axis it fits (or has just come to fit) the centre wins —
  /// writing the offset here is the same per-frame main-thread write finger
  /// tracking does, so the ink never lags the page. Not touching the insets
  /// mid-pinch (an earlier version) left the page wherever the pinch's focal
  /// maths put it until release, i.e. visibly off-centre while zooming out.
  private func recentreDuringPinch() {
    guard !isInfinite, bounds.width > 0 else { return }
    centreFittingAxes(size: applyCenteringInsets())
  }

  // MARK: - PencilKit coordination (the "pencil guard")

  /// Whether `recognizer` is the `PKCanvasView.drawingGestureRecognizer`
  /// (public since iOS 13) of a page currently in the document — the answer
  /// `HnoteCanvasScrollView` gives UIKit when it asks, per recognition attempt,
  /// whether the document pan / pinch must wait for that recognizer to fail
  /// (`gestureRecognizer(_:shouldRequireFailureOf:)`). So neither can begin
  /// while PencilKit is still deciding whether the touches are a stroke, and
  /// both fail outright when it recognises one. UIKit asks only about
  /// recognizers the touches reached: with `.pencilOnly` the drawing recognizer
  /// never receives a finger, so finger scrolling begins as promptly as before
  /// (the gesture matrix in `ravenhUITests/GestureMatrixTests` measures this on
  /// the simulator, where every touch is a finger). With `.anyInput` one finger
  /// goes to PencilKit (it inks) and the pan needs two fingers anyway
  /// (`panTouchCount(for:)`), which the drawing recognizer gives up on.
  /// Looked up in the live page set each time rather than wired once with
  /// `require(toFail:)`: that requirement is permanent and retains the
  /// recognizer, which would have kept every deleted page's `PKCanvasView`
  /// alive until the notebook closed (review of #99); here a removed page
  /// stops being a live one the moment `setPages` drops it and is released.
  private func isLiveDrawingRecognizer(_ recognizer: UIGestureRecognizer) -> Bool {
    pageViews.values.contains { $0.drawingGestureRecognizer === recognizer }
  }

  /// Whether the pan and pinch currently require a page's drawing recognizer
  /// to fail — the delegate method itself, as UIKit would call it (self-test).
  func isCoordinatedWithPencilKit(_ pageView: HnotePageView) -> Bool {
    let drawing = pageView.drawingGestureRecognizer
    let pan = scrollView.gestureRecognizer(scrollView.panGestureRecognizer, shouldRequireFailureOf: drawing)
    let pinch = scrollView.pinchGestureRecognizer.map { scrollView.gestureRecognizer($0, shouldRequireFailureOf: drawing) } ?? true
    return pan && pinch
  }

  /// The page under the viewport (the first before the first scroll), or the
  /// one page of an infinite note.
  private var activePageView: HnotePageView? {
    guard !orderedPageIds.isEmpty else { return nil }
    return pageViews[orderedPageIds[max(0, min(activePageIndex, orderedPageIds.count - 1))]]
  }

  /// The gesture log's view of the moment: the drawing recognizer's state on
  /// the active page, the drawing policy, whether PencilKit says a stroke is in
  /// progress, and how many fingers the pan / pinch hold.
  var gestureStateSummary: String {
    let page = activePageView
    let drawing = page.map { HnotePageView.describe($0.drawingGestureRecognizer.state) } ?? "none"
    let policy = page.map { $0.drawingPolicy == .pencilOnly ? "pencilOnly" : "anyInput" } ?? "none"
    let pinch = scrollView.pinchGestureRecognizer?.numberOfTouches ?? 0
    return "drawing=\(drawing) policy=\(policy) stroke=\(isStrokeActive) rqf=\(scrollView.failureRequirementsAnswered) panTouches=\(scrollView.panGestureRecognizer.numberOfTouches) pinchTouches=\(pinch)"
  }

  /// What a UI test can read about the document (XCUITest cannot see inside
  /// PencilKit): `key=value` pairs — the scroll offset, total zoom (baked ×
  /// live), the canvas point under the viewport's centre in natural (1×)
  /// units (stable across a zoom bake or an infinite window slide, unlike the
  /// offset), content size, page count, active page, its stroke count, how far
  /// the active page's centre sits from the viewport's (paged notebooks; the
  /// #95 centring check) and its on-screen width, plus `gestureStateSummary`.
  func gestureReadout() -> String {
    let zoom = committedZoom * scrollView.zoomScale
    let size = scrollView.contentSize
    let centre = currentInfiniteViewport()?.center ?? CGPoint(
      x: (scrollView.contentOffset.x + scrollView.bounds.width / 2) / zoom,
      y: (scrollView.contentOffset.y + scrollView.bounds.height / 2) / zoom
    )
    var parts = [
      String(format: "offset=%.0f,%.0f", scrollView.contentOffset.x, scrollView.contentOffset.y),
      String(format: "zoom=%.3f", zoom),
      String(format: "centre=%.1f,%.1f", centre.x, centre.y),
      String(format: "content=%.0fx%.0f", size.width, size.height),
      "pages=\(orderedPageIds.count)",
      "active=\(max(0, activePageIndex))",
    ]
    if let page = activePageView {
      parts.append("strokes=\(page.strokeCount) markers=\(page.markerCount) masked=\(page.maskedCount) tool=\(page.toolReadout) scribbles=\(page.scribbleEraseCount)")
      parts.append("reloads=\(page.drawingReloadCount) mounts=\(page.canvasWindowAttachCount)")
      // The newest stroke's recorded width on the page (it is in page points: the
      // canvas owns the zoom) and on screen now (page × baked zoom × live zoom).
      if let w = page.lastInkWidth {
        parts.append(String(format: "inkScreen=%.2f inkPage=%.3f", w * page.currentDisplayScale * scrollView.zoomScale, w))
      }
      parts.append(String(format: "canvasZoom=%.3f anchor=%.0f,%.0f reanchors=%d", page.canvasZoomScale, page.canvasAnchor.x, page.canvasAnchor.y, page.reanchorCount))
      if let at = page.lastInkStartNatural { parts.append(String(format: "inkAt=%.0f,%.0f", at.x, at.y)) }
      // The image layers' bounding box on screen (this view's coordinates).
      let imageFrames = page.imageLayerFrames
      if let first = imageFrames.first {
        let box = imageFrames.dropFirst().reduce(first) { $0.union($1) }
        let onScreen = page.convert(box, to: self)
        parts.append(String(format: "images=%d imagesMid=%.0f,%.0f imagesW=%.0f", imageFrames.count, onScreen.midX, onScreen.midY, onScreen.width))
      }
      if let t = page.inkingToolWidth { parts.append(String(format: "toolWidth=%.2f", t)) }
      // The PencilKit surface (a stroke's Metal drawable is this × the screen
      // scale) and whether it covers everything of the page in view.
      let visible = scrollView.convert(scrollView.bounds, to: page)
      parts.append(String(format: "canvas=%.0fx%.0f", page.canvasFrameSize.width, page.canvasFrameSize.height))
      parts.append("covers=\(page.canvasCovers(visible) ? 1 : 0) reframes=\(page.canvasReframeCount)")
      let frame = page.convert(page.bounds, to: self)
      parts.append(String(format: "pageDx=%.1f pageWidth=%.0f pageTop=%.1f viewport=%.0fx%.0f fit=%.3f", frame.midX - bounds.midX, frame.width, frame.minY, bounds.width, bounds.height, PageFit.minimumPageWidthFraction))
    }
    parts.append(String(format: "follow=%.1f stalls=%d zoomCover=%.2f", panFollow.maxInRangeError, panFollow.stalls, zoomCoverOpacity))
    // How long the last cover stayed before it faded, covers dropped by the timeout,
    // and re-anchors that were covered.
    parts.append(String(format: "sharpenMs=%.0f sharpenTimeouts=%d reanchorCovers=%d", lastSharpenWaitMs, sharpenTimeoutCount, reanchorCoverCount))
    parts.append(gestureStateSummary)
    return parts.joined(separator: " ")
  }

  /// UI-test hook: PencilKit's stroke state held on the active page for
  /// `seconds` (`HnotePageView.holdStrokeForTest`).
  func holdTestStroke(seconds: TimeInterval) {
    activePageView?.holdStrokeForTest(seconds: seconds)
  }

  /// `drawStroke` on the active page (the UI-test "test ink" hook).
  func drawTestStroke(promise: Promise) {
    guard let page = activePageView else { promise.reject("ERR_PAGE", "No page"); return }
    let points = stride(from: 0, through: 200, by: 10).map { CGPoint(x: 60 + Double($0), y: 120 + 40 * sin(Double($0) / 25)) }
    drawStroke(pageId: page.pageId, points: points, promise: promise)
  }

  /// How many fingers the document pan takes, from the drawing policy. With a
  /// Pencil around (`.pencilOnly`) one finger pans: PencilKit ignores fingers
  /// then, and a palm that reaches the pan during a stroke is stopped by the
  /// failure requirement / `strokeActive` refusal, not by guessing at its
  /// shape. Where a finger inks instead (`.anyInput`: iPhone, a Pencil-less
  /// iPad) PencilKit's own model applies — one finger draws, two fingers
  /// scroll — and since the canvas's own scrolling is off, the two-finger
  /// pan / pinch is this outer scroll view's (one finger would race the
  /// drawing recognizer for the same touch and lose to it).
  static func panTouchCount(for policy: PKCanvasViewDrawingPolicy) -> Int { policy == .anyInput ? 2 : 1 }

  private func applyPanTouchCount() {
    let count = Self.panTouchCount(for: HnotePencilPresence.drawingPolicy)
    if scrollView.panGestureRecognizer.minimumNumberOfTouches != count {
      scrollView.panGestureRecognizer.minimumNumberOfTouches = count
    }
  }

  /// A page's `isInkingInProgress` flipped (synchronously, from PencilKit's
  /// delegate or an eraser / lasso pan).
  private func strokeStateDidChange(_ active: Bool) {
    if active { strokeDidBegin() } else { strokeDidEnd() }
  }

  /// The Pencil is down: nothing else may move the document until it lifts.
  /// A pan, pinch, deceleration or settle already in flight stops where it is.
  private func strokeDidBegin() {
    var stopped: [String] = []
    if scrollView.isZooming, let pinch = scrollView.pinchGestureRecognizer {
      // Disabling a recognizer mid-gesture cancels it; UIKit then reports the
      // end of the zoom, which `scrollViewDidEndZooming` defers.
      pinch.isEnabled = false
      pinch.isEnabled = true
      stopped.append("pinch")
    }
    // Only a pan that has actually begun: a finger merely being tracked has a
    // pan still in `.possible`, which `HnoteCanvasScrollView` refuses when asked.
    if scrollView.isDragging {
      scrollView.panGestureRecognizer.isEnabled = false
      scrollView.panGestureRecognizer.isEnabled = true
      stopped.append("pan")
    }
    if scrollView.isDecelerating {
      scrollView.setContentOffset(scrollView.contentOffset, animated: false)
      stopped.append("deceleration")
    }
    if isSettlingOffset {
      stopSettle()
      settleDeferredByStroke = true
      stopped.append("settle")
    }
    // The frozen post-zoom snapshot would hide the ink being written: PencilKit
    // does not report a finished render after a canvas zoom change, so the
    // cover otherwise stays for its whole `sharpenTimeout`.
    if zoomCoverView != nil {
      removeZoomCover()
      stopped.append("zoom cover")
    }
    HnoteGestureLog.log("stroke began \(gestureStateSummary) offset=\(scrollView.contentOffset) zoom=\(scrollView.zoomScale)\(stopped.isEmpty ? "" : " stopped: " + stopped.joined(separator: ", "))")
  }

  private func strokeDidEnd() {
    HnoteGestureLog.log("stroke ended \(gestureStateSummary) offset=\(scrollView.contentOffset) zoom=\(scrollView.zoomScale)")
    // Next main turn: the page finishes its own end-of-stroke work first (undo
    // registration, the deferred window slide), then the document may move again.
    DispatchQueue.main.async { [weak self] in self?.runDeferredMotionWork() }
  }

  /// The zoom bake and / or settle that a stroke held back.
  private func runDeferredMotionWork() {
    guard superview != nil, !isStrokeActive else { return }
    if let scale = deferredBakeScale {
      deferredBakeScale = nil
      settleDeferredByStroke = false
      HnoteGestureLog.log("deferred zoom bake at \(scale)")
      bakeZoomIntoLayout(finalScale: scale)
      settleWhenIdle()
    } else if settleDeferredByStroke {
      settleDeferredByStroke = false
      settleWhenIdle()
    } else {
      runDeferredRefit()
    }
  }

  /// An Apple Pencil touched or hovered: from now on only it draws (persisted,
  /// see `HnotePencilPresence`), on every page of this and every later notebook,
  /// and one finger pans.
  private func notePencilSeen(_ how: String) {
    guard HnotePencilPresence.markPencilSeen() else { return }
    for pageView in pageViews.values { pageView.applyDrawingPolicy() }
    applyPanTouchCount()
    HnoteGestureLog.log("apple pencil seen (\(how)): canvas is now pencil-only, one finger pans")
  }

  @objc private func handlePencilHover(_ recognizer: UIHoverGestureRecognizer) {
    if recognizer.state == .began { notePencilSeen("hover") }
  }

  // MARK: - UIScrollViewDelegate

  public func viewForZooming(in scrollView: UIScrollView) -> UIView? {
    return contentView
  }

  public func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
    HnoteGestureLog.log("pan began \(gestureStateSummary) offset=\(scrollView.contentOffset)")
    panFollow.begin(offset: scrollView.contentOffset, translation: scrollView.panGestureRecognizer.translation(in: self))
    // Anchored on the first drag frame: how UIKit absorbs its begin slop is
    // its business; what must hold is 1:1 tracking from there on.
    panFollowNeedsRebase = true
    hasUserScrolledOrZoomed = true
    // A pan started right after a zoom must take over cleanly: first hand any
    // in-flight settle spring to the finger, then drop the post-zoom snapshot cover
    // so it can't sit static over a live pan (which reads as "the contents and the
    // page moving separately"). By now the crisp render is up, so removing the cover
    // just reveals the real page.
    cancelSettleAnimationIfNeeded()
    removeZoomCover()
  }

  public func scrollViewWillBeginZooming(_ scrollView: UIScrollView, with view: UIView?) {
    HnoteGestureLog.log("pinch began \(gestureStateSummary) zoom=\(scrollView.zoomScale)")
    hasUserScrolledOrZoomed = true
    cancelSettleAnimationIfNeeded()
    removeZoomCover()
  }

  private var hasNativeMotion: Bool {
    scrollView.isTracking || scrollView.isDragging || scrollView.isDecelerating ||
      scrollView.isZooming || scrollView.isZoomBouncing
  }

  /// End-of-gesture delegate calls can arrive before UIKit clears its motion
  /// flags. Try on the next main turn, using CURRENT geometry, never a target
  /// captured before another gesture. Native motion gets first ownership; its
  /// end callback retries this if it is still active now.
  private func settleWhenIdle() {
    DispatchQueue.main.async { [weak self] in
      guard let self, self.superview != nil, !self.isBakingZoom,
            !self.hasNativeMotion, !self.isSettlingOffset else { return }
      // Never under the Pencil: the stroke's end retries (`runDeferredMotionWork`).
      if self.isStrokeActive { self.settleDeferredByStroke = true; return }
      // A rotation that arrived mid-gesture re-fits now (it places the offset itself).
      self.runDeferredRefit()
      // Insets first (the range to settle into), then the spring — not
      // `updateContentInsetForCentering`, whose instant centring would replace
      // the settle's motion on a fitting axis with a jump.
      if self.isInfinite { self.updateContentInsetForCentering() } else { self.applyCenteringInsets() }
      self.startSettle(to: self.clampedOffset(self.scrollView.contentOffset))
    }
  }

  /// Begins the per-frame settle from the current offset to `target`. Skipped for a
  /// sub-half-point move (nothing to animate).
  private func startSettle(to target: CGPoint) {
    stopSettle()
    let from = scrollView.contentOffset
    guard hypot(target.x - from.x, target.y - from.y) > 0.5 else { return }
    HnoteGestureLog.log("settle \(from) → \(target) inset=\(scrollView.contentInset) content=\(scrollView.contentSize)")
    settleFrom = from
    settleTo = target
    settleStart = CACurrentMediaTime()
    // The settle is programmatic, not a finger pull — make sure the pull-to-add
    // affordance isn't left showing as the content passes back through the
    // overscrolled region on its way to rest.
    updatePullToAddAffordance(pull: 0)
    let link = CADisplayLink(target: self, selector: #selector(stepSettle))
    // ProMotion: the settle is finger-like motion, so ask for the full rate
    // while (and only while) it runs. Needs CADisableMinimumFrameDurationOnPhone
    // on iPhone (Info.plist); iPad Pro honours it as is.
    link.preferredFrameRateRange = CAFrameRateRange(minimum: 80, maximum: 120, preferred: 120)
    // `.common` so the settle keeps ticking during scroll-tracking run-loop modes.
    link.add(to: .main, forMode: .common)
    settleLink = link
  }

  /// One frame of the settle: ease-out cubic (same shape as the old
  /// `.curveEaseOut`), written straight to `contentOffset` on the main thread.
  @objc private func stepSettle() {
    // A native bounce may start after the link was scheduled. Never let two
    // animations write the offset in the same frame.
    guard !hasNativeMotion else {
      // A brief touch may end without a drag delegate callback. Pause in place
      // so releasing that touch still resumes from the current position. A real
      // drag/pinch cancels the link in its willBegin delegate callback.
      settleFrom = scrollView.contentOffset
      settleTo = clampedOffset(settleFrom)
      settleStart = CACurrentMediaTime()
      return
    }
    let elapsed = CACurrentMediaTime() - settleStart
    let t = settleDuration > 0 ? Swift.min(Swift.max(elapsed / settleDuration, 0), 1) : 1
    let eased = 1 - pow(1 - CGFloat(t), 3)
    scrollView.contentOffset = CGPoint(
      x: settleFrom.x + (settleTo.x - settleFrom.x) * eased,
      y: settleFrom.y + (settleTo.y - settleFrom.y) * eased
    )
    if t >= 1 { stopSettle() }
  }

  private func stopSettle() {
    settleLink?.invalidate()
    settleLink = nil
  }

  /// Hands an in-flight settle over to the finger. With a per-frame settle this is
  /// trivial — `contentOffset` is already exactly what's on screen (no presentation
  /// layer to interrogate), so simply stopping the link lets the new gesture
  /// continue from precisely where the spring was, with nothing left driving the
  /// offset behind it.
  private func cancelSettleAnimationIfNeeded() {
    stopSettle()
  }

  /// Tears down the zoom cover instantly (no fade), used when a new gesture
  /// starts so the frozen snapshot can't lag behind live pan/zoom.
  private func removeZoomCover() {
    let cover = zoomCoverView
    zoomCoverView = nil
    cover?.layer.removeAllAnimations()
    cover?.removeFromSuperview()
  }

  public func scrollViewDidZoom(_ scrollView: UIScrollView) {
    guard !isBakingZoom else { return }
    // Every pinch frame: a paged document that is smaller than the viewport on
    // an axis is put back in the middle of it (equal margins), whatever the
    // pinch's focal maths or the two-finger pan inside the pinch did on that
    // axis; an axis the page overflows keeps zooming about the fingers. Never
    // while the Pencil is down (a pinch cannot begin then, but one may be ending).
    if !isStrokeActive { recentreDuringPinch() }
    // Keep the eraser ring sized correctly against the fast (blurry) live
    // transform; the crisp re-render happens once, on release, in `bakeZoomIntoLayout`.
    pushLiveZoomToPages()
    applyAwaitedDisplayScales()
    syncCanvasViewports()
  }

  public func scrollViewDidEndZooming(_ scrollView: UIScrollView, with view: UIView?, atScale scale: CGFloat) {
    guard !isBakingZoom else { return }
    HnoteGestureLog.log("pinch ended at \(scale) \(gestureStateSummary)")
    // The bake re-sets every page's drawing: under a stroke in progress it
    // would drop the stroke, so it waits for the Pencil to lift.
    if isStrokeActive { deferredBakeScale = scale; return }
    bakeZoomIntoLayout(finalScale: scale)
    settleWhenIdle()
  }

  /// Fold the just-finished live pinch (`finalScale` = `scrollView.zoomScale`)
  /// into `committedZoom` and re-lay-out the document at that size, so each
  /// `PKCanvasView` is physically larger and PencilKit re-renders its tiles at
  /// native resolution (crisp) — instead of the scroll view's CALayer transform
  /// bitmap-scaling a 1× render (blurry). The focal point under the viewport
  /// center is preserved so the page doesn't jump on release. Because the layout
  /// scales uniformly by `committedZoom` (margins/gaps included), a content point
  /// `P` before the bake maps exactly to `P × finalScale` after it.
  private func bakeZoomIntoLayout(finalScale: CGFloat) {
    HnoteGestureLog.log("zoom bake at \(finalScale) (committed \(committedZoom)) \(gestureStateSummary)")
    guard bounds.width > 0 else { return }
    let newCommitted = (committedZoom * finalScale).clampedZoom(zoomFloor, zoomCeiling)
    // The realized factor may differ from `finalScale` if we hit a zoom bound.
    let appliedFactor = newCommitted / committedZoom
    guard abs(appliedFactor - 1) > 0.0001 else {
      // No effective change (already at a bound, or a pure two-finger PAN — the
      // pinch recognizer fires DidEndZooming with ~no scale change). Resync the
      // eraser scale and let the scroll view's own spring return any overscroll:
      // UIKit drives its bounce per-frame on the main thread, the same mechanism
      // that moves content under a tracked finger (which renders lag-free) —
      // only CA-ANIMATED offset changes (e.g. `UIView.animate`) are forbidden
      // in this file, because Metal-backed ink presents a frame behind those.
      pushLiveZoomToPages()
      return
    }

    // Content point under the on-screen center, in contentView (pre-bake) coords.
    // The screen center expressed in the scroll view's OWN coordinate system is
    // `bounds` center (`bounds.origin == contentOffset`, so this already folds in
    // the current pan); `convert` then accounts for the live zoom transform.
    let screenCenterInScroll = CGPoint(x: scrollView.bounds.midX, y: scrollView.bounds.midY)
    let focusInContent = scrollView.convert(screenCenterInScroll, to: contentView)
    let scaledFocus = CGPoint(x: focusInContent.x * appliedFactor, y: focusInContent.y * appliedFactor)
    // Infinite canvas: the same point in canvas space, to re-place the window around.
    let focusNatural = CGPoint(x: infiniteOrigin.x + focusInContent.x / committedZoom, y: infiniteOrigin.y + focusInContent.y / committedZoom)

    // Freeze the current on-screen appearance and lay it over the scroll view
    // BEFORE the swap. `afterScreenUpdates: false` captures what's already
    // rendered (including PencilKit ink) without forcing an extra commit; the
    // cover is cross-faded out below once the crisp render lands underneath.
    removeZoomCover()
    // Always worth a cover: it hides the 1–2 frame blank flash while the rescaled
    // PKDrawing re-tiles. Suppressing it during motion (an earlier attempt at the
    // ghost) just traded the ghost for that flash on every zoom. The cover is kept
    // and LOCKSTEPPED to the content instead — see `coverAnchorOffset`.
    let cover = scrollView.snapshotView(afterScreenUpdates: false)
    if let cover {
      cover.isUserInteractionEnabled = false
      cover.frame = scrollView.frame
      addSubview(cover)
      zoomCoverView = cover
    }

    // The whole swap (reset live zoom → grow layout → re-anchor → rescale ink)
    // must land in ONE screen commit with NO implicit animation. `scrollViewDidEndZooming`
    // frequently runs inside the zoom-bounce animation context, so a plain
    // constraint/offset change here gets animated → the visible stutter. Disabling
    // CATransaction actions + `performWithoutAnimation`, plus the `isBakingZoom`
    // reentrancy guard, makes the transition a single instantaneous frame.
    // Keep the focal point exactly put during the swap. Once native motion
    // finishes, settleWhenIdle computes the valid resting offset.
    var seamlessTarget = CGPoint.zero
    isBakingZoom = true
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    UIView.performWithoutAnimation {
      committedZoom = newCommitted
      scrollView.zoomScale = 1
      updateZoomBounds()
      rebuildPageConstraints()
      layoutIfNeeded()

      // The same content point now lives at `focus × appliedFactor` (uniform
      // scale). Put it back under the on-screen center so the ink stays exactly
      // where/what size it was during the pinch — only sharper, not resized/moved.
      // With `zoomScale == 1` a contentView point `P` sits on screen at
      // `P − contentOffset`, so the offset that centers `scaledFocus` is
      // `scaledFocus − halfViewport` (the visible half-size — NOT the bounds
      // center, which double-counts the old contentOffset and flings the page).
      updateContentInsetForCentering()
      if isInfinite {
        // The window keeps its laid-out size; re-place it (origin + offset + the
        // page's drawing transform, in one pass) so the focal point is at the
        // window's centre and still under the viewport's centre. Never out of range.
        placeInfiniteWindow(viewportCenterNatural: focusNatural)
        seamlessTarget = scrollView.contentOffset
      } else {
        seamlessTarget = CGPoint(
          x: scaledFocus.x - scrollView.bounds.width / 2,
          y: scaledFocus.y - scrollView.bounds.height / 2
        )
        // Hold the EXACT focal-preserving position for now (even if it's past a valid
        // edge), so the ink stays precisely where the pinch left it and the frozen
        // cover stays pixel-aligned for the sharpen. If it's out of range we spring to
        // the valid rest below instead of clamping instantly — an instant clamp is what
        // made zooming near an edge "not zoom into the right area" (the focal point got
        // yanked away on release). A centered zoom needs no subsequent movement.
        scrollView.contentOffset = seamlessTarget
      }
      // Now that the pages are physically enlarged, scale each drawing's
      // coordinates by the same factor so the ink fills the bigger page (crisp,
      // correct size) instead of staying fixed-size and shrinking.
      pushDisplayScaleToPages()
      pushLiveZoomToPages()
    }
    CATransaction.commit()
    isBakingZoom = false
    syncCanvasViewports()
    if panFollow.active { panFollowNeedsRebase = true }
    // The bake left the content at `seamlessTarget`, which is exactly the framing the
    // cover was captured at — so that's the offset where the two are pixel-aligned.
    // Any later offset change is tracked against this in `scrollViewDidScroll`.
    coverAnchorOffset = scrollView.contentOffset

    // The cover already follows contentOffset in scrollViewDidScroll. A zoom no
    // longer re-sets any page's drawing (each canvas zooms itself), and PencilKit
    // reports NO finished render after a canvas zoom change (measured: the cover
    // used to wait out its whole `sharpenTimeout`, 1.5 s, on every release), so a
    // zoom-only bake holds the frozen snapshot for `zoomOnlyCoverHold` and fades it. Where a page's drawing WAS re-set (a re-anchor on
    // an infinite canvas, `isRescaleRenderPending`) PencilKit does report a
    // finished render: the cover then stays fully opaque until every visible
    // page has (`onRescaleRendered`), capped by `sharpenTimeout` so a stuck
    // render cannot freeze the view.
    if let cover = zoomCoverView {
      coverBakeTime = CACurrentMediaTime()
      if pagesAwaitingRescaleRender > 0 {
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.sharpenTimeout) { [weak self] in
          // `alpha == 1`: not already fading (a fade keeps `zoomCoverView` until it ends).
          guard let self, self.zoomCoverView === cover, cover.alpha == 1 else { return }
          self.sharpenTimeoutCount += 1
          self.fadeOutZoomCover(cover)
        }
        revealSharpenedInkIfReady()
      } else {
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.zoomOnlyCoverHold) { [weak self] in
          guard let self, self.zoomCoverView === cover else { return }
          self.fadeOutZoomCover(cover)
        }
      }
    }
  }

  /// How long the frozen snapshot stays after a zoom-only bake. PencilKit
  /// re-tiles a zoomed canvas without a callback: measured on the simulator, a
  /// 3000-stroke page shows missing then washed-out tiles for ~270 ms after a
  /// zoom-out release (300 strokes: ~150 ms), so a 50 ms hold faded straight into
  /// half-drawn ink (16 video frames per release); 300 ms showed none.
  static let zoomOnlyCoverHold: TimeInterval = 0.3
  /// Nothing is moving the document and nothing is being written: a page may re-set
  /// its drawing now (a re-anchor, `HnotePageView.reanchorIfNeeded`) under a cover.
  /// A zoom bake in progress counts as rest: it has its own cover up, which the
  /// re-anchor shares (its re-set is flagged `isRescaleRenderPending`, so the bake's
  /// cover waits for the render callback).
  private var isAtRestForReanchor: Bool {
    if isBakingZoom { return true }
    return !hasNativeMotion && !isSettlingOffset && !isSlidingWindow && !isStrokeActive && deferredBakeScale == nil
      && zoomCoverView == nil
  }

  /// How many re-anchors put up a cover (test readout).
  private(set) var reanchorCoverCount = 0
  /// The least time a cover over a drawing re-set (a re-anchor) stays up, from the
  /// re-set. PencilKit's render callback is NOT "the tiles are on screen": on the
  /// simulator it arrived 47 ms (300 strokes) / 157 ms (3000) after the re-set, and
  /// the video then showed the ink missing (100 % / 88 % of its pixels) for ~100 ms and
  /// filling in until ~230 / ~330 ms. The notebook is at rest under this cover, so a
  /// longer hold costs nothing visible; a stroke, pan or pinch drops it at once.
  static let reanchorCoverHold: TimeInterval = 0.5
  /// Until when `revealSharpenedInkIfReady` keeps the cover (set per re-set).
  private var coverHoldUntil: CFTimeInterval = 0

  /// A page is about to re-set its drawing at rest (`onWillReanchor`): freeze the
  /// screen under the same snapshot cover a zoom bake uses, lifted when the page's
  /// render callback arrives (`onRescaleRendered` → `revealSharpenedInkIfReady`),
  /// capped by `sharpenTimeout`. The document is at rest, so the static cover cannot
  /// ghost; a pan, pinch or stroke beginning removes it as for a bake. A bake's own
  /// cover is kept as it is.
  private func coverForReanchor() {
    guard !isBakingZoom, zoomCoverView == nil, let cover = scrollView.snapshotView(afterScreenUpdates: false) else { return }
    cover.isUserInteractionEnabled = false
    cover.frame = scrollView.frame
    addSubview(cover)
    zoomCoverView = cover
    coverAnchorOffset = scrollView.contentOffset
    coverBakeTime = CACurrentMediaTime()
    reanchorCoverCount += 1
    DispatchQueue.main.asyncAfter(deadline: .now() + Self.sharpenTimeout) { [weak self] in
      guard let self, self.zoomCoverView === cover, cover.alpha == 1 else { return }
      self.sharpenTimeoutCount += 1
      self.fadeOutZoomCover(cover)
    }
  }

  /// The longest the frozen cover may wait for PencilKit's re-render.
  static let sharpenTimeout: TimeInterval = 1.5
  private var coverBakeTime: CFTimeInterval = 0
  /// Covers dropped by the timeout rather than a finished render (test readout).
  private(set) var sharpenTimeoutCount = 0
  /// Bake → crisp ink revealed, last zoom (test readout, ms).
  private(set) var lastSharpenWaitMs: Double = 0

  /// The zoom cover's on-screen opacity right now (0 = none; test readout).
  var zoomCoverOpacity: Float { zoomCoverView.map { $0.layer.presentation()?.opacity ?? $0.layer.opacity } ?? 0 }

  /// Pages in or near the viewport still re-rendering a rescaled drawing.
  var pagesAwaitingRescaleRender: Int {
    let visible = scrollView.convert(scrollView.bounds, to: contentView)
    return pageViews.values.filter { $0.isRescaleRenderPending && $0.frame.intersects(visible) }.count
  }

  /// Drops the zoom cover once nothing visible is still re-rendering.
  private func revealSharpenedInkIfReady() {
    guard let cover = zoomCoverView, cover.alpha == 1, !isBakingZoom, pagesAwaitingRescaleRender == 0 else { return }
    let hold = coverHoldUntil - CACurrentMediaTime()
    if hold > 0 {
      DispatchQueue.main.asyncAfter(deadline: .now() + hold) { [weak self] in
        guard let self, self.zoomCoverView === cover else { return }
        self.revealSharpenedInkIfReady()
      }
      return
    }
    fadeOutZoomCover(cover)
  }

  /// The fade owns only its snapshot; cancellation cannot move the document or
  /// remove a newer pinch's snapshot.
  private func fadeOutZoomCover(_ cover: UIView) {
    guard cover.alpha == 1 else { return }
    lastSharpenWaitMs = (CACurrentMediaTime() - coverBakeTime) * 1000
    UIView.animate(
      withDuration: 0.1, delay: 0, options: [.curveEaseOut],
      animations: { cover.alpha = 0 },
      completion: { [weak self] _ in
        cover.removeFromSuperview()
        if self?.zoomCoverView === cover { self?.zoomCoverView = nil }
      }
    )
  }

  /// Clamps a proposed content offset to the scroll view's valid range (its
  /// content bounds, respecting `contentInset`), so a baked-zoom re-center can't
  /// leave the document parked in dead space past the edge.
  private func clampedOffset(_ offset: CGPoint) -> CGPoint {
    let inset = scrollView.contentInset
    let size = expectedContentSize()
    let minX = -inset.left
    let minY = -inset.top
    let maxX = max(minX, size.width - scrollView.bounds.width + inset.right)
    let maxY = max(minY, size.height - scrollView.bounds.height + inset.bottom)
    return CGPoint(
      x: Swift.min(Swift.max(offset.x, minX), maxX),
      y: Swift.min(Swift.max(offset.y, minY), maxY)
    )
  }

  public func scrollViewDidScroll(_ scrollView: UIScrollView) {
    // Skip the reentrant callback fired by the bake's own `contentOffset` write —
    // it would read half-updated geometry and could flash the pull-to-add UI.
    guard !isBakingZoom, !isSlidingWindow else { return }
    // The two-finger pan inside a pinch moves the offset without a scale change
    // (`scrollViewDidZoom` does not fire for it): a fitting axis goes straight
    // back to the centre. Idempotent, so the write's own reentrant callback is a no-op.
    if scrollView.isZooming, !isStrokeActive { recentreDuringPinch() }
    recenterInfiniteWindowIfNeeded()
    applyAwaitedDisplayScales()
    syncCanvasViewports()
    // Keep the frozen cover locked to the page. The content can still be moving here
    // from sources `scrollViewWillBeginDragging` never sees — deceleration and
    // rubber-band bounce left over from the pan half of a two-finger gesture (that
    // hook already fired, so it won't fire again), and UIKit's zoom-bounce spring.
    // A static cover over that motion is the ghost; translating it by the offset
    // delta keeps it pixel-aligned, so it still hides the re-tile flash without ever
    // separating from the page. Content shifts by −delta on screen as the offset
    // grows, so the cover translates by −delta too.
    if let cover = zoomCoverView {
      cover.transform = CGAffineTransform(
        translationX: coverAnchorOffset.x - scrollView.contentOffset.x,
        y: coverAnchorOffset.y - scrollView.contentOffset.y
      )
    }
    updateActivePageIfNeeded()
    // Skipped during the programmatic settle: that motion is not a finger pull, so
    // pull-to-add must not arm (or fire its haptic) as the content springs back
    // through the overscrolled region. A real pull still fires it — creation is
    // gated on finger-lift in `scrollViewDidEndDragging`, which a settle never hits.
    if !isSettlingOffset { checkOverscrollCreatePage() }
    trackPanFollow()
  }

  /// The valid (non-rubber-band) offset range right now.
  private func validOffsetRange() -> CGRect {
    let inset = scrollView.adjustedContentInset
    let size = scrollView.contentSize
    let minX = -inset.left, minY = -inset.top
    let maxX = max(minX, size.width - scrollView.bounds.width + inset.right)
    let maxY = max(minY, size.height - scrollView.bounds.height + inset.bottom)
    return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
  }

  /// One drag frame into `panFollow`: during the pinch half of a gesture the
  /// fingers legitimately do not map 1:1, so measuring restarts after it.
  private func trackPanFollow() {
    guard panFollow.active, scrollView.isDragging else { return }
    let translation = scrollView.panGestureRecognizer.translation(in: self)
    if scrollView.isZooming || scrollView.isZoomBouncing || scrollView.pinchGestureRecognizer?.state == .changed || scrollView.pinchGestureRecognizer?.state == .began {
      panFollowNeedsRebase = true; return
    }
    if panFollowNeedsRebase {
      panFollowNeedsRebase = false
      panFollow.rebase(offset: scrollView.contentOffset, translation: translation)
      return
    }
    if let error = panFollow.frame(offset: scrollView.contentOffset, translation: translation, range: validOffsetRange()), error > 1 {
      HnoteGestureLog.log("pan off the finger by \(error) at offset=\(scrollView.contentOffset) expected=\(panFollow.expected(translation: translation)) range=\(validOffsetRange())")
    }
  }

  private func updateActivePageIfNeeded() {
    guard !orderedPageIds.isEmpty, bounds.width > 0 else { return }
    if isInfinite {
      guard activePageIndex != 0 else { return }
      activePageIndex = 0
      onActivePageChange(["pageId": orderedPageIds[0], "index": 0])
      scheduleReadyReport()
      return
    }
    // Page metrics in laid-out (committedZoom-baked) coordinates — dividing
    // contentOffset by the LIVE `scrollView.zoomScale` below lands us in that
    // same space.
    let pageWidth = pageNaturalWidth * committedZoom
    let pageHeight = pageWidth * pageHeightMultiplier
    let pageStep = pageHeight + pageGap * committedZoom
    let zoomScale = max(scrollView.zoomScale, 0.0001)

    let naturalOffsetY = scrollView.contentOffset.y / zoomScale
    let naturalViewportCenterY = naturalOffsetY + (scrollView.bounds.height / zoomScale) / 2
    let index = min(
      max(Int(floor(naturalViewportCenterY / pageStep)), 0),
      orderedPageIds.count - 1
    )

    guard index != activePageIndex else { return }
    activePageIndex = index
    onActivePageChange(["pageId": orderedPageIds[index], "index": index])
    scheduleReadyReport()
  }

  private func checkOverscrollCreatePage() {
    // An infinite note has exactly one canvas; it grows by itself, never by pull.
    guard !orderedPageIds.isEmpty, !isInfinite else { return }
    // expectedContentSize() already includes zoomScale — scrollView.contentSize
    // does too, so multiplying either by zoomScale again (as an earlier version
    // did) inflates the bottom edge past anywhere the user can actually pull,
    // and the trigger never fires.
    let contentHeight = expectedContentSize().height

    // The true bottom REST offset, for BOTH a tall document (bottom of content)
    // and a short one centered in the viewport (its centering `contentInset`
    // resolves this to the page's bottom rest). No short-document guard: the
    // trigger below fires only on an explicit rubber-band pull PAST this rest
    // (impossible without an intentional drag, now that `alwaysBounceVertical`
    // is on), so a short page can't false-trigger just by sitting there.
    let maxOffsetY = contentHeight - scrollView.bounds.height + scrollView.contentInset.bottom
    // How far past the last page's bottom edge the user has rubber-band-pulled,
    // in fixed screen points (the pull effort shouldn't scale with zoom). Drives
    // both the visual affordance and the create trigger, so they always agree.
    let pull = scrollView.contentOffset.y - maxOffsetY
    updatePullToAddAffordance(pull: pull)
    // Requires an actual rubber-band pull *past* the last page's bottom edge
    // (only possible because `scrollView.bounces = true`), not just scrolling
    // near the end of content — GoodNotes-style "pull past the edge to add a
    // page", with the bounce itself providing the resistance feel.
    //
    // This only ARMS the trigger; the page is created on finger-lift
    // (`scrollViewDidEndDragging`). Swiping back up past the threshold before
    // releasing disarms it here, cancelling the create. `didTriggerOverscrollCreate`
    // is reset the same way so a subsequent pull can re-arm cleanly.
    pullArmedForCreate = pull >= overscrollCreatePageThreshold
    if !pullArmedForCreate {
      didTriggerOverscrollCreate = false
    }
  }

  public func scrollViewDidEndDragging(_ scrollView: UIScrollView, willDecelerate decelerate: Bool) {
    HnoteGestureLog.log("pan ended \(gestureStateSummary) decelerate=\(decelerate) offset=\(scrollView.contentOffset) follow=\(panFollow.maxInRangeError) stalls=\(panFollow.stalls)/\(panFollow.frames)")
    panFollow.end()
    // Motion has fully stopped (no bounce/momentum to come) — apply any inset
    // recenter that was deferred while dragging. The decelerating case ends in
    // `scrollViewDidEndDecelerating` instead.
    if !decelerate { settleWhenIdle() }

    // Finger just lifted. Create a page only if the pull was still past the
    // threshold at release (and we haven't already fired for this pull).
    guard pullArmedForCreate, !didTriggerOverscrollCreate else { return }
    didTriggerOverscrollCreate = true
    pullArmedForCreate = false
    onRequestCreatePage([:])
  }

  public func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
    HnoteGestureLog.log("deceleration ended offset=\(scrollView.contentOffset) inset=\(scrollView.contentInset) content=\(scrollView.contentSize)")
    // Let UIKit finish its spring before correcting any remaining overscroll.
    settleWhenIdle()
  }

  // MARK: - Page long-press → delete

  /// Two-finger, not one: a plain single-finger long-press on the page needs to
  /// stay free for the system's own edit/paste menu (e.g. over a pasted image
  /// or lasso-captured selection) — see `HnotePageView.setupUndoGesture` for the
  /// matching two-finger pattern already used for undo on this same surface.
  /// Where the document was when a two-finger hold recognised: the page
  /// actions open on lift only if it is still there (a hold that became a
  /// pinch or a pan was a zoom, not a request for the page menu).
  private var pageHoldStart: (offset: CGPoint, zoom: CGFloat)?

  @objc private func handlePageLongPress(_ recognizer: UILongPressGestureRecognizer) {
    switch recognizer.state {
    case .began:
      pageHoldStart = (scrollView.contentOffset, committedZoom * scrollView.zoomScale)
    case .ended:
      defer { pageHoldStart = nil }
      guard let start = pageHoldStart, let pageView = recognizer.view as? HnotePageView else { return }
      let offset = scrollView.contentOffset
      let still = hypot(offset.x - start.offset.x, offset.y - start.offset.y) < 2
        && abs(committedZoom * scrollView.zoomScale - start.zoom) < 0.001
        && !scrollView.isDragging && !scrollView.isZooming
      HnoteGestureLog.log("page hold ended still=\(still)")
      if still { onPageLongPress(["pageId": pageView.pageId]) }
    default:
      pageHoldStart = nil
    }
  }

  // MARK: - Prop handlers

  func setPages(_ pages: [HnotePageRecord]) {
    let newIds = pages.map(\.id)
    // New pages read `HnotePencilPresence.drawingPolicy` as they are created
    // (the system toggle may have changed since this view was); keep the pan
    // touch count in step with it.
    applyPanTouchCount()

    // The web side recreates the `pages` array/objects on every re-render of the owning
    // screen, even for state changes unrelated to pages (opening the link
    // picker, editing the title, switching tools) — the bridge sees a "new"
    // value and calls this every time. Skip the (potentially large) Auto
    // Layout constraint teardown/rebuild below when the page set itself
    // hasn't actually changed — but background/image-layer fields can change
    // independently of the id list, so those are always re-synced below.
    if newIds != orderedPageIds {
      let newIdSet = Set(newIds)

      for id in orderedPageIds where !newIdSet.contains(id) {
        pageViews[id]?.removeFromSuperview()
        pageViews.removeValue(forKey: id)
      }

      for page in pages where pageViews[page.id] == nil {
        let pageView = HnotePageView(pageId: page.id)
        pageView.translatesAutoresizingMaskIntoConstraints = false
        pageView.setTool(currentTool)
        pageView.setColor(currentColorHex)
        pageView.setStrokeWidth(currentStrokeWidth)
        pageView.setNib(currentNib)
        pageView.setEraser(currentEraser)
        pageView.scribbleToErase = scribbleToErase
        configureLayoutMode(pageView)
        pageView.onImagesRestored = { [weak self] images in self?.onImagesRestored(["pageId": page.id, "images": images]) }
        pageView.onHistoryChanged = { [weak self] undo, redo in self?.onHistoryChanged(["pageId": page.id, "canUndo": undo, "canRedo": redo]) }
        pageView.onDrawingChanged = { [weak self] in
          self?.onDrawingChanged(["pageId": page.id])
        }
        pageView.onRescaleRendered = { [weak self] in self?.revealSharpenedInkIfReady() }
        pageView.reanchorGate = { [weak self] in self?.isAtRestForReanchor ?? true }
        pageView.onWillReanchor = { [weak self] atRest in
          guard let self else { return }
          // Also under a zoom bake's cover, which then waits for this re-set too.
          self.coverHoldUntil = CACurrentMediaTime() + Self.reanchorCoverHold
          if atRest { self.coverForReanchor() }
        }
        pageView.onContentExtentChanged = { [weak self] in
          self?.syncInfiniteWindow()
        }
        pageView.onInkingStateChanged = { [weak self] active in self?.strokeStateDidChange(active) }
        pageView.onLoadStateChanged = { [weak self] _ in self?.scheduleReadyReport() }
        pageView.onImageTransformChanged = { [weak self] imageId, x, y, width, height, rotation in
          self?.onImageTransformChanged([
            "pageId": page.id, "imageId": imageId,
            "x": x, "y": y, "width": width, "height": height, "rotation": rotation,
          ])
        }
        pageView.onSelectionScreenshot = { [weak self] path in
          self?.onSelectionScreenshot(["pageId": page.id, "path": path])
        }
        pageView.onImageDelete = { [weak self] imageId in
          self?.onImageDeleteRequested(["pageId": page.id, "imageId": imageId])
        }
        pageView.onEraserStrokeEnded = { [weak self] in
          self?.onRequestPenTool([:])
        }
        pageView.onPasteImage = { [weak self] path, aspectRatio, x, y in
          self?.onPasteImage([
            "pageId": page.id, "path": path,
            "aspectRatio": aspectRatio, "x": x, "y": y,
          ])
        }

        let longPress = UILongPressGestureRecognizer(target: self, action: #selector(handlePageLongPress(_:)))
        longPress.numberOfTouchesRequired = 2
        longPress.allowedTouchTypes = [UITouch.TouchType.direct.rawValue as NSNumber]
        // Recognises alongside the pinch / two-finger pan (two fingers resting
        // before a pinch is normal), and so acts on lift, only if the document
        // did not move under it — see `handlePageLongPress`.
        longPress.delegate = HeldPressYieldsToDocument.shared
        pageView.addGestureRecognizer(longPress)

        contentView.addSubview(pageView)
        pageViews[page.id] = pageView
      }

      orderedPageIds = newIds
      if activePageIndex >= orderedPageIds.count {
        activePageIndex = -1
      }
      rebuildPageConstraints()
    }

    let openingIndex = isInfinite ? 0 : max(activePageIndex, 0)
    for (index, page) in pages.enumerated() {
      guard let pageView = pageViews[page.id] else { continue }
      pageView.waitsForFirstRender = index == openingIndex
      pageView.setBackgroundUrl(page.backgroundUrl)
      pageView.setTemplate(page.template)
      pageView.setDrawingUrl(page.drawingUrl)
      pageView.setImages(page.images)
    }

    // A freshly added/loaded page adopts the current baked zoom: its layout
    // grows via `committedZoom` constraints, and `setDisplayScale` scales its
    // drawing to match (a no-op for pages already at scale). Also push the live
    // zoom for the eraser counter-scale.
    pushDisplayScaleToPages()
    pushLiveZoomToPages()
    scheduleReadyReport()
  }

  // MARK: - Load gate

  /// The page the notebook screen must wait for and its `HnotePageView.loadState`:
  /// the single canvas of an infinite note, otherwise the page under the
  /// viewport (the first page before the first scroll). Nil while there are no
  /// pages at all (a brand-new notebook before its first page is created).
  func currentPageLoadState() -> (pageId: String, state: String)? {
    guard !orderedPageIds.isEmpty else { return nil }
    let index = isInfinite ? 0 : min(max(activePageIndex, 0), orderedPageIds.count - 1)
    let pageId = orderedPageIds[index]
    guard let pageView = pageViews[pageId] else { return nil }
    return (pageId, pageView.loadState)
  }

  /// True once the current page's drawing, background and media are decoded
  /// and laid out — what `onReadyChanged` last said "ready" about.
  var isCurrentPageReady: Bool { currentPageLoadState()?.state == "ready" }

  /// Coalesces to one report per run-loop turn, after the pending layout pass
  /// (a `pendingDrawing` is applied in `layoutSubviews`; reporting synchronously
  /// from `setPages` would say "loading" and then "ready" a moment later anyway).
  private func scheduleReadyReport() {
    guard !readyReportScheduled else { return }
    readyReportScheduled = true
    DispatchQueue.main.async { [weak self] in
      guard let self else { return }
      self.readyReportScheduled = false
      self.reportReadyStateIfChanged()
    }
  }

  /// Every page's load state, aggregated: the notebook is presented only once
  /// ALL pages (not just the one under the viewport) have their drawing,
  /// background and media decoded and laid out — scrolling to a later page
  /// must never show it filling in.
  func notebookLoadProgress() -> NotebookLoadProgress {
    NotebookLoadProgress(states: orderedPageIds.map { pageViews[$0]?.loadState ?? "loading" })
  }

  /// True once every page is ready — what `onReadyChanged` last said "ready" about.
  var isNotebookReady: Bool { notebookLoadProgress().state == "ready" }

  private func reportReadyStateIfChanged() {
    guard let current = currentPageLoadState() else { return }
    let progress = notebookLoadProgress()
    let state = progress.state
    if let last = reportedReadyState, last.pageId == current.pageId, last.state == state,
       last.ready == progress.ready, last.total == progress.total { return }
    reportedReadyState = (current.pageId, state, progress.ready, progress.total)
    let elapsedMs = Int((CFAbsoluteTimeGetCurrent() - openedAt) * 1000)
    if state == "ready" {
      // Time-to-ready for the notebook as the user sees it: from this view's
      // creation (the screen opening) to the frame the gate can open on.
      NSLog("[hnote-canvas] %@ notebook (%d pages) ready %d ms after open", layout, progress.total, elapsedMs)
    }
    onReadyChanged([
      "pageId": current.pageId, "state": state, "ready": state == "ready", "elapsedMs": elapsedMs,
      "pagesReady": progress.ready + progress.failed, "pagesTotal": progress.total,
    ])
  }

  // MARK: - Infinite canvas window

  /// Places the window so `viewportCenterNatural` (a canvas point) sits at the
  /// window's centre AND under the viewport's centre, in one instantaneous
  /// change (no animation, nothing visibly moves when called from a slide/bake).
  /// `scrollView.zoomScale` must be 1 (it is, outside a live pinch).
  private func placeInfiniteWindow(viewportCenterNatural center: CGPoint) {
    // Not before the scroll view has its size: a placement against a zero
    // viewport would land half a window off and pollute `infiniteReach`.
    guard isInfinite, bounds.width > 0, scrollView.bounds.width > 0, scrollView.bounds.height > 0 else { return }
    let side = infiniteWindowSide
    let half = side / 2 / committedZoom
    let origin = CGPoint(x: center.x - half, y: center.y - half)
    let offset = CGPoint(x: side / 2 - scrollView.bounds.width / 2, y: side / 2 - scrollView.bounds.height / 2)
    let shift = CGPoint(x: offset.x - scrollView.contentOffset.x, y: offset.y - scrollView.contentOffset.y)
    HnoteGestureLog.log("infinite window placed at centre=\(center) (was origin=\(infiniteOrigin) offset=\(scrollView.contentOffset)) \(gestureStateSummary)")
    isSlidingWindow = true
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    UIView.performWithoutAnimation {
      infiniteOrigin = origin
      infiniteWindowPlaced = true
      if scrollView.contentOffset != offset { scrollView.contentOffset = offset }
      // Anything else that remembers an offset moves with it.
      coverAnchorOffset.x += shift.x; coverAnchorOffset.y += shift.y
      settleFrom.x += shift.x; settleFrom.y += shift.y
      settleTo.x += shift.x; settleTo.y += shift.y
      if panFollow.active { panFollowNeedsRebase = true }
      infinitePage?.setViewport(origin: origin, displayScale: committedZoom)
    }
    CATransaction.commit()
    isSlidingWindow = false
    syncCanvasViewports()
    extendInfiniteReach()
  }

  /// Slides the window back under the viewport once the viewport has drifted
  /// more than a sixth of the window from its centre, so the user never reaches
  /// an edge (the viewport is at most a third of the window, so after a slide
  /// there is always at least a sixth of a window — half a screen — of drawable
  /// room beyond every visible edge). Runs on every scroll frame, including
  /// mid-drag and mid-deceleration (UIScrollView applies gestures as per-frame
  /// deltas, so moving `contentOffset` underneath is seamless). Deferred while
  /// a Pencil stroke is in progress (re-setting the drawing under PencilKit
  /// would drop the stroke) and during a live pinch (the bake re-places).
  private func recenterInfiniteWindowIfNeeded() {
    guard isInfinite, infiniteWindowPlaced, !isBakingZoom, !isSlidingWindow, bounds.width > 0, let page = infinitePage else { return }
    guard scrollView.bounds.width > 0, scrollView.bounds.height > 0 else { return }
    guard !scrollView.isZooming, !scrollView.isZoomBouncing, abs(scrollView.zoomScale - 1) < 0.0001 else { return }
    guard !page.isInkingInProgress else { return }
    let side = infiniteWindowSide
    let center = CGPoint(x: scrollView.contentOffset.x + scrollView.bounds.width / 2, y: scrollView.contentOffset.y + scrollView.bounds.height / 2)
    let drift = CGPoint(x: center.x - side / 2, y: center.y - side / 2)
    guard abs(drift.x) > side / 6 || abs(drift.y) > side / 6 else { return }
    // Whole laid-out points, so the slide is pixel-exact on screen.
    let shift = CGPoint(x: drift.x.rounded(), y: drift.y.rounded())
    placeInfiniteWindow(viewportCenterNatural: CGPoint(
      x: infiniteOrigin.x + (side / 2 + shift.x) / committedZoom,
      y: infiniteOrigin.y + (side / 2 + shift.y) / committedZoom
    ))
  }

  /// Content changed or layout mode arrived: re-sync the page's viewport and
  /// slide if the (deferred) viewport drift calls for it.
  private func syncInfiniteWindow() {
    guard isInfinite else { return }
    if !infiniteWindowPlaced { updateContentInsetForCentering() }
    recenterInfiniteWindowIfNeeded()
    syncCanvasViewports()
    extendInfiniteReach()
  }

  /// Keeps every page's PKCanvasView viewport-sized (see
  /// `HnotePageView.setCanvasVisibleRect`). PencilKit draws a stroke in
  /// progress — and the page's existing ink with it — through a Metal drawable
  /// the size of the canvas, and gets none past ~8192 px on a side ("No
  /// drawable available; skipping frame"): an infinite window always was that
  /// big (#108), and a paged page is that big once the baked zoom passes ≈3.2×
  /// on a 13" iPad (a Letter page 1000 × 1294 pt × zoom × 2 px). Past it the
  /// ink on screen vanished or jumped for the length of every stroke and came
  /// back on lift. Pages off screen keep their last frame (nothing inks there);
  /// one scrolling into view is re-framed before it shows.
  private func syncCanvasViewports() {
    guard scrollView.bounds.width > 0, scrollView.bounds.height > 0 else { return }
    for pageView in pageViews.values {
      pageView.setCanvasVisibleRect(scrollView.convert(scrollView.bounds, to: pageView))
    }
  }

  private func extendInfiniteReach() {
    guard isInfinite, infiniteWindowPlaced else { return }
    let side = infiniteWindowSide / committedZoom
    var reach = infiniteReach.union(CGRect(origin: infiniteOrigin, size: CGSize(width: side, height: side)))
    if let extent = infinitePage?.contentExtentNatural { reach = reach.union(extent) }
    infiniteReach = reach
  }

  /// The document's current laid-out size in points, including live zoom —
  /// what the self-test reads to check an infinite canvas fills the viewport.
  func currentContentSize() -> CGSize {
    layoutIfNeeded()
    return expectedContentSize()
  }

  /// Natural canvas area reachable so far (every window position visited plus
  /// the content's extent) — how the self-test watches an infinite canvas grow
  /// in all four directions. The whole page for a paged notebook.
  func currentCanvasRect() -> CGRect {
    layoutIfNeeded()
    if isInfinite { extendInfiniteReach(); return infiniteReach.isNull ? .zero : infiniteReach }
    let width = pageNaturalWidth
    return CGRect(x: 0, y: 0, width: width, height: width * pageHeightMultiplier)
  }

  /// Pans the viewport by (dx, dy) screen points as if the user had dragged,
  /// then lets the window follow — the self-test's way to travel the canvas.
  func panBy(dx: CGFloat, dy: CGFloat, promise: Promise) {
    hasUserScrolledOrZoomed = true
    scrollView.contentOffset = CGPoint(x: scrollView.contentOffset.x + dx, y: scrollView.contentOffset.y + dy)
    recenterInfiniteWindowIfNeeded()
    promise.resolve(nil)
  }

  // MARK: - Infinite canvas viewport (remembered per notebook by the app)

  /// A viewport request made before the scroll view has a size (a notebook
  /// being opened): applied by the first placement instead of the origin.
  private var pendingInfiniteViewport: (center: CGPoint, zoom: CGFloat)?

  /// The viewport as the app remembers it between opens: the canvas point
  /// (natural coordinates) under the centre of the screen plus the baked zoom.
  /// nil for a paged notebook or before the window has been placed.
  func currentInfiniteViewport() -> (center: CGPoint, zoom: CGFloat)? {
    guard isInfinite, infiniteWindowPlaced, scrollView.bounds.width > 0 else { return nil }
    let center = CGPoint(
      x: infiniteOrigin.x + (scrollView.contentOffset.x + scrollView.bounds.width / 2) / committedZoom,
      y: infiniteOrigin.y + (scrollView.contentOffset.y + scrollView.bounds.height / 2) / committedZoom
    )
    return (center, committedZoom)
  }

  /// The canvas point under the centre of the screen in the infinite canvas's
  /// image units (fractions of `infiniteUnitWidth` from the canvas origin, the
  /// space `ImageGeometry` is stored in) — where an image added from the
  /// toolbar (image tool, "+ scan") lands. nil for a paged notebook.
  func infiniteViewportCentreInImageUnits() -> CGPoint? {
    guard let current = currentInfiniteViewport(), infiniteUnitWidth > 0 else { return nil }
    return CGPoint(x: current.center.x / infiniteUnitWidth, y: current.center.y / infiniteUnitWidth)
  }

  /// Puts `center` (a canvas point) under the centre of the screen at `zoom`
  /// (clamped to the zoom range), instantly — the same single-frame window
  /// placement a zoom bake or slide does. Before the first layout the request
  /// is kept and applied in place of the origin placement, so a reopened
  /// notebook never shows the origin first.
  func setInfiniteViewport(center: CGPoint, zoom: CGFloat) {
    guard isInfinite, center.x.isFinite, center.y.isFinite, zoom.isFinite, zoom > 0 else { return }
    pendingInfiniteViewport = (center, zoom)
    applyPendingInfiniteViewportIfPossible()
  }

  /// Frames the drawing's bounding box, plus `margin` screen points on every
  /// side, in the viewport (zoom clamped to the range, so a huge drawing is
  /// framed at the minimum zoom around its centre). An empty canvas goes back
  /// to where a new note starts — the origin at 1× — and returns false.
  @discardableResult
  func fitInfiniteContent(margin: CGFloat = 24) -> Bool {
    guard isInfinite, scrollView.bounds.width > 0, scrollView.bounds.height > 0 else { return false }
    guard let extent = infinitePage?.contentExtentNatural, extent.width.isFinite, extent.height.isFinite else {
      setInfiniteViewport(center: CGPoint(x: scrollView.bounds.width / 2, y: scrollView.bounds.height / 2), zoom: 1)
      return false
    }
    let available = CGSize(
      width: max(scrollView.bounds.width - 2 * margin, 1),
      height: max(scrollView.bounds.height - 2 * margin, 1)
    )
    let zoom = min(available.width / max(extent.width, 1), available.height / max(extent.height, 1))
    setInfiniteViewport(center: CGPoint(x: extent.midX, y: extent.midY), zoom: zoom)
    return true
  }

  /// The natural canvas rect on screen right now (nil before the window is placed).
  func currentInfiniteVisibleRect() -> CGRect? {
    guard let (center, zoom) = currentInfiniteViewport() else { return nil }
    let size = CGSize(width: scrollView.bounds.width / zoom, height: scrollView.bounds.height / zoom)
    return CGRect(x: center.x - size.width / 2, y: center.y - size.height / 2, width: size.width, height: size.height)
  }

  /// The drawing's bounding box in natural canvas coordinates (nil when empty
  /// or not an infinite canvas) — what "jump to content" frames.
  func infiniteContentExtent() -> CGRect? { isInfinite ? infinitePage?.contentExtentNatural : nil }

  /// Whether any of the drawing's bounding box is on screen — nil when there is
  /// no content (or no infinite window) to speak of. A test hook.
  func infiniteContentIsVisible() -> Bool? {
    guard let visible = currentInfiniteVisibleRect(), let extent = infiniteContentExtent() else { return nil }
    return visible.intersects(extent)
  }

  private func applyPendingInfiniteViewportIfPossible() {
    guard let request = pendingInfiniteViewport, isInfinite, bounds.width > 0,
          scrollView.bounds.width > 0, scrollView.bounds.height > 0 else { return }
    pendingInfiniteViewport = nil
    // The request owns the viewport from here on: no later layout pass may
    // re-place the window at the origin, and no settle/cover from an earlier
    // gesture may keep moving the old one.
    hasUserScrolledOrZoomed = true
    stopSettle()
    removeZoomCover()
    let zoom = request.zoom.clampedZoom(minZoom, maxZoom)
    isBakingZoom = true
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    UIView.performWithoutAnimation {
      if abs(zoom - committedZoom) > 0.0001 {
        committedZoom = zoom
        scrollView.zoomScale = 1
        updateZoomBounds()
        rebuildPageConstraints()
        layoutIfNeeded()
      }
      // Re-places the window (origin + offset + the page's drawing transform at
      // the new scale) with the requested point at its centre.
      placeInfiniteWindow(viewportCenterNatural: request.center)
    }
    CATransaction.commit()
    isBakingZoom = false
    pushLiveZoomToPages()
  }

  /// Appends a pen stroke through `points` (natural 1× page points) on a page,
  /// as if the user drew it — the self-test's way to put ink on a canvas.
  func drawStroke(pageId: String, points: [CGPoint], promise: Promise) {
    guard let pageView = pageViews[pageId] else { promise.reject("ERR_PAGE", "Unknown page \(pageId)"); return }
    pageView.appendStroke(naturalPoints: points)
    promise.resolve(nil)
  }

  func setTool(_ tool: String) {
    currentTool = tool
    for pageView in pageViews.values { pageView.setTool(tool) }
  }

  func setColor(_ hex: String) {
    currentColorHex = hex
    for pageView in pageViews.values { pageView.setColor(hex) }
  }

  func setStrokeWidth(_ width: Double) {
    currentStrokeWidth = width
    for pageView in pageViews.values { pageView.setStrokeWidth(width) }
  }

  func setNib(_ nib: PenNib) {
    currentNib = nib
    for pageView in pageViews.values { pageView.setNib(nib) }
  }

  private var currentEraser = EraserConfig()
  private var scribbleToErase = false

  /// The eraser in hand (mode / size / filter), for every page.
  func setEraser(_ config: EraserConfig) {
    currentEraser = config
    for pageView in pageViews.values { pageView.setEraser(config) }
  }

  /// Scribble-to-erase on or off (Settings → pencil), for every page.
  func setScribbleToErase(_ on: Bool) {
    scribbleToErase = on
    for pageView in pageViews.values { pageView.scribbleToErase = on }
  }

  // MARK: - Async functions (page-keyed)

  func exportDrawing(pageId: String, promise: Promise) {
    guard let pageView = pageViews[pageId] else {
      promise.reject("ERR_PAGE_NOT_FOUND", "No page with id \(pageId)")
      return
    }
    pageView.exportDrawing(promise: promise)
  }

  func exportPreview(pageId: String, scale: Double, promise: Promise) {
    guard let pageView = pageViews[pageId] else {
      promise.reject("ERR_PAGE_NOT_FOUND", "No page with id \(pageId)")
      return
    }
    pageView.exportPreview(scale: scale, promise: promise)
  }

  func loadDrawing(pageId: String, base64: String, promise: Promise) {
    guard let pageView = pageViews[pageId] else {
      promise.reject("ERR_PAGE_NOT_FOUND", "No page with id \(pageId)")
      return
    }
    pageView.loadDrawing(base64: base64, promise: promise)
  }

  func undo(pageId: String, promise: Promise) {
    guard let pageView = pageViews[pageId] else {
      promise.reject("ERR_PAGE_NOT_FOUND", "No page with id \(pageId)")
      return
    }
    pageView.undoDrawing(promise: promise)
  }

  func redo(pageId: String, promise: Promise) {
    guard let pageView = pageViews[pageId] else {
      promise.reject("ERR_PAGE_NOT_FOUND", "No page with id \(pageId)")
      return
    }
    pageView.redoDrawing(promise: promise)
  }

  func loadDrawingFromFile(pageId: String, path: String, promise: Promise) {
    guard let pageView = pageViews[pageId] else {
      promise.reject("ERR_PAGE_NOT_FOUND", "No page with id \(pageId)")
      return
    }
    pageView.loadDrawingFromFile(path: path, promise: promise)
  }

  func exportDrawingToFile(pageId: String, path: String, promise: Promise) {
    guard let pageView = pageViews[pageId] else {
      promise.reject("ERR_PAGE_NOT_FOUND", "No page with id \(pageId)")
      return
    }
    pageView.exportDrawingToFile(path: path, promise: promise)
  }

  func exportPreviewToFile(pageId: String, scale: Double, path: String, promise: Promise) {
    guard let pageView = pageViews[pageId] else {
      promise.reject("ERR_PAGE_NOT_FOUND", "No page with id \(pageId)")
      return
    }
    pageView.exportPreviewToFile(scale: scale, path: path, promise: promise)
  }

  func scrollToPage(index: Int, animated: Bool, promise: Promise) {
    guard index >= 0, index < orderedPageIds.count, bounds.width > 0 else {
      promise.reject("ERR_PAGE_INDEX", "Index \(index) out of range")
      return
    }
    if isInfinite { promise.resolve(nil); return } // one canvas; the viewport is wherever the user left it
    // Page metrics in laid-out (committedZoom-baked) coords; × live zoom lands
    // in the scroll view's content-offset space.
    let pageWidth = pageNaturalWidth * committedZoom
    let pageHeight = pageWidth * pageHeightMultiplier
    let pageStep = pageHeight + pageGap * committedZoom
    let liveZoom = scrollView.zoomScale
    // Clamped into the scroll view's valid range, which on an axis the document
    // does not fill is its centred position (the centering insets) — so jumping
    // to the first page of a short, zoomed-out document keeps it centred rather
    // than pinning it to the top.
    let target = clampedOffset(CGPoint(x: scrollView.contentOffset.x, y: CGFloat(index) * pageStep * liveZoom))
    // Conservative: while zoomed, jump instantly rather than easing a long
    // programmatic scroll of the enlarged canvas (finger-driven springs are
    // per-frame and fine; this is not a gesture, and instant navigation is
    // also snappier). At the fit keep the animation.
    let animateJump = animated && abs(committedZoom - zoomFloor) < 0.02
    scrollView.setContentOffset(target, animated: animateJump)
    promise.resolve(nil)
  }
}

private extension CGFloat {
  /// Clamp to a zoom range. Explicit `Swift.min`/`Swift.max` so the bare names
  /// don't resolve to `CGFloat`'s own `min`/`max` representable-value statics.
  func clampedZoom(_ lower: CGFloat, _ upper: CGFloat) -> CGFloat {
    Swift.min(Swift.max(self, lower), upper)
  }
}
