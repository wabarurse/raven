import Foundation

// Handwritten-note sync (the protocol backend/internal/hnotes/sync_service.go
// serves): hydrate on first launch, push dirty state afterwards. Port of
// the deleted Capacitor app's src/hnotes/sync.ts.
//
// Hydration: on first launch (or reinstall) pull the full server snapshot into
// the local store. Per-hnote resumable — a failed hnote is rolled back locally
// and retried on the next launch; already-present ids are skipped (local state
// wins, since the device is the only writer).
//
// Push (single writer): upload dirty blobs first, then commit one full-state
// manifest. The manifest deliberately contains EVERY live row, not just dirty
// ones — partial manifests would break server-side derivations that look
// across rows (the cover key comes from page 0, positions must be a complete
// sequence). Fully idempotent: a retried push after a lost response converges.

struct SnapshotImage: Decodable {
  let id: String
  let x, y, width, height, rotation: Double
  let url: String
  let createdAt, updatedAt: String
}

struct SnapshotPage: Decodable {
  let id: String
  let position: Int
  let drawingUrl, previewUrl, backgroundUrl: String?
  let template: String?
  let images: [SnapshotImage]?
  let createdAt, updatedAt: String
}

struct SnapshotHnote: Decodable {
  let id: String
  let title: String?
  let isPinned: Bool
  let layout: String?
  let createdAt, updatedAt: String
  let pages: [SnapshotPage]?
}

struct Snapshot: Decodable {
  let serverTime: String
  let hnotes: [SnapshotHnote]
}

// The push manifest, field for field what SyncPushRequest (sync_service.go) decodes.
struct ManifestHnote: Encodable {
  let id: String
  let title: String?
  let isPinned: Bool
  let layout: String
  let hasPreview: Bool
  let createdAt, updatedAt: String
}
struct ManifestPage: Encodable {
  let id, hnoteId: String
  let position: Int
  let hasDrawing, hasPreview, hasBackground: Bool
  let template: String
  let createdAt, updatedAt: String
}
struct ManifestImage: Encodable {
  let id, hnoteId, pageId: String
  let x, y, width, height, rotation: Double
  let createdAt, updatedAt: String
}
struct ManifestPageDelete: Encodable { let id: String; let hnoteId: String? }
struct ManifestImageDelete: Encodable { let id: String; let hnoteId: String?; let pageId: String? }
struct ManifestDeletes: Encodable {
  let hnotes: [String]
  let pages: [ManifestPageDelete]
  let images: [ManifestImageDelete]
}
struct Manifest: Encodable {
  let clientTime: String
  let hnotes: [ManifestHnote]
  let pages: [ManifestPage]
  let images: [ManifestImage]
  let deletes: ManifestDeletes
}

struct PushResponse: Decodable { let serverTime: String }
struct RemoteHnotePin: Decodable { let id: String; let isPinned: Bool }

/// Single-flight hydrate and push; the actor serialises the bookkeeping,
/// the database serialises its own queue.
actor HnoteSyncClient {
  let db: SQLiteDatabase
  let blobs: HnoteBlobs
  let api: ApiClient

  private var hydrating: Task<Bool, Error>?
  private var pushing: Task<SyncResult, Error>?

  /// `token` is read per request so a token saved in Settings applies to the
  /// next sync without rebuilding the client; tests inject a fixed one.
  init(db: SQLiteDatabase, blobs: HnoteBlobs, session: URLSession = .shared, token: @escaping @Sendable () -> String? = { ApiTokenStore.read() }) {
    self.db = db
    self.blobs = blobs
    self.api = ApiClient(session: session, token: token)
  }

  // MARK: - Status

  func isHydrated() throws -> Bool {
    try HnoteSchema.syncState(db, "hydrated") == "1"
  }

  var isPushing: Bool { pushing != nil }

  func countPendingChanges() throws -> Int {
    try db.get(HnoteSchema.pendingChangesSql)?.int("n") ?? 0
  }

  func lastPushAt() throws -> String? {
    try HnoteSchema.syncState(db, "last_push_at")
  }

  // MARK: - Hydrate

  /// Resolves true once the store is hydrated (now or previously). Failures are
  /// per-hnote: successful hnotes stay, the flag is only set when every hnote
  /// made it, so the next launch retries just the missing ones.
  func hydrate(_ baseUrl: URL) async throws -> Bool {
    if let running = hydrating { return try await running.value }
    let task = Task<Bool, Error> {
      if try isHydrated() { return true }
      return try await doHydrate(baseUrl)
    }
    hydrating = task
    defer { hydrating = nil }
    return try await task.value
  }

  private func doHydrate(_ baseUrl: URL) async throws -> Bool {
    let snapshot = try await api.fetch(Snapshot.self, baseUrl, "/api/hnotes/sync/snapshot")
    var allSucceeded = true
    for h in snapshot.hnotes {
      // Device already has it — local state wins. That includes a notebook in
      // this device's trash (its row stays until restored or deleted forever):
      // hydrate never brings it back to the library.
      if try db.get("SELECT id FROM hnotes WHERE id = ?", [h.id]) != nil { continue }
      // Deleted here but not pushed yet (offline, failed push): the tombstone
      // is the local state, and the deletion goes up on the next push — never
      // resurrect the notebook from the server copy.
      if try db.get("SELECT id FROM tombstones WHERE entity = 'hnote' AND id = ?", [h.id]) != nil { continue }
      do {
        try await hydrateHnote(h, baseUrl: baseUrl)
      } catch {
        NSLog("[ravenh] hydration failed for hnote %@; will retry next launch: %@", h.id, error.localizedDescription)
        try? db.run("DELETE FROM hnotes WHERE id = ?", [h.id])
        try? blobs.remove(HnotePaths.hnoteDir(h.id))
        allSucceeded = false
      }
    }
    if allSucceeded { try HnoteSchema.setSyncState(db, "hydrated", "1") }
    return allSucceeded
  }

  private func hydrateHnote(_ h: SnapshotHnote, baseUrl: URL) async throws {
    // Snapshot URLs may be our API (token) or presigned object-store URLs (no token).
    let auth = { (remote: URL) in self.api.authHeaders(for: remote, base: baseUrl) }
    // Blobs before rows: a crash mid-download leaves stray files (overwritten
    // on retry) but never a row pointing at a missing blob.
    struct PagePaths { var drawing: String?; var preview: String?; var background: String? }
    var pagePaths: [String: PagePaths] = [:]
    var imagePaths: [String: String] = [:]
    let pages = h.pages ?? []

    for page in pages {
      var paths = PagePaths()
      if let remote = page.drawingUrl.flatMap(URL.init(string:)) {
        paths.drawing = HnotePaths.drawing(h.id, page.id)
        try await blobs.download(remote, rel: paths.drawing!, headers: auth(remote))
      }
      if let remote = page.previewUrl.flatMap(URL.init(string:)) {
        paths.preview = HnotePaths.preview(h.id, page.id)
        try await blobs.download(remote, rel: paths.preview!, headers: auth(remote))
      }
      if let remote = page.backgroundUrl.flatMap(URL.init(string:)) {
        paths.background = HnotePaths.background(h.id, page.id)
        try await blobs.download(remote, rel: paths.background!, headers: auth(remote))
      }
      pagePaths[page.id] = paths
      for image in page.images ?? [] {
        guard let remote = URL(string: image.url) else { continue }
        let rel = HnotePaths.image(h.id, page.id, image.id)
        try await blobs.download(remote, rel: rel, headers: auth(remote))
        imagePaths[image.id] = rel
      }
    }

    let coverPath = pages.min(by: { $0.position < $1.position }).flatMap { pagePaths[$0.id]?.preview }
    let title = h.title?.trimmingCharacters(in: .whitespacesAndNewlines)

    try db.transaction {
      try db.run(
        """
        INSERT OR IGNORE INTO hnotes (id, title, is_pinned, layout, preview_path, created_at, updated_at, dirty)
        VALUES (?, COALESCE(?, \(HnoteSchema.nextTitleSql())), ?, ?, ?, ?, ?, 0)
        """,
        [h.id, title?.isEmpty == false ? title : nil, h.isPinned, h.layout == "infinite" ? "infinite" : "pages", coverPath, h.createdAt, h.updatedAt])
      for page in pages {
        let paths = pagePaths[page.id] ?? PagePaths()
        try db.run(
          """
          INSERT OR IGNORE INTO hnote_pages
            (id, hnote_id, position, drawing_path, preview_path, background_path, template, created_at, updated_at, dirty, drawing_dirty, background_dirty)
          VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, 0, 0, 0)
          """,
          [page.id, h.id, page.position, paths.drawing, paths.preview, paths.background, page.template ?? "blank", page.createdAt, page.updatedAt])
        for image in page.images ?? [] {
          guard let path = imagePaths[image.id] else { continue }
          try db.run(
            """
            INSERT OR IGNORE INTO hnote_page_images
              (id, hnote_page_id, image_path, x, y, width, height, rotation, created_at, updated_at, dirty, image_dirty)
            VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 0, 0)
            """,
            [image.id, page.id, path, image.x, image.y, image.width, image.height, image.rotation, image.createdAt, image.updatedAt])
        }
      }
    }
  }

  // MARK: - Push

  /// Single-flight push; concurrent callers share the running attempt.
  func push(_ baseUrl: URL) async throws -> SyncResult {
    if let running = pushing { return try await running.value }
    let task = Task<SyncResult, Error> {
      let result = try await doPush(baseUrl)
      try await syncBookmarks(baseUrl)
      return result
    }
    pushing = task
    defer { pushing = nil }
    return try await task.value
  }

  private func doPush(_ baseUrl: URL) async throws -> SyncResult {
    // Snapshot state up front: rows written *during* the push keep their dirty
    // flags because the clear step below compares updated_at to this snapshot.
    // Live notebooks only: a trashed one is NOT in the manifest (the server
    // would revive it — its upsert clears deleted_at); its tombstone below
    // soft-deletes it there. Its dirty rows and blobs stay dirty and go up
    // once it is restored (the restore drops the tombstone and re-dirties it).
    let hnotes = try db.all("SELECT * FROM hnotes WHERE deleted_at IS NULL")
    let pages = try db.all("SELECT p.* FROM hnote_pages p JOIN hnotes h ON h.id = p.hnote_id WHERE h.deleted_at IS NULL")
    let images = try db.all(
      "SELECT i.*, p.hnote_id FROM hnote_page_images i JOIN hnote_pages p ON p.id = i.hnote_page_id JOIN hnotes h ON h.id = p.hnote_id WHERE h.deleted_at IS NULL")
    let tombstones = try db.all("SELECT * FROM tombstones")

    let anythingDirty = !tombstones.isEmpty
      || hnotes.contains { $0.bool("dirty") }
      || pages.contains { $0.bool("dirty") || $0.bool("drawing_dirty") || $0.bool("background_dirty") }
      || images.contains { $0.bool("dirty") || $0.bool("image_dirty") }
    if !anythingDirty { return .nothingDirty }

    let base = baseUrl.absoluteString.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    func endpoint(_ path: String) throws -> URL {
      guard let url = URL(string: base + path) else { throw ApiError(status: 0, message: "invalid url \(base)\(path)") }
      return url
    }

    // 1. Dirty blobs first (individually retryable; orphans on failure are
    // harmless — deterministic keys get overwritten on the next attempt).
    for page in pages {
      let blobBase = "/api/hnotes/\(page.string("hnote_id"))/pages/\(page.string("id"))/blobs"
      if page.bool("drawing_dirty"), let drawing = page.optString("drawing_path") {
        try await blobs.upload(try endpoint("\(blobBase)/drawing"), rel: drawing, headers: api.authHeaders())
        if let preview = page.optString("preview_path") { try await blobs.upload(try endpoint("\(blobBase)/preview"), rel: preview, headers: api.authHeaders()) }
      }
      if page.bool("background_dirty"), let background = page.optString("background_path") {
        try await blobs.upload(try endpoint("\(blobBase)/background"), rel: background, headers: api.authHeaders())
      }
    }
    for image in images where image.bool("image_dirty") {
      try await blobs.upload(
        try endpoint("/api/hnotes/\(image.string("hnote_id"))/pages/\(image.string("hnote_page_id"))/blobs/images/\(image.string("id"))"),
        rel: image.string("image_path"), headers: api.authHeaders())
    }

    // 2. Full-state manifest. `layout` rides along for the server's INSERT only —
    // its upsert never changes an existing row's layout.
    let manifest = Manifest(
      clientTime: Timestamps.now(),
      hnotes: hnotes.map { h in
        ManifestHnote(id: h.string("id"), title: h.optString("title"), isPinned: h.bool("is_pinned"), layout: h.optString("layout") ?? "pages",
                      hasPreview: h.optString("preview_path") != nil, createdAt: h.string("created_at"), updatedAt: h.string("updated_at"))
      },
      pages: pages.map { p in
        ManifestPage(id: p.string("id"), hnoteId: p.string("hnote_id"), position: p.int("position"),
                     hasDrawing: p.optString("drawing_path") != nil, hasPreview: p.optString("preview_path") != nil, hasBackground: p.optString("background_path") != nil,
                     template: p.optString("template") ?? "blank", createdAt: p.string("created_at"), updatedAt: p.string("updated_at"))
      },
      images: images.map { i in
        ManifestImage(id: i.string("id"), hnoteId: i.string("hnote_id"), pageId: i.string("hnote_page_id"),
                      x: i.double("x"), y: i.double("y"), width: i.double("width"), height: i.double("height"), rotation: i.double("rotation"),
                      createdAt: i.string("created_at"), updatedAt: i.string("updated_at"))
      },
      deletes: ManifestDeletes(
        hnotes: tombstones.filter { $0.string("entity") == "hnote" }.map { $0.string("id") },
        pages: tombstones.filter { $0.string("entity") == "page" }.map { ManifestPageDelete(id: $0.string("id"), hnoteId: $0.optString("hnote_id")) },
        images: tombstones.filter { $0.string("entity") == "image" }.map { ManifestImageDelete(id: $0.string("id"), hnoteId: $0.optString("hnote_id"), pageId: $0.optString("page_id")) }
      )
    )
    let body = try JSONEncoder().encode(manifest)
    let response = try await api.fetch(PushResponse.self, baseUrl, "/api/hnotes/sync/push", method: "POST", json: body)

    // 3. Success — clear flags, but only on rows unchanged since the snapshot.
    try db.transaction {
      for h in hnotes { try db.run("UPDATE hnotes SET dirty = 0 WHERE id = ? AND updated_at = ?", [h.string("id"), h.string("updated_at")]) }
      for p in pages { try db.run("UPDATE hnote_pages SET dirty = 0, drawing_dirty = 0, background_dirty = 0 WHERE id = ? AND updated_at = ?", [p.string("id"), p.string("updated_at")]) }
      for i in images { try db.run("UPDATE hnote_page_images SET dirty = 0, image_dirty = 0 WHERE id = ? AND updated_at = ?", [i.string("id"), i.string("updated_at")]) }
      for t in tombstones { try db.run("DELETE FROM tombstones WHERE entity = ? AND id = ?", [t.string("entity"), t.string("id")]) }
      try HnoteSchema.setSyncState(db, "last_push_at", response.serverTime)
    }
    return .pushed(serverTime: response.serverTime)
  }

  /// Explicit metadata writes win over stale ink manifests. Offline changes stay
  /// in the outbox; a pull never overwrites a bookmark edited during the request.
  private func syncBookmarks(_ baseUrl: URL) async throws {
    // A trashed notebook's edit waits for its restore (the server answers a
    // PATCH on its soft-deleted row with 404, which would stall every sync).
    let pending = try db.all("SELECT b.* FROM hnote_bookmarks b JOIN hnotes h ON h.id = b.hnote_id WHERE h.deleted_at IS NULL")
    for row in pending {
      let body = try JSONSerialization.data(withJSONObject: ["is_pinned": row.bool("value")])
      _ = try await api.request(baseUrl, "/api/hnotes/\(row.string("hnote_id"))", method: "PATCH", json: body)
      try db.run("DELETE FROM hnote_bookmarks WHERE hnote_id = ? AND revision = ?", [row.string("hnote_id"), row.int("revision")])
    }
    let remote = try await api.fetch([RemoteHnotePin].self, baseUrl, "/api/hnotes")
    try db.transaction {
      for h in remote {
        try db.run(
          "UPDATE hnotes SET is_pinned = ? WHERE id = ? AND NOT EXISTS (SELECT 1 FROM hnote_bookmarks WHERE hnote_id = ?)",
          [h.isPinned, h.id, h.id])
      }
    }
  }

  // MARK: - Schedule

  /// Run one lifecycle step. Deliberately without background tasks: every edit
  /// is already durable on-device, so the server mirror only needs to catch up
  /// when the app is used — on foreground (hydrate if never hydrated, push
  /// pending ink, pull bookmarks) and on background (fire-and-forget push).
  /// Returns true when a pass pulled server data (first hydration) so the
  /// caller can refresh its lists; throws the first failure for status display.
  @discardableResult
  func onAppState(active: Bool, baseUrl: URL) async throws -> Bool {
    if active {
      let wasHydrated = try isHydrated()
      let hydrated = try await hydrate(baseUrl)
      _ = try await push(baseUrl) // includes bookmark pulls even when this device has no ink edits
      return hydrated && !wasHydrated
    } else {
      _ = try await push(baseUrl)
      return false
    }
  }
}
