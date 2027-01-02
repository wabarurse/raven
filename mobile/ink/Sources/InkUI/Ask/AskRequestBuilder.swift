#if canImport(UIKit)
import Foundation
import InkAsk
import InkCore
import InkRender

/// The lassoed area as the question carries it: where it is on the page, a picture of it (everything visible there: paper, PDF, pictures, ink,
/// unsaved ink included; opaque PNG, at most 2000 px), the page's size and number, the page's largest empty areas and the pen in hand.
///
/// Made when the question is sent. The GPU work of the picture is submitted from the main thread (it reads the stores, so it sees the page as it is
/// now); waiting for it, reading the pixels back and encoding the PNG are off the main thread, and a picture over the limits is made again smaller
/// (`AskPicture.fit`).
@MainActor
final class AskRequestBuilder: AskRequestSource {
  struct Area: Equatable {
    let page: PageID
    /// The lasso's outline and its box, page units.
    let outline: [Vec2]
    let box: Rect
  }

  /// The pieces of a picture's GPU work that may cross threads: the pending image is read back on a background thread, once.
  private final class PendingBox: @unchecked Sendable {
    let image: NotebookRenderer.PendingImage?
    init(_ image: NotebookRenderer.PendingImage?) { self.image = image }
  }

  var area: Area?
  /// Runs before the picture is made and the question goes out (the app makes sure the server has the notebook's pages the agent may read over MCP; its outcome is a hint: the ask goes ahead whatever it says).
  var beforeSending: () async -> Void = {}
  private let strokes: StrokeStore
  private let draftStrokes: (PageID) -> [Stroke]
  private let images: ImageStore
  private let pen: PenConfigurationStore
  private let notebook: () -> (id: String, title: String)
  private let snapshot: () -> AskNotebook?
  private let submitPicture: (PageID, Rect, Double) -> NotebookRenderer.PendingImage?

  init(strokes: StrokeStore, draftStrokes: @escaping (PageID) -> [Stroke], images: ImageStore, pen: PenConfigurationStore, notebook: @escaping () -> (id: String, title: String),
       snapshot: @escaping () -> AskNotebook?, submitPicture: @escaping (PageID, Rect, Double) -> NotebookRenderer.PendingImage?) {
    self.strokes = strokes
    self.draftStrokes = draftStrokes
    self.images = images
    self.pen = pen
    self.notebook = notebook
    self.snapshot = snapshot
    self.submitPicture = submitPicture
  }

  func makeRequest(conversation: AskConversation, question: String) async throws -> AskRequest {
    guard let area else { throw AskProblem.selection("lasso something first") }
    await beforeSending()
    guard let seen = snapshot(), let index = seen.pages.firstIndex(where: { $0.id == area.page }) else { throw AskProblem.selection("that page is gone") }
    let page = seen.pages[index]   // the page as it was when the question was sent: a page that grew since is asked about at its size then
    guard let plan = SelectionPicturePlan(area: area.box, pageSize: page.size) else { throw AskProblem.selection("that area is not on the page any more") }

    // What is on the page, as boxes, taken now on the main thread (value copies); the emptiest areas are found off it.
    // The answers he has not decided on yet count too, or a follow-up would be told their place is free.
    let ink = (strokes.strokes(on: page.id)?.strokes ?? []) + draftStrokes(page.id)
    let pictures = images.images(on: page.id).map { $0.bounds } + [plan.rect]
    let size = page.size
    let freeTask = Task.detached(priority: .userInitiated) { FreeSpaceFinder.largestEmptyRects(pageSize: size, occupied: FreeSpaceFinder.occupiedRects(of: ink) + pictures) }

    let render: @Sendable (Int) async throws -> Data = { [weak self] longSide in
      let perUnit = plan.pixelsPerUnit(longSide: longSide)
      let pending = await MainActor.run { PendingBox(self?.submitPicture(page.id, plan.rect, perUnit)) }
      guard let image = pending.image?.finish(), let png = PNGEncoder.encode(image) else { throw AskProblem.selection("couldn't picture that area") }
      return png
    }
    let png = try await AskPicture.fit(longSide: plan.firstLongSide, render: render)
    let free = await freeTask.value.map { WireRect(x: $0.minX, y: $0.minY, w: $0.width, h: $0.height) }
    let width = PNGEncoder.size(ofPNG: png)?.width ?? Int(plan.rect.width * plan.pixelsPerUnit(longSide: plan.firstLongSide))
    let color = pen.configuration.color
    let hex = String(format: "%02X%02X%02X", color.red, color.green, color.blue)
    let who = notebook()
    let raven = AskRequest.Raven(
      conversation: conversation.id, notebook: .init(id: who.id, title: who.title),
      page: .init(id: page.id.raw.uuidString.lowercased(), number: index + 1, count: seen.pages.count, width: page.size.x, height: page.size.y, paper: page.darkPaper ? "dark" : "light"),
      selection: plan.wireSelection(pixelWidth: width), free: free, ink: .init(color: hex, width: pen.configuration.thickness))
    return AskRequest(history: conversation.turns, question: question, png: png, raven: raven)
  }
}
#endif
