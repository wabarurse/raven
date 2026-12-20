import Foundation

struct SyncError: Error, LocalizedError {
  let message: String
  var errorDescription: String? { message }
}

/// The notes sync client: port of the former TypeScript sync engine
/// (`push.ts`, `pull.ts`, `scheduler.ts`), statement for statement, so this
/// app and the TypeScript apps resolve the same situation the same way.
/// `ravenNotesTests/SyncGoldenTests` replays scenarios recorded from the
/// TypeScript engine and requires the same requests and the same rows.
///
/// The rules, in short:
/// - push: file bytes first, then one metadata manifest. The server answers
///   with its canonical note rows; where it kept another device's text, ours
///   is saved as a "(conflict copy …)" note, never dropped. Flags are cleared
///   only on rows whose `updated_at` is still the one that was sent, so an
///   edit made mid-push stays dirty and rides the next push.
/// - pull: rows with un-pushed local changes are left alone; the cursor only
///   advances when nothing is dirty, so a skipped row is offered again.
/// - syncNow: push, then pull; one run at a time.
///
/// An actor: runs off the main thread, and suspends only at network calls,
/// which is exactly where the TypeScript engine can be interleaved.
actor SyncEngine {
  nonisolated let db: SQLiteDatabase
  nonisolated let blobs: BlobStore
  nonisolated let api: ApiTransport
  nonisolated let clock: EngineClock
  nonisolated let status: SyncStatusStore
  private let baseUrl: @Sendable () -> String
  private let newUUID: @Sendable () -> String
  /// Called after a pull or push changed local rows, so the app can re-read them.
  private var onRemoteChange: (@Sendable () -> Void)?

  static let cursorKey = "revision_cursor"
  static let pushDebounce: Duration = .milliseconds(1500)
  static let autoSyncInterval: Duration = .seconds(30)

  init(db: SQLiteDatabase, blobs: BlobStore, api: ApiTransport, clock: EngineClock, status: SyncStatusStore = SyncStatusStore(),
       baseUrl: @escaping @Sendable () -> String, newUUID: @escaping @Sendable () -> String = { UUID().uuidString.lowercased() }) {
    self.db = db
    self.blobs = blobs
    self.api = api
    self.clock = clock
    self.status = status
    self.baseUrl = baseUrl
    self.newUUID = newUUID
  }

  func setOnRemoteChange(_ handler: (@Sendable () -> Void)?) { onRemoteChange = handler }

  private func fail(_ error: Error) {
    status.set(.error, ApiAuth.isTokenRejected(error) ? .token : ApiAuth.isUnreachable(error) ? .unreachable : .other)
  }

  nonisolated func countPending() -> Int {
    (try? db.get(NotesSchema.pendingCountSql)?.int("n")) ?? 0
  }

  // MARK: - Push

  private var pushing: Task<Bool, Error>?

  /// Single-flight push; concurrent callers share the running attempt.
  /// Returns false when there was nothing to push.
  @discardableResult
  func push() async throws -> Bool {
    if let pushing { return try await pushing.value }
    let task = Task { try await doPush() }
    pushing = task
    defer { pushing = nil }
    return try await task.value
  }

  private func doPush() async throws -> Bool {
    let notes = try db.all("SELECT * FROM notes WHERE dirty = 1")
    let files = try db.all("SELECT * FROM files WHERE dirty = 1 OR blob_dirty = 1")
    if notes.isEmpty && files.isEmpty { return false }

    status.set(.pushing)
    do {
      let base = baseUrl()

      // 1. Dirty file bytes first (blobs-first: an interrupted push leaves only
      //    orphaned objects at deterministic keys, overwritten on retry).
      for f in files where f.bool("blob_dirty") && !f.bool("is_deleted") {
        let rel = NotePaths.original(f.string("id"), f.string("ext"))
        guard blobs.has(rel) else { throw SyncError(message: "an attachment is missing from local storage. its upload is still pending.") }
        let mime = f.string("mime_type")
        try await blobs.upload(rel, to: "\(base)/api/sync/files/\(f.string("id"))/blob?ext=\(Self.encodeURIComponent(f.string("ext")))&mime=\(Self.encodeURIComponent(mime))", contentType: mime)
      }

      // 2. Metadata manifest (last write wins, resolved server-side on updated_at).
      let request = PushRequest(
        clientTime: clock.nowISO(),
        notes: notes.map { n in
          SyncNoteWire(baseUpdatedAt: n.optString("base_updated_at"), id: n.string("id"), title: n.string("title"), content: n.string("content"),
                       isPinned: n.bool("is_pinned"), isPublic: n.bool("is_public"), isDeleted: n.bool("is_deleted"),
                       createdAt: n.string("created_at"), updatedAt: n.string("updated_at"))
        },
        files: files.map { f in
          SyncFilePushWire(id: f.string("id"), name: f.string("name"), ext: f.string("ext"), mimeType: f.string("mime_type"), sizeBytes: f.int("size_bytes"),
                           // Deterministic: the server renders a thumbnail for PDFs on blob upload.
                           hasThumbnail: f.string("mime_type") == "application/pdf",
                           isPinned: f.bool("is_pinned"), isDeleted: f.bool("is_deleted"),
                           createdAt: f.string("created_at"), updatedAt: f.string("updated_at"))
        })
      // Remember, durably and before the manifest leaves the device, that these notes were
      // offered to the server: if the answer is lost, "never acknowledged" no longer means
      // "never sent" (`NotesRepo.hardDeleteNote`). After the blob uploads, so a push that
      // fails there (offline, a missing attachment) marks nothing it did not send.
      try batch(notes.map { ("INSERT OR IGNORE INTO note_push_attempts (id) VALUES (?)", [$0.string("id")]) })
      let response = try await api.fetch(PushResponse.self, "/api/sync/push", method: "POST", body: try JSONEncoder().encode(request))

      // 3. Clear flags, but only on rows unchanged since the snapshot, so an
      //    edit made mid-push keeps its dirty flag and rides the next push.
      var ops: [(sql: String, params: [Any?])] = []
      for n in notes {
        let id = n.string("id"), title = n.string("title"), sentAt = n.string("updated_at")
        let remote = response.notes?.first(where: { $0.id == id })
        // Deleted forever while this push was in flight: the row had no base yet, so
        // `hardDeleteNote` removed it at once, but the server has it now. Put back a
        // hidden tombstone (`NotesRepo.hardDeleteNote`, server-known case) so the delete
        // still reaches the server and the next pull cannot bring the note back. It runs
        // after this row's other ops, which then found no row and did nothing. (The clock
        // is read only for a missing row: the golden fixtures count its ticks.)
        let gone = try db.get("SELECT 1 AS one FROM notes WHERE id = ?", [id]) == nil
        let tombstone = gone ? Self.inFlightPurgeTombstone(n, remote: remote, now: clock.nowISO()) : nil
        defer { if let tombstone { ops.append(tombstone) } }
        guard let remote else {
          ops.append(("UPDATE notes SET dirty = 0, base_updated_at = updated_at WHERE id = ? AND updated_at = ?", [id, sentAt]))
          continue
        }
        let remoteTitle = remote.title ?? ""
        // Keep the losing local text as a normal, syncable note. Never silently
        // discard simultaneous/offline edits, including edits versus deletion.
        let displaced = !n.bool("is_deleted") && (remote.content != n.string("content") || (!remoteTitle.isEmpty && remoteTitle != title) || remote.isDeleted)
        if displaced {
          let ts = clock.nowISO()
          // is_public stays 0: a conflict copy is a new note and must not
          // inherit the original's public web page.
          ops.append(("""
            INSERT INTO notes (id, title, content, is_pinned, is_public, is_deleted, created_at, updated_at, dirty)
            SELECT ?, ?, content, 0, 0, 0, ?, ?, 1 FROM notes WHERE id = ? AND updated_at = ?
            """, [newUUID(), "\(title) (conflict copy \(ts.replacingOccurrences(of: ":", with: "-").replacingOccurrences(of: ".", with: "-")))", ts, ts, id, sentAt]))
        }
        ops.append((
          "UPDATE notes SET title = ?, content = ?, is_pinned = ?, is_public = ?, is_deleted = ?, updated_at = ?, base_updated_at = ?, dirty = 0 WHERE id = ? AND updated_at = ?",
          [remoteTitle.isEmpty ? title : remoteTitle, remote.content, remote.isPinned ? 1 : 0, remote.isPublic ? 1 : 0, remote.isDeleted ? 1 : 0, remote.updatedAt, remote.updatedAt, id, sentAt]))
        // The server now holds exactly what this device sent, so a keystroke made
        // mid-flight builds on that revision: record it (the row stays dirty) or
        // the next push would present the device's own text as a foreign
        // concurrent edit and the server would keep it as a "(conflict copy …)".
        // A displaced row keeps its old base: the competing text must still be
        // preserved when the local edit is retried (WAB-226).
        if !displaced { ops.append(("UPDATE notes SET base_updated_at = ? WHERE id = ? AND updated_at <> ?", [remote.updatedAt, id, sentAt])) }
        // Delete forever: the server answered with the row as it kept it. Deleted: the
        // row stays as a hidden tombstone (dirty = 0, purge_pending = 1) until a pull has
        // passed it. Not deleted: another device's newer edit won, so the note is back
        // with that text and the purge is off (never destroy a newer edit unseen).
        ops.append(("UPDATE notes SET purge_pending = 0 WHERE id = ? AND is_deleted = 0 AND purge_pending = 1", [id]))
      }
      for f in files {
        ops.append(("UPDATE files SET dirty = 0, blob_dirty = 0, has_thumbnail = ? WHERE id = ? AND updated_at = ?",
                    [f.string("mime_type") == "application/pdf" ? 1 : 0, f.string("id"), f.string("updated_at")]))
      }
      try batch(ops)
      // Files (and legacy servers without canonical rows) need a replay when the
      // server rejected a stale write that predates our current pull cursor.
      let staleFiles = response.applied?.files.map { $0 < files.count } ?? false
      let staleNotes = response.notes == nil && (response.applied?.notes.map { $0 < notes.count } ?? false)
      if staleFiles || staleNotes { try NotesSchema.setSyncState(db, Self.cursorKey, "0") }
      onRemoteChange?()
      return true
    } catch {
      fail(error)
      throw error
    }
  }

  /// The tombstone for a note pushed while it was deleted forever (its row is gone).
  /// No-op when the row still exists. If the server already holds the delete, nothing is
  /// left to push (`dirty = 0`); else the tombstone is queued as a delete on top of the
  /// server's revision.
  static func inFlightPurgeTombstone(_ n: Row, remote: SyncNoteWire?, now: String) -> (sql: String, params: [Any?]) {
    let serverDeleted = remote?.isDeleted ?? n.bool("is_deleted")
    let serverAt = remote?.updatedAt ?? n.string("updated_at")
    return ("""
      INSERT INTO notes (id, title, content, is_pinned, is_public, is_deleted, created_at, updated_at, base_updated_at, dirty, purge_pending)
      SELECT ?, ?, ?, 0, 0, 1, ?, ?, ?, ?, 1 WHERE NOT EXISTS (SELECT 1 FROM notes WHERE id = ?)
      """, [n.string("id"), n.string("title"), n.string("content"), n.string("created_at"),
            serverDeleted ? serverAt : now, serverAt, serverDeleted ? 0 : 1, n.string("id")])
  }

  // MARK: - Pull

  private var pulling: Task<Bool, Error>?

  /// Single-flight delta pull; concurrent callers share the running attempt.
  /// Returns true when local rows or blobs changed.
  @discardableResult
  func pull() async throws -> Bool {
    if let pulling { return try await pulling.value }
    let task = Task { try await doPull() }
    pulling = task
    defer { pulling = nil }
    return try await task.value
  }

  private func localDirty(_ table: String, _ id: String) throws -> Bool {
    try db.get("SELECT dirty FROM \(table) WHERE id = ?", [id])?.int("dirty") == 1
  }

  /// Tombstones of notes deleted forever whose delete the server has confirmed.
  private func confirmedPurges() throws -> [String] {
    try db.all("SELECT id FROM notes WHERE purge_pending = 1 AND dirty = 0").map { $0.string("id") }
  }

  private func doPull() async throws -> Bool {
    let cursor = try NotesSchema.syncState(db, Self.cursorKey) ?? "0"
    // Only a tombstone confirmed before this request went out is certainly behind the
    // cursor this pull returns; one confirmed meanwhile waits for the next pull.
    let tombstones = try confirmedPurges()
    status.set(.pulling)
    do {
      let base = baseUrl()
      let resp = try await api.fetch(PullResponse.self, "/api/sync/pull?cursor=\(Self.encodeURIComponent(cursor))")

      // Publish how big this delta is so the UI can show "syncing… 24/126"
      // instead of an unqualified spinner over an empty list.
      let metaTotal = resp.notes.count + resp.files.count
      status.setProgress(0, metaTotal)

      var ops: [(sql: String, params: [Any?])] = []
      var changed = false

      // Notes: local dirty rows win (their edits are still un-pushed).
      for n in resp.notes {
        if try localDirty("notes", n.id) { continue }
        changed = true
        ops.append(("""
          INSERT INTO notes (id, title, content, is_pinned, is_public, is_deleted, created_at, updated_at, base_updated_at, dirty)
          VALUES (?, COALESCE(?, (SELECT title FROM notes WHERE id = ?), \(Titles.nextSql)), ?, ?, ?, ?, ?, ?, ?, 0)
          ON CONFLICT(id) DO UPDATE SET
            title = excluded.title, content = excluded.content, is_pinned = excluded.is_pinned,
            is_public = excluded.is_public,
            is_deleted = excluded.is_deleted, updated_at = excluded.updated_at, base_updated_at = excluded.base_updated_at, dirty = 0,
            purge_pending = 0
          WHERE notes.dirty = 0
            AND (notes.purge_pending = 0 OR (excluded.is_deleted = 0 AND excluded.updated_at > notes.updated_at))
          """, [n.id, NotesRepo.cleanTitle(n.title), n.id, n.content, n.isPinned ? 1 : 0, n.isPublic ? 1 : 0, n.isDeleted ? 1 : 0, n.createdAt, n.updatedAt, n.updatedAt]))
      }

      // Files: metadata rows now; blobs downloaded after the batch.
      struct Fetch { let id: String; let ext: String; let url: String; let thumbnailUrl: String? }
      var blobsToFetch: [Fetch] = []
      var blobsToDrop: [(id: String, ext: String)] = []
      for f in resp.files {
        if try localDirty("files", f.id) { continue }
        changed = true
        let ext = Self.extFromUrl(f.url)
        ops.append(("""
          INSERT INTO files (id, name, ext, mime_type, size_bytes, has_thumbnail, is_pinned, is_deleted, storage_cached, created_at, updated_at, dirty, blob_dirty)
          VALUES (?, ?, ?, ?, ?, ?, ?, ?, 0, ?, ?, 0, 0)
          ON CONFLICT(id) DO UPDATE SET
            name = excluded.name, ext = excluded.ext, mime_type = excluded.mime_type,
            size_bytes = excluded.size_bytes, has_thumbnail = excluded.has_thumbnail,
            is_pinned = excluded.is_pinned, is_deleted = excluded.is_deleted,
            updated_at = excluded.updated_at, dirty = 0, blob_dirty = 0
          WHERE files.dirty = 0 AND files.blob_dirty = 0
          """, [f.id, f.name, ext, f.mimeType, f.sizeBytes, (f.thumbnailUrl ?? "").isEmpty ? 0 : 1, f.isPinned ? 1 : 0, f.isDeleted ? 1 : 0, f.createdAt, f.updatedAt]))
        if f.isDeleted {
          blobsToDrop.append((f.id, ext))
        } else {
          blobsToFetch.append(Fetch(id: f.id, ext: ext, url: f.url, thumbnailUrl: (f.thumbnailUrl ?? "").isEmpty ? nil : f.thumbnailUrl))
        }
      }

      try batch(ops)
      status.setProgress(metaTotal, metaTotal)

      // Best-effort blob cache maintenance (failures just leave storage_cached=0,
      // so the UI falls back to the stable proxy URL, which still works online).
      // Retry uncached attachments even when there is no new server delta. A
      // failed download must not be stranded behind an advanced metadata cursor.
      let uncached = try db.all("SELECT id, ext, has_thumbnail FROM files WHERE storage_cached = 0 AND is_deleted = 0 AND dirty = 0 AND blob_dirty = 0")
      for file in uncached where !blobsToFetch.contains(where: { $0.id == file.string("id") }) {
        let id = file.string("id")
        blobsToFetch.append(Fetch(id: id, ext: file.string("ext"), url: "\(base)/api/files/\(id)/content",
                                  thumbnailUrl: file.bool("has_thumbnail") ? "\(base)/api/files/\(id)/thumbnail" : nil))
      }
      // Blob downloads dominate a cold start; count each one.
      var done = metaTotal
      let total = metaTotal + blobsToFetch.count
      status.setProgress(done, total)
      for b in blobsToDrop {
        if try localDirty("files", b.id) { continue }
        try? blobs.remove(NotePaths.original(b.id, b.ext))
        try? blobs.remove(NotePaths.thumbnail(b.id))
      }
      for b in blobsToFetch {
        status.setProgress(done, total)
        done += 1
        if try localDirty("files", b.id) { continue }
        let originalPath = NotePaths.original(b.id, b.ext)
        if !blobs.has(originalPath) {
          do {
            try await blobs.download(from: b.url, to: originalPath)
            changed = true
            if let thumbnail = b.thumbnailUrl { try await blobs.download(from: thumbnail, to: NotePaths.thumbnail(b.id)) }
            try db.run("UPDATE files SET storage_cached = 1 WHERE id = ? AND dirty = 0", [b.id])
          } catch {
            // leave uncached; retried on the next pull
          }
        } else {
          try db.run("UPDATE files SET storage_cached = 1 WHERE id = ? AND dirty = 0", [b.id])
        }
      }

      // A local edit may have arrived while the request or SQLite batch was in
      // flight. Replay this delta after uploading it instead of losing its remote
      // counterpart. Older servers omit cursor: request full hydration on retry.
      // The cursor and the tombstones go together: once the cursor is past a purged
      // note the server never offers it again, so its row can finally go. A tombstone
      // a newer remote edit has revived (purge_pending = 0 by now) is kept.
      if countPending() == 0, let next = resp.cursor, !next.isEmpty {
        try db.transaction {
          try NotesSchema.setSyncState(db, Self.cursorKey, next)
          for id in tombstones { try db.run("DELETE FROM notes WHERE id = ? AND purge_pending = 1 AND dirty = 0", [id]) }
          try db.run("DELETE FROM note_push_attempts WHERE id NOT IN (SELECT id FROM notes)")
        }
      }
      status.setProgress(total, total)
      if changed { onRemoteChange?() }
      return changed
    } catch {
      fail(error)
      throw error
    }
  }

  // MARK: - Scheduler

  private var syncing: Task<Void, Never>?
  private var pushTimer: Task<Void, Never>?
  private var autoSync: Task<Void, Never>?

  /// Push then pull (launch, foreground, pull-to-refresh, the footer pill).
  /// Publishing local edits first means the final pull also reconciles writes
  /// the server rejected because another device was newer. Never throws: a
  /// failure lands in the status and local changes stay queued for the retry.
  func syncNow() async {
    if let syncing { return await syncing.value }
    let task = Task {
      do {
        try await push()
        try await pull()
        status.markSynced(at: Date(timeIntervalSince1970: Double(clock.nowMs()) / 1000))
        status.set(countPending() > 0 ? .pending : .idle)
      } catch {
        fail(error)
      }
    }
    syncing = task
    await task.value
    syncing = nil
  }

  /// Debounced sync after a local write; coalesces bursts.
  func kickPush() {
    if syncing == nil { status.set(.pending) }
    pushTimer?.cancel()
    pushTimer = Task {
      try? await Task.sleep(for: Self.pushDebounce)
      if Task.isCancelled { return }
      pushTimer = nil
      await syncNow()
    }
  }

  /// Periodic full syncs; runs one immediately.
  func startAutoSync() {
    guard autoSync == nil else { return }
    autoSync = Task {
      while !Task.isCancelled {
        await syncNow()
        try? await Task.sleep(for: Self.autoSyncInterval)
      }
    }
  }

  func stopAutoSync() {
    autoSync?.cancel()
    autoSync = nil
    pushTimer?.cancel()
    pushTimer = nil
  }

  // MARK: - Helpers

  /// Apply many statements atomically (one transaction).
  private func batch(_ ops: [(sql: String, params: [Any?])]) throws {
    if ops.isEmpty { return }
    try db.transaction {
      for op in ops { try db.run(op.sql, op.params) }
    }
  }

  /// The proxy content URL has no extension; recover it from a MinIO-style URL
  /// if present, else "bin" (only affects the local cache filename).
  static func extFromUrl(_ url: String) -> String {
    guard let range = url.range(of: #"original\.([a-z0-9]+)"#, options: [.regularExpression, .caseInsensitive]) else { return "bin" }
    return url[range].dropFirst("original.".count).lowercased()
  }

  /// JavaScript's `encodeURIComponent`.
  static func encodeURIComponent(_ text: String) -> String {
    let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_.!~*'()")
    return text.addingPercentEncoding(withAllowedCharacters: allowed) ?? text
  }
}
