import Combine
import XCTest
@testable import ravenh

/// "Changing the title of the note is really glitchy": the header rename
/// keeps a local draft while the field is up and writes once when it ends.
/// Typing never writes the store or re-renders the notebook screen, a sync
/// pass never touches the draft, and leaving with the field open keeps it.
@MainActor
final class TitleEditorTests: XCTestCase {
  // MARK: - TitleEditor (pure)

  func testCommitReturnsTheTrimmedDraftOnceAndOnlyWhenChanged() {
    let editor = TitleEditor()
    XCTAssertNil(editor.commit(), "not editing: nothing to write")

    editor.begin(current: "lecture")
    XCTAssertTrue(editor.isEditing)
    XCTAssertEqual(editor.draft, "lecture", "the field opens on the stored title")
    editor.draft = "  lecture 2  "
    XCTAssertEqual(editor.commit(), "lecture 2")
    XCTAssertFalse(editor.isEditing)
    XCTAssertNil(editor.commit(), "return then the focus loss that follows it write once")

    editor.begin(current: "lecture 2")
    editor.draft = "lecture 2 "
    XCTAssertNil(editor.commit(), "unchanged (bar whitespace): no write")
  }

  func testAnEmptyDraftKeepsTheCurrentTitle() {
    let editor = TitleEditor()
    editor.begin(current: "lecture")
    editor.draft = "   "
    XCTAssertNil(editor.commit())
    XCTAssertFalse(editor.isEditing)

    editor.begin(current: nil)
    XCTAssertEqual(editor.draft, "", "never named: an empty field with the placeholder")
    XCTAssertNil(editor.commit())
  }

  func testBeginWhileEditingKeepsTheDraftAndCancelWritesNothing() {
    let editor = TitleEditor()
    editor.begin(current: "a")
    editor.draft = "ab"
    editor.begin(current: "a")
    XCTAssertEqual(editor.draft, "ab")
    editor.cancel()
    XCTAssertFalse(editor.isEditing)
    XCTAssertNil(editor.commit())
  }

  // MARK: - NotebookModel

  private func makeApp() throws -> AppModel {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("ravenh-title-\(UUID().uuidString)")
    addTeardownBlock { try? FileManager.default.removeItem(at: root) }
    return try AppModel(root: root, session: MockServer.session)
  }

  private func waitUntil(_ what: String, timeout: TimeInterval = 3, file: StaticString = #filePath, line: UInt = #line, _ condition: @MainActor () -> Bool) async {
    let deadline = Date().addingTimeInterval(timeout)
    while !condition(), Date() < deadline { try? await Task.sleep(nanoseconds: 20_000_000) }
    XCTAssertTrue(condition(), what, file: file, line: line)
  }

  func testTypingNeitherWritesNorRepublishesAndSyncNeverClobbersTheDraft() async throws {
    let app = try makeApp()
    let hnote = try app.repo.createHnote(title: "lecture", layout: .pages)
    app.reload()
    let model = NotebookModel(hnoteId: hnote.id, app: app)
    defer { model.leave() }

    var screenRenders = 0
    let counting = model.objectWillChange.sink { _ in screenRenders += 1 }
    defer { counting.cancel() }

    model.beginTitleEdit()
    XCTAssertEqual(model.titleEditor.draft, "lecture")
    for prefix in ["m", "me", "mee", "meet", "meeti", "meetim", "meeti", "meet", "meeti", "meetin", "meeting"] {
      model.titleEditor.draft = prefix
    }
    XCTAssertEqual(screenRenders, 0, "a keystroke re-rendered the notebook screen (and its canvas host)")
    XCTAssertEqual(try app.repo.getHnote(hnote.id)?.title, "lecture", "typing wrote the store")
    XCTAssertEqual(app.hnotes.first?.title, "lecture", "typing refreshed the list / tab strip")

    // Another device renames it and a sync pass lands mid-edit: the header's
    // stored title follows, the open draft does not move.
    _ = try app.repo.updateHnote(hnote.id, title: .some("from the server"))
    app.reload()
    await waitUntil("the remote title reaches the header") { model.title == "from the server" }
    XCTAssertEqual(model.titleEditor.draft, "meeting")
    XCTAssertTrue(model.titleEditor.isEditing)

    model.commitTitle()
    XCTAssertFalse(model.titleEditor.isEditing)
    XCTAssertEqual(try app.repo.getHnote(hnote.id)?.title, "meeting")
    XCTAssertEqual(model.title, "meeting")
    XCTAssertEqual(app.hnotes.first?.displayTitle, "meeting", "the list and tab strip read the committed title")
  }

  func testAnEmptyCommitKeepsTheTitleAndLeavingCommitsAnOpenEdit() throws {
    let app = try makeApp()
    let hnote = try app.repo.createHnote(title: "lecture", layout: .pages)
    app.reload()
    let model = NotebookModel(hnoteId: hnote.id, app: app)

    model.beginTitleEdit()
    model.titleEditor.draft = ""
    model.commitTitle()
    XCTAssertEqual(try app.repo.getHnote(hnote.id)?.title, "lecture", "a cleared field keeps the name")

    // Back / another tab / the library with the field still open.
    model.beginTitleEdit()
    model.titleEditor.draft = "lecture notes"
    model.leave()
    XCTAssertEqual(try app.repo.getHnote(hnote.id)?.title, "lecture notes")
    XCTAssertEqual(app.hnotes.first?.displayTitle, "lecture notes")
  }
}
