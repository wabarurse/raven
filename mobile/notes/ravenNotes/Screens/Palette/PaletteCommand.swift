import Foundation

/// One thing the palette can do. The registry below builds the list for the moment (an open note or not).
struct PaletteCommand: Identifiable {
  let id: String
  let title: String
  let icon: String
  let run: () -> Void
}

/// Builds the palette's commands from the shell's state. A factory: the list depends on whether a note is open and on
/// that note's state (pin or unpin, public or private), and every command is a call into `ShellModel`, the one place
/// that knows how each action is done.
@MainActor
enum CommandCatalog {
  static func commands(shell: ShellModel) -> [PaletteCommand] {
    var list = [PaletteCommand(id: "new", title: "New note", icon: "plus") { shell.createNote() }]
    if let note = shell.currentNote {
      let id = note.id
      let reading = shell.activeNote?.mode == .read
      list += [
        PaletteCommand(id: "pin", title: note.isBookmarked ? "Unpin this note" : "Pin this note", icon: "bookmark") { shell.togglePin(id) },
        PaletteCommand(id: "public", title: note.isPublic ? "Make private" : "Make public", icon: "globe") { shell.togglePublic(id) },
        PaletteCommand(id: "pdf", title: "Export PDF", icon: "file-text") { shell.activeNote?.exportPdf() },
        PaletteCommand(id: "mode", title: reading ? "Edit mode" : "Reading view", icon: reading ? "pencil" : "eye") { shell.activeNote?.toggleMode() },
        PaletteCommand(id: "rename", title: "Rename note", icon: "pencil") { shell.activeNote?.beginRename() },
        PaletteCommand(id: "find", title: "Find in note", icon: "search") { shell.activeNote?.findInNote() },
        PaletteCommand(id: "undo", title: "Undo", icon: "undo-2") { shell.activeNote?.undo() },
        PaletteCommand(id: "redo", title: "Redo", icon: "redo-2") { shell.activeNote?.redo() },
        PaletteCommand(id: "trash-note", title: "Move to trash", icon: "trash-2") { shell.trash(id) },
      ]
    }
    list += [
      PaletteCommand(id: "open-trash", title: "Open trash", icon: "trash-2") { shell.openTrash() },
      PaletteCommand(id: "settings", title: "Settings", icon: "sliders-horizontal") { shell.openSettings() },
      PaletteCommand(id: "sync", title: "Sync now", icon: "refresh-cw") { [app = shell.app] in Task { await app.syncNow() } },
    ]
    return list
  }
}

/// A line of the palette.
enum PaletteItem: Identifiable {
  case note(NoteRow)
  case command(PaletteCommand)
  /// "New note “query”": a note with the typed title.
  case create(String)

  var id: String {
    switch self {
    case .note(let row): return "note-" + row.id
    case .command(let command): return "command-" + command.id
    case .create(let title): return "create-" + title
    }
  }

  var group: String {
    switch self {
    case .note: return "Notes"
    case .command, .create: return "Actions"
    }
  }
}

/// What the palette lists for what was typed: with nothing typed, the recent notes and every command; with a query, the
/// notes that match (best first, each with where it matched), the commands whose name has every word, and a way to make
/// a note of that name. Pure, so the ranking is unit-tested.
enum PaletteModel {
  static let recentCount = 4
  static let hitCount = 6

  static func items(query: String, notes: [Note], index: () -> NoteIndex, commands: [PaletteCommand]) -> [PaletteItem] {
    let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
    let words = trimmed.lowercased().split(whereSeparator: \.isWhitespace).map(String.init)
    if words.isEmpty {
      let recent = NotesListModel.rows(notes, section: .files, sort: .updated).prefix(recentCount)
      return recent.map { PaletteItem.note(NoteRow(note: $0.note, excerpt: preview($0.note.content), offset: nil)) } + commands.map(PaletteItem.command)
    }
    let hits = NotesListModel.searchRows(notes, index: index(), query: trimmed).prefix(hitCount)
    var result: [PaletteItem] = hits.map(PaletteItem.note)
    result += commands.filter { command in words.allSatisfy { command.title.lowercased().contains($0) } }.map(PaletteItem.command)
    let exists = notes.contains { $0.title.lowercased() == trimmed.lowercased() }
    if !exists { result.append(.create(trimmed)) }
    return result
  }

  /// The first words of a note, without its Markdown marks.
  static func preview(_ markdown: String, limit: Int = 90) -> String {
    var text = markdown
    for (pattern, template) in [("(?m)^#{1,6} ", ""), ("(?m)^\\s*- \\[[ xX]\\] ", ""), ("(?m)^\\s*[-*+] ", ""), ("!\\[[^\\]]*\\]\\([^)]*\\)", ""), ("\\*\\*|`|\\[\\[|\\]\\]", "")] {
      text = text.replacingOccurrences(of: pattern, with: template, options: .regularExpression)
    }
    text = text.replacingOccurrences(of: "\\s*\\n\\s*", with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces)
    return String(text.prefix(limit))
  }
}
