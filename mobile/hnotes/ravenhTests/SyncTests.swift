import XCTest
@testable import ravenh

/// The sync client against the in-process mock server (TestStack.swift):
/// same endpoints, ordering and semantics as the deleted Capacitor app's src/hnotes/sync.ts.
/// Nothing here opens a socket.
final class SyncTests: XCTestCase {
  var stack: TestStack!

  override func setUpWithError() throws {
    MockServer.reset()
    stack = try TestStack()
  }

  override func tearDown() {
    stack = nil
    MockServer.reset()
  }

  private func ok(_ data: Any) -> MockReply { .json(["data": data]) }

  func testPushUploadsDirtyBlobsThenOneFullManifestAndClearsOnlyWhatItSent() async throws {
    let repo = stack.repo
    let hnote = try repo.createHnote(title: "Doc")
    let page = try repo.createPage(hnote.id)
    try repo.savePageDrawing(page.id, drawingTmp: stack.tempFile("d", "ink"), previewTmp: stack.tempFile("p", "png"))
    let gone = try repo.createPage(hnote.id)
    try repo.deletePage(gone.id)
    MockServer.handler = { request in
      if request.url.hasSuffix("/api/hnotes") { return self.ok([]) }
      return self.ok(["serverTime": "2026-09-19T00:00:00Z"])
    }

    let v1 = try await stack.sync.countPendingChanges()
    XCTAssertGreaterThan(v1, 0)
    let result = try await stack.sync.push(api)
    XCTAssertEqual(result, .pushed(serverTime: "2026-09-19T00:00:00Z"))

    let seen = MockServer.recorded
    let uploads = seen.filter { $0.method == "PUT" }
    XCTAssertEqual(uploads.map { [$0.url, $0.text] }, [
      ["http://api.test/api/hnotes/\(hnote.id)/pages/\(page.id)/blobs/drawing", "ink"],
      ["http://api.test/api/hnotes/\(hnote.id)/pages/\(page.id)/blobs/preview", "png"],
    ])
    let posts = seen.filter { $0.method == "POST" }
    XCTAssertEqual(posts.map { $0.url }, ["http://api.test/api/hnotes/sync/push"])
    // Blobs before the manifest.
    XCTAssertLessThan(seen.firstIndex { $0.method == "PUT" }!, seen.firstIndex { $0.method == "POST" }!)
    let manifest = posts[0].json
    let hnotes = try XCTUnwrap(manifest["hnotes"] as? [[String: Any]])
    XCTAssertEqual(hnotes.count, 1)
    XCTAssertEqual(hnotes[0]["id"] as? String, hnote.id)
    XCTAssertEqual(hnotes[0]["title"] as? String, "Doc")
    XCTAssertEqual(hnotes[0]["hasPreview"] as? Bool, true)
    XCTAssertEqual(hnotes[0]["layout"] as? String, "pages")
    let pages = try XCTUnwrap(manifest["pages"] as? [[String: Any]])
    XCTAssertEqual(pages.count, 1)
    XCTAssertEqual(pages[0]["id"] as? String, page.id)
    XCTAssertEqual(pages[0]["position"] as? Int, 0)
    XCTAssertEqual(pages[0]["hasDrawing"] as? Bool, true)
    XCTAssertEqual(pages[0]["template"] as? String, "blank")
    let deletes = try XCTUnwrap(manifest["deletes"] as? [String: Any])
    let deletedPages = try XCTUnwrap(deletes["pages"] as? [[String: Any]])
    XCTAssertEqual(deletedPages.map { $0["id"] as? String }, [gone.id])
    XCTAssertEqual(deletedPages.map { $0["hnoteId"] as? String }, [hnote.id])
    XCTAssertNotNil(manifest["clientTime"])

    let v2 = try await stack.sync.countPendingChanges()
    XCTAssertEqual(v2, 0)
    let v3 = try await stack.sync.lastPushAt()
    XCTAssertEqual(v3, "2026-09-19T00:00:00Z")
    let again = try await stack.sync.push(api)
    XCTAssertEqual(again, .nothingDirty)
  }

  func testFailedPushKeepsEverythingDirty() async throws {
    let repo = stack.repo
    let hnote = try repo.createHnote(title: "Doc")
    _ = try repo.createPage(hnote.id)
    MockServer.handler = { request in
      request.url.hasSuffix("/api/hnotes") ? self.ok([]) : .json(["error": "boom"], status: 500)
    }
    do {
      _ = try await stack.sync.push(api)
      XCTFail("expected a throw")
    } catch let error as ApiError {
      XCTAssertEqual(error.status, 500)
      XCTAssertEqual(error.message, "boom")
    }
    let v4 = try await stack.sync.countPendingChanges()
    XCTAssertGreaterThan(v4, 0)
    let last = try await stack.sync.lastPushAt()
    XCTAssertNil(last)
  }

  func testHydrateImportsSnapshotOnceBlobsBeforeRowsSkippingLocalIds() async throws {
    let repo = stack.repo
    let local = try repo.createHnote(title: "Local wins")
    let snapshot: [String: Any] = [
      "serverTime": "now",
      "hnotes": [
        ["id": local.id, "title": "Server copy", "isPinned": false, "createdAt": "2020", "updatedAt": "2020", "pages": []],
        ["id": "h0", "title": "Old server", "isPinned": false, "createdAt": "2019", "updatedAt": "2019", "pages": []], // pre-layout server: no field
        [
          "id": "h1", "title": NSNull(), "isPinned": true, "layout": "infinite", "createdAt": "2021", "updatedAt": "2021",
          "pages": [[
            "id": "p1", "position": 0, "drawingUrl": "http://s.test/d", "previewUrl": "http://s.test/p", "backgroundUrl": NSNull(),
            "template": "lined", "createdAt": "2021", "updatedAt": "2021",
            "images": [["id": "i1", "x": 0, "y": 0, "width": 0.5, "height": 0.5, "rotation": 0, "url": "http://s.test/i", "createdAt": "2021", "updatedAt": "2021"]],
          ]],
        ],
      ],
    ]
    MockServer.handler = { request in
      if request.url.hasSuffix("/api/hnotes/sync/snapshot") { return self.ok(snapshot) }
      return .text("downloaded \(request.url)")
    }
    let hydrated = try await stack.sync.hydrate(api)
    XCTAssertTrue(hydrated)
    let v5 = try await stack.sync.isHydrated()
    XCTAssertTrue(v5)
    let downloads = MockServer.recorded.filter { $0.method == "GET" && !$0.url.hasSuffix("snapshot") }.map { $0.url }
    XCTAssertEqual(downloads, ["http://s.test/d", "http://s.test/p", "http://s.test/i"])
    XCTAssertEqual(try repo.getHnote(local.id)?.title, "Local wins")
    let h1 = try XCTUnwrap(repo.getHnote("h1"))
    XCTAssertEqual(h1.title, "new hnote (1)")
    XCTAssertTrue(h1.isPinned)
    XCTAssertEqual(h1.layout, HnoteLayout.infinite)
    XCTAssertEqual(try repo.getHnote("h0")?.layout, HnoteLayout.pages)
    XCTAssertTrue(h1.previewUrl?.contains("hnotes/h1/pages/p1/preview.png") == true)
    let page = try XCTUnwrap(repo.listPages("h1").first)
    XCTAssertEqual(page.template, "lined")
    XCTAssertEqual(page.images.map { $0.id }, ["i1"])
    XCTAssertEqual(stack.contents(ofUrl: page.drawingUrl), "downloaded http://s.test/d")
    XCTAssertEqual(stack.contents(ofUrl: page.images[0].url), "downloaded http://s.test/i")
    let flags = try stack.db.get("SELECT dirty, drawing_dirty FROM hnote_pages WHERE id = 'p1'")
    XCTAssertEqual(flags?.int("dirty"), 0)
    XCTAssertEqual(flags?.int("drawing_dirty"), 0)
    let v6 = try await stack.sync.countPendingChanges()
    XCTAssertEqual(v6, 1) // only the local notebook

    MockServer.handler = { _ in XCTFail("must not refetch"); return .text("", status: 500) }
    let second = try await stack.sync.hydrate(api)
    XCTAssertTrue(second)
  }

  /// Delete a notebook while the push cannot reach the server (hydration never
  /// completed either): the next hydrate pass must not bring it back from the
  /// snapshot, and its tombstone still goes up with the next successful push.
  func testHydrateNeverResurrectsALocallyDeletedNotebook() async throws {
    let snapshot: [String: Any] = [
      "serverTime": "now",
      "hnotes": [
        ["id": "keep", "title": "Keep", "isPinned": false, "createdAt": "2020", "updatedAt": "2020", "pages": []],
        ["id": "gone", "title": "Gone", "isPinned": false, "createdAt": "2020", "updatedAt": "2020", "pages": []],
        ["id": "bad", "title": "Bad", "isPinned": false, "createdAt": "2020", "updatedAt": "2020",
         "pages": [["id": "bp", "position": 0, "drawingUrl": "http://s.test/missing", "createdAt": "2020", "updatedAt": "2020"]]],
      ],
    ]
    var missing = true
    var pushes: [[String: Any]] = []
    MockServer.handler = { request in
      if request.url.hasSuffix("/api/hnotes/sync/snapshot") { return self.ok(snapshot) }
      if request.url.hasSuffix("/missing") && missing { return .text("gone", status: 404) }
      if request.url.hasSuffix("/api/hnotes/sync/push") {
        pushes.append(request.json)
        return self.ok(["serverTime": "pushed"])
      }
      if request.url.hasSuffix("/api/hnotes") { return self.ok([]) }
      return .text("bytes")
    }
    // First pass: "bad" fails, so the store is not marked hydrated.
    let first = try await stack.sync.hydrate(api)
    XCTAssertFalse(first)
    XCTAssertNotNil(try stack.repo.getHnote("gone"))

    // The user deletes "gone" on the device; the push is attempted later.
    try stack.repo.deleteHnote("gone")
    XCTAssertNil(try stack.repo.getHnote("gone"))

    // Second pass (next foreground): hydrate again, then push.
    missing = false
    let second = try await stack.sync.hydrate(api)
    XCTAssertTrue(second)
    XCTAssertNil(try stack.repo.getHnote("gone"), "a tombstoned notebook must not be re-hydrated from the server")
    XCTAssertEqual(Set(try stack.repo.listHnotes().map(\.id)), ["keep", "bad"])
    _ = try await stack.sync.push(api)
    let deletes = (pushes.last?["deletes"] as? [String: Any])?["hnotes"] as? [String]
    XCTAssertEqual(deletes, ["gone"], "the deletion is pushed to the server")
    XCTAssertEqual(try stack.db.get("SELECT COUNT(*) AS n FROM tombstones")?.int("n"), 0)
  }

  func testHydrateRollsBackAFailedHnoteAndRetriesNextTime() async throws {
    let snapshot: [String: Any] = [
      "serverTime": "now",
      "hnotes": [
        ["id": "good", "title": "Good", "isPinned": false, "createdAt": "2020", "updatedAt": "2020", "pages": []],
        ["id": "bad", "title": "Bad", "isPinned": false, "createdAt": "2020", "updatedAt": "2020",
         "pages": [["id": "bp", "position": 0, "drawingUrl": "http://s.test/missing", "createdAt": "2020", "updatedAt": "2020"]]],
      ],
    ]
    var missing = true
    MockServer.handler = { request in
      if request.url.hasSuffix("/api/hnotes/sync/snapshot") { return self.ok(snapshot) }
      if request.url.hasSuffix("/missing") && missing { return .text("gone", status: 404) }
      return .text("bytes")
    }
    let v7 = try await stack.sync.hydrate(api)
    XCTAssertFalse(v7)
    let v8 = try await stack.sync.isHydrated()
    XCTAssertFalse(v8)
    XCTAssertNotNil(try stack.repo.getHnote("good"))
    XCTAssertNil(try stack.repo.getHnote("bad"))
    XCTAssertFalse(stack.exists("hnotes/bad"))

    missing = false
    let v9 = try await stack.sync.hydrate(api)
    XCTAssertTrue(v9)
    let v10 = try await stack.sync.isHydrated()
    XCTAssertTrue(v10)
    XCTAssertEqual(try stack.repo.listPages("bad").count, 1)
    XCTAssertEqual(try stack.repo.listHnotes().count, 2)
  }

  func testBookmarksPullExplicitOfflineEditsWinAndMidFlightEditsStayPending() async throws {
    let repo = stack.repo
    let hnote = try repo.createHnote(title: "Shared metadata")
    var posted: [Bool] = []
    var remote = true
    var editDuringPatch = false
    MockServer.handler = { request in
      if request.method == "PATCH" {
        let value = request.json["is_pinned"] as? Bool ?? false
        posted.append(value)
        remote = value
        if editDuringPatch {
          editDuringPatch = false
          _ = try? repo.updateHnote(hnote.id, isPinned: true)
        }
        return self.ok([String: Any]())
      }
      if request.url.hasSuffix("/api/hnotes") { return self.ok([["id": hnote.id, "isPinned": remote]]) }
      return self.ok(["serverTime": "now"])
    }
    _ = try await stack.sync.push(api)
    XCTAssertEqual(try repo.getHnote(hnote.id)?.isPinned, true) // pulled from the server
    try repo.updateHnote(hnote.id, isPinned: false)
    editDuringPatch = true
    _ = try await stack.sync.push(api)
    XCTAssertEqual(posted, [false])
    XCTAssertEqual(try repo.getHnote(hnote.id)?.isPinned, true) // the mid-flight edit survived the pull
    let v11 = try await stack.sync.countPendingChanges()
    XCTAssertGreaterThan(v11, 0)
    _ = try await stack.sync.push(api)
    XCTAssertEqual(posted, [false, true])
    let v12 = try await stack.sync.countPendingChanges()
    XCTAssertEqual(v12, 0)
  }

  func testOnAppStateHydratesOnceThenPushes() async throws {
    MockServer.handler = { request in
      if request.url.hasSuffix("/sync/snapshot") { return self.ok(["serverTime": "t", "hnotes": []]) }
      if request.url.hasSuffix("/api/hnotes") { return self.ok([]) }
      return self.ok(["serverTime": "t"])
    }
    let v13 = try await stack.sync.onAppState(active: true, baseUrl: api)
    XCTAssertTrue(v13) // first hydration pulled
    let v14 = try await stack.sync.onAppState(active: true, baseUrl: api)
    XCTAssertFalse(v14)
    _ = try stack.repo.createHnote(title: "x")
    let v15 = try await stack.sync.onAppState(active: false, baseUrl: api)
    XCTAssertFalse(v15)
    let v16 = try await stack.sync.countPendingChanges()
    XCTAssertEqual(v16, 0)
    XCTAssertEqual(MockServer.recorded.filter { $0.url.hasSuffix("/sync/snapshot") }.count, 1)
  }

  func testStoredApiTokenIsSentToOurApiOnlyAndA401ReadsAsRejected() async throws {
    // Without a token nothing is sent — an open server keeps working.
    MockServer.handler = { request in
      if request.url.hasSuffix("/sync/snapshot") { return self.ok(["serverTime": "t", "hnotes": []]) }
      if request.url.hasSuffix("/api/hnotes") { return self.ok([]) }
      return self.ok(["serverTime": "t"])
    }
    _ = try stack.repo.createHnote(title: "open")
    _ = try await stack.sync.onAppState(active: true, baseUrl: api)
    XCTAssertFalse(MockServer.recorded.isEmpty)
    XCTAssertTrue(MockServer.recorded.allSatisfy { $0.authorization == nil })

    // With a token: every JSON call and blob upload to our API carries it; a
    // snapshot blob on another host (presigned object store) does not.
    MockServer.reset()
    let secured = try TestStack(token: "s3cret")
    MockServer.handler = { request in
      if request.url.hasSuffix("/sync/snapshot") {
        return self.ok(["serverTime": "t", "hnotes": [[
          "id": "srv1", "title": "from server", "isPinned": false, "layout": "pages", "createdAt": "t", "updatedAt": "t",
          "pages": [["id": "p1", "position": 0, "template": "blank", "drawingUrl": "http://api.test/api/hnotes/srv1/pages/p1/blobs/drawing",
                     "previewUrl": "http://minio.test/bucket/srv1/p1/preview.png?X-Amz-Signature=1", "images": [],
                     "createdAt": "t", "updatedAt": "t"]],
        ]]])
      }
      if request.url.hasSuffix("/api/hnotes") { return self.ok([]) }
      if request.url.contains("minio.test") || request.url.hasSuffix("/blobs/drawing") && request.method == "GET" { return .text("bytes") }
      return self.ok(["serverTime": "t"])
    }
    let page = try secured.repo.createPage(try secured.repo.createHnote(title: "mine").id)
    try secured.repo.savePageDrawing(page.id, drawingTmp: secured.tempFile("d", "ink"), previewTmp: secured.tempFile("p", "png"))
    _ = try await secured.sync.onAppState(active: true, baseUrl: api)
    let seen = MockServer.recorded
    let ours = seen.filter { $0.url.hasPrefix("http://api.test/") }
    let foreign = seen.filter { !$0.url.hasPrefix("http://api.test/") }
    XCTAssertTrue(ours.contains { $0.url.hasSuffix("/sync/snapshot") })
    XCTAssertTrue(ours.contains { $0.method == "PUT" })
    XCTAssertTrue(ours.contains { $0.method == "GET" && $0.url.hasSuffix("/blobs/drawing") })
    XCTAssertTrue(ours.contains { $0.method == "POST" })
    XCTAssertEqual(ours.map { $0.authorization }, ours.map { _ in "Bearer s3cret" })
    XCTAssertEqual(foreign.map { $0.url }, ["http://minio.test/bucket/srv1/p1/preview.png?X-Amz-Signature=1"])
    XCTAssertTrue(foreign.allSatisfy { $0.authorization == nil })

    // The server's 401 (RAVEN_API_TOKEN set, ours wrong) is the typed "api token rejected" error.
    MockServer.reset()
    let wrong = try TestStack(token: "nope")
    MockServer.handler = { _ in .json(["code": "UNAUTHORIZED", "message": "missing or invalid api token"], status: 401) }
    _ = try wrong.repo.createHnote(title: "x")
    do {
      _ = try await wrong.sync.push(api)
      XCTFail("expected a throw")
    } catch {
      XCTAssertEqual((error as? ApiError)?.status, 401)
      XCTAssertTrue(ApiAuth.isTokenRejected(error))
      XCTAssertEqual(error.localizedDescription, ApiAuth.rejectedMessage)
    }
    XCTAssertTrue(ApiAuth.isTokenRejected(BlobError(message: "blob download failed (401): http://api.test/x")))
    XCTAssertFalse(ApiAuth.isTokenRejected(BlobError(message: "blob download failed (500): http://api.test/x")))
    XCTAssertEqual(ApiAuth.headers(token: "t", for: URL(string: "http://api.test.evil/api/x")!, base: api), [:])
    XCTAssertEqual(ApiAuth.headers(token: "t", for: URL(string: "http://api.test/api/x")!, base: URL(string: "http://api.test/")!), ["Authorization": "Bearer t"])
    XCTAssertEqual(ApiAuth.headers(token: nil), [:])
  }

  func testNetworkErrorsNameTheUrl() async throws {
    _ = try stack.repo.createHnote(title: "x")
    let dead = URL(string: "http://127.0.0.1:1")!
    let deadStack = try TestStack()
    _ = try deadStack.repo.createHnote(title: "x")
    // A real (unmocked) session against a closed loopback port: fails fast, names the URL.
    let sync = HnoteSyncClient(db: deadStack.db, blobs: deadStack.blobs, session: URLSession(configuration: .ephemeral))
    do {
      _ = try await sync.push(dead)
      XCTFail("expected a throw")
    } catch let error as ApiError {
      XCTAssertEqual(error.status, 0)
      XCTAssertTrue(error.message.contains("127.0.0.1:1"), error.message)
    }
  }
}

/// Port of the deleted Capacitor app's src/hnotes/saveQueue.test.ts.
@MainActor
final class PageSaveQueueTests: XCTestCase {
  final class Gate {
    private var continuation: CheckedContinuation<Void, Never>?
    private var opened = false
    func wait() async {
      if opened { return }
      await withCheckedContinuation { continuation = $0 }
    }
    func open() {
      opened = true
      continuation?.resume()
      continuation = nil
    }
  }

  func testFlushWaitsForActiveSaveAndSerialisesNewEditBehindIt() async throws {
    let first = Gate()
    var calls: [String] = []
    let queue = PageSaveQueue(delay: 0.05) { id in
      calls.append(id)
      if calls.count == 1 { await first.wait() }
    }
    queue.schedule("page")
    try await Task.sleep(nanoseconds: 150_000_000)
    XCTAssertEqual(calls, ["page"])
    queue.schedule("page")
    let flushed = Task { try await queue.flush() }
    try await Task.sleep(nanoseconds: 50_000_000)
    XCTAssertEqual(calls.count, 1)
    first.open()
    try await flushed.value
    XCTAssertEqual(calls, ["page", "page"])
    XCTAssertFalse(queue.isPending)
  }

  func testFailedExportStaysPendingAndFlushWaitsForOtherPages() async throws {
    struct DiskFull: Error, LocalizedError { var errorDescription: String? { "disk full" } }
    var calls: [String] = []
    var failing = true
    let queue = PageSaveQueue(delay: 10) { id in
      calls.append(id)
      if id == "a" && failing { throw DiskFull() }
    }
    queue.schedule("a"); queue.schedule("b")
    do {
      try await queue.flush()
      XCTFail("expected a throw")
    } catch {
      XCTAssertEqual(error.localizedDescription, "disk full")
    }
    XCTAssertTrue(queue.isPending)
    failing = false
    try await queue.flush()
    XCTAssertEqual(calls.sorted(), ["a", "a", "b"])
    XCTAssertEqual(calls.last, "a")
    XCTAssertFalse(queue.isPending)
  }

  func testRemovedPagesCannotStartADelayedExport() async throws {
    var calls: [String] = []
    let queue = PageSaveQueue(delay: 0.02) { id in calls.append(id) }
    queue.schedule("deleted")
    queue.forget("deleted")
    try await Task.sleep(nanoseconds: 100_000_000)
    try await queue.flush()
    XCTAssertEqual(calls, [])
  }
}
