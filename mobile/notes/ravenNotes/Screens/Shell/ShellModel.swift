import Foundation
import SwiftUI

/// What the shell asks of the note that is open (the editor screen's model): the commands of the palette and the menu that
/// need the editor itself. A mediator: the shell never reaches into the editor view.
@MainActor
protocol NoteActions: AnyObject {
  var noteId: String { get }
  var mode: EditorMode { get }
  func toggleMode()
  func exportPdf()
  func beginRename()
  func findInNote()
  func attach()
  func undo()
  func redo()
  func dismissKeyboard()
  func jump(to offset: Int)
}

/// A message at the bottom of the editor, with an optional action ("undo").
struct Toast: Identifiable, Equatable {
  let id = UUID()
  let message: String
  var actionTitle: String?
  var action: (() -> Void)?

  static func == (a: Toast, b: Toast) -> Bool { a.id == b.id }
}

/// The editor-first shell's state (direction D): which note is open, where "back" goes, and which layer is over the
/// editor (the library, the palette, settings, an attachment). Every command of the palette and the menus is a method
/// here, so the same action runs the same way from a button, a row menu or the palette. Notes are changed only through
/// `AppModel` (local-first: the UI never calls the API).
@MainActor
final class ShellModel: ObservableObject {
  /// The note in the editor; nil while there is none (no notes at all).
  @Published private(set) var route: NoteRoute?
  /// The notes left behind by following a link or opening another one, nearest last.
  @Published private(set) var history: [String] = []
  @Published var libraryOpen = false
  @Published var paletteOpen = false
  @Published var settingsOpen = false
  @Published var file: FileRoute?
  @Published private(set) var toast: Toast?
  /// The one confirmation sheet (delete forever, empty the trash).
  @Published var actionSheet: ActionSheetRequest?
  /// The library's place: the notes or the trash.
  @Published var section = ListSection.files

  let app: AppModel
  /// The editor of the open note (set by its screen).
  weak var activeNote: NoteActions?
  private var toastTask: Task<Void, Never>?

  static let lastNoteKey = "raven.shell.lastNote"

  init(app: AppModel) {
    self.app = app
  }

  var openId: String? { route?.id }
  var canGoBack: Bool { !history.isEmpty }
  var currentNote: Note? { route.flatMap { app.note($0.id) } }
  /// A layer is over the editor: the editor behind it is not for the accessibility tree, and the format pill steps aside.
  var overlayOpen: Bool { libraryOpen || paletteOpen || settingsOpen || file != nil || actionSheet != nil }

  // MARK: Opening notes

  /// Show a note. The one left behind is remembered, so "back" returns to it.
  func open(_ next: NoteRoute) {
    guard app.note(next.id) != nil else { return }
    if let current = route, current.id != next.id {
      activeNote?.dismissKeyboard()
      history.removeAll { $0 == next.id }
      history.append(current.id)
    } else if route?.id == next.id {
      if let offset = next.offset { activeNote?.jump(to: offset) }
      closeLayers()
      return
    }
    route = next
    UserDefaults.standard.set(next.id, forKey: Self.lastNoteKey)
    closeLayers()
  }

  func open(id: String, offset: Int? = nil) { open(NoteRoute(id: id, offset: offset)) }

  /// Back to the note before, skipping ones that are gone or in the trash.
  func back() {
    // Like `open`: end editing first, so a title being typed is renamed (and its links rewritten) before the screen goes.
    activeNote?.dismissKeyboard()
    while let id = history.popLast() {
      if app.note(id) != nil {
        route = NoteRoute(id: id)
        UserDefaults.standard.set(id, forKey: Self.lastNoteKey)
        return
      }
    }
  }

  /// Something to show on a cold start, or after the open note went away: the note that was open last, else the newest.
  func showSomething() {
    guard route == nil, app.loaded else { return }
    let wanted = UserDefaults.standard.string(forKey: Self.lastNoteKey)
    if let wanted, app.note(wanted) != nil {
      route = NoteRoute(id: wanted)
    } else if let newest = app.notes.max(by: { $0.updatedAt < $1.updatedAt }) {
      route = NoteRoute(id: newest.id)
    }
  }

  /// The stored notes changed (a sync, a write): the open one may be gone.
  func notesChanged() {
    history.removeAll { app.note($0) == nil }
    if let id = openId, app.note(id) == nil {
      route = nil
      showSomething()
    } else if route == nil {
      showSomething()
    }
  }

  func closeLayers() {
    libraryOpen = false
    paletteOpen = false
  }

  // MARK: Commands (the palette, the menus and the buttons all call these)

  /// A new note, open and ready to type in.
  func createNote(title: String? = nil) {
    let made = title.flatMap { app.createNote(title: $0) } ?? app.createNote()
    guard let made else { return }
    open(NoteRoute(id: made.id, mode: .live, focusBody: true))
  }

  func togglePin(_ id: String) {
    guard let note = app.note(id) else { return }
    app.setBookmarked(id, !note.isBookmarked)
    show(note.isBookmarked ? "Unpinned" : "Pinned")
  }

  func togglePublic(_ id: String) {
    guard let note = app.note(id) else { return }
    app.setPublic(id, !note.isPublic)
    show(note.isPublic ? "Private again" : "Public: anyone with the link can read it")
  }

  /// To the trash, with an undo. The open note makes way for the one before it, else the newest left.
  func trash(_ id: String) {
    guard let note = app.note(id) else { return }
    let title = note.title
    if id == openId { activeNote?.dismissKeyboard() }
    app.moveToTrash(id)
    history.removeAll { $0 == id }
    if id == openId {
      route = nil
      // The note it was reached from, else the newest left.
      if let before = history.popLast(), app.note(before) != nil { route = NoteRoute(id: before) } else { showSomething() }
    }
    show("\u{201C}\(title)\u{201D} moved to trash", action: "Undo") { [weak self] in self?.restore(id, open: true) }
  }

  func restore(_ id: String, open openIt: Bool = false) {
    app.restore(id)
    if openIt { open(NoteRoute(id: id)) } else if let note = app.note(id) { show("Restored \u{201C}\(note.title)\u{201D}") }
  }

  /// Delete forever, after asking.
  func confirmDeleteForever(_ note: Note) {
    actionSheet = .confirmDestructive("delete forever", "delete \"\(note.title)\" forever? this cannot be undone.", "delete forever") { [app] in
      app.deleteForever(note.id)
    }
  }

  func confirmEmptyTrash() {
    let ids = app.trashed.map(\.id)
    guard !ids.isEmpty else { return }
    actionSheet = .confirmDestructive("empty trash", "delete \(ids.count) \(ids.count == 1 ? "note" : "notes") forever? this cannot be undone.", "empty trash") { [weak self] in
      ids.forEach { self?.app.deleteForever($0) }
      self?.show("Trash emptied")
    }
  }

  func openTrash() {
    section = .trash
    activeNote?.dismissKeyboard()
    libraryOpen = true
  }

  func openLibrary() {
    activeNote?.dismissKeyboard()
    paletteOpen = false
    libraryOpen = true
  }

  func openPalette() {
    activeNote?.dismissKeyboard()
    libraryOpen = false
    paletteOpen = true
  }

  func openSettings() {
    activeNote?.dismissKeyboard()
    settingsOpen = true
  }

  // MARK: Toast

  func show(_ message: String, action: String? = nil, _ run: (() -> Void)? = nil) {
    let next = Toast(message: message, actionTitle: action, action: run)
    toast = next
    toastTask?.cancel()
    toastTask = Task { [weak self] in
      try? await Task.sleep(for: .seconds(action == nil ? 2.4 : 4.5))
      if !Task.isCancelled, self?.toast == next { self?.toast = nil }
    }
  }

  func dismissToast() { toast = nil }
}
