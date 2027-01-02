#if canImport(UIKit)
import Foundation
import InkAsk
import InkCore
import InkRender

/// The lassoed area as a question carries it: where it is on the page, a picture of it (everything visible there: paper, PDF, pictures, ink; opaque PNG, at most
/// 2000 px), the page's size and number, the card the answer goes on and the pen in hand. One per card.
///
/// Made when the question is sent. The GPU work of the picture is submitted from the main thread (it reads the stores, so it sees the page as it is now); waiting
/// for it, reading the pixels back and encoding the PNG are off the main thread, and a picture over the limits is made again smaller (`AskPicture.fit`).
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

  let area: Area
  private let pages: () -> [AskPageInfo]
  private let pen: PenConfigurationStore
  private let notebook: () -> (id: String, title: String)
  private let usedHeight: () -> Double
  private let submitPicture: (PageID, Rect, Double) -> NotebookRenderer.PendingImage?

  init(area: Area, pages: @escaping () -> [AskPageInfo], pen: PenConfigurationStore, notebook: @escaping () -> (id: String, title: String), usedHeight: @escaping () -> Double,
       submitPicture: @escaping (PageID, Rect, Double) -> NotebookRenderer.PendingImage?) {
    self.area = area
    self.pages = pages
    self.pen = pen
    self.notebook = notebook
    self.usedHeight = usedHeight
    self.submitPicture = submitPicture
  }

  func makeRequest(conversation: AskConversation, question: String) async throws -> AskRequest {
    let seen = pages()   // the notebook as it is when the question is sent: the page numbers of the request mean these
    guard let index = seen.firstIndex(where: { $0.id == area.page }) else { throw AskProblem.selection("that page is gone") }
    let page = seen[index]
    guard let plan = SelectionPicturePlan(area: area.box, pageSize: page.size) else { throw AskProblem.selection("that area is not on the page any more") }
    let render: @Sendable (Int) async throws -> Data = { [weak self] longSide in
      let perUnit = plan.pixelsPerUnit(longSide: longSide)
      let pending = await MainActor.run { PendingBox(self?.submitPicture(page.id, plan.rect, perUnit)) }
      guard let image = pending.image?.finish(), let png = PNGEncoder.encode(image) else { throw AskProblem.selection("couldn't picture that area") }
      return png
    }
    let png = try await AskPicture.fit(longSide: plan.firstLongSide, render: render)
    let width = PNGEncoder.size(ofPNG: png)?.width ?? Int(plan.rect.width * plan.pixelsPerUnit(longSide: plan.firstLongSide))
    let color = pen.configuration.color
    let hex = String(format: "%02X%02X%02X", color.red, color.green, color.blue)
    let who = notebook()
    let raven = AskRequest.Raven(
      conversation: conversation.id, notebook: .init(id: who.id, title: who.title),
      page: .init(id: page.id.raw.uuidString.lowercased(), number: index + 1, count: seen.count, width: page.size.x, height: page.size.y, paper: page.darkPaper ? "dark" : "light"),
      selection: plan.wireSelection(pixelWidth: width), card: .init(width: AskCardMetrics.width, usedHeight: usedHeight().rounded()),
      ink: .init(color: hex, width: pen.configuration.thickness))
    return AskRequest(history: conversation.turns, question: question, png: png, raven: raven)
  }
}
#endif
