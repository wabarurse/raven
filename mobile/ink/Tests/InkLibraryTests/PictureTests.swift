import XCTest
import InkCore
@testable import InkLibrary

/// The page pictures' workflow against the fake server (the same rules as backend/internal/inknotes): a device pushes, the pictures follow, and the
/// rest of the behaviour the owner asked for: the sync first, the hash of the file that was drawn, retries, nothing while he writes, the slow fill-up, an
/// older server, the ask's hook.
final class PictureTests: XCTestCase {
  func rig(_ server: FakeInkServer = FakeInkServer(), state: MemoryPictureState = MemoryPictureState(), on device: Device? = nil) throws -> PictureRig {
    let device = try device ?? Device(server: server)
    let rig = PictureRig(device: device, server: server, state: state)
    addTeardownBlock { rig.service.stop() }
    return rig
  }

  func pictureBody(_ png: Data) -> String { String(decoding: png, as: UTF8.self) }

  // MARK: After the push

  func testAPushedNotebookGetsItsPicturesAfterThePushNamedByTheFilesTheyWereDrawnFrom() async throws {
    let r = try rig()
    let notebook = try makeInkNotebook(on: r.device, pages: 2)
    let report = try await r.syncThenPictures()
    XCTAssertEqual(report.pushed, 1)
    XCTAssertEqual(report.pushedNotebooks, [notebook.id])

    let listed = r.server.listedPages(notebook.id)
    XCTAssertEqual(listed.count, 2)
    XCTAssertEqual(r.server.heldPictures(notebook.id), Set(listed.map { "\($0.key)/\($0.value)" }), "one picture per page, under the hash the row lists")
    for (key, png) in r.server.previews[notebook.id.uuidString.lowercased()] ?? [:] {
      XCTAssertEqual(pictureBody(png), "PNG:" + key.split(separator: "/")[1], "the picture was drawn from the file its name says")
    }
    let paths = r.server.requests.map { $0.url!.path }
    let push = try XCTUnwrap(paths.firstIndex { $0.hasSuffix("sync/push") })
    let firstPicture = try XCTUnwrap(paths.firstIndex { $0.contains("/blobs/preview/") })
    XCTAssertLessThan(push, firstPicture, "pictures go after the push that names their hashes")

    // Nothing more to send: a second push-less run asks the server and sends nothing.
    let before = r.server.pictureUploads.count
    var again = SyncReport(); again.pushedNotebooks = [notebook.id]
    r.service.syncDidFinish(again)
    await r.service.idle()
    XCTAssertEqual(r.server.pictureUploads.count, before)
  }

  func testAFailedUploadNeverFailsTheSyncAndIsRetriedLaterWithAGrowingWait() async throws {
    let r = try rig()
    let notebook = try makeInkNotebook(on: r.device, pages: 2)
    r.server.failPictureUploads = 2
    let started = r.clock.time
    let report = try await r.syncThenPictures()   // does not throw
    XCTAssertEqual(report.pushed, 1)
    XCTAssertFalse(r.device.library.record(notebook.id)!.sync.dirty, "the push stands")
    XCTAssertEqual(r.server.heldPictures(notebook.id).count, 2, "both pictures arrived after the retries")
    XCTAssertGreaterThanOrEqual(r.clock.time.timeIntervalSince(started), 30 + 120, "the first retry waited 30 s, the second 2 min")
    XCTAssertEqual(r.server.pictureUploads.count, 4, "two attempts that dropped, two that went through")
  }

  func testAPictureIsNeverSentUnderAHashItWasNotDrawnFrom() async throws {
    let r = try rig()
    let notebook = try makeInkNotebook(on: r.device, pages: 2)
    let package = r.device.library.packageURL(notebook.id)
    var saved = false
    // The owner's autosave lands while the first page is being drawn.
    r.renderer.whileDrawing = { file, id in
      guard !saved else { return }
      saved = true
      let index = (try? NotebookStorage.readAll(at: package).pages.firstIndex { $0.id.raw.uuidString.lowercased() == id }) ?? 0
      try? writeStroke(into: package, page: index, seed: 9)
    }
    let first = try await r.device.sync()
    r.service.syncDidFinish(first)
    await r.service.idle()
    let listed = r.server.listedPages(notebook.id)
    XCTAssertEqual(r.server.heldPictures(notebook.id).count, 1, "the drawing the save overtook was thrown away; the other page went")
    for key in r.server.heldPictures(notebook.id) { XCTAssertEqual(listed[String(key.split(separator: "/")[0])], String(key.split(separator: "/")[1])) }

    // The save goes up with the next push, and its picture with it.
    r.renderer.whileDrawing = nil
    r.device.library.update(notebook.id) { $0.sync.dirty = true; $0.editedAt = r.device.clock.time.addingTimeInterval(60) }
    r.device.clock.tick(120)
    let second = try await r.device.sync()
    r.service.syncDidFinish(second)
    await r.service.idle()
    let now = r.server.listedPages(notebook.id)
    XCTAssertEqual(r.server.heldPictures(notebook.id), Set(now.map { "\($0.key)/\($0.value)" }), "every page has the picture of its current file, the superseded one is gone")
  }

  func testAPushThatOvertakesTheQueuedWorkIsPictured_NotItsOlderVersion() async throws {
    let r = try rig()
    let notebook = try makeInkNotebook(on: r.device, pages: 1)
    r.conditions.allowed = []   // the owner is writing: nothing is drawn
    r.service.syncDidFinish(try await r.device.sync())
    let oldHash = try XCTUnwrap(r.server.listedPages(notebook.id).values.first)
    try await Task.sleep(nanoseconds: 30_000_000)
    XCTAssertEqual(r.renderer.rendered.count, 0, "nothing is drawn while he writes")

    try writeMore(on: r.device, notebook.id)
    r.device.clock.tick(60)
    let second = try await r.device.sync()
    r.service.syncDidFinish(second)
    r.conditions.allowed = Set(PicturePriority.allCases)
    await r.service.idle()
    let newHash = try XCTUnwrap(r.server.listedPages(notebook.id).values.first)
    XCTAssertNotEqual(oldHash, newHash)
    XCTAssertEqual(r.server.pictureUploads.map { String($0.split(separator: "/").last!) }, [newHash], "only the current version was drawn and sent")
  }

  func testAPageOrNotebookThatGoesWhileItIsDrawnIsSkippedQuietly() async throws {
    // A page file removed during its drawing.
    let a = try rig()
    let notebook = try makeInkNotebook(on: a.device, pages: 2)
    var removed = false
    a.renderer.whileDrawing = { file, _ in if !removed { removed = true; try? FileManager.default.removeItem(at: file) } }
    a.service.syncDidFinish(try await a.device.sync())
    await a.service.idle()
    XCTAssertEqual(a.server.heldPictures(notebook.id).count, 1)

    // The notebook deleted on this device during the drawing.
    let b = try rig()
    let second = try makeInkNotebook(on: b.device, pages: 1)
    b.renderer.whileDrawing = { _, _ in b.device.library.delete(second.id) }
    b.service.syncDidFinish(try await b.device.sync())
    await b.service.idle()
    XCTAssertEqual(b.server.heldPictures(second.id), [])

    // The server has no live notebook any more (its PUT answers 404): nothing to do and nothing retried.
    let c = try rig()
    let third = try makeInkNotebook(on: c.device, pages: 1)
    let report = try await c.device.sync()
    c.server.rows[third.id.uuidString.lowercased()]?.deleted = true
    c.service.syncDidFinish(report)
    await c.service.idle()
    XCTAssertEqual(c.server.pictureUploads.count, 1, "one attempt, answered 404, not tried again")
    XCTAssertEqual(c.server.heldPictures(third.id), [])
  }

  func testTheAppKilledMidWayResumesWithOnlyWhatIsMissing() async throws {
    let server = FakeInkServer()
    let first = try rig(server)
    let notebook = try makeInkNotebook(on: first.device, pages: 3)
    let report = try await first.device.sync()
    server.onPictureUpload = { _ in first.service.stop() }   // the process dies after the first picture
    first.service.syncDidFinish(report)
    await first.service.idle()
    XCTAssertEqual(server.heldPictures(notebook.id).count, 1)

    // A new launch: nothing remembered but the server's list.
    server.onPictureUpload = nil
    let second = try rig(server, on: first.device)
    second.service.syncDidFinish(SyncReport())   // the launch's first sync: the fill-up starts
    await second.service.idle()
    XCTAssertEqual(server.heldPictures(notebook.id).count, 3)
    XCTAssertEqual(server.pictureUploads.count, 3, "the first page's picture was not sent again")
  }

  // MARK: Older server

  func testAServerWithoutThePictureRoutesIsLeftAloneForADay() async throws {
    let r = try rig()
    r.server.previewRoutes = false
    let notebook = try makeInkNotebook(on: r.device, pages: 1)
    let report = try await r.device.sync()
    r.service.syncDidFinish(report)
    await r.service.idle()
    XCTAssertFalse(r.device.library.record(notebook.id)!.sync.dirty, "the sync is fine")
    XCTAssertEqual(try XCTUnwrap(r.state.unsupportedUntil).timeIntervalSince(r.clock.time), 24 * 3600, accuracy: 600, "a day from when it was found")
    let asked = r.server.requests.count
    r.service.syncDidFinish(report)
    await r.service.idle()
    XCTAssertEqual(r.server.requests.count, asked, "not asked again today")

    r.server.previewRoutes = true
    r.clock.advance(25 * 3600)
    r.service.syncDidFinish(report)
    await r.service.idle()
    XCTAssertEqual(r.server.heldPictures(notebook.id).count, 1, "tomorrow it tries again")
  }

  func testAnOldServersBlobRouteThatDoesNotKnowTheKindCountsAsNoRoute() async throws {
    let server = FakeInkServer()
    let device = try Device(server: server)
    let api = InkApi(settings: device.settings, transport: server)
    server.previewRoutes = false
    let key = PictureKey(notebook: UUID(), page: UUID().uuidString, hash: String(repeating: "a", count: 64))
    do { try await api.upload(Data("x".utf8), as: key); XCTFail("expected a failure") } catch { XCTAssertEqual(error as? ApiFailure, .serverLacksInkNotebooks) }
  }

  // MARK: The fill-up

  func testTheLibraryFillsUpNewestFirstOnlyWhenAllowedAndNotAgainForAWeek() async throws {
    let server = FakeInkServer()
    let device = try Device(server: server)
    var ids: [UUID] = []
    for n in 0..<4 { ids.append(try makeInkNotebook(on: device, title: "n\(n)", pages: 2).id) }
    // A page whose file this device does not have: no picture for it, and no trouble.
    let lost = try XCTUnwrap(PackageFiles.scan(device.library.packageURL(ids[0])).first { if case .page = $0.kind { return true } else { return false } })
    _ = try await device.sync()   // (the pictures are not told: these are the library's old notebooks)
    try FileManager.default.removeItem(at: lost.url)

    let r = try rig(server, on: device)
    r.conditions.allowed = [.afterPush, .requested]   // not on Wi-Fi
    r.service.syncDidFinish(SyncReport())
    try await Task.sleep(nanoseconds: 30_000_000)
    XCTAssertEqual(server.pictureUploads.count, 0, "the fill-up waits for Wi-Fi")
    XCTAssertEqual(r.renderer.rendered.count, 0)

    r.conditions.allowed = Set(PicturePriority.allCases)
    await r.service.idle()
    XCTAssertEqual(server.pictureUploads.count, 7, "4 notebooks x 2 pages, minus the page this device does not have")
    var order: [UUID] = []
    for put in server.requests where put.httpMethod == "PUT" && put.url!.path.contains("/blobs/preview/") {
      let id = UUID(uuidString: String(put.url!.path.split(separator: "/")[2]))!
      if order.last != id { order.append(id) }
    }
    XCTAssertEqual(order, ids.reversed(), "the newest notebook first")
    XCTAssertNotNil(r.state.pass?.completedAt)

    let asked = server.requests.count
    r.clock.advance(3 * 24 * 3600)
    r.service.syncDidFinish(SyncReport())
    await r.service.idle()
    XCTAssertEqual(server.requests.count, asked, "a finished fill-up is not run again within a week")

    r.clock.advance(5 * 24 * 3600)
    r.service.syncDidFinish(SyncReport())
    await r.service.idle()
    XCTAssertEqual(server.requests.count, asked + 4, "after a week it asks the server for each notebook again (and sends nothing)")
    XCTAssertEqual(server.pictureUploads.count, 7)
  }

  func testAKilledFillUpResumesBelowWhereItGot() async throws {
    let server = FakeInkServer()
    let device = try Device(server: server)
    var ids: [UUID] = []
    for n in 0..<4 { ids.append(try makeInkNotebook(on: device, title: "n\(n)", pages: 1).id) }
    _ = try await device.sync()
    let state = MemoryPictureState()
    let first = try rig(server, state: state, on: device)
    var sent = 0
    server.onPictureUpload = { _ in sent += 1; if sent == 2 { first.service.stop() } }
    first.service.syncDidFinish(SyncReport())
    await first.service.idle()
    XCTAssertEqual(server.pictureUploads.count, 2)
    XCTAssertNil(state.pass?.completedAt, "not finished")
    XCTAssertNotNil(state.pass?.verifiedAbove)

    server.onPictureUpload = nil
    let listsBefore = server.requests.filter { $0.url!.path.hasSuffix("/previews") }.count
    let second = try rig(server, state: state, on: device)
    second.service.syncDidFinish(SyncReport())
    await second.service.idle()
    XCTAssertEqual(server.pictureUploads.count, 4)
    XCTAssertNotNil(state.pass?.completedAt)
    let listsAfter = server.requests.filter { $0.url!.path.hasSuffix("/previews") }.count
    XCTAssertLessThanOrEqual(listsAfter - listsBefore, 3, "the notebooks already looked at are not asked about again")
  }

  func testAPictureTheServerDroppedIsSentAgain() async throws {
    let r = try rig()
    let notebook = try makeInkNotebook(on: r.device, pages: 2)
    let report = try await r.syncThenPictures()
    let held = try XCTUnwrap(r.server.heldPictures(notebook.id).first)
    r.server.previews[notebook.id.uuidString.lowercased()]?[held] = nil   // the server's clean-up dropped it (a page whose ink went back to an earlier version)
    r.service.syncDidFinish(report)
    await r.service.idle()
    XCTAssertTrue(r.server.heldPictures(notebook.id).contains(held))
    XCTAssertEqual(r.server.heldPictures(notebook.id).count, 2)
  }

  // MARK: The hook for the ask

  func testEnsureOnServerPushesThePictureOnTheWayAndNeverThrows() async throws {
    let server = FakeInkServer()
    let device = try Device(server: server)
    let coordinator = SyncCoordinator(library: device.library, settings: device.settings, engine: { device.engine })
    coordinator.setAutomatic(false)
    let r = try rig(server, on: device)
    let service = PictureSyncService(
      library: device.library, server: InkApi(settings: device.settings, transport: server), renderer: r.renderer, conditions: r.conditions, state: MemoryPictureState(), syncRunner: coordinator)
    addTeardownBlock { service.stop() }
    let notebook = try makeInkNotebook(on: device, pages: 2)
    r.conditions.allowed = []   // the owner is in the middle of writing: the ask goes first anyway

    let outcome = await service.ensureOnServer(notebook.id, within: 10)
    XCTAssertEqual(outcome, .ready)
    XCTAssertEqual(server.heldPictures(notebook.id).count, 2)
    XCTAssertNotNil(server.rows[notebook.id.uuidString.lowercased()], "the notebook itself was pushed by the call")

    // A picture the renderer cannot draw: still an answer, not a failure.
    r.renderer.fail = true
    try writeMore(on: device, notebook.id)
    let partial = await service.ensureOnServer(notebook.id, within: 10)
    XCTAssertEqual(partial, .partial(missing: 1))

    // Off the tailnet.
    server.offline = true
    try writeMore(on: device, notebook.id, seed: 8)
    let offline = await service.ensureOnServer(notebook.id, within: 10)
    guard case .notSynced = offline else { return XCTFail("\(offline)") }
    server.offline = false

    // A slow link: the time limit holds.
    r.renderer.fail = false
    server.pictureDelay = 3
    try writeMore(on: device, notebook.id, seed: 9)
    let started = Date()
    let slow = await service.ensureOnServer(notebook.id, within: 0.4)
    XCTAssertEqual(slow, .timedOut)
    XCTAssertLessThan(Date().timeIntervalSince(started), 2)
    server.pictureDelay = 0

    // An older server.
    server.previewRoutes = false
    try writeMore(on: device, notebook.id, seed: 10)
    let old = await service.ensureOnServer(notebook.id, within: 10)
    XCTAssertEqual(old, .noPictures)
  }
}
