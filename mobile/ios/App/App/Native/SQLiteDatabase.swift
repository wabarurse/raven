import Foundation
import SQLite3

private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

struct SQLiteError: Error, LocalizedError {
  let message: String
  var errorDescription: String? { message }
}

/// One SQLite connection (the Capacitor counterpart of desktop v2's db.rs).
/// Every call runs on the owning plugin's serial queue. Binding follows
/// rusqlite: integral JS numbers bind as INTEGER, others as REAL, booleans as
/// 0/1, strings as TEXT, null as NULL; rows come back as column → value maps.
final class SQLiteDatabase {
  private var db: OpaquePointer?

  init(url: URL) throws {
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    guard sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK else {
      let message = db.map { String(cString: sqlite3_errmsg($0)) } ?? "open failed"
      sqlite3_close(db)
      throw SQLiteError(message: "Could not open \(url.lastPathComponent): \(message)")
    }
    sqlite3_busy_timeout(db, 5000)
    // The Expo app opened both databases this way.
    try exec("PRAGMA journal_mode = WAL; PRAGMA foreign_keys = ON;")
  }

  deinit {
    sqlite3_close(db)
  }

  private var lastError: String { String(cString: sqlite3_errmsg(db)) }

  /// Run a multi-statement script (migrations, BEGIN/COMMIT).
  func exec(_ sql: String) throws {
    var error: UnsafeMutablePointer<CChar>?
    if sqlite3_exec(db, sql, nil, nil, &error) != SQLITE_OK {
      let message = error.map { String(cString: $0) } ?? lastError
      sqlite3_free(error)
      throw SQLiteError(message: message)
    }
  }

  /// Run one statement; returns its rows (empty for statements without results).
  @discardableResult
  func query(_ sql: String, _ params: [Any]) throws -> [[String: Any]] {
    var statement: OpaquePointer?
    guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else {
      throw SQLiteError(message: "\(lastError) in: \(sql.prefix(200))")
    }
    defer { sqlite3_finalize(statement) }
    for (offset, value) in params.enumerated() {
      let index = Int32(offset + 1)
      switch value {
      case is NSNull:
        sqlite3_bind_null(statement, index)
      case let number as NSNumber:
        if CFGetTypeID(number) == CFBooleanGetTypeID() {
          sqlite3_bind_int64(statement, index, number.boolValue ? 1 : 0)
        } else if CFNumberIsFloatType(number) && number.doubleValue.rounded() != number.doubleValue {
          sqlite3_bind_double(statement, index, number.doubleValue)
        } else if CFNumberIsFloatType(number) && abs(number.doubleValue) >= 9.007_199_254_740_992e15 {
          sqlite3_bind_double(statement, index, number.doubleValue)
        } else {
          sqlite3_bind_int64(statement, index, number.int64Value)
        }
      case let text as String:
        sqlite3_bind_text(statement, index, text, -1, SQLITE_TRANSIENT)
      default:
        sqlite3_bind_text(statement, index, String(describing: value), -1, SQLITE_TRANSIENT)
      }
    }
    var rows: [[String: Any]] = []
    while true {
      let step = sqlite3_step(statement)
      if step == SQLITE_DONE { break }
      guard step == SQLITE_ROW else { throw SQLiteError(message: "\(lastError) in: \(sql.prefix(200))") }
      var row: [String: Any] = [:]
      for column in 0..<sqlite3_column_count(statement) {
        let name = String(cString: sqlite3_column_name(statement, column))
        switch sqlite3_column_type(statement, column) {
        case SQLITE_INTEGER: row[name] = NSNumber(value: sqlite3_column_int64(statement, column))
        case SQLITE_FLOAT: row[name] = NSNumber(value: sqlite3_column_double(statement, column))
        case SQLITE_TEXT: row[name] = String(cString: sqlite3_column_text(statement, column))
        case SQLITE_BLOB:
          let count = Int(sqlite3_column_bytes(statement, column))
          if let bytes = sqlite3_column_blob(statement, column) {
            row[name] = Data(bytes: bytes, count: count).base64EncodedString()
          } else {
            row[name] = ""
          }
        default: row[name] = NSNull()
        }
      }
      rows.append(row)
    }
    return rows
  }

  /// Apply many statements atomically.
  func batch(_ ops: [(sql: String, params: [Any])]) throws {
    try exec("BEGIN IMMEDIATE")
    do {
      for op in ops { try query(op.sql, op.params) }
      try exec("COMMIT")
    } catch {
      try? exec("ROLLBACK")
      throw error
    }
  }
}
