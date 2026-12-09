import UIKit
import XCTest
@testable import ravenh

/// An infinite notebook remembers where it was looking (per notebook, on this
/// device only) and can jump back to its content when the viewport is lost.
@MainActor
final class ViewportTests: XCTestCase {
  private var host: UIView {
    let window = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first
    return window ?? UIWindow(frame: CGRect(x: 0, y: 0, width: 834, height: 1194))
  }

  private func freshDefaults() throws -> UserDefaults {
    let suite = "ravenh-viewport-tests-\(UUID().uuidString)"
    let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
    addTeardownBlock { defaults.removePersistentDomain(forName: suite) }
    return defaults
  }

  // MARK: - Persistence (UserDefaults keyed by hnote id, never synced)

  func testStoreRoundTripsPerNotebook() throws {
    let store = ViewportStore(defaults: try freshDefaults())
    XCTAssertNil(store.load("a"))
    let first = CanvasViewport(centerX: 1234.5, centerY: -678.25, zoom: 2.5)
    let second = CanvasViewport(centerX: -10, centerY: 20, zoom: 0.5)
    store.save(first, for: "a")
    store.save(second, for: "b")
    XCTAssertEqual(store.load("a"), first)
    XCTAssertEqual(store.load("b"), second)
    // Overwrite, forget, forget again (harmless).
    store.save(second, for: "a")
    XCTAssertEqual(store.load("a"), second)
    store.forget("a")
    store.forget("a")
    XCTAssertNil(store.load("a"))
    XCTAssertEqual(store.load("b"), second, "forgetting one notebook leaves the others")
    store.removeAll()
    XCTAssertNil(store.load("b"))
  }

  func testStoreIgnoresGarbage() throws {
    let defaults = try freshDefaults()
    let store = ViewportStore(defaults: defaults)
    store.save(CanvasViewport(centerX: .nan, centerY: 0, zoom: 1), for: "nan")
    store.save(CanvasViewport(centerX: 0, centerY: 0, zoom: 0), for: "zero-zoom")
    store.save(CanvasViewport(centerX: 0, centerY: .infinity, zoom: 1), for: "inf")
    XCTAssertNil(store.load("nan"))
    XCTAssertNil(store.load("zero-zoom"))
    XCTAssertNil(store.load("inf"))
    defaults.set("not a viewport", forKey: ViewportStore.keyPrefix + "junk")
    defaults.set(["x": 1.0, "y": "two", "zoom": 1.0], forKey: ViewportStore.keyPrefix + "junk2")
    XCTAssertNil(store.load("junk"))
    XCTAssertNil(store.load("junk2"))
    XCTAssertEqual(defaults.dictionaryRepresentation().keys.filter { $0.hasPrefix(ViewportStore.keyPrefix) }.count, 2)
    store.removeAll()
    XCTAssertEqual(defaults.dictionaryRepresentation().keys.filter { $0.hasPrefix(ViewportStore.keyPrefix) }.count, 0)
  }

  /// The whole path a notebook takes: pan away, remember, reopen, restore.
  func testNotebookModelRemembersAndRestoresTheViewport() async throws {
    // The real app model on a temp root with the mock session (no request can leave the process).
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("ravenh-viewport-\(UUID().uuidString)")
    addTeardownBlock { try? FileManager.default.removeItem(at: root) }
    let app = try AppModel(root: root, session: MockServer.session)
    let hnote = try app.repo.createHnote(layout: .infinite)
    let store = ViewportStore(defaults: try freshDefaults())

    let first = NotebookModel(hnoteId: hnote.id, app: app, viewports: store)
    first.canvas.ground.frame = CGRect(x: 0, y: 0, width: 390, height: 700)
    host.addSubview(first.canvas.ground)
    defer { first.canvas.ground.removeFromSuperview() }
    first.canvas.ground.layoutIfNeeded()
    let origin = try XCTUnwrap(first.canvas.viewport)
    XCTAssertEqual(origin.centerX, 195, accuracy: 0.5, "a new note starts with the origin at the top-left")
    XCTAssertEqual(origin.centerY, 350, accuracy: 0.5)
    XCTAssertEqual(origin.zoom, 1)
    XCTAssertNil(store.load(hnote.id))

    try await first.canvas.pan(dx: 900, dy: 1400)
    first.rememberViewport()
    let remembered = try XCTUnwrap(store.load(hnote.id))
    XCTAssertEqual(remembered.centerX, 195 + 900, accuracy: 0.5)
    XCTAssertEqual(remembered.centerY, 350 + 1400, accuracy: 0.5)
    first.leave()
    first.canvas.ground.removeFromSuperview()

    // Reopen: the model asks for the viewport before the canvas has a size; the
    // first layout applies it instead of the origin placement.
    let second = NotebookModel(hnoteId: hnote.id, app: app, viewports: store)
    second.canvas.ground.frame = CGRect(x: 0, y: 0, width: 390, height: 700)
    host.addSubview(second.canvas.ground)
    defer { second.canvas.ground.removeFromSuperview() }
    second.canvas.ground.layoutIfNeeded()
    let restored = try XCTUnwrap(second.canvas.viewport)
    XCTAssertEqual(restored.centerX, remembered.centerX, accuracy: 0.5)
    XCTAssertEqual(restored.centerY, remembered.centerY, accuracy: 0.5)
    XCTAssertEqual(restored.zoom, remembered.zoom, accuracy: 0.001)
    // A later layout pass (rotation, a save-triggered relayout) must not yank it back to the origin.
    second.canvas.ground.setNeedsLayout()
    second.canvas.ground.layoutIfNeeded()
    let still = try XCTUnwrap(second.canvas.viewport)
    XCTAssertEqual(still.centerX, remembered.centerX, accuracy: 0.5)
    XCTAssertEqual(still.centerY, remembered.centerY, accuracy: 0.5)

    // A paged notebook has no viewport to remember.
    let paged = try app.repo.createHnote(layout: .pages)
    let pagedModel = NotebookModel(hnoteId: paged.id, app: app, viewports: store)
    pagedModel.canvas.ground.frame = CGRect(x: 0, y: 0, width: 390, height: 700)
    host.addSubview(pagedModel.canvas.ground)
    defer { pagedModel.canvas.ground.removeFromSuperview() }
    pagedModel.canvas.ground.layoutIfNeeded()
    XCTAssertNil(pagedModel.canvas.viewport)
    pagedModel.rememberViewport()
    XCTAssertNil(store.load(paged.id))
  }

  // MARK: - Ground view: set / get / fit

  private func infiniteGround(size: CGSize = CGSize(width: 390, height: 700)) -> TwozeroHnoteGroundView {
    let ground = TwozeroHnoteGroundView()
    ground.minZoom = CanvasConstants.minZoom
    ground.maxZoom = CanvasConstants.maxZoom
    ground.pageMargin = 0
    ground.pageGap = 0
    ground.layout = "infinite"
    ground.setPages([HnotePageRecord(json: ["id": "infinite-page", "template": "blank"])])
    ground.frame = CGRect(origin: .zero, size: size)
    return ground
  }

  func testViewportSetBeforeLayoutWinsOverTheOriginAndZoomIsClampedAndBaked() throws {
    let ground = infiniteGround()
    XCTAssertNil(ground.currentInfiniteViewport(), "nothing to report before the first layout")
    ground.setInfiniteViewport(center: CGPoint(x: -3000, y: 4500), zoom: 2)
    XCTAssertNil(ground.currentInfiniteViewport(), "kept pending until the scroll view has a size")
    host.addSubview(ground)
    defer { ground.removeFromSuperview() }
    ground.layoutIfNeeded()
    let viewport = try XCTUnwrap(ground.currentInfiniteViewport())
    XCTAssertEqual(viewport.center.x, -3000, accuracy: 0.5)
    XCTAssertEqual(viewport.center.y, 4500, accuracy: 0.5)
    XCTAssertEqual(viewport.zoom, 2, accuracy: 0.001)
    // The visible natural area shrinks with the zoom: 390×700 points at 2× is 195×350 canvas units.
    let visible = try XCTUnwrap(ground.currentInfiniteVisibleRect())
    XCTAssertEqual(visible.width, 195, accuracy: 0.5)
    XCTAssertEqual(visible.height, 350, accuracy: 0.5)
    XCTAssertEqual(visible.midX, -3000, accuracy: 0.5)

    // Once on screen the change is immediate, and the zoom is clamped to the range.
    ground.setInfiniteViewport(center: CGPoint(x: 10, y: 20), zoom: 100)
    let clamped = try XCTUnwrap(ground.currentInfiniteViewport())
    XCTAssertEqual(clamped.center.x, 10, accuracy: 0.5)
    XCTAssertEqual(clamped.center.y, 20, accuracy: 0.5)
    XCTAssertEqual(clamped.zoom, CanvasConstants.maxZoom, accuracy: 0.001)
    ground.setInfiniteViewport(center: .zero, zoom: 0.01)
    XCTAssertEqual(try XCTUnwrap(ground.currentInfiniteViewport()).zoom, CanvasConstants.minZoom, accuracy: 0.001)
    // Garbage never moves it.
    ground.setInfiniteViewport(center: CGPoint(x: CGFloat.nan, y: 0), zoom: 1)
    ground.setInfiniteViewport(center: .zero, zoom: 0)
    XCTAssertEqual(try XCTUnwrap(ground.currentInfiniteViewport()).zoom, CanvasConstants.minZoom, accuracy: 0.001)
    XCTAssertEqual(try XCTUnwrap(ground.currentInfiniteViewport()).center.x, 0, accuracy: 0.5)
  }

  func testPagedNotebookHasNoInfiniteViewport() {
    let ground = TwozeroHnoteGroundView()
    ground.setPages([HnotePageRecord(json: ["id": "p1", "template": "blank"])])
    ground.frame = CGRect(x: 0, y: 0, width: 390, height: 700)
    host.addSubview(ground)
    defer { ground.removeFromSuperview() }
    ground.layoutIfNeeded()
    XCTAssertNil(ground.currentInfiniteViewport())
    XCTAssertNil(ground.infiniteContentIsVisible())
    XCTAssertFalse(ground.fitInfiniteContent())
    ground.setInfiniteViewport(center: CGPoint(x: 100, y: 100), zoom: 2)
    XCTAssertNil(ground.currentInfiniteViewport())
  }

  func testJumpToContentFramesTheDrawingWithAMarginAfterTheViewportIsLost() throws {
    let ground = infiniteGround()
    host.addSubview(ground)
    defer { ground.removeFromSuperview() }
    ground.layoutIfNeeded()
    XCTAssertNil(ground.infiniteContentIsVisible(), "empty canvas: nothing to see")
    // Empty canvas: "jump" goes home to the origin and reports that there was nothing.
    ground.setInfiniteViewport(center: CGPoint(x: 5000, y: 5000), zoom: 3)
    XCTAssertFalse(ground.fitInfiniteContent(margin: 32))
    let home = try XCTUnwrap(ground.currentInfiniteViewport())
    XCTAssertEqual(home.center.x, 195, accuracy: 0.5)
    XCTAssertEqual(home.center.y, 350, accuracy: 0.5)
    XCTAssertEqual(home.zoom, 1, accuracy: 0.001)

    // Ink a 1000×200 box far from the origin, then pan so none of it is on screen.
    let drawn = expectation(description: "stroke appended")
    ground.drawStroke(pageId: "infinite-page", points: [
      CGPoint(x: 2000, y: -3000), CGPoint(x: 3000, y: -3000), CGPoint(x: 3000, y: -2800), CGPoint(x: 2000, y: -2800), CGPoint(x: 2000, y: -3000),
    ], promise: Promise(resolve: { _ in drawn.fulfill() }, reject: { _, _ in XCTFail("stroke rejected") }))
    wait(for: [drawn], timeout: 2)
    XCTAssertEqual(ground.infiniteContentIsVisible(), false, "the ink is far from the origin")
    // PencilKit interpolates the points as a B-spline, so the ink's box is not
    // exactly the control polygon: frame what the page reports.
    let extent = try XCTUnwrap(ground.infiniteContentExtent())
    XCTAssertEqual(extent.width, 1000, accuracy: 60)
    XCTAssertEqual(extent.midX, 2500, accuracy: 60)

    XCTAssertTrue(ground.fitInfiniteContent(margin: 32))
    let fitted = try XCTUnwrap(ground.currentInfiniteViewport())
    let visible = try XCTUnwrap(ground.currentInfiniteVisibleRect())
    XCTAssertEqual(ground.infiniteContentIsVisible(), true)
    XCTAssertEqual(fitted.center.x, extent.midX, accuracy: 0.5, "centred on the box")
    XCTAssertEqual(fitted.center.y, extent.midY, accuracy: 0.5)
    // ~1000 wide into 390 − 2×32 = 326 points → zoom ≈ 0.33, below the 0.5 floor, so
    // the box is framed at the minimum zoom around its centre instead.
    XCTAssertEqual(fitted.zoom, CanvasConstants.minZoom, accuracy: 0.001)
    XCTAssertTrue(visible.contains(CGPoint(x: extent.midX, y: extent.midY)))

    // A box that fits: 100×60 → limited by width, (390 − 64) / 100 ≈ 3.26 (within range).
    let ground2 = infiniteGround()
    host.addSubview(ground2)
    defer { ground2.removeFromSuperview() }
    ground2.layoutIfNeeded()
    let drawn2 = expectation(description: "small stroke appended")
    ground2.drawStroke(pageId: "infinite-page", points: [
      CGPoint(x: -700, y: 900), CGPoint(x: -600, y: 900), CGPoint(x: -600, y: 960), CGPoint(x: -700, y: 960), CGPoint(x: -700, y: 900),
    ], promise: Promise(resolve: { _ in drawn2.fulfill() }, reject: { _, _ in XCTFail("stroke rejected") }))
    wait(for: [drawn2], timeout: 2)
    XCTAssertEqual(ground2.infiniteContentIsVisible(), false)
    let smallExtent = try XCTUnwrap(ground2.infiniteContentExtent())
    XCTAssertEqual(smallExtent.width, 100, accuracy: 15)
    XCTAssertEqual(smallExtent.height, 60, accuracy: 15)
    XCTAssertTrue(ground2.fitInfiniteContent(margin: 32))
    let small = try XCTUnwrap(ground2.currentInfiniteViewport())
    let smallVisible = try XCTUnwrap(ground2.currentInfiniteVisibleRect())
    XCTAssertEqual(small.center.x, smallExtent.midX, accuracy: 0.5)
    XCTAssertEqual(small.center.y, smallExtent.midY, accuracy: 0.5)
    XCTAssertEqual(small.zoom, 326 / smallExtent.width, accuracy: 0.01, "fills the width minus the margin")
    // The whole box plus its margin (32 screen points = 32 ÷ zoom canvas units) is on screen.
    let framed = smallExtent.insetBy(dx: -32 / small.zoom, dy: -32 / small.zoom)
    XCTAssertTrue(smallVisible.insetBy(dx: -0.5, dy: -0.5).contains(framed), "\(smallVisible) should contain \(framed)")
    XCTAssertEqual(smallVisible.width, framed.width, accuracy: 0.5, "width-limited: the margin is exactly the slack")
    XCTAssertEqual(ground2.infiniteContentIsVisible(), true)
  }

  // MARK: - A re-anchor under the ground view's cover

  /// Panning the window past the anchor's band (about 12 000 canvas points) makes
  /// the page re-anchor its drawing: the ground view puts its frozen cover up
  /// first, once the notebook is at rest, and lifts it when PencilKit has
  /// rendered the re-set drawing (capped by `sharpenTimeout`).
  func testAReanchorIsCoveredAtRestAndTheCoverLifts() throws {
    let ground = infiniteGround()
    host.addSubview(ground)
    defer { ground.removeFromSuperview() }
    ground.layoutIfNeeded()
    let drawn = expectation(description: "stroke appended")
    ground.drawStroke(pageId: "infinite-page", points: [CGPoint(x: 100, y: 100), CGPoint(x: 300, y: 140)],
                      promise: Promise(resolve: { _ in drawn.fulfill() }, reject: { _, _ in XCTFail("stroke rejected") }))
    wait(for: [drawn], timeout: 2)
    let page = try XCTUnwrap(ground.pageViews["infinite-page"])
    let before = page.reanchorCount
    let covers = ground.reanchorCoverCount
    let panned = expectation(description: "panned")
    ground.panBy(dx: 0, dy: 14_000, promise: Promise(resolve: { _ in panned.fulfill() }, reject: { _, _ in XCTFail("pan rejected") }))
    wait(for: [panned], timeout: 2)
    // The slide itself is mid-motion for the gate; the re-anchor lands at rest, under a cover.
    let end = Date().addingTimeInterval(3)
    while page.reanchorCount == before, Date() < end { RunLoop.current.run(until: Date().addingTimeInterval(0.02)) }
    XCTAssertEqual(page.reanchorCount, before + 1, "the window left the anchor's band: one re-anchor")
    XCTAssertEqual(ground.reanchorCoverCount, covers + 1, "and it was covered")
    let lifted = Date().addingTimeInterval(TwozeroHnoteGroundView.sharpenTimeout + 1)
    while ground.zoomCoverOpacity > 0, Date() < lifted { RunLoop.current.run(until: Date().addingTimeInterval(0.02)) }
    XCTAssertEqual(ground.zoomCoverOpacity, 0, "the cover lifts (the render callback, or the timeout at the latest)")
    // PencilKit's render callback comes before its tiles are on screen (video: the ink
    // missing for ~100 ms after a callback-timed lift): the cover is held at least
    // `reanchorCoverHold` from the re-set, and it was not the timeout that lifted it.
    XCTAssertGreaterThanOrEqual(ground.lastSharpenWaitMs, TwozeroHnoteGroundView.reanchorCoverHold * 1000 - 20)
    XCTAssertLessThan(ground.lastSharpenWaitMs, TwozeroHnoteGroundView.sharpenTimeout * 1000)
    XCTAssertEqual(page.strokeCount, 1)
  }
}
