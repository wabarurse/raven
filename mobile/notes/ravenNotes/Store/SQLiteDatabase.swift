import Foundation
import SQLite3

private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

struct SQLiteError: Error, LocalizedError {
  let message: String
  var errorDescription: String? { message }
}

/// One row, column name → value, with the typed getters the repo needs.
/// INTEGER comes back as Int64, REAL as Double, TEXT as String, NULL as absent.
struct Row {
  let values: [String: Any]

  subscript(_ name: String) -> Any? { values[name] }
  func string(_ name: String) -> String { optString(name) ?? "" }
  func optString(_ name: String) -> String? {
    switch values[name] {
    case let s as String: return s
    case let n as Int64: return String(n)
    case let d as Double: return String(d)
    default: return nil
    }
  }
  func int(_ name: String) -> Int {
    switch values[name] {
    case let n as Int64: return Int(n)
    case let d as Double: return Int(d)
    case let s as String: return Int(s) ?? 0
    default: return 0
    }
  }
  func optInt(_ name: String) -> Int? { values[name] == nil ? nil : int(name) }
  func double(_ name: String) -> Double {
    switch values[name] {
    case let n as Int64: return Double(n)
    case let d as Double: return d
    case let s as String: return Double(s) ?? 0
    default: return 0
    }
  }
  func bool(_ name: String) -> Bool { int(name) == 1 }
}

/// One SQLite connection behind a serial queue (the raw-sqlite3 counterpart
/// of the Capacitor app's SQLiteDatabase + `serialSql`). Every call runs on
/// the queue; `transaction` runs its body on the queue too, so nested calls
/// from inside it are executed inline rather than re-entering the queue.
/// Binding: Int/Int64/Bool → INTEGER, Double → REAL, String → TEXT, nil → NULL.
final class SQLiteDatabase {
  private var db: OpaquePointer?
  private let queue = DispatchQueue(label: "com.twozero.raven.native.sqlite")
  private let queueKey = DispatchSpecificKey<Void>()
  let url: URL

  init(url: URL) throws {
    self.url = url
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    guard sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK else {
      let message = db.map { String(cString: sqlite3_errmsg($0)) } ?? "open failed"
      sqlite3_close(db)
      throw SQLiteError(message: "Could not open \(url.lastPathComponent): \(message)")
    }
    sqlite3_busy_timeout(db, 5000)
    queue.setSpecific(key: queueKey, value: ())
  }

  deinit {
    sqlite3_close(db)
  }

  private func onQueue<T>(_ body: () throws -> T) rethrows -> T {
    if DispatchQueue.getSpecific(key: queueKey) != nil { return try body() }
    return try queue.sync(execute: body)
  }

  private var lastError: String { String(cString: sqlite3_errmsg(db)) }

  /// Run a multi-statement script (migrations, pragmas).
  func exec(_ sql: String) throws {
    try onQueue {
      var error: UnsafeMutablePointer<CChar>?
      if sqlite3_exec(db, sql, nil, nil, &error) != SQLITE_OK {
        let message = error.map { String(cString: $0) } ?? lastError
        sqlite3_free(error)
        throw SQLiteError(message: message)
      }
    }
  }

  /// Run one statement; returns its rows (empty for statements without results).
  @discardableResult
  func query(_ sql: String, _ params: [Any?] = []) throws -> [Row] {
    try onQueue {
      var statement: OpaquePointer?
      guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else {
        throw SQLiteError(message: "\(lastError) in: \(sql.prefix(200))")
      }
      defer { sqlite3_finalize(statement) }
      for (offset, value) in params.enumerated() {
        let index = Int32(offset + 1)
        switch value {
        case nil, is NSNull:
          sqlite3_bind_null(statement, index)
        case let b as Bool:
          sqlite3_bind_int64(statement, index, b ? 1 : 0)
        case let n as Int:
          sqlite3_bind_int64(statement, index, Int64(n))
        case let n as Int64:
          sqlite3_bind_int64(statement, index, n)
        case let n as Int32:
          sqlite3_bind_int64(statement, index, Int64(n))
        case let d as Double:
          sqlite3_bind_double(statement, index, d)
        case let f as Float:
          sqlite3_bind_double(statement, index, Double(f))
        case let f as CGFloat:
          sqlite3_bind_double(statement, index, Double(f))
        case let text as String:
          sqlite3_bind_text(statement, index, text, -1, SQLITE_TRANSIENT)
        case let data as Data:
          _ = data.withUnsafeBytes { sqlite3_bind_blob(statement, index, $0.baseAddress, Int32(data.count), SQLITE_TRANSIENT) }
        default:
          sqlite3_bind_text(statement, index, String(describing: value!), -1, SQLITE_TRANSIENT)
        }
      }
      var rows: [Row] = []
      while true {
        let step = sqlite3_step(statement)
        if step == SQLITE_DONE { break }
        guard step == SQLITE_ROW else { throw SQLiteError(message: "\(lastError) in: \(sql.prefix(200))") }
        var row: [String: Any] = [:]
        for column in 0..<sqlite3_column_count(statement) {
          let name = String(cString: sqlite3_column_name(statement, column))
          switch sqlite3_column_type(statement, column) {
          case SQLITE_INTEGER: row[name] = sqlite3_column_int64(statement, column)
          case SQLITE_FLOAT: row[name] = sqlite3_column_double(statement, column)
          case SQLITE_TEXT: row[name] = String(cString: sqlite3_column_text(statement, column))
          case SQLITE_BLOB:
            let count = Int(sqlite3_column_bytes(statement, column))
            if let bytes = sqlite3_column_blob(statement, column) { row[name] = Data(bytes: bytes, count: count) }
          default: break
          }
        }
        rows.append(Row(values: row))
      }
      return rows
    }
  }

  func get(_ sql: String, _ params: [Any?] = []) throws -> Row? {
    try query(sql, params).first
  }

  func all(_ sql: String, _ params: [Any?] = []) throws -> [Row] {
    try query(sql, params)
  }

  @discardableResult
  func run(_ sql: String, _ params: [Any?] = []) throws -> Int {
    try onQueue {
      try query(sql, params)
      return Int(sqlite3_changes(db))
    }
  }

  /// Apply `body` atomically (BEGIN IMMEDIATE … COMMIT, ROLLBACK on throw).
  /// Nested transactions run inside the outer one.
  func transaction<T>(_ body: () throws -> T) throws -> T {
    try onQueue {
      if depth > 0 {
        depth += 1
        defer { depth -= 1 }
        return try body()
      }
      try exec("BEGIN IMMEDIATE")
      depth = 1
      defer { depth = 0 }
      do {
        let result = try body()
        try exec("COMMIT")
        return result
      } catch {
        try? exec("ROLLBACK")
        throw error
      }
    }
  }

  private var depth = 0

  var userVersion: Int {
    get { (try? get("PRAGMA user_version"))?.int("user_version") ?? 0 }
  }
}
