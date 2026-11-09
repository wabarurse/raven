import Foundation

/// The notebook title's inline rename: a local draft while the field is up,
/// written once when editing ends (return, the field losing focus, a tap on
/// the canvas, leaving the notebook or the app going to the background).
///
/// Its own `ObservableObject`, deliberately not forwarded through
/// `NotebookModel`: a keystroke re-renders the title field only — never the
/// notebook screen, its tool row or the canvas host — and nothing (a save,
/// a list refresh, a sync pass) writes into the draft while you type.
@MainActor
final class TitleEditor: ObservableObject {
  @Published private(set) var isEditing = false
  /// What the field shows while editing. Only the field writes it.
  @Published var draft = ""
  /// The stored title when editing began (nil = never named).
  private var original: String?

  /// Opens the field on the stored title. A second call while editing is a
  /// no-op (keeps the draft).
  func begin(current: String?) {
    guard !isEditing else { return }
    original = current
    draft = current ?? ""
    isEditing = true
  }

  /// Ends editing. Returns the title to write, or nil when there is nothing
  /// to write: the draft is unchanged, or empty — a cleared field keeps the
  /// current name instead of inventing one. Idempotent: return and the focus
  /// loss that follows it commit once.
  func commit() -> String? {
    guard isEditing else { return nil }
    isEditing = false
    let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
    let before = original?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    guard !trimmed.isEmpty, trimmed != before else { return nil }
    return trimmed
  }

  /// Ends editing without writing.
  func cancel() { isEditing = false }
}
