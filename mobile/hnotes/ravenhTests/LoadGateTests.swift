import Combine
import PencilKit
import UIKit
import XCTest
@testable import ravenh

/// "Ensure all the content is loaded before the note is visible": the notebook
/// screen gates on `NotebookModel.isReady`, which follows the canvas
/// controller's latched ready state, which follows the ground view's report on
/// the current page's drawing / background / media loads.
@MainActor
final class LoadGateTests: XCTestCase {
  private var host: UIView {
    let window = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first
    return window ?? UIWindow(frame: CGRect(x: 0, y: 0, width: 834, height: 1194))
  }

  private func makeApp() throws -> AppModel {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("ravenh-loadgate-\(UUID().uuidString)")
    addTeardownBlock { try? FileManager.default.removeItem(at: root) }
    return try AppModel(root: root, session: MockServer.session)
  }

  /// Spins the main run loop until `condition` holds (the ready report is
  /// coalesced to one per run-loop turn and the decode hops off main).
  private func waitUntil(_ what: String, timeout: TimeInterval = 5, file: StaticString = #filePath, line: UInt = #line, _ condition: @MainActor () -> Bool) async {
    let deadline = Date().addingTimeInterval(timeout)
    while !condition(), Date() < deadline {
      try? await Task.sleep(nanoseconds: 20_000_000)
    }
    XCTAssertTrue(condition(), what, file: file, line: line)
  }

  private func describe(_ controller: HnoteCanvasController) -> String {
    let g = controller.ground
    return "controller state=\(controller.loadState) ready=\(controller.isReady) ground=\(String(describing: g.currentPageLoadState())) frame=\(g.frame) window=\(g.window != nil)"
  }

  private func writeDrawing(strokes: Int, to url: URL) throws {
    var drawing = PKDrawing()
    for i in 0..<strokes {
      let y = CGFloat(40 + i * 12)
      let points = stride(from: 0, through: 200, by: 10).map { x in
        PKStrokePoint(location: CGPoint(x: CGFloat(x) + 40, y: y), timeOffset: TimeInterval(x) / 100, size: CGSize(width: 3, height: 3), opacity: 1, force: 1, azimuth: 0, altitude: .pi / 2)
      }
      drawing.strokes.append(PKStroke(ink: PKInk(.pen, color: .white), path: PKStrokePath(controlPoints: points, creationDate: Date())))
    }
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try drawing.dataRepresentation().write(to: url)
  }

  func testNotebookIsNotReadyUntilTheCurrentPageHasLoadedAndLaidOut() async throws {
    let app = try makeApp()
    let hnote = try app.repo.createHnote(layout: .pages)
    let model = NotebookModel(hnoteId: hnote.id, app: app)
    defer { model.leave() }
    // Not mounted yet: the page has no bounds, nothing is laid out, the gate stays shut.
    XCTAssertFalse(model.isReady)
    XCTAssertFalse(model.canvas.isReady)
    try await Task.sleep(nanoseconds: 50_000_000)
    XCTAssertFalse(model.isReady, "a page without bounds is not ready even with nothing to decode")
    XCTAssertEqual(model.canvas.loadState, "loading")

    model.canvas.ground.frame = CGRect(x: 0, y: 0, width: 390, height: 700)
    host.addSubview(model.canvas.ground)
    defer { model.canvas.ground.removeFromSuperview() }
    model.canvas.ground.layoutIfNeeded()
    await waitUntil("the blank first page becomes ready once laid out: \(describe(model.canvas))") { model.isReady }
    XCTAssertEqual(model.canvas.loadState, "ready")
    XCTAssertTrue(model.canvas.ground.isCurrentPageReady)
  }

  func testReadyWaitsForTheDrawingAndLatchesAcrossLaterPushes() async throws {
    let app = try makeApp()
    let hnote = try app.repo.createHnote(layout: .infinite)
    let page = try app.repo.createPage(hnote.id, template: "dark")
    let drawingUrl = app.blobs.root.appendingPathComponent("\(hnote.id)/\(page.id)/drawing.drawing")
    try writeDrawing(strokes: 400, to: drawingUrl)

    let controller = HnoteCanvasController(layout: .infinite)
    var reports: [String] = []
    var readyMs: Int?
    controller.onLoadStateChanged = { reports.append($0) }
    controller.onReady = { readyMs = $0 }
    controller.ground.frame = CGRect(x: 0, y: 0, width: 390, height: 700)
    host.addSubview(controller.ground)
    defer { controller.ground.removeFromSuperview() }
    controller.ground.layoutIfNeeded()

    var record = page
    record.drawingUrl = drawingUrl.absoluteString
    controller.setPages([record])
    XCTAssertFalse(controller.isReady, "ready is reported after the decode, never synchronously from setPages")
    await waitUntil("the drawing decodes and the page reports ready") { controller.isReady }
    XCTAssertEqual(controller.loadState, "ready")
    XCTAssertEqual(reports.last, "ready")
    XCTAssertFalse(reports.contains("failed"))
    XCTAssertNotNil(readyMs, "time-to-ready is reported for the log")
    XCTAssertEqual(controller.ground.currentPageLoadState()?.pageId, page.id)
    let exported = drawingUrl.deletingLastPathComponent().appendingPathComponent("exported.drawing")
    try await controller.exportDrawingToFile(pageId: page.id, url: exported)
    XCTAssertEqual(try PKDrawing(data: Data(contentsOf: exported)).strokes.count, 400, "the gate opened only once every stroke was in the canvas")

    // A later push with an image whose file does not exist flips the load
    // state, but the gate stays open — content never hides again mid-session.
    record.images = [HnotePageImage(id: "img-missing", x: 10, y: 10, width: 100, height: 100, rotation: 0, url: drawingUrl.deletingLastPathComponent().appendingPathComponent("missing.jpg").absoluteString, createdAt: page.createdAt, updatedAt: page.updatedAt)]
    controller.setPages([record])
    await waitUntil("the missing image is reported") { controller.loadState != "ready" }
    XCTAssertTrue(controller.isReady, "ready is latched")
  }

  /// "All of a notebook's content is loaded before it is presented": with a
  /// light first page and a heavy LAST page, the gate waits for the last page
  /// too (scrolling to it later must never show it filling in), and the
  /// progress bar counts pages as they settle.
  func testGateWaitsForEveryPageNotJustTheVisibleOne() async throws {
    let app = try makeApp()
    let hnote = try app.repo.createHnote(layout: .pages)
    let first = try app.repo.createPage(hnote.id, template: "grid-dark")
    let middle = try app.repo.createPage(hnote.id, template: "dark")
    let last = try app.repo.createPage(hnote.id, template: "grid-dark")
    let drawingUrl = app.blobs.root.appendingPathComponent("\(hnote.id)/\(last.id)/drawing.drawing")
    try writeDrawing(strokes: 600, to: drawingUrl)

    let controller = HnoteCanvasController(layout: .pages)
    var progressSeen: [Int] = []
    let observer = controller.$pagesReady.sink { progressSeen.append($0) }
    defer { observer.cancel() }
    controller.ground.frame = CGRect(x: 0, y: 0, width: 390, height: 700)
    host.addSubview(controller.ground)
    defer { controller.ground.removeFromSuperview() }
    controller.ground.layoutIfNeeded()
    var heavy = last
    heavy.drawingUrl = drawingUrl.absoluteString
    controller.setPages([first, middle, heavy])
    XCTAssertFalse(controller.isReady)
    await waitUntil("every page settles: \(describe(controller)) progress=\(controller.pagesReady)/\(controller.pagesTotal)") { controller.isReady }
    XCTAssertFalse(controller.timedOut, "opened by the ready report, not the safety net")
    XCTAssertEqual(controller.pagesTotal, 3)
    XCTAssertEqual(controller.pagesReady, 3)
    XCTAssertEqual(controller.progress, 1)
    XCTAssertTrue(controller.ground.isNotebookReady)
    for id in [first.id, middle.id, last.id] {
      XCTAssertEqual(controller.ground.pageViews[id]?.loadState, "ready", "page \(id) loaded before the gate opened")
    }
    XCTAssertEqual(progressSeen.last, 3)
    let exported = drawingUrl.deletingLastPathComponent().appendingPathComponent("exported.drawing")
    try await controller.exportDrawingToFile(pageId: last.id, url: exported)
    XCTAssertEqual(try PKDrawing(data: Data(contentsOf: exported)).strokes.count, 600, "the off-screen last page's ink was in place when the gate opened")
  }

  /// The safety net: a controller that never hears "ready" (here: no pages at
  /// all, so the ground view has nothing to report on) still reveals the canvas
  /// after the timeout — and one that does hear it in time is not marked as timed out.
  func testGateOpensAnywayAfterTheTimeout() async throws {
    let stuck = HnoteCanvasController(layout: .pages, readyTimeout: 0.3)
    stuck.ground.frame = CGRect(x: 0, y: 0, width: 390, height: 700)
    host.addSubview(stuck.ground)
    defer { stuck.ground.removeFromSuperview() }
    stuck.ground.layoutIfNeeded()
    try await Task.sleep(nanoseconds: 100_000_000)
    XCTAssertFalse(stuck.isReady, "nothing reported yet and the timeout has not elapsed")
    await waitUntil("the timeout reveals the canvas") { stuck.isReady }
    XCTAssertTrue(stuck.timedOut)
    XCTAssertEqual(stuck.loadState, "loading", "the ground view still never said ready")

    let app = try makeApp()
    let hnote = try app.repo.createHnote(layout: .pages)
    let prompt = NotebookModel(hnoteId: hnote.id, app: app)
    defer { prompt.leave() }
    prompt.canvas.ground.frame = CGRect(x: 0, y: 0, width: 390, height: 700)
    host.addSubview(prompt.canvas.ground)
    defer { prompt.canvas.ground.removeFromSuperview() }
    prompt.canvas.ground.layoutIfNeeded()
    await waitUntil("a real page is ready long before the timeout") { prompt.isReady }
    XCTAssertFalse(prompt.canvas.timedOut)
  }

  func testPageWhoseBlobCannotBeReadShowsOnceNothingIsSyncing() async throws {
    let app = try makeApp()
    let hnote = try app.repo.createHnote(layout: .pages)
    let page = try app.repo.createPage(hnote.id, template: "blank")
    let controller = HnoteCanvasController(layout: .pages)
    controller.ground.frame = CGRect(x: 0, y: 0, width: 390, height: 700)
    host.addSubview(controller.ground)
    defer { controller.ground.removeFromSuperview() }
    controller.ground.layoutIfNeeded()
    var record = page
    record.drawingUrl = app.blobs.root.appendingPathComponent("\(hnote.id)/\(page.id)/not-downloaded-yet.drawing").absoluteString
    controller.setPages([record])
    await waitUntil("an unreadable drawing is reported as failed") { controller.loadState == "failed" }
    XCTAssertFalse(controller.isReady, "a failed page does not open the gate by itself (the blob may still be downloading)")

    // The notebook model opens it when no sync pass is running: nothing more
    // is coming, so the page is shown as it is. In the unit-test host no sync
    // ever runs, which is exactly that case.
    let model = NotebookModel(hnoteId: hnote.id, app: app)
    defer { model.leave() }
    model.canvas.ground.frame = CGRect(x: 0, y: 0, width: 390, height: 700)
    host.addSubview(model.canvas.ground)
    defer { model.canvas.ground.removeFromSuperview() }
    model.canvas.ground.layoutIfNeeded()
    var broken = model.pages
    broken[0].drawingUrl = record.drawingUrl
    model.canvas.setPages(broken)
    await waitUntil("the model opens the gate on a failed page while idle") { model.isReady }
    XCTAssertEqual(model.canvas.loadState, "failed")
    XCTAssertNil(model.canvas.loadingDetail)
  }
}
