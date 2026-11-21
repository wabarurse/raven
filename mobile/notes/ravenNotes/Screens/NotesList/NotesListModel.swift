import Foundation
import SwiftUI

/// The list's places (LibraryHeader.svelte, `layout="full"`).
enum ListSection: String {
  case files, search, bookmarks, trash

  var title: String {
    switch self {
    case .files: return "notes"
    case .search: return "search"
    case .bookmarks: return "bookmarks"
    case .trash: return "trash"
    }
  }
}

/// The sort menu (LibraryHeader.svelte `sorts`); the raw value is what the
/// other apps store under `twozero.notes.sort`.
enum NoteSort: String, CaseIterable {
  case title, updated, created

  var label: String {
    switch self {
    case .title: return "file name (a to z)"
    case .updated: return "modified time (new to old)"
    case .created: return "created time (new to old)"
    }
  }
}

/// One list row: the note plus, in search, where it matched.
struct NoteRow: Identifiable, Equatable {
  let note: Note
  var excerpt: String?
  var offset: Int?
  var id: String { note.id }
}

/// What the notes list shows and in which order: the state behind
/// NotesList.svelte (`section`, `sort`, `sorted`). Pure where it can be, so
/// the ordering is unit-tested without a view.
@MainActor
final class NotesListModel: ObservableObject {
  @Published var section = ListSection.files
  @Published var sort: NoteSort {
    didSet { UserDefaults.standard.set(sort.rawValue, forKey: AppConfig.sortKey) }
  }

  init() {
    // Modified (new to old) by default: editing a note moves it to the top.
    sort = UserDefaults.standard.string(forKey: AppConfig.sortKey).flatMap(NoteSort.init) ?? .updated
  }

  func rows(notes: [Note], trashed: [Note]) -> [NoteRow] {
    Self.rows(section == .trash ? trashed : notes, section: section, sort: sort)
  }

  var emptyText: String {
    switch section {
    case .search: return "type to search your notes."
    case .bookmarks: return "bookmark a note to see it here."
    case .trash: return "nothing in trash."
    case .files: return "no notes yet. tap + to write one."
    }
  }

  /// Bookmarked notes lead, then the chosen order. Stable, like
  /// `Array.prototype.sort`: equal rows keep the store's order.
  nonisolated static func rows(_ notes: [Note], section: ListSection, sort: NoteSort) -> [NoteRow] {
    notes.enumerated()
      .filter { section != .bookmarks || $0.element.isBookmarked }
      .sorted { a, b in
        let first = a.element, second = b.element
        if first.isBookmarked != second.isBookmarked { return first.isBookmarked }
        let order: ComparisonResult
        switch sort {
        case .title: order = Collation.compare(first.title, second.title)
        case .updated: order = Collation.compare(second.updatedAt, first.updatedAt)
        case .created: order = Collation.compare(second.createdAt, first.createdAt)
        }
        return order == .orderedSame ? a.offset < b.offset : order == .orderedAscending
      }
      .map { NoteRow(note: $0.element) }
  }
}

/// `String.prototype.localeCompare` with the default locale: what the other
/// apps sort titles (and, as strings, timestamps) with.
enum Collation {
  static func compare(_ a: String, _ b: String) -> ComparisonResult {
    a.compare(b, options: [], range: nil, locale: Locale.current)
  }
}
