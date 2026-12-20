import Foundation

/// The local-first repository: port of the former TypeScript engine's `repo.ts`.
/// Every read and write hits on-device SQLite (and the blob cache for file
/// bytes); nothing here talks to the server. Writes bump `updated_at` and set
/// `dirty = 1`; deletes are soft (`is_deleted = 1`). The sync engine scans
/// those flags.
struct NotesRepo {
  let db: SQLiteDatabase
  let blobs: BlobStore
  let clock: EngineClock
  /// Lowercase, like `crypto.randomUUID()` in the other apps.
  var newUUID: () -> String = { UUID().uuidString.lowercased() }

  // MARK: Notes

  func listNotes() throws -> [Note] {
    try db.all("SELECT * FROM notes WHERE is_deleted = 0 ORDER BY is_pinned DESC, created_at DESC").map(Note.init)
  }

  func getNote(_ id: String) throws -> Note? {
    try db.get("SELECT * FROM notes WHERE id = ? AND is_deleted = 0", [id]).map(Note.init)
  }

  @discardableResult
  func createNote(title: String? = nil, content: String = "", isBookmarked: Bool = false) throws -> Note {
    let id = newUUID()
    let ts = clock.nowISO()
    try db.run(
      "INSERT INTO notes (id, title, content, is_pinned, is_deleted, created_at, updated_at, dirty) VALUES (?, COALESCE(?, \(Titles.nextSql)), ?, ?, 0, ?, ?, 1)",
      [id, Self.cleanTitle(title), content, isBookmarked ? 1 : 0, ts, ts])
    guard let note = try getNote(id) else { throw RepoError(message: "could not create note.") }
    return note
  }

  @discardableResult
  func updateNote(_ id: String, _ write: NoteWrite) throws -> Note? {
    var body = write
    // A rename rewrites the links that point at this note, in every note, in
    // the same transaction: [[Old]] → [[New]], headings and aliases kept.
    var referenceWrites: [(sql: String, params: [Any?])] = []
    if let requested = body.title {
      let all = try listNotes()
      let current = all.first { $0.id == id }
      let title = try Self.cleanTitle(requested) ?? db.get("SELECT \(Titles.nextSql) AS title")?.string("title") ?? ""
      body.title = title
      if let current, current.title != title {
        let index = Knowledge.buildIndex(all.map { note in
          NoteDocument(id: note.id, title: note.title, content: note.id == id ? body.content ?? note.content : note.content)
        })
        for change in Knowledge.renameReferences(index, targetId: id, title: title) {
          if change.id == id {
            body.content = change.content
          } else {
            referenceWrites.append((
              "UPDATE notes SET content = ?, updated_at = ?, dirty = 1 WHERE id = ? AND content = ? AND is_deleted = 0",
              [change.content, clock.nowISO(), change.id, all.first { $0.id == change.id }?.content]))
          }
        }
      }
    }
    var sets: [String] = []
    var args: [Any?] = []
    if let title = body.title { sets.append("title = COALESCE(?, \(Titles.nextSql))"); args.append(Self.cleanTitle(title)) }
    if let content = body.content { sets.append("content = ?"); args.append(content) }
    if let bookmarked = body.isBookmarked { sets.append("is_pinned = ?"); args.append(bookmarked ? 1 : 0) }
    if let isPublic = body.isPublic { sets.append("is_public = ?"); args.append(isPublic ? 1 : 0) }
    if sets.isEmpty { return try getNote(id) }
    let stamp = clock.nowISO()
    try db.transaction {
      try db.run("UPDATE notes SET \(sets.joined(separator: ", ")), updated_at = ?, dirty = 1 WHERE id = ?", args + [stamp, id])
      for op in referenceWrites { try db.run(op.sql, op.params) }
    }
    return try getNote(id)
  }

  func deleteNote(_ id: String) throws {
    try db.run("UPDATE notes SET is_deleted = 1, updated_at = ?, dirty = 1 WHERE id = ?", [clock.nowISO(), id])
  }

  /// Notes in the trash, most recently trashed first. A note deleted forever is
  /// not in it any more (it is only waiting for the server, see `hardDeleteNote`).
  func listTrashedNotes() throws -> [Note] {
    try db.all("SELECT * FROM notes WHERE is_deleted = 1 AND purge_pending = 0 ORDER BY updated_at DESC").map(Note.init)
  }

  /// Bring a trashed note back (pushes as an un-delete). A note deleted forever
  /// stays gone.
  func restoreNote(_ id: String) throws {
    try db.run("UPDATE notes SET is_deleted = 0, updated_at = ?, dirty = 1 WHERE id = ? AND purge_pending = 0", [clock.nowISO(), id])
  }

  /// "Delete forever" (trash → the owner confirms).
  ///
  /// - A note provably never sent (no acknowledged push, `base_updated_at` NULL, and no
  ///   push was ever attempted for it, `note_push_attempts`) has nothing to tell the
  ///   server: the row goes at once. An attempt counts even when its answer was lost: the
  ///   server may hold the note, and a plain delete would let the next pull bring it back.
  /// - A note the server knows must not just vanish: the row would be gone before the
  ///   push that carries `is_deleted = 1`, the server would keep the note and a pull
  ///   (or another app) would bring it back. So the row is marked `purge_pending`
  ///   (hidden from every list, the trash, search and link lookups) and stays `dirty`
  ///   so the next push sends the delete as it does for any trashed note. When the
  ///   server confirms that push the row stays as a hidden tombstone, which keeps the
  ///   very next pull (the cursor is still behind the delete) from putting it back in
  ///   the trash; the pull that moves the cursor past it removes the row
  ///   (`SyncEngine.doPull`). If the trash had already synced (`dirty = 0`) there is
  ///   nothing to push, the row is a tombstone straight away. It is not deleted right
  ///   away even then: the pull cursor can still be behind that delete (a failed pull
  ///   after the push), and the next pull would hand the row back.
  func hardDeleteNote(_ id: String) throws {
    guard let row = try db.get("SELECT base_updated_at FROM notes WHERE id = ?", [id]) else { return }
    if row.optString("base_updated_at") == nil, try db.get("SELECT 1 AS one FROM note_push_attempts WHERE id = ?", [id]) == nil {
      try db.run("DELETE FROM notes WHERE id = ?", [id])
      return
    }
    // Server-known, or possibly so: the tombstone path. A note the server never saw gets a
    // deleted row from the push (the server inserts it as deleted, no conflict copy).
    // Already trashed: keep its updated_at (the push in flight, if any, still matches it).
    // dirty is set only when the server has not seen the delete.
    try db.run("""
      UPDATE notes SET purge_pending = 1,
        dirty = CASE WHEN is_deleted = 1 THEN dirty ELSE 1 END,
        updated_at = CASE WHEN is_deleted = 1 THEN updated_at ELSE ? END,
        is_deleted = 1
      WHERE id = ?
      """, [clock.nowISO(), id])
  }

  // MARK: Files

  func listFiles() throws -> [FileAsset] {
    try db.all("SELECT * FROM files WHERE is_deleted = 0 ORDER BY is_pinned DESC, created_at DESC").map(FileAsset.init)
  }

  func getFile(_ id: String) throws -> FileAsset? {
    try db.get("SELECT * FROM files WHERE id = ? AND is_deleted = 0", [id]).map(FileAsset.init)
  }

  /// Create a file locally from raw bytes: write the blob into the cache and
  /// insert a dirty row (`blob_dirty`, so the next push uploads the bytes).
  @discardableResult
  func createFile(name: String, mimeType: String, bytes: Data) throws -> FileAsset {
    let id = newUUID()
    let ext = Self.fileExtension(name)
    let ts = clock.nowISO()
    try blobs.writeBytes(NotePaths.original(id, ext), bytes)
    try db.run(
      """
      INSERT INTO files (id, name, ext, mime_type, size_bytes, has_thumbnail, is_pinned, is_deleted, storage_cached, created_at, updated_at, dirty, blob_dirty)
      VALUES (?, ?, ?, ?, ?, 0, 0, 0, 1, ?, ?, 1, 1)
      """,
      [id, name, ext, mimeType.isEmpty ? "application/octet-stream" : mimeType, bytes.count, ts, ts])
    guard let file = try getFile(id) else { throw RepoError(message: "could not import attachment.") }
    return file
  }

  func deleteFile(_ id: String) throws {
    try db.run("UPDATE files SET is_deleted = 1, updated_at = ?, dirty = 1 WHERE id = ?", [clock.nowISO(), id])
  }

  /// Renaming metadata does not move the original bytes or change the stable id.
  @discardableResult
  func renameFile(_ id: String, _ name: String) throws -> FileAsset {
    let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
    let forbidden = trimmed.unicodeScalars.contains { $0.value < 0x20 || $0 == "/" || $0 == "\\" }
    if trimmed.isEmpty || forbidden { throw RepoError(message: "use a file name without slashes or control characters.") }
    try db.run("UPDATE files SET name = ?, updated_at = ?, dirty = 1 WHERE id = ? AND is_deleted = 0", [trimmed, clock.nowISO(), id])
    guard let file = try getFile(id) else { throw RepoError(message: "this attachment is unavailable.") }
    return file
  }

  // MARK: Helpers

  /// `title?.trim() || null`: a blank title falls back to the next default.
  static func cleanTitle(_ title: String?) -> String? {
    guard let trimmed = title?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
    return trimmed
  }

  /// repo.ts `extractExtension`: lowercase, 1–8 of [a-z0-9], else "bin".
  static func fileExtension(_ name: String) -> String {
    guard let dot = name.lastIndex(of: "."), name.index(after: dot) != name.endIndex else { return "bin" }
    let ext = name[name.index(after: dot)...].lowercased()
    let valid = (1...8).contains(ext.unicodeScalars.count) && ext.unicodeScalars.allSatisfy { ("a"..."z").contains($0) || ("0"..."9").contains($0) }
    return valid ? ext : "bin"
  }
}
