import ExpoModulesCore
import UIKit

/// Owns the whole multi-page hnote document: a native `UIScrollView` provides
/// pinch-zoom (focal-point anchoring, momentum, rubber-band bounce — all native,
/// for free) and paging/panning, with one `HnotePageView` per page stacked
/// vertically inside it. RN keeps owning data (React Query hooks, autosave,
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
  private let scrollView = UIScrollView()
  private let contentView = UIView()

  private var pageViews: [String: HnotePageView] = [:]
  private var orderedPageIds: [String] = []
  private var pageConstraints: [NSLayoutConstraint] = []

  private var currentTool = "pen"
  private var currentColorHex = "#000000"
  private var currentStrokeWidth = 4.0

  // Geometry, mirrored from RN props — RN's TS constants remain the single
  // source of truth; these are just the Swift-side copies forwarded down so
  // page layout here matches the toolbar/screen exactly.
  var pageAspectRatio: CGFloat = 8.5 / 11 { didSet { rebuildPageConstraints() } }
  var pageMargin: CGFloat = 16 { didSet { rebuildPageConstraints() } }
  var pageGap: CGFloat = 24 { didSet { rebuildPageConstraints() } }
  var minZoom: CGFloat = 0.5 { didSet { updateZoomBounds() } }
  var maxZoom: CGFloat = 5.0 { didSet { updateZoomBounds() } }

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
  // (b) each page's DRAWING coordinates (`HnotePageView.setDisplayScale`, so the
  // ink grows WITH the page and re-renders at native resolution — a bare layout
  // grow would leave stroke coordinates fixed and the ink would shrink relative
  // to the page). `scrollView.zoomScale` carries only the LIVE in-flight pinch
  // (a fast, blurry transform) on top, reset to 1 in `scrollViewDidEndZooming`.
  private var committedZoom: CGFloat = 1
  /// True only while `bakeZoomIntoLayout` is mutating zoom/constraints/offset.
  /// Resetting `zoomScale` and `contentOffset` fires reentrant
  /// `scrollViewDidZoom`/`scrollViewDidScroll` callbacks mid-bake; letting them
  /// run their centering/active-page/overscroll work against the half-updated
  /// state is what made the release visibly stutter, so they early-return while
  /// this is set (the bake reasserts the final state itself).
  private var isBakingZoom = false
  /// A frozen snapshot of the page laid OVER the scroll view during a zoom bake,
  /// cross-faded out once PencilKit has re-rendered the rescaled drawing — hides
  /// the 1–2 frame blank flash that a `PKDrawing` swap causes (PencilKit discards
  /// its tiles and re-renders asynchronously). Because the bake is visually
  /// seamless (same size/position), the snapshot stays aligned with the crisp
  /// result underneath, so fading it reads as "sharpening", never a blink.
  private var zoomCoverView: UIView?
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

  public required init(appContext: AppContext? = nil) {
    super.init(appContext: appContext)
    backgroundColor = UIColor(white: 23.0 / 255.0, alpha: 1)
    setupScrollView()
  }

  private func setupScrollView() {
    scrollView.delegate = self
    scrollView.bounces = true
    scrollView.bouncesZoom = true
    // Let even a single page (shorter than the viewport) be rubber-band-pulled
    // past its bottom, so pull-to-add-page works from the very first page — not
    // only once the document overflows the screen.
    scrollView.alwaysBounceVertical = true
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
    NSLog("HNOTE_DBG WAB35 pinch-clamp build loaded (2026-07-17)")
    pullToAddContainer.translatesAutoresizingMaskIntoConstraints = false
    pullToAddContainer.alpha = 0
    pullToAddContainer.isUserInteractionEnabled = false
    insertSubview(pullToAddContainer, belowSubview: scrollView)

    pullToAddIcon.contentMode = .scaleAspectFit
    pullToAddIcon.tintColor = UIColor(white: 0.6, alpha: 1)
    pullToAddIcon.translatesAutoresizingMaskIntoConstraints = false

    pullToAddLabel.text = "Pull to Add Page"
    pullToAddLabel.textColor = UIColor(white: 0.6, alpha: 1)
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
      pullToAddIcon.tintColor = .systemBlue
      pullToAddLabel.text = "Release to Add Page"
      pullToAddLabel.textColor = .systemBlue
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
      pullToAddIcon.tintColor = UIColor(white: 0.6, alpha: 1)
      pullToAddIcon.transform = .identity
      pullToAddLabel.text = "Pull to Add Page"
      pullToAddLabel.textColor = UIColor(white: 0.6, alpha: 1)
      didArmPullToAdd = false
    }
  }

  public override func layoutSubviews() {
    super.layoutSubviews()
    updateContentInsetForCentering()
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
    let margin = pageMargin * committedZoom
    var previousBottomAnchor = contentView.topAnchor
    var topGap = pageGap * committedZoom / 2

    for id in orderedPageIds {
      guard let pageView = pageViews[id] else { continue }
      let leading = pageView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: margin)
      let trailing = pageView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -margin)
      let top = pageView.topAnchor.constraint(equalTo: previousBottomAnchor, constant: topGap)
      let height = pageView.heightAnchor.constraint(equalTo: pageView.widthAnchor, multiplier: 1 / pageAspectRatio)
      pageConstraints.append(contentsOf: [leading, trailing, top, height])
      previousBottomAnchor = pageView.bottomAnchor
      topGap = pageGap * committedZoom
    }

    if let lastId = orderedPageIds.last, let lastPageView = pageViews[lastId] {
      pageConstraints.append(
        contentView.bottomAnchor.constraint(equalTo: lastPageView.bottomAnchor, constant: pageGap * committedZoom / 2)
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
    let constraint = contentView.widthAnchor.constraint(
      equalToConstant: stableContentWidth * committedZoom
    )
    constraint.isActive = true
    contentWidthConstraint = constraint
  }

  /// The live pinch range allowed on top of the baked zoom, so the composed
  /// `effectiveZoom` (committedZoom × zoomScale) always stays within
  /// [minZoom, maxZoom] regardless of how much is already baked in.
  private func updateZoomBounds() {
    scrollView.minimumZoomScale = minZoom / committedZoom
    scrollView.maximumZoomScale = maxZoom / committedZoom
  }

  /// Pushes the LIVE (in-flight pinch) zoom to every page so the eraser ring can
  /// counter-scale and stay a constant on-screen size. NOT `effectiveZoom`: the
  /// baked zoom now lives in each page's drawing coordinates (`setDisplayScale`),
  /// so only the live transform on top needs countering — at rest this is 1.
  private func pushLiveZoomToPages() {
    for pageView in pageViews.values { pageView.setZoomScale(scrollView.zoomScale) }
  }

  /// Bakes the current document zoom into every page's DRAWING coordinates, so
  /// the ink grows with the enlarged page and re-renders crisp (rather than
  /// staying fixed-size and shrinking relative to the page). Called only when
  /// `committedZoom` actually changes (bake) or a page is (re)created — the
  /// per-page rescale is not something to run every pinch frame.
  private func pushDisplayScaleToPages() {
    for pageView in pageViews.values { pageView.setDisplayScale(committedZoom) }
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
      return CGSize(width: stableContentWidth * committedZoom * liveZoom, height: bounds.height * liveZoom)
    }
    let pageWidth = (stableContentWidth - pageMargin * 2) * committedZoom
    let pageHeight = pageWidth / pageAspectRatio
    let totalHeight = CGFloat(orderedPageIds.count) * (pageHeight + pageGap * committedZoom)
    return CGSize(width: stableContentWidth * committedZoom * liveZoom, height: totalHeight * liveZoom)
  }

  /// Centers the document within the viewport when it's smaller than the
  /// viewport on a given axis (zoomed out, or a short document), GoodNotes-
  /// style — via `contentInset`, which is purely a `UIScrollView` property and
  /// can never conflict with `contentView`'s Auto Layout constraints the way
  /// directly mutating `contentView.center` did before (see the type doc above).
  private func updateContentInsetForCentering() {
    guard bounds.width > 0 else { return }
    // NEVER mutate `contentInset` while the user is dragging or the scroll view
    // is mid-bounce/deceleration (but DO during a zoom bake, which reasserts its
    // own offset). UIScrollView instantly shifts `contentOffset` when the inset
    // changes, so a relayout that lands during the edge rubber-band snap-back
    // (e.g. a save-driven `rebuildPageConstraints`/`layoutSubviews` from RN) jerks
    // the page and its contents — the "items lag behind / glitch on edge snap-back"
    // bug. The inset only actually changes when content size/zoom changes, which
    // can't happen during a pure pan, so deferring it to the settle
    // (`scrollViewDidEndDragging`/`DidEndDecelerating`) is loss-free. This mirrors
    // the same lesson the live-pinch path already applies in `scrollViewDidZoom`.
    if !isBakingZoom, scrollView.isDragging || scrollView.isDecelerating {
      return
    }
    let size = expectedContentSize()
    let horizontalInset = max((scrollView.bounds.width - size.width) / 2, 0)
    let verticalInset = max((scrollView.bounds.height - size.height) / 2, 0)
    scrollView.contentInset = UIEdgeInsets(
      top: verticalInset, left: horizontalInset, bottom: verticalInset, right: horizontalInset
    )

    // `contentInset` only defines the rest position the scroll view springs
    // back to after a user-driven pan/zoom — it has no effect on the initial
    // `contentOffset`, which defaults to (0, 0). Without this, the document
    // renders pinned to the top-left on first appearance until some unrelated
    // prop update (e.g. a save-triggered relayout) happens to nudge the
    // scroll view into its inset rest position. Snap to it directly — every
    // call, not just once — until the user actually touches the canvas, at
    // which point their gesture owns the offset and we stop overriding it.
    if !hasUserScrolledOrZoomed {
      scrollView.contentOffset = CGPoint(x: -horizontalInset, y: -verticalInset)
    }
  }

  // MARK: - UIScrollViewDelegate

  public func viewForZooming(in scrollView: UIScrollView) -> UIView? {
    return contentView
  }

  public func scrollViewWillBeginDragging(_ scrollView: UIScrollView) {
    hasUserScrolledOrZoomed = true
    // A pan started right after a zoom must take over cleanly: drop the post-zoom
    // snapshot cover so it can't sit static over a live pan (which reads as "the
    // contents and the page moving separately"). By now the crisp render is up, so
    // removing it just reveals the real page.
    removeZoomCover()
  }

  public func scrollViewWillBeginZooming(_ scrollView: UIScrollView, with view: UIView?) {
    hasUserScrolledOrZoomed = true
    removeZoomCover()
  }

  /// When zoomed in, never let a flick's momentum land in an overscrolled position:
  /// clamp the deceleration target to the valid content range. An overscrolled
  /// landing would rubber-band back, and that automatic snap-back is a fast content
  /// motion the zoom-enlarged `PKCanvasView` re-tiles its ink a frame behind — the
  /// "strokes lag behind the page" glitch. At ~1× we leave the target alone so the
  /// bottom overscroll that arms pull-to-add-page still works.
  public func scrollViewWillEndDragging(
    _ scrollView: UIScrollView, withVelocity velocity: CGPoint,
    targetContentOffset: UnsafeMutablePointer<CGPoint>
  ) {
    guard abs(committedZoom - 1) >= 0.02 else { return }
    targetContentOffset.pointee = clampedOffset(targetContentOffset.pointee)
  }

  /// Tears down the zoom cover instantly (no fade), used when a new gesture
  /// starts so the frozen snapshot can't lag behind live pan/zoom.
  private func removeZoomCover() {
    zoomCoverView?.layer.removeAllAnimations()
    zoomCoverView?.removeFromSuperview()
    zoomCoverView = nil
  }

  /// Enables the rubber-band edge bounce ONLY at natural (1×) zoom. The "ink lags
  /// behind the page on the snap-back" glitch is PencilKit re-tiling the
  /// zoom-enlarged canvas as the content springs back from an overscrolled edge
  /// (it only happens when panned *outside* the page and it snaps back — panning
  /// *within* the page is fine). At 1× each page's canvas is viewport-sized and
  /// fully rendered, so its edge bounce is smooth — and it's needed there:
  /// `alwaysBounceVertical` + this bounce is what arms pull-to-add-page. Once zoomed
  /// (in OR out), `bounces = false` makes the content stop hard at its valid edges,
  /// so there is no drag-time overscroll to snap back from. (Momentum overscroll is
  /// blocked separately in `scrollViewWillEndDragging`, and the zoom-settle no
  /// longer animates — see `bakeZoomIntoLayout` — so when zoomed there is no
  /// automatic slide left for the ink to lag through.)
  private func updateBounceForZoom() {
    // A small tolerance so pinching roughly back to natural size re-enables the
    // bounce (and pull-to-add) — and because a ~1× canvas is small enough not to
    // re-tile/lag on a bounce anyway. Any real zoom (well beyond 2%) disables it.
    scrollView.bounces = abs(committedZoom - 1) < 0.02
  }

  public func scrollViewDidZoom(_ scrollView: UIScrollView) {
    guard !isBakingZoom else { return }
    // Deliberately NOT re-centering (contentInset) here: mutating contentInset
    // every zoom frame shifts the content the moment it crosses fit-to-width
    // (inset flips >0 → 0), which the user sees as a jump. Centering is applied
    // on zoom-end (the bake) and on layout instead. During the live pinch we only
    // keep the eraser ring sized correctly against the fast (blurry) transform;
    // the crisp re-render happens once, on release, in `bakeZoomIntoLayout`.
    pushLiveZoomToPages()
  }

  public func scrollViewDidEndZooming(_ scrollView: UIScrollView, with view: UIView?, atScale scale: CGFloat) {
    bakeZoomIntoLayout(finalScale: scale)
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
    guard bounds.width > 0 else { return }
    let newCommitted = (committedZoom * finalScale).clampedZoom(minZoom, maxZoom)
    // The realized factor may differ from `finalScale` if we hit a zoom bound.
    let appliedFactor = newCommitted / committedZoom
    guard abs(appliedFactor - 1) > 0.0001 else {
      // No effective change (already at a bound, or a pure two-finger PAN — the
      // pinch recognizer fires DidEndZooming with ~no scale change). Resync the
      // eraser scale, and if the zoom machinery let the gesture end overscrolled,
      // land on the valid rest in this same frame: returning with an
      // out-of-range offset hands it to UIKit's animated snap-back, the exact
      // automatic slide the zoom-enlarged ink lags behind. (With the per-frame
      // clamp in `scrollViewDidScroll` the residual here is at most a frame of
      // finger motion — this is a safety net.)
      pushLiveZoomToPages()
      if abs(committedZoom - 1) >= 0.02 {
        let clamped = clampedOffset(scrollView.contentOffset)
        if clamped != scrollView.contentOffset {
          UIView.performWithoutAnimation { scrollView.contentOffset = clamped }
        }
      }
      return
    }

    // Content point under the on-screen center, in contentView (pre-bake) coords.
    // The screen center expressed in the scroll view's OWN coordinate system is
    // `bounds` center (`bounds.origin == contentOffset`, so this already folds in
    // the current pan); `convert` then accounts for the live zoom transform.
    let screenCenterInScroll = CGPoint(x: scrollView.bounds.midX, y: scrollView.bounds.midY)
    let focusInContent = scrollView.convert(screenCenterInScroll, to: contentView)
    let scaledFocus = CGPoint(x: focusInContent.x * appliedFactor, y: focusInContent.y * appliedFactor)

    // Freeze the current on-screen appearance and lay it over the scroll view
    // BEFORE the swap. `afterScreenUpdates: false` captures what's already
    // rendered (including PencilKit ink) without forcing an extra commit; the
    // cover is cross-faded out below once the crisp render lands underneath.
    removeZoomCover()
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
    // `settled` = the valid offset the content must end at; `seamlessTarget` = the
    // offset that keeps the focal point exactly put (equals the pre-bake offset in
    // the common case). They differ only when the pinch ended overscrolled / at a
    // page edge, where the content genuinely has to move to a valid rest.
    var settled = CGPoint.zero
    var seamlessTarget = CGPoint.zero
    isBakingZoom = true
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    UIView.performWithoutAnimation {
      committedZoom = newCommitted
      scrollView.zoomScale = 1
      updateZoomBounds()
      // Disable the edge rubber-band once zoomed (in or out) so there's no
      // overscroll snap-back for the zoom-enlarged ink to lag/re-tile through;
      // re-enable it at 1×.
      updateBounceForZoom()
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
      seamlessTarget = CGPoint(
        x: scaledFocus.x - scrollView.bounds.width / 2,
        y: scaledFocus.y - scrollView.bounds.height / 2
      )
      settled = clampedOffset(seamlessTarget)
      // Land at the VALID rest immediately, in this same non-animated commit — the
      // whole "snap back" happens in one hidden frame, so there is NO automatic
      // slide for the zoom-enlarged PKCanvasView to re-tile its ink behind. (An
      // animated ease to `settled` was the glitch; see the cover handling below.)
      // `settled == seamlessTarget` for a centered zoom, so the common case is
      // unchanged; only an overscrolled pinch clamps here.
      scrollView.contentOffset = settled
      // Now that the pages are physically enlarged, scale each drawing's
      // coordinates by the same factor so the ink fills the bigger page (crisp,
      // correct size) instead of staying fixed-size and shrinking.
      pushDisplayScaleToPages()
      pushLiveZoomToPages()
    }
    CATransaction.commit()
    isBakingZoom = false

    // The content is already at its valid rest (`settled`) — there is NO offset
    // animation, so nothing slides and the ink can't lag. All that's left is to
    // dissolve the frozen snapshot cover into the freshly re-tiled crisp render (a
    // pure blurry→crisp "sharpen in place", the same for a centered zoom and an
    // overscrolled one). For an overscrolled pinch the cover was captured at the
    // pre-bake framing (≈ `seamlessTarget`) while the content now rests at
    // `settled`, so translate the cover by `seamlessTarget − settled` to line it up
    // with the page underneath before fading — otherwise the fade would ghost.
    if let cover = zoomCoverView {
      cover.transform = CGAffineTransform(
        translationX: seamlessTarget.x - settled.x,
        y: seamlessTarget.y - settled.y
      )
      // The small delay lets PencilKit re-render the rescaled drawing first, so the
      // reveal is a sharpen, never a blank flash.
      UIView.animate(
        withDuration: 0.18, delay: 0.04, options: [.curveEaseOut],
        animations: { cover.alpha = 0 },
        completion: { [weak self] _ in
          cover.removeFromSuperview()
          if self?.zoomCoverView === cover { self?.zoomCoverView = nil }
        }
      )
    }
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
    guard !isBakingZoom else { return }
    clampOffsetWhileZoomed()
    updateActivePageIfNeeded()
    checkOverscrollCreatePage()
  }

  /// While zoomed, pin `contentOffset` to its valid range on every scroll
  /// callback. `bounces = false` only clamps the PAN gesture — UIScrollView's
  /// pinch/zoom machinery still lets a TWO-finger gesture drag the content past
  /// its edges, and on release UIKit animates it back into range by itself.
  /// That animated snap-back of the zoom-enlarged `PKCanvasView` is exactly the
  /// motion PencilKit re-tiles its ink a frame behind (the "ink lags the page"
  /// glitch). Clamping here is synchronous and per-frame — the same way finger
  /// tracking moves content, which is confirmed lag-free on device — so
  /// overscroll never exists and there is nothing left for UIKit to animate.
  /// It also truncates to ≤1 frame any automatic slide from a source not
  /// anticipated here. At ~1× this is inert: the small canvas bounces smoothly
  /// and the bottom overscroll must stay reachable for pull-to-add-page.
  private func clampOffsetWhileZoomed() {
    guard abs(committedZoom - 1) >= 0.02 else { return }
    let current = scrollView.contentOffset
    var target = clampedOffset(current)
    if abs(scrollView.zoomScale - 1) > 0.001 {
      // Mid-pinch, only clamp axes where the content exceeds the viewport. A
      // smaller-than-viewport axis floats with the pinch's focal anchor (its
      // centering `contentInset` is stale until zoom-end) and the bake centers
      // it on release — same as today.
      let size = expectedContentSize()
      if size.width < scrollView.bounds.width { target.x = current.x }
      if size.height < scrollView.bounds.height { target.y = current.y }
    }
    // Only write on a real excursion: the reentrant `scrollViewDidScroll` from
    // this write then no-ops instead of ping-ponging on float noise.
    if abs(target.x - current.x) > 0.5 || abs(target.y - current.y) > 0.5 {
      scrollView.contentOffset = target
    }
  }

  private func updateActivePageIfNeeded() {
    guard !orderedPageIds.isEmpty, bounds.width > 0 else { return }
    // Page metrics in laid-out (committedZoom-baked) coordinates — dividing
    // contentOffset by the LIVE `scrollView.zoomScale` below lands us in that
    // same space.
    let pageWidth = (stableContentWidth - pageMargin * 2) * committedZoom
    let pageHeight = pageWidth / pageAspectRatio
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
  }

  private func checkOverscrollCreatePage() {
    guard !orderedPageIds.isEmpty else { return }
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
    // Motion has fully stopped (no bounce/momentum to come) — apply any inset
    // recenter that was deferred while dragging. The decelerating case ends in
    // `scrollViewDidEndDecelerating` instead.
    if !decelerate { updateContentInsetForCentering() }

    // Finger just lifted. Create a page only if the pull was still past the
    // threshold at release (and we haven't already fired for this pull).
    guard pullArmedForCreate, !didTriggerOverscrollCreate else { return }
    didTriggerOverscrollCreate = true
    pullArmedForCreate = false
    onRequestCreatePage([:])
  }

  public func scrollViewDidEndDecelerating(_ scrollView: UIScrollView) {
    // The vertical bounce / momentum has settled — apply any inset recenter that
    // was deferred while the scroll view was in motion.
    updateContentInsetForCentering()
  }

  // MARK: - Page long-press → delete

  /// Two-finger, not one: a plain single-finger long-press on the page needs to
  /// stay free for the system's own edit/paste menu (e.g. over a pasted image
  /// or lasso-captured selection) — see `HnotePageView.setupUndoGesture` for the
  /// matching two-finger pattern already used for undo on this same surface.
  @objc private func handlePageLongPress(_ recognizer: UILongPressGestureRecognizer) {
    guard recognizer.state == .began, let pageView = recognizer.view as? HnotePageView else { return }
    onPageLongPress(["pageId": pageView.pageId])
  }

  // MARK: - Prop handlers

  func setPages(_ pages: [HnotePageRecord]) {
    let newIds = pages.map(\.id)

    // RN recreates the `pages` array/objects on every re-render of the owning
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
        pageView.onDrawingChanged = { [weak self] in
          self?.onDrawingChanged(["pageId": page.id])
        }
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

    for page in pages {
      guard let pageView = pageViews[page.id] else { continue }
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
    // Page metrics in laid-out (committedZoom-baked) coords; × live zoom lands
    // in the scroll view's content-offset space.
    let pageWidth = (stableContentWidth - pageMargin * 2) * committedZoom
    let pageHeight = pageWidth / pageAspectRatio
    let pageStep = pageHeight + pageGap * committedZoom
    let liveZoom = scrollView.zoomScale
    let targetY = min(
      CGFloat(index) * pageStep * liveZoom,
      max(0, expectedContentSize().height - scrollView.bounds.height)
    )
    // When zoomed, an animated scroll is an automatic slide the enlarged
    // canvas re-tiles its ink behind (same glitch as the edge snap-back) —
    // jump instantly instead. At ~1× the animation is smooth; keep it.
    let animateJump = animated && abs(committedZoom - 1) < 0.02
    scrollView.setContentOffset(CGPoint(x: scrollView.contentOffset.x, y: targetY), animated: animateJump)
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
