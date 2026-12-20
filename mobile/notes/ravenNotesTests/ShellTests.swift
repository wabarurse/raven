import XCTest
@testable import ravenNotes

/// Direction D's logic without a view: the format commands the pill adds, which formats the caret is in, the palette's
/// ranking and commands, the library's groups and dates, and the shell's navigation (history, trash with undo).
@MainActor
final class ShellTests: XCTestCase {
  private var root: URL!
  private var server: ScriptedServer!

  override func setUp() {
    root = FileManager.default.temporaryDirectory.appendingPathComponent("raven-shell-\(UUID().uuidString)")
    server = ScriptedServer()
    UserDefaults.standard.removeObject(forKey: ShellModel.lastNoteKey)
  }

  override func tearDown() {
    try? FileManager.default.removeItem(at: root)
    UserDefaults.standard.removeObject(forKey: ShellModel.lastNoteKey)
  }

  private func shell() throws -> ShellModel {
    let app = try AppModel(root: root, api: server, blobs: server)
    server.db = app.db
    return ShellModel(app: app)
  }

  // MARK: The pill's commands

  /// `‹…›` marks the selection, `|` the caret.
  private func run(_ source: String, _ command: (NSString, NSRange) -> TextEdit) -> String {
    var text = source
    var selection = NSRange(location: 0, length: 0)
    if let open = text.range(of: "‹"), let close = text.range(of: "›") {
      text.removeSubrange(close)
      text.removeSubrange(open)
      let from = (source as NSString).range(of: "‹").location
      selection = NSRange(location: from, length: (source as NSString).range(of: "›").location - from - 1)
    } else if let bar = text.range(of: "|") {
      selection = NSRange(location: (source as NSString).range(of: "|").location, length: 0)
      text.removeSubrange(bar)
    }
    let edit = command(text as NSString, selection)
    let result = NSMutableString(string: edit.applied(to: text))
    if edit.selection.length > 0 {
      result.insert("›", at: NSMaxRange(edit.selection))
      result.insert("‹", at: edit.selection.location)
    } else {
      result.insert("|", at: edit.selection.location)
    }
    return result as String
  }

  func testItalicWrapsUnwrapsAndLeavesBoldAlone() {
    func italic(_ source: String) -> String { run(source) { EditorCommands.italic($0, selection: $1) } }
    XCTAssertEqual(italic("a ‹word› b"), "a *‹word›* b")
    XCTAssertEqual(italic("a *‹word›* b"), "a ‹word› b")
    XCTAssertEqual(italic("a **‹word›** b"), "a ***‹word›*** b", "a bold pair is not an italic one")
    XCTAssertEqual(italic("a ***‹word›*** b"), "a **‹word›** b")
  }

  func testLinkAndBulletCommands() {
    XCTAssertEqual(run("see ‹Atlas›") { EditorCommands.wikiLink($0, selection: $1) }, "see [[‹Atlas›]]")
    XCTAssertEqual(run("see [[‹Atlas›]]") { EditorCommands.wikiLink($0, selection: $1) }, "see ‹Atlas›")
    XCTAssertEqual(run("ite|m") { EditorCommands.bullet($0, selection: $1) }, "- ite|m")
    XCTAssertEqual(run("- ite|m") { EditorCommands.bullet($0, selection: $1) }, "ite|m")
  }

  func testFormatStateFollowsTheCaretAndTheSelection() {
    func state(_ source: String) -> EditorCommands.FormatState {
      var text = source
      var selection = NSRange(location: 0, length: 0)
      if let open = text.range(of: "‹"), let close = text.range(of: "›") {
        let from = (source as NSString).range(of: "‹").location
        selection = NSRange(location: from, length: (source as NSString).range(of: "›").location - from - 1)
        text.removeSubrange(close)
        text.removeSubrange(open)
      } else if let bar = text.range(of: "|") {
        selection = NSRange(location: (source as NSString).range(of: "|").location, length: 0)
        text.removeSubrange(bar)
      }
      return EditorCommands.state(text as NSString, selection: selection)
    }
    XCTAssertEqual(state("## Ti|tle").heading, true)
    XCTAssertEqual(state("plain wo|rd").heading, false)
    XCTAssertEqual(state("a **bo|ld** b").bold, true, "the caret's word")
    XCTAssertEqual(state("a **bo|ld** b").italic, false)
    XCTAssertEqual(state("a *it|alic* b").italic, true)
    XCTAssertEqual(state("a *‹italic›* b").italic, true)
    XCTAssertEqual(state("a [[Ato|las]] b").link, true)
    XCTAssertEqual(state("- ite|m").list, true)
    XCTAssertEqual(state("- ite|m").task, false)
    XCTAssertEqual(state("- [x] ta|sk").task, true)
    XCTAssertEqual(state("- [x] ta|sk").list, false)
    XCTAssertEqual(state(""), EditorCommands.FormatState())
  }

  // MARK: Library

  func testDatesReadTimeTodayYesterdayThenMonthAndDay() {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC")!
    let now = ISO8601DateFormatter().date(from: "2026-12-19T15:30:00Z")!
    XCTAssertEqual(LibraryDate.short("2026-12-18T09:00:00.000Z", now: now, calendar: calendar), "Yesterday")
    XCTAssertTrue(LibraryDate.short("2026-12-19T09:05:00.000Z", now: now, calendar: calendar).contains(":"), "today: the time")
    XCTAssertEqual(LibraryDate.short("2026-11-02T09:00:00.000Z", now: now, calendar: calendar), "Nov 2")
    XCTAssertEqual(LibraryDate.short("garbage"), "")
  }

  // MARK: Palette

  private func note(_ id: String, _ title: String, _ content: String = "", pinned: Bool = false, updated: String = "2026-01-01T00:00:00.000Z") -> Note {
    Note(row: Row(values: ["id": id, "title": title, "content": content, "is_pinned": Int64(pinned ? 1 : 0), "is_public": Int64(0), "created_at": updated, "updated_at": updated]))
  }

  func testThePaletteListsRecentNotesAndCommandsThenRanksHits() throws {
    let notes = [
      note("a", "Trip to Lisbon", "Flights booked. See [[Packing list]].", updated: "2026-01-05T00:00:00.000Z"),
      note("b", "Packing list", "- [ ] Passport\n- [ ] Charger", updated: "2026-01-04T00:00:00.000Z"),
      note("c", "Budget", "Rent and travel.", updated: "2026-01-03T00:00:00.000Z"),
    ]
    let index = Knowledge.buildIndex(notes.map { NoteDocument(id: $0.id, title: $0.title, content: $0.content) })
    let commands = [PaletteCommand(id: "new", title: "New note", icon: "plus") {}, PaletteCommand(id: "settings", title: "Settings", icon: "x") {}]

    let idle = PaletteModel.items(query: "  ", notes: notes, index: { index }, commands: commands)
    XCTAssertEqual(idle.map(\.id), ["note-a", "note-b", "note-c", "command-new", "command-settings"], "recent notes by edit time, then every command")

    let hits = PaletteModel.items(query: "packing", notes: notes, index: { index }, commands: commands)
    XCTAssertEqual(hits.first?.id, "note-b", "a title match first")
    XCTAssertTrue(hits.contains { $0.id == "create-packing" }, "a note of that name can be made")
    XCTAssertFalse(hits.contains { $0.id.hasPrefix("command-") })

    let command = PaletteModel.items(query: "set", notes: notes, index: { index }, commands: commands)
    XCTAssertTrue(command.contains { $0.id == "command-settings" })

    let exact = PaletteModel.items(query: "Budget", notes: notes, index: { index }, commands: commands)
    XCTAssertFalse(exact.contains { $0.id.hasPrefix("create-") }, "no new note offered for a title that exists")
    XCTAssertEqual(PaletteModel.preview("# Title\n- [ ] one\n**bold** [[Link]]\n"), "Title one bold Link")
  }

  func testTheCatalogFollowsTheOpenNote() throws {
    let shell = try shell()
    XCTAssertEqual(CommandCatalog.commands(shell: shell).map(\.id), ["new", "open-trash", "settings", "sync"], "no note open: no note commands")
    let made = try XCTUnwrap(shell.app.createNote())
    shell.open(NoteRoute(id: made.id))
    let ids = CommandCatalog.commands(shell: shell).map(\.id)
    XCTAssertTrue(["pin", "public", "pdf", "mode", "rename", "trash-note"].allSatisfy(ids.contains))
    XCTAssertEqual(CommandCatalog.commands(shell: shell).first { $0.id == "pin" }?.title, "Pin this note")
    shell.togglePin(made.id)
    XCTAssertEqual(CommandCatalog.commands(shell: shell).first { $0.id == "pin" }?.title, "Unpin this note")
  }

  // MARK: Shell

  func testBackFollowsTheNotesOpenedAndSkipsTheOnesGone() throws {
    let shell = try shell()
    let a = try XCTUnwrap(shell.app.createNote()), b = try XCTUnwrap(shell.app.createNote()), c = try XCTUnwrap(shell.app.createNote())
    shell.open(NoteRoute(id: a.id))
    shell.open(NoteRoute(id: b.id))
    shell.open(NoteRoute(id: c.id))
    XCTAssertEqual(shell.history, [a.id, b.id])
    XCTAssertTrue(shell.canGoBack)

    shell.app.moveToTrash(b.id)
    shell.back()
    XCTAssertEqual(shell.openId, a.id, "the trashed note in between is skipped")
    XCTAssertFalse(shell.canGoBack)
    shell.back()
    XCTAssertEqual(shell.openId, a.id, "nothing before the first note")
  }

  /// Leaving a note by "back" ends its editing first (like opening another one), so a half-typed title is committed
  /// (renamed, links rewritten) while the note's screen is still there.
  func testBackEndsEditingBeforeTheNoteGoes() throws {
    let shell = try shell()
    let a = try XCTUnwrap(shell.app.createNote()), b = try XCTUnwrap(shell.app.createNote())
    shell.open(NoteRoute(id: a.id))
    shell.open(NoteRoute(id: b.id))
    let editor = FakeNoteActions(noteId: b.id)
    shell.activeNote = editor
    shell.back()
    XCTAssertEqual(editor.dismissed, 1, "the keyboard went down before the switch")
    XCTAssertEqual(shell.openId, a.id)
  }

  func testOpeningTheOpenNoteChangesNothingAndClosesTheLayers() throws {
    let shell = try shell()
    let a = try XCTUnwrap(shell.app.createNote())
    shell.open(NoteRoute(id: a.id))
    shell.libraryOpen = true
    shell.open(NoteRoute(id: a.id))
    XCTAssertEqual(shell.history, [])
    XCTAssertFalse(shell.libraryOpen)
    shell.open(NoteRoute(id: "missing"))
    XCTAssertEqual(shell.openId, a.id, "an unknown note is not opened")
  }

  func testTrashingTheOpenNoteOpensTheNewestAndUndoBringsItBack() throws {
    let shell = try shell()
    let a = try XCTUnwrap(shell.app.createNote()), b = try XCTUnwrap(shell.app.createNote())
    shell.open(NoteRoute(id: a.id))
    shell.open(NoteRoute(id: b.id))
    shell.trash(b.id)
    XCTAssertEqual(shell.openId, a.id, "the note left takes over")
    XCTAssertEqual(shell.app.trashed.map(\.id), [b.id])
    XCTAssertEqual(shell.history, [], "the trashed note is not a place to go back to")
    let toast = try XCTUnwrap(shell.toast)
    XCTAssertEqual(toast.actionTitle, "Undo")
    toast.action?()
    XCTAssertEqual(shell.openId, b.id, "undo restores the note and shows it")
    XCTAssertEqual(shell.app.trashed, [])

    shell.trash(b.id)
    shell.trash(a.id)
    XCTAssertNil(shell.openId, "no notes left: the empty editor")
  }

  func testPinAndPublicAreToggledThroughTheStore() throws {
    let shell = try shell()
    let a = try XCTUnwrap(shell.app.createNote())
    shell.togglePin(a.id)
    shell.togglePublic(a.id)
    XCTAssertEqual(shell.app.note(a.id)?.isBookmarked, true)
    XCTAssertEqual(shell.app.note(a.id)?.isPublic, true)
    XCTAssertEqual(shell.toast?.message, "Public: anyone with the link can read it")
  }

  func testAColdStartShowsTheNoteThatWasOpenLastElseTheNewest() throws {
    let first = try shell()
    let a = try XCTUnwrap(first.app.createNote()), b = try XCTUnwrap(first.app.createNote())
    first.showSomething()
    XCTAssertNotNil(first.openId, "the newest")
    first.open(NoteRoute(id: a.id))
    _ = b
    let second = ShellModel(app: first.app)
    second.showSomething()
    XCTAssertEqual(second.openId, a.id, "the note open last")
  }
}

/// The open note as the shell sees it: counts what it was asked to do.
@MainActor
private final class FakeNoteActions: NoteActions {
  let noteId: String
  var mode = EditorMode.live
  private(set) var dismissed = 0

  init(noteId: String) { self.noteId = noteId }

  func toggleMode() {}
  func exportPdf() {}
  func beginRename() {}
  func findInNote() {}
  func attach() {}
  func undo() {}
  func redo() {}
  func dismissKeyboard() { dismissed += 1 }
  func jump(to offset: Int) {}
}
