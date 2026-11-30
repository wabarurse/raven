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

  /// What the search field holds (the search place only).
  @Published var query = ""

  /// The attachments section under the notes starts folded and remembers
  /// (AttachmentCatalog.svelte, `twozero.attachments.collapsed` = "true" / "false").
  @Published var attachmentsCollapsed = UserDefaults.standard.string(forKey: NotesListModel.attachmentsCollapsedKey) != "false" {
    didSet { UserDefaults.standard.set(String(attachmentsCollapsed), forKey: Self.attachmentsCollapsedKey) }
  }
  static let attachmentsCollapsedKey = "twozero.attachments.collapsed"

  /// AttachmentCatalog.svelte `visible`: the files the apps can show (image,
  /// video, PDF) whose name contains the query, by name.
  nonisolated static func attachments(_ files: [FileAsset], query: String) -> [FileAsset] {
    let needle = query.lowercased()
    return files
      .filter { Attachments.kind(mime: $0.mimeType, name: $0.name) != nil && (needle.isEmpty || $0.name.lowercased().contains(needle)) }
      .sorted { Collation.compare($0.name, $1.name) == .orderedAscending }
  }

  /// `index` is only asked for when a search needs it.
  func rows(notes: [Note], trashed: [Note], index: () -> NoteIndex) -> [NoteRow] {
    if section == .search, !query.isEmpty { return Self.searchRows(notes, index: index(), query: query) }
    return Self.rows(section == .trash ? trashed : notes, section: section, sort: sort)
  }

  /// NotesList.svelte `sorted` while searching: `searchNotes`' results, best
  /// score first (stable), each with the excerpt and offset of its match.
  nonisolated static func searchRows(_ notes: [Note], index: NoteIndex, query: String) -> [NoteRow] {
    let byId = Dictionary(notes.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    return Knowledge.search(index, query).enumerated()
      .sorted { $0.element.score != $1.element.score ? $0.element.score > $1.element.score : $0.offset < $1.offset }
      .compactMap { result in byId[result.element.note.id].map { NoteRow(note: $0, excerpt: result.element.excerpt, offset: result.element.offset) } }
  }

  /// NotesList.svelte `highlight`: the excerpt split around the search term,
  /// so the match can be emphasised.
  nonisolated static func highlight(_ text: String, term: String) -> [(text: String, match: Bool)] {
    var needle = term.trimmingCharacters(in: .whitespacesAndNewlines)
    if needle.hasPrefix("\"") { needle.removeFirst() }
    if needle.hasSuffix("\"") { needle.removeLast() }
    guard !needle.isEmpty else { return [(text, false)] }
    var parts: [(text: String, match: Bool)] = []
    var at = text.startIndex
    while let found = text.range(of: needle, options: .caseInsensitive, range: at..<text.endIndex) {
      if found.lowerBound > at { parts.append((String(text[at..<found.lowerBound]), false)) }
      parts.append((String(text[found]), true))
      at = found.upperBound
    }
    if at < text.endIndex { parts.append((String(text[at...]), false)) }
    return parts
  }

  var emptyText: String {
    switch section {
    case .search: return query.isEmpty ? "type to search your notes." : "no notes match that search."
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
