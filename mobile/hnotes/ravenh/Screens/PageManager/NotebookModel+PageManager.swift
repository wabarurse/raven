import Combine
import Foundation

/// `NotebookModel` already has the whole `PageManagerSource` surface (the
/// canvas worker keeps it stable); this adds the derived change stream.
extension NotebookModel: PageManagerSource {
  var changes: AnyPublisher<Void, Never> { objectWillChange.map { _ in () }.eraseToAnyPublisher() }
}
