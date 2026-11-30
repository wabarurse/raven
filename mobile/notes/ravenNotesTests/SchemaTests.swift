import XCTest
@testable import ravenNotes

/// The local schema and default-title SQL against the frozen golden fixtures
/// (golden/expected/schema.json, titles.json; generated from the TypeScript schema).
final class SchemaTests: XCTestCase {
  private func memory() throws -> SQLiteDatabase {
    try SQLiteDatabase(url: FileManager.default.temporaryDirectory.appendingPathComponent("raven-schema-\(UUID().uuidString)/twozero.db"))
  }

  private func describe(_ db: SQLiteDatabase) throws -> [String: Any] {
    func names(_ type: String) throws -> [String] {
      try db.all("SELECT name FROM sqlite_master WHERE type = ? AND name NOT LIKE 'sqlite_%' ORDER BY name", [type]).map { $0.string("name") }
    }
    var tables: [String: Any] = [:]
    for table in try names("table") { tables[table] = try db.all("PRAGMA table_info(\(table))").map(\.values) }
    var indexes: [String: Any] = [:]
    for index in try names("index") { indexes[index] = try db.all("PRAGMA index_info(\(index))").map { $0.string("name") } }
    return ["userVersion": db.userVersion, "tables": tables, "indexes": indexes]
  }

  func testAFreshStoreHasTheEnginesSchema() throws {
    let golden = try XCTUnwrap(try Golden.notes("expected/schema.json") as? [String: Any])
    let db = try memory()
    try NotesSchema.migrate(db)
    XCTAssertEqual(NotesSchema.migrations.count, (golden["migrations"] as? [Any])?.count, "the golden schema has a migration the Swift port lacks")
    let got = try describe(db)
    for key in ["userVersion", "tables", "indexes"] {
      XCTAssertJSONEqual(golden[key] as Any, got[key] as Any, "\(key):")
    }
    // Idempotent: a second open changes nothing.
    try NotesSchema.migrate(db)
    XCTAssertEqual(db.userVersion, NotesSchema.migrations.count)
  }

  func testAVersionOneStoreUpgradesLikeTheEngine() throws {
    let seed = try XCTUnwrap(try Golden.notes("cases/schema.json") as? [String: Any])
    let golden = try XCTUnwrap((try Golden.notes("expected/schema.json") as? [String: Any])?["upgraded"] as? [String: Any])
    let db = try memory()
    try db.exec(NotesSchema.migrations[0])
    try db.exec("PRAGMA user_version = 1")
    for (table, key) in [("notes", "notes"), ("sync_state", "sync_state")] {
      for row in seed[key] as? [[String: Any]] ?? [] {
        let columns = row.keys.sorted()
        try db.run("INSERT INTO \(table) (\(columns.joined(separator: ", "))) VALUES (\(columns.map { _ in "?" }.joined(separator: ", ")))", columns.map { row[$0] })
      }
    }
    try NotesSchema.migrate(db)
    let got: [String: Any] = [
      "userVersion": db.userVersion,
      "notes": try db.all("SELECT * FROM notes ORDER BY id").map(\.values),
      "syncState": try db.all("SELECT * FROM sync_state ORDER BY key").map(\.values),
    ]
    XCTAssertJSONEqual(golden, got)
  }

  func testDefaultTitlesNumberLikeTheEngine() throws {
    let golden = try XCTUnwrap(try Golden.notes("expected/titles.json") as? [String: Any])
    let sql = try XCTUnwrap(((golden["sql"] as? [String: Any])?["note"] as? [String: Any])?["next"] as? String)
    XCTAssertEqual(Titles.nextSql, sql)

    let inputs = try XCTUnwrap(try Golden.notes("cases/titles.json") as? [[String: Any]])
    let expected = try XCTUnwrap(golden["cases"] as? [[String: Any]])
    var checked = 0
    for (input, want) in zip(inputs, expected) where input["kind"] as? String == "note" {
      let db = try memory()
      try db.exec("CREATE TABLE notes (id TEXT PRIMARY KEY, title TEXT, created_at TEXT NOT NULL, dirty INTEGER NOT NULL DEFAULT 0)")
      for row in input["rows"] as? [[String: Any]] ?? [] {
        try db.run("INSERT INTO notes (id, title, created_at) VALUES (?, ?, ?)", [row["id"], row["title"] is NSNull ? nil : row["title"], row["created_at"]])
      }
      let next = try db.get("SELECT \(Titles.nextSql) AS title")?.string("title")
      try db.exec(Titles.backfillSql)
      let after = try db.all("SELECT id, title, dirty FROM notes ORDER BY id").map(\.values)
      XCTAssertJSONEqual(want, ["name": input["name"] as Any, "next": next as Any, "after": after], "\(input["name"] ?? ""):")
      checked += 1
    }
    XCTAssertGreaterThanOrEqual(checked, 3)
  }

  func testTheWriteClockNeverRepeatsAndMatchesJavaScript() {
    let fixed = Timestamps.date("2026-11-21T12:00:00.000Z")!
    let clock = EngineClock(now: { fixed })
    XCTAssertEqual(clock.nowISO(), "2026-11-21T12:00:00.000Z")
    XCTAssertEqual(clock.nowISO(), "2026-11-21T12:00:00.001Z")
    XCTAssertEqual(clock.nowISO(), "2026-11-21T12:00:00.002Z")
  }

  func testTimestampsFromEveryWriterParse() {
    let ms = Timestamps.date("2026-11-21T12:00:00.250Z")!
    XCTAssertEqual(Timestamps.date("2026-11-21T12:00:00.250123Z"), ms)
    XCTAssertEqual(Timestamps.date("2026-11-21T12:00:00.25Z"), ms)
    XCTAssertEqual(Timestamps.date("2026-11-21T13:00:00.250+01:00"), ms)
    XCTAssertEqual(Timestamps.date("2026-11-21T12:00:00Z"), ms.addingTimeInterval(-0.25))
    XCTAssertNil(Timestamps.date("not a date"))
    XCTAssertNil(Timestamps.date(""))
  }
}
