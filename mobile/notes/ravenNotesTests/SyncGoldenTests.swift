import XCTest
@testable import ravenNotes

/// The Swift repo + sync engine against the TypeScript engine, case by case.
/// `mobile/notes/golden/cases/sync.json` is the script (a starting store,
/// local writes, sync runs with the server's replies); `expected/sync.json`
/// is what shared/notesEngine did with it (scripts/notes-swift-golden/sync.ts).
/// The Swift side must send the same requests in the same order with the same
/// bodies, and leave the same rows, cursor, cached blobs and status.
final class SyncGoldenTests: XCTestCase {
  /// SYNC_CLOCK in scripts/notes-swift-golden/sync.ts.
  private static let clockStart = Timestamps.date("2026-11-21T12:00:00.000Z")!
  private static let clockStep: TimeInterval = 3600

  func testEveryCaseMatchesTheTypeScriptEngine() async throws {
    let cases = try XCTUnwrap(try Golden.notes("cases/sync.json") as? [[String: Any]])
    let expected = try XCTUnwrap(try Golden.notes("expected/sync.json") as? [[String: Any]])
    XCTAssertEqual(cases.count, expected.count, "cases and expectations are out of step: run node scripts/notes-swift-golden/run.mjs --write")
    XCTAssertGreaterThanOrEqual(cases.count, 20)

    for (index, input) in cases.enumerated() {
      let name = input["name"] as? String ?? "case \(index)"
      let want = expected[index]
      XCTAssertEqual(want["name"] as? String, name)
      let now = Self.clockStart.addingTimeInterval(Double(index) * Self.clockStep)
      let stack = try TestStack(now: { now })
      try stack.insert("notes", input["notes"] as? [[String: Any]] ?? [])
      try stack.insert("files", input["files"] as? [[String: Any]] ?? [])
      try stack.insert("sync_state", input["syncState"] as? [[String: Any]] ?? [])
      stack.server.seedBlobs(input["blobs"] as? [String] ?? [])

      var steps: [[String: Any]] = []
      for step in input["steps"] as? [[String: Any]] ?? [] {
        steps.append(try await run(step, on: stack, in: name))
      }

      let got: [String: Any] = [
        "name": name,
        "steps": steps,
        "notes": try stack.dump("SELECT * FROM notes ORDER BY id"),
        "files": try stack.dump("SELECT * FROM files ORDER BY id"),
        "syncState": try stack.dump("SELECT * FROM sync_state ORDER BY key"),
        "blobs": stack.server.blobs,
      ]
      XCTAssertJSONEqual(want, got, "\"\(name)\":")
    }
  }

  private func run(_ step: [String: Any], on stack: TestStack, in name: String) async throws -> [String: Any] {
    let op = step["op"] as? String ?? ""
    let id = step["id"] as? String ?? ""
    switch op {
    case "push", "pull", "sync":
      stack.server.script(replies: step["replies"] as? [[String: Any]] ?? [], blobFail: step["blobFail"] as? [[String: Any]] ?? [])
      var result: Any = NSNull()
      var error: Any = NSNull()
      do {
        switch op {
        case "push": result = try await stack.engine.push()
        case "pull": result = try await stack.engine.pull()
        default: await stack.engine.syncNow()
        }
      } catch let thrown {
        error = ApiAuth.isTokenRejected(thrown) ? "token" : "other"
      }
      XCTAssertEqual(stack.server.unusedReplies, 0, "\"\(name)\": scripted replies were never requested")
      let snapshot = stack.status.snapshot
      return [
        "op": op, "result": result, "error": error, "requests": stack.server.requests,
        "status": snapshot.status.rawValue,
        "errorKind": snapshot.errorKind?.rawValue ?? NSNull(),
        "progress": snapshot.progress.map { ["done": $0.done, "total": $0.total] } ?? NSNull(),
        "pending": stack.engine.countPending(),
      ]
    case "create":
      let note = try stack.repo.createNote(title: step["title"] as? String, content: step["content"] as? String ?? "", isBookmarked: step["bookmarked"] as? Bool ?? false)
      return ["op": op, "result": note.id]
    case "update":
      try stack.repo.updateNote(id, NoteWrite(content: step["content"] as? String, isBookmarked: step["bookmarked"] as? Bool, isPublic: step["public"] as? Bool))
    case "delete": try stack.repo.deleteNote(id)
    case "restore": try stack.repo.restoreNote(id)
    case "hardDelete": try stack.repo.hardDeleteNote(id)
    case "createFile":
      let file = try stack.repo.createFile(name: step["name"] as? String ?? "", mimeType: step["mime"] as? String ?? "", bytes: Data((step["text"] as? String ?? "").utf8))
      return ["op": op, "result": file.id]
    case "renameFile":
      do { try stack.repo.renameFile(id, step["name"] as? String ?? "") } catch { return ["op": op, "result": error.localizedDescription] }
    case "deleteFile": try stack.repo.deleteFile(id)
    case "sql":
      try stack.db.run(step["sql"] as? String ?? "", (step["params"] as? [Any] ?? []).map { $0 is NSNull ? nil : $0 })
    default:
      XCTFail("\"\(name)\": unknown step \(op)")
    }
    return ["op": op, "result": NSNull()]
  }
}
