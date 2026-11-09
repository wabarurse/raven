import Combine
import Foundation

/// The trash's view model (raven's trash section, for notebooks): the trashed
/// notebooks, most recently trashed first, and the writes on them — restore,
/// delete forever, empty trash. raven keeps trashed items until you delete
/// them (no retention / auto-purge), so this does too.
///
/// Sync: moving to the trash leaves a tombstone (the next push soft-deletes
/// the server copy); a restore drops it and re-dirties the notebook, so the
/// next push re-sends it (the server's upsert clears `deleted_at`); delete
/// forever removes rows and blobs and keeps a tombstone so hydrate never
/// brings the notebook back. See `HnoteRepo.trashHnote` and friends.
@MainActor
final class TrashModel: ObservableObject {
  /// The last failed write, for the screen's alert.
  @Published var error: String?

  let app: AppModel
  private var subscription: AnyCancellable?

  init(app: AppModel) {
    self.app = app
    subscription = app.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
  }

  var items: [Hnote] { app.trashed }
  var count: Int { app.trashed.count }
  var isEmpty: Bool { app.trashed.isEmpty }

  /// Back to the library (and to the server on the next push).
  func restore(_ hnote: Hnote) {
    run { try app.repo.restoreHnote(hnote.id) }
  }

  /// Gone from this device for good; the server copy stays soft-deleted.
  func deleteForever(_ hnote: Hnote) {
    run {
      try app.repo.deleteHnote(hnote.id)
      ViewportStore().forget(hnote.id)
    }
  }

  func emptyTrash() {
    run {
      for id in try app.repo.emptyTrash() { ViewportStore().forget(id) }
    }
  }

  private func run(_ body: () throws -> Void) {
    do {
      try body()
      app.changed()
    } catch {
      self.error = error.localizedDescription
      app.reload()
    }
  }

  /// "deleted Nov 8" (the card's date line).
  static func deletedLabel(_ hnote: Hnote) -> String {
    guard let iso = hnote.deletedAt, let date = Timestamps.date(iso) else { return "deleted" }
    return "deleted " + date.formatted(.dateTime.month(.abbreviated).day())
  }
}
