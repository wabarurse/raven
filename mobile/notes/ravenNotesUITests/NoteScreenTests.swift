import AVFoundation
import XCTest

/// The note screen and the native Markdown editor, on the simulator, against
/// the loopback fake API: read, edit, format, rename, tick a box, follow a
/// link, and what reaches the server. The editor's accessibility value is the
/// note's Markdown exactly as stored, so every assertion is on the real text.
final class NoteScreenTests: XCTestCase {
  private var app: XCUIApplication!

  override func setUpWithError() throws {
    continueAfterFailure = false
    try FakeApi.reset()
    try FakeApi.seedDemo()
    app = TestApp.launch(server: try FakeApi.require())
    row("Reading list").waitToExist(15)
  }

  private func row(_ title: String) -> XCUIElement { app.buttons.matching(identifier: "note-row").matching(NSPredicate(format: "label == %@", title)).firstMatch }
  private var editor: XCUIElement { app.textViews["note-editor"] }
  private var titleField: XCUIElement { app.textFields["note-title"] }
  private var markdown: String { editor.value as? String ?? "" }

  private func open(_ title: String) {
    row(title).waitToExist().tap()
    editor.waitToExist()
  }

  private func waitForMarkdown(_ expected: String, file: StaticString = #filePath, line: UInt = #line) {
    let matches = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", expected), object: editor)
    if XCTWaiter().wait(for: [matches], timeout: 6) != .completed {
      XCTFail("the note's text is\n\(markdown.debugDescription)\nnot\n\(expected.debugDescription)", file: file, line: line)
    }
  }

  /// Waits until `element` stops moving (the formatting bar rides on the keyboard, which is
  /// still sliding in the first time it shows on a cold simulator; a tap then misses).
  private func waitUntilSettled(_ element: XCUIElement, timeout: TimeInterval = 5) {
    var last = element.frame
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
      Thread.sleep(forTimeInterval: 0.25)
      let now = element.frame
      if now == last && element.isHittable { return }
      last = now
    }
  }

  /// A note tapped in the list opens in reading view with its text; the
  /// header toggles to editing and back; typed text is saved locally, shown
  /// again on reopening, and pushed.
  func testReadEditAndTheEditReachesTheServer() throws {
    open("Groceries")
    XCTAssertEqual(titleField.value as? String, "Groceries")
    XCTAssertEqual(markdown, "- [ ] oat milk\n- [ ] coffee beans\n- [x] lemons\n")
    XCTAssertEqual(app.buttons["mode-button"].label, "edit note")
    XCTAssertFalse(app.otherElements["formatting-bar"].exists, "reading view has no keyboard and no formatting bar")
    Shots.save("note-reading")

    app.buttons["mode-button"].tap()
    XCTAssertEqual(app.buttons["mode-button"].label, "reading view")
    // A tap puts the caret where the finger was: the end of the second line.
    editor.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 330, dy: 84 + 25.6)).tap()
    app.buttons["done-button"].waitToExist()
    XCTAssertTrue(app.buttons["format-bold"].waitToExist().isHittable, "the formatting bar rides on the keyboard")
    editor.typeText(" and tea")
    let edited = "- [ ] oat milk\n- [ ] coffee beans and tea\n- [x] lemons\n"
    waitForMarkdown(edited)
    Shots.save("note-editing")
    app.buttons["done-button"].tap()
    app.buttons["mode-button"].waitToExist()

    app.buttons["back-button"].tap()
    XCTAssertEqual(row("Groceries").waitToExist().label, "Groceries")
    open("Groceries")
    XCTAssertEqual(markdown, edited, "the edit was saved locally")
    XCTAssertEqual(app.buttons["mode-button"].label, "reading view", "the note remembers it was being edited")

    let pushed = try FakeApi.waitForNote { $0["title"] as? String == "Groceries" && $0["content"] as? String == edited }
    XCTAssertEqual(pushed["id"] as? String, "11111111-1111-4111-8111-111111111103")
  }

  /// + new opens a note ready to type; heading, checklist, bold, Return in a
  /// list, undo and redo do what the web editor's commands do to the text.
  func testANewNoteTypesWithTheFormattingBar() throws {
    app.buttons["new-note-button"].tap()
    editor.waitToExist()
    app.buttons["format-heading"].waitToExist()
    XCTAssertEqual(titleField.value as? String, "new note (1)")

    editor.typeText("Plan")
    waitForMarkdown("Plan")
    waitUntilSettled(app.buttons["format-heading"])
    app.buttons["format-heading"].tap()
    waitForMarkdown("## Plan")
    editor.typeText("\n")
    app.buttons["format-checklist"].tap()
    waitForMarkdown("## Plan\n- [ ] ")
    editor.typeText("first")
    editor.typeText("\n")
    waitForMarkdown("## Plan\n- [ ] first\n- [ ] ")
    editor.typeText("second")
    editor.typeText("\n")
    // Return on the empty item ends the list.
    editor.typeText("\n")
    waitForMarkdown("## Plan\n- [ ] first\n- [ ] second\n")
    app.buttons["format-bold"].tap()
    waitForMarkdown("## Plan\n- [ ] first\n- [ ] second\n**text**")
    // The placeholder is selected: typing replaces it.
    editor.typeText("done")
    waitForMarkdown("## Plan\n- [ ] first\n- [ ] second\n**done**")

    app.buttons["format-undo"].tap()
    XCTAssertNotEqual(markdown, "## Plan\n- [ ] first\n- [ ] second\n**done**", "undo takes the last edit back")
    app.buttons["format-redo"].tap()
    waitForMarkdown("## Plan\n- [ ] first\n- [ ] second\n**done**")
    Shots.save("note-new")

    app.buttons["format-dismiss-keyboard"].tap()
    app.buttons["mode-button"].waitToExist()
    let pushed = try FakeApi.waitForNote { $0["title"] as? String == "new note (1)" }
    XCTAssertEqual(pushed["content"] as? String, "## Plan\n- [ ] first\n- [ ] second\n**done**")
  }

  /// Renaming a note in its title field rewrites the links that point at it.
  func testRenamingANoteRewritesLinksToIt() throws {
    open("Project Atlas")
    app.buttons["mode-button"].tap()
    titleField.tap()
    titleField.typeText(" 2\n")
    XCTAssertEqual(titleField.value as? String, "Project Atlas 2")
    app.buttons["back-button"].tap()
    XCTAssertTrue(row("Project Atlas 2").waitToExist().exists)

    open("Reading list")
    Shots.save("note-rich")
    XCTAssertTrue(markdown.contains("See [[Project Atlas 2]] and"), "the link followed the rename: \(markdown)")
    _ = try FakeApi.waitForNote { $0["title"] as? String == "Project Atlas 2" }
    _ = try FakeApi.waitForNote { ($0["content"] as? String ?? "").contains("[[Project Atlas 2]]") }
  }

  /// In reading view a task box ticks on a tap, a wiki link opens its note,
  /// and a link to a note that does not exist creates it.
  func testReadingViewTicksBoxesAndFollowsLinks() throws {
    try FakeApi.seed(notes: [[
      "id": "11111111-1111-4111-8111-111111111199", "title": "Links", "content": "- [ ] tick me\n\n[[Groceries]] is linked.\n\n[[Not written yet]] is not.\n",
      "isPinned": false, "isPublic": false, "isDeleted": false, "createdAt": "2026-11-20T09:00:00Z", "updatedAt": "2026-11-21T09:00:00Z",
    ]])
    app.buttons["sync-pill"].tap()
    open("Links")
    let origin = editor.coordinate(withNormalizedOffset: .zero)
    // The editor's column starts 20pt in; the body's first line is under the title.
    let firstLine: CGFloat = 71 + 13
    let lineHeight: CGFloat = 25.6

    origin.withOffset(CGVector(dx: 28, dy: firstLine)).tap()
    waitForMarkdown("- [x] tick me\n\n[[Groceries]] is linked.\n\n[[Not written yet]] is not.\n")
    XCTAssertFalse(app.buttons["done-button"].exists, "ticking a box in reading view raises no keyboard")
    Shots.save("note-links")

    origin.withOffset(CGVector(dx: 50, dy: firstLine + 2 * lineHeight)).tap()
    let opened = NSPredicate(format: "value == %@", "Groceries")
    XCTAssertEqual(XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: opened, object: titleField)], timeout: 6), .completed, "the wiki link opened its note")
    app.buttons["back-button"].tap()
    editor.waitToExist()
    XCTAssertEqual(titleField.value as? String, "Links", "back returns to the note the link was in")

    origin.withOffset(CGVector(dx: 50, dy: firstLine + 4 * lineHeight)).tap()
    let created = NSPredicate(format: "value == %@", "Not written yet")
    XCTAssertEqual(XCTWaiter().wait(for: [XCTNSPredicateExpectation(predicate: created, object: titleField)], timeout: 6), .completed, "a link to a missing note creates it")
    XCTAssertEqual(markdown, "")
  }

  /// A note is open for editing when another device changes it: the periodic
  /// sync (every 30 s) brings the new text into the open editor, and the
  /// caret stays where it was, so typing continues in the same place.
  func testASyncUpdateReachesAnOpenNoteAndTheCaretStays() throws {
    open("Groceries")
    app.buttons["mode-button"].tap()
    // The caret goes to the end of the second line, as in the edit test.
    editor.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 330, dy: 84 + 25.6)).tap()
    app.buttons["done-button"].waitToExist()

    let remote = "- [ ] oat milk\n- [ ] coffee beans\n- [x] lemons\n- [ ] bread\n"
    try FakeApi.seed(notes: [[
      "id": "11111111-1111-4111-8111-111111111103", "title": "Groceries", "content": remote,
      "isPinned": false, "isPublic": false, "isDeleted": false, "createdAt": "2026-11-19T09:00:00Z", "updatedAt": "2031-01-01T00:00:00Z",
    ]])
    let arrived = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", remote), object: editor)
    XCTAssertEqual(XCTWaiter().wait(for: [arrived], timeout: 45), .completed, "the other device's edit never reached the open note: \(markdown.debugDescription)")
    XCTAssertTrue(app.buttons["done-button"].exists, "the keyboard stayed up")

    editor.typeText(" and tea")
    waitForMarkdown("- [ ] oat milk\n- [ ] coffee beans and tea\n- [x] lemons\n- [ ] bread\n")
  }

  /// A picture embedded in a note (pushed from another device) is fetched and
  /// drawn in the text; a tap on it opens the attachment screen; back returns to the note.
  func testAnEmbeddedPictureShowsInTheNoteAndOpens() throws {
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    let png = UIGraphicsImageRenderer(size: CGSize(width: 300, height: 200), format: format).pngData { context in
      UIColor(red: 0.42, green: 0.3, blue: 0.72, alpha: 1).setFill()
      context.fill(CGRect(x: 0, y: 0, width: 300, height: 200))
      UIColor.white.setFill()
      context.cgContext.fillEllipse(in: CGRect(x: 110, y: 60, width: 80, height: 80))
    }
    let fileId = "22222222-2222-4222-8222-222222222201"
    let server = try FakeApi.require()
    try FakeApi.seed(notes: [[
      "id": "11111111-1111-4111-8111-111111111198", "title": "Trip", "content": "A picture:\n\n![harbour.png](\(server)/api/files/\(fileId)/content)\n\nand text after.\n",
      "isPinned": false, "isPublic": false, "isDeleted": false, "createdAt": "2026-11-20T09:00:00Z", "updatedAt": "2026-11-21T10:00:00Z",
    ]], files: [[
      "id": fileId, "name": "harbour.png", "mimeType": "image/png", "sizeBytes": png.count, "contentBase64": png.base64EncodedString(),
      "createdAt": "2026-11-20T09:00:00Z", "updatedAt": "2026-11-21T10:00:00Z",
    ]])
    app.buttons["sync-pill"].tap()
    open("Trip")
    // The picture is loaded off the main thread, then drawn in its line.
    Thread.sleep(forTimeInterval: 2)
    Shots.save("note-picture")

    // Third line of the body, 200pt tall: tap its middle.
    editor.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 120, dy: 71 + 2 * 25.6 + 100)).tap()
    XCTAssertEqual(app.staticTexts["file-name"].waitToExist().label, "harbour.png")
    XCTAssertTrue(app.descendants(matching: .any)["file-image"].waitForExistence(timeout: 6), "the attachment screen shows the image")
    Shots.save("file-image")
    app.buttons["back-button"].tap()
    editor.waitToExist()
    XCTAssertEqual(titleField.value as? String, "Trip", "back returns to the note")
  }

  /// The attachments section under the notes lists the files by name; a PDF
  /// opens in the attachment screen; renaming it there reaches the list and the server.
  func testTheAttachmentListOpensAPdfAndRenamesIt() throws {
    let pdf = UIGraphicsPDFRenderer(bounds: CGRect(x: 0, y: 0, width: 300, height: 400)).pdfData { context in
      context.beginPage()
      ("Quarterly report" as NSString).draw(at: CGPoint(x: 30, y: 40), withAttributes: [.font: UIFont.boldSystemFont(ofSize: 24)])
    }
    let stamp = "2026-11-21T10:00:00Z"
    try FakeApi.seed(files: [
      ["id": "22222222-2222-4222-8222-222222222202", "name": "report.pdf", "mimeType": "application/pdf", "sizeBytes": pdf.count, "contentBase64": pdf.base64EncodedString(), "createdAt": stamp, "updatedAt": stamp],
      ["id": "22222222-2222-4222-8222-222222222203", "name": "harbour.png", "mimeType": "image/png", "sizeBytes": 68, "createdAt": stamp, "updatedAt": stamp],
      ["id": "22222222-2222-4222-8222-222222222204", "name": "notes.txt", "mimeType": "text/plain", "sizeBytes": 3, "createdAt": stamp, "updatedAt": stamp],
    ])
    app.buttons["sync-pill"].tap()

    // Folded until asked for; only what the app can show is listed, by name.
    let toggle = app.buttons["attachments-toggle"]
    let listed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "2, collapsed"), object: toggle.waitToExist())
    XCTAssertEqual(XCTWaiter().wait(for: [listed], timeout: 10), .completed, "the section counts the two files: \(toggle.value ?? "")")
    let rows = app.buttons.matching(identifier: "attachment-row")
    XCTAssertEqual(rows.count, 0)
    app.swipeUp()
    toggle.tap()
    XCTAssertEqual(rows.element(boundBy: 0).waitToExist().label, "open attachment harbour.png")
    XCTAssertEqual(rows.element(boundBy: 1).label, "open attachment report.pdf")
    XCTAssertEqual(rows.count, 2)
    Shots.save("attachments-list")

    rows.element(boundBy: 1).tap()
    XCTAssertEqual(app.staticTexts["file-name"].waitToExist().label, "report.pdf")
    XCTAssertTrue(app.descendants(matching: .any)["file-pdf"].waitForExistence(timeout: 8), "the PDF reader is shown")
    Thread.sleep(forTimeInterval: 1)
    Shots.save("file-pdf")

    app.buttons["rename-file-button"].tap()
    let field = app.textFields["file-name-field"]
    XCTAssertEqual(field.waitToExist().value as? String, "report.pdf")
    field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: "report.pdf".count) + "q3.pdf\n")
    let renamed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", "q3.pdf"), object: app.staticTexts["file-name"])
    XCTAssertEqual(XCTWaiter().wait(for: [renamed], timeout: 6), .completed, "the header shows the new name")
    XCTAssertFalse(field.exists, "the name field closed")

    app.buttons["back-button"].tap()
    XCTAssertEqual(rows.element(boundBy: 1).waitToExist().label, "open attachment q3.pdf")
    let deadline = Date().addingTimeInterval(12)
    var names: [String] = []
    while Date() < deadline {
      names = try FakeApi.files().compactMap { $0["name"] as? String }
      if names.contains("q3.pdf") { break }
      Thread.sleep(forTimeInterval: 0.3)
    }
    XCTAssertTrue(names.contains("q3.pdf"), "the rename was pushed: the server holds \(names)")
  }

  /// A one-second 64x64 H.264 movie, made here: there is no camera roll to borrow one from.
  private func makeMovie() throws -> Data {
    let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mp4")
    let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
    let input = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 64, AVVideoHeightKey: 64])
    let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
      kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32ARGB, kCVPixelBufferWidthKey as String: 64, kCVPixelBufferHeightKey as String: 64,
    ])
    writer.add(input)
    XCTAssertTrue(writer.startWriting(), "\(String(describing: writer.error))")
    writer.startSession(atSourceTime: .zero)
    for frame in 0..<10 {
      var buffer: CVPixelBuffer?
      CVPixelBufferCreate(nil, 64, 64, kCVPixelFormatType_32ARGB, nil, &buffer)
      guard let buffer else { continue }
      CVPixelBufferLockBaseAddress(buffer, [])
      memset(CVPixelBufferGetBaseAddress(buffer), Int32(60 + frame * 15), CVPixelBufferGetDataSize(buffer))
      CVPixelBufferUnlockBaseAddress(buffer, [])
      let deadline = Date().addingTimeInterval(5)
      while !input.isReadyForMoreMediaData, Date() < deadline { Thread.sleep(forTimeInterval: 0.01) }
      XCTAssertTrue(adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: 10)))
    }
    input.markAsFinished()
    let done = DispatchSemaphore(value: 0)
    writer.finishWriting { done.signal() }
    done.wait()
    XCTAssertEqual(writer.status, .completed, "\(String(describing: writer.error))")
    // The movie itself must be sound, or the test below would prove nothing about the app.
    let asset = AVURLAsset(url: url)
    XCTAssertTrue(asset.isPlayable, "the generated movie is not playable")
    XCTAssertEqual(asset.tracks(withMediaType: .video).count, 1)
    return try Data(contentsOf: url)
  }

  /// A video opens on the attachment screen in the system player.
  func testAVideoOpensOnTheAttachmentScreen() throws {
    let movie = try makeMovie()
    XCTAssertGreaterThan(movie.count, 500)
    let stamp = "2026-11-21T10:00:00Z"
    try FakeApi.seed(files: [
      ["id": "22222222-2222-4222-8222-222222222205", "name": "clip.mp4", "mimeType": "video/mp4", "sizeBytes": movie.count, "contentBase64": movie.base64EncodedString(), "createdAt": stamp, "updatedAt": stamp],
    ])
    app.buttons["sync-pill"].tap()
    let toggle = app.buttons["attachments-toggle"]
    let listed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "1, collapsed"), object: toggle.waitToExist())
    XCTAssertEqual(XCTWaiter().wait(for: [listed], timeout: 10), .completed, "the section counts the video: \(toggle.value ?? "")")
    app.swipeUp()
    toggle.tap()
    let row = app.buttons.matching(identifier: "attachment-row").firstMatch
    XCTAssertEqual(row.waitToExist().label, "open attachment clip.mp4")
    row.tap()
    XCTAssertEqual(app.staticTexts["file-name"].waitToExist().label, "clip.mp4")
    XCTAssertTrue(app.descendants(matching: .any)["file-video"].waitForExistence(timeout: 8), "the player is shown")
    XCTAssertFalse(app.staticTexts["file-note"].exists, "no 'cannot be shown' note")
    Thread.sleep(forTimeInterval: 1.5)
    Shots.save("file-video")
  }

  /// The photo picker, driven as far as the simulator allows: attach from the
  /// formatting bar, pick the first photo of the simulator's library, and the
  /// note gets an embed whose bytes reach the server.
  func testAttachingAPhotoFromThePicker() throws {
    app.buttons["new-note-button"].tap()
    editor.waitToExist()
    app.buttons["format-attach-file"].waitToExist().tap()
    app.buttons["attach-photo"].waitToExist().tap()

    // The system picker (out of process): its photos are images in a scroll view.
    let photo = app.scrollViews.images.firstMatch
    guard photo.waitForExistence(timeout: 15) else {
      Shots.save("picker-missing")
      return XCTFail("the photo picker showed no photo to pick (see picker-missing.png)")
    }
    // The picker's cells and its confirm button carry no stable identifiers
    // (they changed between iOS versions): tap where iOS 26 on an iPhone puts
    // the first photo of the grid, then the checkmark at the top right.
    let window = app.windows.firstMatch
    window.coordinate(withNormalizedOffset: CGVector(dx: 0.17, dy: 0.43)).tap()
    Thread.sleep(forTimeInterval: 1)
    Shots.save("picker-picked")
    window.coordinate(withNormalizedOffset: CGVector(dx: 0.905, dy: 0.126)).tap()

    let embedded = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value CONTAINS %@", "/content)"), object: editor)
    let outcome = XCTWaiter().wait(for: [embedded], timeout: 20)
    if outcome != .completed { Shots.save("picker-after") }
    XCTAssertEqual(outcome, .completed, "the picked photo was not embedded: \(markdown.debugDescription)")
    XCTAssertTrue(markdown.contains("![photo."), markdown)
    Thread.sleep(forTimeInterval: 2)
    Shots.save("note-attached-photo")

    let deadline = Date().addingTimeInterval(15)
    var held: [[String: Any]] = [], uploaded: [[String: Any]] = []
    while Date() < deadline {
      held = try FakeApi.files()
      uploaded = held.filter { ($0["bytes"] as? Int ?? 0) > 0 }
      if !uploaded.isEmpty { break }
      Thread.sleep(forTimeInterval: 0.4)
    }
    XCTAssertEqual(uploaded.count, 1, "the photo's bytes were pushed: \(held)")
    XCTAssertTrue((uploaded.first?["mimeType"] as? String ?? "").hasPrefix("image/"))
  }

  /// "export pdf" hands the note to the system share sheet as "<title>.pdf".
  func testExportPdfOpensTheShareSheet() throws {
    open("Groceries")
    app.buttons["note-actions-button"].tap()
    app.buttons["action-export"].waitToExist().tap()
    let sheet = app.otherElements["ActivityListView"]
    XCTAssertTrue(sheet.waitForExistence(timeout: 10), "the share sheet opened")
    XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Groceries")).firstMatch.waitForExistence(timeout: 5), "it offers Groceries.pdf")
    Shots.save("export-pdf")
  }

  /// The search place: typing narrows the list to the notes that match, each
  /// with the line it matched on; a hit opens its note; clearing brings every note back.
  func testSearchFindsNotesByTheirText() throws {
    app.buttons["search-tab"].tap()
    XCTAssertEqual(app.staticTexts["pane-title"].label, "search")
    let field = app.textFields["search-field"]
    field.waitToExist().typeText("coffee")
    let hit = row("Groceries")
    XCTAssertTrue(hit.waitToExist().exists)
    XCTAssertTrue((hit.value as? String ?? "").contains("coffee beans"), "the row shows where it matched: \(hit.value ?? "")")
    XCTAssertFalse(row("Reading list").exists)
    Shots.save("search")

    hit.tap()
    editor.waitToExist()
    XCTAssertEqual(titleField.value as? String, "Groceries")
    app.buttons["back-button"].tap()

    field.waitToExist().tap()
    field.typeText("zzz")
    XCTAssertEqual(app.staticTexts["empty-list"].waitToExist().label, "no notes match that search.")
    app.buttons["search-clear"].tap()
    XCTAssertTrue(row("Reading list").waitToExist().exists)
    app.buttons["files"].tap()
    XCTAssertEqual(app.staticTexts["pane-title"].label, "notes")
  }

  /// "find in note" closes the sheet and opens the system's find bar over
  /// the note's text, in reading view too; the note's text is not changed by it.
  func testFindInNoteOpensTheFindBar() throws {
    open("Reading list")
    let before = markdown
    app.buttons["note-actions-button"].tap()
    app.buttons["find in note"].waitToExist().tap()
    let field = app.searchFields.firstMatch
    XCTAssertTrue(field.waitForExistence(timeout: 6), "the find bar has a search field")
    field.typeText("Atlas")
    Shots.save("note-find")
    XCTAssertFalse(app.buttons["action-bookmark"].exists, "the actions sheet closed")
    XCTAssertEqual(markdown, before)
  }

  /// The actions sheet: bookmark, make public, delete (confirmed) and back to the list.
  func testTheActionsSheetBookmarksPublishesAndDeletes() throws {
    open("Ideas")
    app.buttons["note-actions-button"].tap()
    XCTAssertTrue(app.buttons["find in note"].waitToExist().exists)
    XCTAssertFalse(app.buttons["action-open"].isEnabled, "a private note has no web page")
    Shots.save("note-actions")
    app.buttons["action-bookmark"].tap()
    app.buttons["note-actions-button"].tap()
    XCTAssertEqual(app.buttons["action-bookmark"].waitToExist().label, "remove bookmark")
    app.buttons["action-public"].tap()
    app.buttons["note-actions-button"].tap()
    XCTAssertEqual(app.buttons["action-public"].waitToExist().label, "make private")
    XCTAssertTrue(app.buttons["action-open"].isEnabled)

    app.buttons["action-delete"].tap()
    app.buttons["delete"].waitToExist().tap()
    XCTAssertTrue(row("Reading list").waitToExist().exists, "deleting returns to the list")
    XCTAssertFalse(row("Ideas").exists)
    XCTAssertEqual(app.buttons["trash-button"].label, "trash (2)", "the note is in the trash, next to the one trashed on another device")
    let pushed = try FakeApi.waitForNote { $0["title"] as? String == "Ideas" && $0["isDeleted"] as? Bool == true }
    XCTAssertEqual(pushed["isPinned"] as? Bool, true)
    XCTAssertEqual(pushed["isPublic"] as? Bool, true)
  }
}
