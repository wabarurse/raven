import Combine
import Foundation

/// `NotebookModel` already has the whole `PageManagerSource` surface (the
/// canvas worker keeps it stable); this adds the two derived members.
extension NotebookModel: PageManagerSource {
  /// An infinite note is one canvas and never takes pages, so it is not a move target.
  var moveTargets: [Hnote] { app.hnotes.filter { $0.id != hnoteId && $0.layout != .infinite } }

  var changes: AnyPublisher<Void, Never> { objectWillChange.map { _ in () }.eraseToAnyPublisher() }
}
