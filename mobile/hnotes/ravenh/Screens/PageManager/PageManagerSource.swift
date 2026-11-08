import Combine
import Foundation

/// Everything the page manager needs from an open notebook — and nothing
/// else. The seam between the chrome (this folder) and the canvas layer's
/// `NotebookModel`: the page manager never reaches into the canvas, and a
/// unit test can stand a fake notebook in for the real one.
@MainActor
protocol PageManagerSource: AnyObject {
  var hnoteId: String { get }
  /// In page order.
  var pages: [HnotePage] { get }
  var activePageIndex: Int { get }
  var activePage: HnotePage? { get }
  /// Notebooks the selected pages can move to (paged ones other than this).
  var moveTargets: [Hnote] { get }
  /// The PDF export's share sheet, presented by whoever is in front.
  var shareItem: ShareItem? { get set }
  /// Fires before any of the above changes (the source's `objectWillChange`).
  var changes: AnyPublisher<Void, Never> { get }

  func jump(to index: Int)
  func addPage(template: String) async
  /// Land pending ink first: copies and moves read the saved blobs.
  func flushAll() async throws
  /// One repo write; the source refreshes its pages and schedules a push.
  func edit(_ body: (HnoteRepo) throws -> Void)
  func exportPdf(pageIds: Set<String>?) async
}
