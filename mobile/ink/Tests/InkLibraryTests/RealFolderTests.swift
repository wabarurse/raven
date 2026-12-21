import XCTest
import InkCore
@testable import InkLibrary

/// Folders between two devices through the REAL Go server (`npm run test:ravenink:sync` sets RAVEN_REAL_API): the tree, moves, the delete that moves its contents up,
/// the delete that takes them with it, two devices naming a folder alike, and a client that makes its tree again.
final class RealFolderTests: XCTestCase {
  var url: String!

  override func setUpWithError() throws {
    let env = ProcessInfo.processInfo.environment
    guard let url = env["RAVEN_REAL_API"] else { throw XCTSkip("RAVEN_REAL_API is not set") }
    guard let host = URL(string: url)?.host, host == "127.0.0.1" || host == "localhost" else { throw XCTSkip("the real-server run is for a loopback server only") }
    self.url = url
  }

  func device(clock: TestClock) throws -> Device { try Device(server: URLSessionTransport(), address: url, clock: clock) }

  func testATreeAMoveARenameAndBothKindsOfDeleteReachTheOtherDevice() async throws {
    let clock = TestClock()
    clock.time = Date()
    let a = try device(clock: clock), b = try device(clock: clock)
    let tag = UUID().uuidString.prefix(6)

    let course = try a.library.createFolder(name: "course \(tag)")
    let sets = try a.library.createFolder(name: "Problem Sets", in: course.id)
    let note = try a.library.create(title: "Set 8", template: .gridDark, in: sets.id)
    clock.tick()
    _ = try await a.sync()
    _ = try await b.sync()
    XCTAssertEqual(b.library.folder(sets.id)?.parentID, course.id)
    XCTAssertEqual(b.library.record(note.id)?.folderID, sets.id)
    XCTAssertEqual(b.library.pathText(to: sets.id), "course \(tag) / Problem Sets")

    // B moves the notebook to the top and renames the folder: a metadata change, so A downloads nothing.
    clock.tick(30)
    try b.library.moveNotebook(note.id, to: nil)
    try b.library.renameFolder(sets.id, to: "Sets")
    _ = try await b.sync()
    let seen = try await a.sync()
    XCTAssertGreaterThanOrEqual(seen.foldersPulled, 1)
    XCTAssertNil(a.library.record(note.id)?.folderID)
    XCTAssertEqual(a.library.folder(sets.id)?.name, "Sets")

    // A deletes the course: the server moves "Sets" up to the top in the same step and B sees it there.
    clock.tick(30)
    a.library.deleteFolder(course.id)
    _ = try await a.sync()
    _ = try await b.sync()
    XCTAssertNil(b.library.folderOf(course.id))
    XCTAssertEqual(b.library.folder(sets.id)?.name, "Sets")
    XCTAssertNil(b.library.folder(sets.id)?.parentID)
    XCTAssertTrue(a.library.allFolders.filter { $0.id == course.id }.isEmpty, "the tombstone is forgotten once the server has it")

    // Delete with contents.
    let outer = try b.library.createFolder(name: "outer \(tag)")
    let inner = try b.library.createFolder(name: "inner", in: outer.id)
    let inside = try b.library.create(title: "inside", template: .gridDark, in: inner.id)
    clock.tick()
    _ = try await b.sync()
    _ = try await a.sync()
    XCTAssertEqual(a.library.record(inside.id)?.folderID, inner.id)
    clock.tick(30)
    a.library.deleteFolder(outer.id, contents: true)
    _ = try await a.sync()
    _ = try await b.sync()
    XCTAssertNil(b.library.record(inside.id), "the notebook inside was deleted with its folders")
    XCTAssertNil(b.library.folderOf(inner.id))
  }

  func testTwoDevicesNamingAFolderAlikeAndAClientMakingItsTreeAgain() async throws {
    let clock = TestClock()
    clock.time = Date()
    let a = try device(clock: clock), b = try device(clock: clock)
    let name = "Notes \(UUID().uuidString.prefix(6))"
    let fa = try a.library.createFolder(name: name)
    let fb = try b.library.createFolder(name: name.lowercased())
    _ = try await a.sync()
    _ = try await b.sync()
    _ = try await a.sync()
    XCTAssertEqual(a.library.folder(fa.id)?.name, name)
    XCTAssertEqual(b.library.folder(fb.id)?.name, name.lowercased() + " 2", "the second one to arrive gets a suffix and takes it")
    XCTAssertEqual(a.library.folder(fb.id)?.name, name.lowercased() + " 2")

    // Pushing the very same folders again (what a script that makes its tree twice does): applied, same revisions, nothing spent.
    let api = InkApi(settings: a.settings, transport: URLSessionTransport())
    let wire = a.library.allFolders.map { WireFolder(id: $0.id.uuidString.lowercased(), parentId: $0.parentID?.uuidString.lowercased(), name: $0.name, createdAt: $0.createdAt, editedAt: $0.editedAt) }
    let before = try await api.pull(since: 0).revision
    let first = try await api.push(folders: wire, notebooks: [], now: clock.time).folderResults
    let second = try await api.push(folders: wire, notebooks: [], now: clock.time).folderResults
    XCTAssertEqual(first.map { $0.status }, Array(repeating: "applied", count: wire.count))
    XCTAssertEqual(first.map { $0.revision }, second.map { $0.revision })
    let after = try await api.pull(since: 0).revision
    XCTAssertEqual(before, after, "re-pushing an identical folder writes nothing")
  }

  /// A puts X under Y and B puts Y under X, both offline. A syncs first. B's move would make a cycle: it loses, B's sync still succeeds (a refused push would be
  /// re-sent on every sync and stop B's sync for good), and both devices end with X under Y and Y at the top, nothing hidden.
  func testOppositeMovesOnTwoDevicesNeverStopTheSyncAndConverge() async throws {
    let clock = TestClock()
    clock.time = Date()
    let a = try device(clock: clock), b = try device(clock: clock)
    let tag = UUID().uuidString.prefix(6)
    let x = try a.library.createFolder(name: "x \(tag)")
    let y = try a.library.createFolder(name: "y \(tag)")
    let note = try a.library.create(title: "in x", template: .gridDark, in: x.id)
    clock.tick()
    _ = try await a.sync()
    _ = try await b.sync()

    clock.tick(10)
    try a.library.moveFolder(x.id, to: y.id)
    clock.tick(30)
    try b.library.moveFolder(y.id, to: x.id)
    _ = try await a.sync()
    _ = try await b.sync()
    _ = try await a.sync()

    for (name, device) in [("A", a), ("B", b)] {
      XCTAssertEqual(device.library.folder(x.id)?.parentID, y.id, "\(name): X under Y")
      XCTAssertNil(device.library.folder(y.id)?.parentID, "\(name): Y at the top")
      XCTAssertTrue(device.library.listing(in: nil).folders.contains { $0.id == y.id }, "\(name): the tree is reachable from the top")
      XCTAssertEqual(device.library.record(note.id)?.folderID, x.id, "\(name): the notebook stays in X")
      XCTAssertFalse(device.library.hasUnsynced, "\(name): nothing left waiting")
    }
  }
}
