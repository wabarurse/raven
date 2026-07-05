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
  private let overscrollCreatePageThreshold: CGFloat = 240
  private var hasUserScrolledOrZoomed = false

  let onDrawingChanged = EventDispatcher()
  let onActivePageChange = EventDispatcher()
  let onRequestCreatePage = EventDispatcher()
  let onPageLongPress = EventDispatcher()
  let onImageTransformChanged = EventDispatcher()

  public required init(appContext: AppContext? = nil) {
    super.init(appContext: appContext)
    backgroundColor = UIColor(white: 23.0 / 255.0, alpha: 1)
    setupScrollView()
  }

  private func setupScrollView() {
    scrollView.delegate = self
    scrollView.bounces = true
    scrollView.bouncesZoom = true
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

    rebuildPageConstraints()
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
    let zoomScale = max(scrollView.zoomScale, 0.0001)
    let scaledContentHeight = scrollView.contentSize.height * zoomScale

    // If the document doesn't even fill one screen yet, there's nowhere
    // further to scroll, so "near the bottom" is trivially/permanently true —
    // don't auto-create pages just because a short document leaves empty
    // space below it (only once you've scrolled near the end of genuinely
    // overflowing content, GoodNotes-style).
    guard scaledContentHeight > scrollView.bounds.height else {
      didTriggerOverscrollCreate = false
      return
    }

    let maxOffsetY = scaledContentHeight - scrollView.bounds.height
    // Requires an actual rubber-band pull *past* the last page's bottom edge
    // (only possible because `scrollView.bounces = true`), not just scrolling
    // near the end of content — GoodNotes-style "pull past the edge to add a
    // page" rather than firing the instant you reach the last page.
    let pulledPastEnd = scrollView.contentOffset.y >= maxOffsetY + overscrollCreatePageThreshold * zoomScale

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
