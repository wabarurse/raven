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
  var minZoom: CGFloat = 0.5 { didSet { scrollView.minimumZoomScale = minZoom } }
  var maxZoom: CGFloat = 5.0 { didSet { scrollView.maximumZoomScale = maxZoom } }

  private var activePageIndex = -1
  private var didTriggerOverscrollCreate = false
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

  // Upper bound on the ink re-render scale (screen scale × zoom). A full
  // US-Letter page re-rasterized at very high zoom is a lot of memory, so cap
  // the effective scale rather than letting it track maxZoom unbounded.
  private let renderScaleCap: CGFloat = 8.0
  /// Last render scale actually pushed to the pages, so `scrollViewDidZoom` can
  /// re-sharpen progressively DURING a pinch without re-rasterizing every frame
  /// (only when the target scale moves by a meaningful step).
  private var lastAppliedRenderScale: CGFloat = 0

  let onDrawingChanged = EventDispatcher()
  let onActivePageChange = EventDispatcher()
  let onRequestCreatePage = EventDispatcher()
  let onPageLongPress = EventDispatcher()
  let onImageTransformChanged = EventDispatcher()
  let onSelectionScreenshot = EventDispatcher()
  let onImageDeleteRequested = EventDispatcher()
  let onRequestPenTool = EventDispatcher()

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
    scrollView.minimumZoomScale = minZoom
    scrollView.maximumZoomScale = maxZoom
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
      contentView.widthAnchor.constraint(equalTo: scrollView.frameLayoutGuide.widthAnchor),
    ])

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
    NSLog("HNOTE_DBG gesture-ui-fixes build loaded (2026-07-03)")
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

    var previousBottomAnchor = contentView.topAnchor
    var topGap = pageGap / 2

    for id in orderedPageIds {
      guard let pageView = pageViews[id] else { continue }
      let leading = pageView.leadingAnchor.constraint(equalTo: contentView.leadingAnchor, constant: pageMargin)
      let trailing = pageView.trailingAnchor.constraint(equalTo: contentView.trailingAnchor, constant: -pageMargin)
      let top = pageView.topAnchor.constraint(equalTo: previousBottomAnchor, constant: topGap)
      let height = pageView.heightAnchor.constraint(equalTo: pageView.widthAnchor, multiplier: 1 / pageAspectRatio)
      pageConstraints.append(contentsOf: [leading, trailing, top, height])
      previousBottomAnchor = pageView.bottomAnchor
      topGap = pageGap
    }

    if let lastId = orderedPageIds.last, let lastPageView = pageViews[lastId] {
      pageConstraints.append(
        contentView.bottomAnchor.constraint(equalTo: lastPageView.bottomAnchor, constant: pageGap / 2)
      )
    } else {
      pageConstraints.append(
        contentView.heightAnchor.constraint(equalTo: scrollView.frameLayoutGuide.heightAnchor)
      )
    }

    NSLayoutConstraint.activate(pageConstraints)
    updateContentInsetForCentering()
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
  /// entirely. Page width always equals `bounds.width - 2 * pageMargin`
  /// because `contentView`'s width is pinned 1:1 to the scroll view's own
  /// (unzoomed) frame width.
  private func expectedContentSize() -> CGSize {
    guard bounds.width > 0 else { return .zero }
    guard !orderedPageIds.isEmpty else { return CGSize(width: bounds.width, height: bounds.height) }
    let pageWidth = bounds.width - pageMargin * 2
    let pageHeight = pageWidth / pageAspectRatio
    let totalHeight = CGFloat(orderedPageIds.count) * (pageHeight + pageGap)
    let zoom = scrollView.zoomScale
    return CGSize(width: bounds.width * zoom, height: totalHeight * zoom)
  }

  /// Centers the document within the viewport when it's smaller than the
  /// viewport on a given axis (zoomed out, or a short document), GoodNotes-
  /// style — via `contentInset`, which is purely a `UIScrollView` property and
  /// can never conflict with `contentView`'s Auto Layout constraints the way
  /// directly mutating `contentView.center` did before (see the type doc above).
  private func updateContentInsetForCentering() {
    guard bounds.width > 0 else { return }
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
  }

  public func scrollViewWillBeginZooming(_ scrollView: UIScrollView, with view: UIView?) {
    hasUserScrolledOrZoomed = true
  }

  public func scrollViewDidZoom(_ scrollView: UIScrollView) {
    updateContentInsetForCentering()
    // Re-sharpen live during the pinch (throttled), not just on zoom-end — the
    // old zoom-end-only path left ink/PDF blurry the entire time the user was
    // held zoomed in.
    updateRenderScaleForZoom(throttleStep: 0.5)
  }

  public func scrollViewDidEndZooming(_ scrollView: UIScrollView, with view: UIView?, atScale scale: CGFloat) {
    updateRenderScaleForZoom()
  }

  /// Push the current effective render scale (screen scale × zoom, capped) down
  /// to every page so PencilKit re-renders ink crisply at the zoomed size
  /// rather than letting the scroll view's transform bitmap-scale a 1× render.
  /// `throttleStep` skips the (expensive) re-rasterization when the target scale
  /// has barely moved since the last push — 0 forces it (used on zoom-end).
  private func updateRenderScaleForZoom(throttleStep: CGFloat = 0) {
    let native = UIScreen.main.scale
    // Never below native (zoom-out shouldn't soften ink), never above the cap.
    let scale = min(max(native * scrollView.zoomScale, native), renderScaleCap)
    // Zoom is pushed to every page every call (cheap — just stores a CGFloat) so
    // the eraser can counter-scale and stay a constant on-screen size; this is
    // NOT gated by `throttleStep`, which only guards the expensive ink
    // re-rasterization below.
    for pageView in pageViews.values { pageView.setZoomScale(scrollView.zoomScale) }
    if throttleStep > 0, abs(scale - lastAppliedRenderScale) < throttleStep { return }
    lastAppliedRenderScale = scale
    for pageView in pageViews.values { pageView.setRenderScale(scale) }
  }

  public func scrollViewDidScroll(_ scrollView: UIScrollView) {
    updateActivePageIfNeeded()
    checkOverscrollCreatePage()
  }

  private func updateActivePageIfNeeded() {
    guard !orderedPageIds.isEmpty, bounds.width > 0 else { return }
    let pageWidth = bounds.width - pageMargin * 2
    let pageHeight = pageWidth / pageAspectRatio
    let pageStep = pageHeight + pageGap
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
    let pulledPastEnd = pull >= overscrollCreatePageThreshold

    if pulledPastEnd && !didTriggerOverscrollCreate {
      didTriggerOverscrollCreate = true
      onRequestCreatePage([:])
    } else if !pulledPastEnd {
      didTriggerOverscrollCreate = false
    }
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
      pageView.setImages(page.images)
    }

    // A freshly added page (e.g. overscroll-create while zoomed in) must adopt
    // the current render scale so its ink isn't blurry until the next zoom.
    updateRenderScaleForZoom()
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
    let pageWidth = bounds.width - pageMargin * 2
    let pageHeight = pageWidth / pageAspectRatio
    let pageStep = pageHeight + pageGap
    let targetY = min(
      CGFloat(index) * pageStep * scrollView.zoomScale,
      max(0, scrollView.contentSize.height * scrollView.zoomScale - scrollView.bounds.height)
    )
    scrollView.setContentOffset(CGPoint(x: scrollView.contentOffset.x, y: targetY), animated: animated)
    promise.resolve(nil)
  }
}
