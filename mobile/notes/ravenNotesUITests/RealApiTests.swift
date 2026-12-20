import XCTest

/// The app against the REAL Go API (backend/cmd/api), not the fake one:
/// `npm run test:ravennotes:sync` (mobile/notes/scripts/sync-roundtrip.mjs)
/// starts Postgres and MinIO from docker-compose.dev.yml under a project of
/// its own, the API on a loopback port with a bearer token, runs this class
/// and removes the stack. Skipped everywhere else; never a server that is
/// not on loopback. "Another device" here is plain HTTP on the same API.
final class RealApiTests: XCTestCase {
  private var server = ""
  private var token = ""

  override func setUpWithError() throws {
    continueAfterFailure = false
    let env = ProcessInfo.processInfo.environment
    guard let url = env["RAVEN_REAL_API"], url.hasPrefix("http://127.0.0.1:"), let token = env["RAVEN_REAL_API_TOKEN"], !token.isEmpty else {
      throw XCTSkip("no real API on loopback: run `npm run test:ravennotes:sync`")
    }
    server = url
    self.token = token
  }

  private func call(_ method: String, _ path: String, body: Data? = nil, contentType: String = "application/json", auth: Bool = true) throws -> (status: Int, data: Data) {
    var request = URLRequest(url: try XCTUnwrap(URL(string: server + path)))
    request.httpMethod = method
    request.httpBody = body
    if body != nil { request.setValue(contentType, forHTTPHeaderField: "Content-Type") }
    if auth { request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization") }
    var result: Result<(Int, Data), Error> = .failure(URLError(.unknown))
    let done = DispatchSemaphore(value: 0)
    URLSession.shared.dataTask(with: request) { data, response, error in
      if let error { result = .failure(error) } else { result = .success(((response as? HTTPURLResponse)?.statusCode ?? 0, data ?? Data())) }
      done.signal()
    }.resume()
    done.wait()
    let (status, data) = try result.get()
    return (status, data)
  }

  /// Everything the server holds, as a fresh device would pull it.
  private func pulled() throws -> (notes: [[String: Any]], files: [[String: Any]]) {
    let (status, data) = try call("GET", "/api/sync/pull?cursor=0")
    XCTAssertEqual(status, 200)
    let body = (try JSONSerialization.jsonObject(with: data) as? [String: Any])?["data"] as? [String: Any] ?? [:]
    return (body["notes"] as? [[String: Any]] ?? [], body["files"] as? [[String: Any]] ?? [])
  }

  private func waitForServerNote(_ timeout: TimeInterval = 15, where match: ([String: Any]) -> Bool) throws -> [String: Any] {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
      if let found = try pulled().notes.first(where: match) { return found }
      Thread.sleep(forTimeInterval: 0.4)
    }
    XCTFail("the real API never received the expected note. it holds: \(try pulled().notes.map { "\($0["title"] ?? ""): \($0["content"] ?? "")" })")
    return [:]
  }

  private func push(_ body: [String: Any]) throws {
    var payload = body
    payload["clientTime"] = ISO8601DateFormatter().string(from: Date())
    let (status, data) = try call("POST", "/api/sync/push", body: try JSONSerialization.data(withJSONObject: payload))
    XCTAssertEqual(status, 200, "push from the other device: \(String(data: data, encoding: .utf8) ?? "")")
  }

  private func waitFor(_ element: XCUIElement, _ format: String, _ argument: String, timeout: TimeInterval = 15, _ message: String) {
    let matches = XCTNSPredicateExpectation(predicate: NSPredicate(format: format, argument), object: element)
    if XCTWaiter().wait(for: [matches], timeout: timeout) != .completed { XCTFail("\(message) (it is \(element.value ?? "nil"))") }
  }

  /// Without the token the real server refuses and the app says so; with it,
  /// a note written on the phone reaches the server, a note and a picture
  /// pushed by another device reach the phone, and an edit made elsewhere
  /// replaces the phone's copy.
  func testNotesAndAPictureRoundTripThroughTheRealApi() throws {
    XCTAssertEqual(try call("GET", "/api/sync/pull?cursor=0", auth: false).status, 401, "the real API requires the token")
    XCTAssertEqual(try pulled().notes.count, 0, "the stack is this run's own, empty")

    let app = TestApp.launch(server: server)
    app.openLibrary()
    let pill = app.buttons["library-sync-pill"]
    waitFor(pill.waitToExist(15), "value BEGINSWITH %@", "api token rejected", "no token yet: the sync says the token was rejected")

    // The token goes in the way a user enters it.
    app.buttons["settings-button"].tap()
    XCTAssertEqual(app.staticTexts["server-url"].waitToExist().label, server)
    let field = app.secureTextFields["api-token-field"]
    field.tap()
    field.typeText(token)
    app.buttons["save-token-button"].tap()
    app.buttons["done-button"].tap()
    app.otherElements["sheet"].waitToVanish()
    waitFor(pill, "value BEGINSWITH %@", "synced", "with the token the sync goes through")

    // Phone → server.
    app.buttons["library-new-button"].tap()
    let editor = app.textViews["note-editor"]
    editor.waitToExist()
    editor.typeText("written on the phone")
    app.buttons["format-dismiss-keyboard"].waitToExist().tap()
    let mine = try waitForServerNote { $0["content"] as? String == "written on the phone" }
    XCTAssertEqual(mine["title"] as? String, "new note (1)")
    let mineId = try XCTUnwrap(mine["id"] as? String)
    app.openLibrary()

    // Server → phone: another device pushes a picture, a note that embeds it, and an edit to the phone's note.
    let format = UIGraphicsImageRendererFormat()
    format.scale = 1
    let png = UIGraphicsImageRenderer(size: CGSize(width: 240, height: 160), format: format).pngData { context in
      UIColor(red: 0.2, green: 0.55, blue: 0.5, alpha: 1).setFill()
      context.fill(CGRect(x: 0, y: 0, width: 240, height: 160))
    }
    let fileId = UUID().uuidString.lowercased(), noteId = UUID().uuidString.lowercased()
    let stamp = ISO8601DateFormatter().string(from: Date().addingTimeInterval(5))
    try push(["notes": [], "files": [[
      "id": fileId, "name": "harbour.png", "ext": "png", "mimeType": "image/png", "sizeBytes": png.count, "hasThumbnail": false,
      "isPinned": false, "isDeleted": false, "createdAt": stamp, "updatedAt": stamp,
    ]]])
    // The blob route names the extension and type in the query, like the engine's upload does (sync/push.ts).
    let upload = try call("PUT", "/api/sync/files/\(fileId)/blob?ext=png&mime=image%2Fpng", body: png, contentType: "image/png")
    XCTAssertTrue((200..<300).contains(upload.status), "the other device uploads the bytes: \(upload.status) \(String(data: upload.data, encoding: .utf8) ?? "")")
    try push(["files": [], "notes": [
      ["id": noteId, "title": "From another device", "content": "A picture:\n\n![harbour.png](\(server)/api/files/\(fileId)/content)\n",
       "isPinned": false, "isPublic": false, "isDeleted": false, "createdAt": stamp, "updatedAt": stamp],
      ["id": mineId, "title": "new note (1)", "content": "written on the phone\nand edited elsewhere",
       "isPinned": false, "isPublic": false, "isDeleted": false, "createdAt": mine["createdAt"] ?? stamp, "updatedAt": stamp],
    ]])

    pill.tap()
    let other = app.buttons.matching(identifier: "note-row").matching(NSPredicate(format: "label == %@", "From another device")).firstMatch
    other.waitToExist(15).tap()
    editor.waitToExist()
    XCTAssertEqual(editor.value as? String, "A picture:\n\n![harbour.png](\(server)/api/files/\(fileId)/content)\n")
    // The picture comes from the real API (MinIO behind it), with the token; a tap on it opens the attachment.
    Thread.sleep(forTimeInterval: 2.5)
    Shots.save("real-api-picture")
    editor.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 100, dy: 95 + 2 * 25.6 + 80)).tap()
    XCTAssertEqual(app.staticTexts["file-name"].waitToExist().label, "harbour.png")
    XCTAssertTrue(app.descendants(matching: .any)["file-image"].waitForExistence(timeout: 8), "the picture was fetched from the real API and is shown")
    app.buttons["file-back-button"].tap()
    editor.waitToExist()
    app.openLibrary()
    app.buttons.matching(identifier: "note-row").matching(NSPredicate(format: "label == %@", "new note (1)")).firstMatch.waitToExist().tap()
    waitFor(editor.waitToExist(), "value == %@", "written on the phone\nand edited elsewhere", "the edit made on the other device replaced the phone's copy")

    let files = try pulled().files
    XCTAssertEqual(files.count, 1)
    XCTAssertEqual(files.first?["name"] as? String, "harbour.png")
  }
}
