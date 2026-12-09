import Foundation

/// Local-first repository: every read and write hits on-device SQLite + the
/// file blob store — no network anywhere. Port of the deleted Capacitor app's src/hnotes/repo.ts.
///
/// Sync bookkeeping: every write bumps updated_at and sets the relevant dirty
/// flag(s); hard deletes leave a tombstone. The sync client scans these —
/// nothing here talks to the server. Blob writes land before the row that
/// references them. Calls are synchronous and thread-safe (the database runs
/// its own serial queue); call heavy paths from a background task.
final class HnoteRepo {
  let db: SQLiteDatabase
  let blobs: HnoteBlobs
  var randomUUID: () -> String = { UUID().uuidString.lowercased() }

  init(db: SQLiteDatabase, blobs: HnoteBlobs) {
    self.db = db
    self.blobs = blobs
  }

  private var now: String { Timestamps.now() }

  // MARK: - Row mapping

  private func toHnote(_ row: Row) -> Hnote {
    Hnote(
      id: row.string("id"),
      title: row.optString("title"),
      previewUrl: row.optString("preview_path").map { blobs.versionedUrl($0, row.string("updated_at")) },
      isPinned: row.bool("is_pinned"),
      layout: row.optString("layout") == "infinite" ? .infinite : .pages,
      createdAt: row.string("created_at"),
      updatedAt: row.string("updated_at"),
      coverTemplate: row.optString("cover_template"),
      deletedAt: row.optString("deleted_at")
    )
  }

  /// `hnotes.*` plus the first page's template (the cover placeholder).
  private static let hnoteColumns = "h.*, (SELECT template FROM hnote_pages p WHERE p.hnote_id = h.id ORDER BY p.position LIMIT 1) AS cover_template"

  private func toImage(_ row: Row) -> HnotePageImage {
    HnotePageImage(
      id: row.string("id"),
      x: row.double("x"), y: row.double("y"),
      width: row.double("width"), height: row.double("height"),
      rotation: row.double("rotation"),
      // Image bytes are immutable once created — no cache-buster needed.
      url: blobs.url(row.string("image_path")).absoluteString,
      createdAt: row.string("created_at"),
      updatedAt: row.string("updated_at")
    )
  }

  private func toPage(_ row: Row, images: [HnotePageImage]) -> HnotePage {
    HnotePage(
      id: row.string("id"),
      hnoteId: row.string("hnote_id"),
      position: row.int("position"),
      drawingUrl: row.optString("drawing_path").map { blobs.versionedUrl($0, row.string("updated_at")) },
      previewUrl: row.optString("preview_path").map { blobs.versionedUrl($0, row.string("updated_at")) },
      backgroundUrl: row.optString("background_path").map { blobs.versionedUrl($0, row.string("created_at")) },
      template: row.optString("template") ?? "blank",
      images: images,
      createdAt: row.string("created_at"),
      updatedAt: row.string("updated_at")
    )
  }

  // MARK: - Hnotes

  /// The library: live notebooks only (the trash has its own list).
  func listHnotes() throws -> [Hnote] {
    try db.all("SELECT \(Self.hnoteColumns) FROM hnotes h WHERE h.deleted_at IS NULL ORDER BY h.is_pinned DESC, h.updated_at DESC").map(toHnote)
  }

  /// The trash, most recently trashed first (raven's listTrashedNotes).
  func listTrashedHnotes() throws -> [Hnote] {
    try db.all("SELECT \(Self.hnoteColumns) FROM hnotes h WHERE h.deleted_at IS NOT NULL ORDER BY h.deleted_at DESC, h.id").map(toHnote)
  }

  /// Any notebook, trashed or not (`Hnote.isTrashed` tells which).
  func getHnote(_ id: String) throws -> Hnote? {
    try db.get("SELECT \(Self.hnoteColumns) FROM hnotes h WHERE h.id = ?", [id]).map(toHnote)
  }

  /// `layout` is decided here, once: there is deliberately no update path for it.
  @discardableResult
  func createHnote(title: String? = nil, isPinned: Bool = false, layout: HnoteLayout = .pages) throws -> Hnote {
    let id = randomUUID()
    let ts = now
    let trimmed = title?.trimmingCharacters(in: .whitespacesAndNewlines)
    try db.run(
      "INSERT INTO hnotes (id, title, is_pinned, layout, created_at, updated_at, dirty) VALUES (?, COALESCE(?, \(HnoteSchema.nextTitleSql())), ?, ?, ?, ?, 1)",
      [id, trimmed?.isEmpty == false ? trimmed : nil, isPinned, layout.rawValue, ts, ts]
    )
    return try getHnote(id)!
  }

  /// Title and pin only — a notebook's `layout` cannot change after creation.
  @discardableResult
  func updateHnote(_ id: String, title: String?? = nil, isPinned: Bool? = nil) throws -> Hnote? {
    var sets: [String] = []
    var args: [Any?] = []
    if let title {
      sets.append("title = COALESCE(?, \(HnoteSchema.nextTitleSql()))")
      let trimmed = title?.trimmingCharacters(in: .whitespacesAndNewlines)
      args.append(trimmed?.isEmpty == false ? trimmed : nil)
    }
    if let isPinned {
      sets.append("is_pinned = ?")
      args.append(isPinned)
    }
    if sets.isEmpty { return try getHnote(id) }
    try db.transaction {
      try db.run("UPDATE hnotes SET \(sets.joined(separator: ", ")), updated_at = ?, dirty = 1 WHERE id = ?", args + [now, id])
      if let isPinned {
        try db.run(
          """
          INSERT INTO hnote_bookmarks (hnote_id, value) SELECT id, ? FROM hnotes WHERE id = ?
          ON CONFLICT(hnote_id) DO UPDATE SET value = excluded.value, revision = revision + 1
          """, [isPinned, id])
      }
    }
    return try getHnote(id)
  }

  // MARK: - Trash (raven's deleteNote / restoreNote / hardDeleteNote, for notebooks)

  /// Move a notebook to the trash: it leaves the library but keeps its pages,
  /// ink and blobs on the device. The tombstone is the outbox entry — the next
  /// push soft-deletes it on the server (`deletes.hnotes` → `deleted_at`), and
  /// the push leaves the notebook's rows out of the manifest while it is here.
  func trashHnote(_ id: String) throws {
    let ts = now
    try db.transaction {
      guard try db.run("UPDATE hnotes SET deleted_at = ?, updated_at = ? WHERE id = ? AND deleted_at IS NULL", [ts, ts, id]) > 0 else { return }
      try db.run("INSERT OR REPLACE INTO tombstones (entity, id, deleted_at) VALUES ('hnote', ?, ?)", [id, ts])
    }
  }

  /// Bring a trashed notebook back. Its tombstone goes (if the soft delete never
  /// reached the server, the server never hears of it) and the row turns dirty,
  /// so the next push re-sends it with its pages — the server's upsert clears
  /// `deleted_at`. Unpushed ink and bookmark edits from before the trash go up too.
  func restoreHnote(_ id: String) throws {
    try db.transaction {
      guard try db.run("UPDATE hnotes SET deleted_at = NULL, updated_at = ?, dirty = 1 WHERE id = ? AND deleted_at IS NOT NULL", [now, id]) > 0 else { return }
      try db.run("DELETE FROM tombstones WHERE entity = 'hnote' AND id = ?", [id])
    }
  }

  /// Delete every notebook in the trash forever; returns the ids that went.
  @discardableResult
  func emptyTrash() throws -> [String] {
    let ids = try db.all("SELECT id FROM hnotes WHERE deleted_at IS NOT NULL").map { $0.string("id") }
    for id in ids { try deleteHnote(id) }
    return ids
  }

  /// Delete forever (the trash's "delete forever" / "empty trash"): rows and
  /// blobs go, and a tombstone makes sure the server copy is soft-deleted
  /// (re-sending it is a no-op there) and that hydrate never brings it back.
  func deleteHnote(_ id: String) throws {
    try db.transaction {
      try db.run("DELETE FROM hnotes WHERE id = ?", [id]) // pages/images cascade
      // Page/image tombstones are unnecessary: the server soft-deletes the whole hnote.
      try db.run("DELETE FROM tombstones WHERE hnote_id = ?", [id])
      try db.run("INSERT OR REPLACE INTO tombstones (entity, id, deleted_at) VALUES ('hnote', ?, ?)", [id, now])
    }
    try blobs.remove(HnotePaths.hnoteDir(id))
  }

  // MARK: - Pages

  func listPages(_ hnoteId: String) throws -> [HnotePage] {
    let pageRows = try db.all("SELECT * FROM hnote_pages WHERE hnote_id = ? ORDER BY position", [hnoteId])
    if pageRows.isEmpty { return [] }
    let imageRows = try db.all(
      """
      SELECT i.* FROM hnote_page_images i
      JOIN hnote_pages p ON p.id = i.hnote_page_id
      WHERE p.hnote_id = ? ORDER BY i.created_at
      """, [hnoteId])
    var imagesByPage: [String: [HnotePageImage]] = [:]
    for row in imageRows { imagesByPage[row.string("hnote_page_id"), default: []].append(toImage(row)) }
    return pageRows.map { toPage($0, images: imagesByPage[$0.string("id")] ?? []) }
  }

  private func getPageRow(_ pageId: String) throws -> Row? {
    try db.get("SELECT * FROM hnote_pages WHERE id = ?", [pageId])
  }

  func getPage(_ pageId: String) throws -> HnotePage? {
    guard let row = try getPageRow(pageId) else { return nil }
    let images = try db.all("SELECT * FROM hnote_page_images WHERE hnote_page_id = ? ORDER BY created_at", [pageId]).map(toImage)
    return toPage(row, images: images)
  }

  /// Renumber a document's pages 0..n-1, marking only shifted rows dirty.
  private func resequencePages(_ hnoteId: String) throws {
    let rows = try db.all("SELECT id, position FROM hnote_pages WHERE hnote_id = ? ORDER BY position", [hnoteId])
    for (index, row) in rows.enumerated() where row.int("position") != index {
      try db.run("UPDATE hnote_pages SET position = ?, updated_at = ?, dirty = 1 WHERE id = ?", [index, now, row.string("id")])
    }
  }

  /// Keep the hnote's cover preview in lockstep with its first page.
  private func refreshCoverPreview(_ hnoteId: String) throws {
    let first = try db.get("SELECT preview_path FROM hnote_pages WHERE hnote_id = ? ORDER BY position LIMIT 1", [hnoteId])
    try db.run("UPDATE hnotes SET preview_path = ?, updated_at = ?, dirty = 1 WHERE id = ?", [first?.optString("preview_path"), now, hnoteId])
  }

  @discardableResult
  func createPage(_ hnoteId: String, atPosition: Int? = nil, template: String = "blank") throws -> HnotePage {
    let id = randomUUID()
    let ts = now
    try db.transaction {
      let endPosition = (try db.get("SELECT MAX(position) AS max FROM hnote_pages WHERE hnote_id = ?", [hnoteId])?.optInt("max") ?? -1) + 1
      // An infinite note is one canvas: a second page is never created for it.
      if try db.get("SELECT layout FROM hnotes WHERE id = ?", [hnoteId])?.optString("layout") == "infinite", endPosition > 0 {
        throw BlobError(message: "an infinite note has exactly one page")
      }
      let position = atPosition.map { min($0, endPosition) } ?? endPosition
      if position < endPosition {
        try db.run("UPDATE hnote_pages SET position = position + 1, updated_at = ?, dirty = 1 WHERE hnote_id = ? AND position >= ?", [ts, hnoteId, position])
      }
      try db.run(
        "INSERT INTO hnote_pages (id, hnote_id, position, template, created_at, updated_at, dirty) VALUES (?, ?, ?, ?, ?, ?, 1)",
        [id, hnoteId, position, template, ts, ts])
    }
    return try getPage(id)!
  }

  func deletePage(_ pageId: String) throws {
    guard let row = try getPageRow(pageId) else { return }
    let hnoteId = row.string("hnote_id")
    try db.transaction {
      try db.run("DELETE FROM hnote_pages WHERE id = ?", [pageId]) // images cascade
      try db.run("INSERT OR REPLACE INTO tombstones (entity, id, hnote_id, deleted_at) VALUES ('page', ?, ?, ?)", [pageId, hnoteId, now])
      try resequencePages(hnoteId)
      try refreshCoverPreview(hnoteId)
    }
    try blobs.remove(HnotePaths.pageDir(hnoteId, pageId))
  }

  func deletePages(_ pageIds: [String]) throws {
    for id in pageIds { try deletePage(id) }
  }

  /// Persist a page's drawing + preview from freshly exported temp files
  /// (moved, not copied, into the blob store). Disk first, then the row flips
  /// dirty — a crash in between just re-exports on the next save.
  func savePageDrawing(_ pageId: String, drawingTmp: URL, previewTmp: URL) throws {
    guard let row = try getPageRow(pageId) else { return }
    let hnoteId = row.string("hnote_id")
    let drawingPath = HnotePaths.drawing(hnoteId, pageId)
    let previewPath = HnotePaths.preview(hnoteId, pageId)
    try blobs.importFile(from: drawingTmp, rel: drawingPath, copy: false)
    try blobs.importFile(from: previewTmp, rel: previewPath, copy: false)
    try db.transaction {
      try db.run(
        "UPDATE hnote_pages SET drawing_path = ?, preview_path = ?, updated_at = ?, dirty = 1, drawing_dirty = 1 WHERE id = ?",
        [drawingPath, previewPath, now, pageId])
      if row.int("position") == 0 { try refreshCoverPreview(hnoteId) }
    }
  }

  /// Attach an on-device rasterized PDF page (or any image) as the page backdrop.
  func setPageBackground(_ pageId: String, source: URL) throws {
    guard let row = try getPageRow(pageId) else { return }
    let backgroundPath = HnotePaths.background(row.string("hnote_id"), pageId)
    try blobs.importFile(from: source, rel: backgroundPath, copy: false)
    try db.run("UPDATE hnote_pages SET background_path = ?, updated_at = ?, dirty = 1, background_dirty = 1 WHERE id = ?", [backgroundPath, now, pageId])
  }

  /// Set the page's procedural background template (blank/grid, light or dark).
  func setPageTemplate(_ pageId: String, template: String) throws {
    guard try getPageRow(pageId) != nil else { return }
    try db.run("UPDATE hnote_pages SET template = ?, updated_at = ?, dirty = 1 WHERE id = ?", [template, now, pageId])
  }

  /// Rasterized PDF pages (one PNG each) as new pages with backgrounds:
  /// appended, or inserted from `atPosition` on (scanned pages go after the
  /// current page; the pages behind them move down and sync as moved).
  @discardableResult
  func importPdf(_ hnoteId: String, pageImages: [URL], atPosition: Int? = nil) throws -> [HnotePage] {
    var pages: [HnotePage] = []
    for (offset, url) in pageImages.enumerated() {
      let page = try createPage(hnoteId, atPosition: atPosition.map { $0 + offset })
      try setPageBackground(page.id, source: url)
      pages.append(try getPage(page.id) ?? page)
    }
    return pages
  }

  // MARK: - Page images

  @discardableResult
  func addPageImage(_ pageId: String, source: URL, geometry: ImageGeometry) throws -> HnotePageImage? {
    guard let page = try getPageRow(pageId) else { return nil }
    let id = randomUUID()
    let imagePath = HnotePaths.image(page.string("hnote_id"), pageId, id)
    try blobs.importFile(from: source, rel: imagePath, copy: true)
    let ts = now
    try db.run(
      """
      INSERT INTO hnote_page_images (id, hnote_page_id, image_path, x, y, width, height, rotation, created_at, updated_at, dirty, image_dirty)
      VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 1, 1)
      """,
      [id, pageId, imagePath, geometry.x, geometry.y, geometry.width, geometry.height, geometry.rotation, ts, ts])
    try touchPage(pageId)
    return try db.get("SELECT * FROM hnote_page_images WHERE id = ?", [id]).map(toImage)
  }

  func updatePageImage(_ imageId: String, geometry: ImageGeometry) throws {
    try db.run(
      "UPDATE hnote_page_images SET x = ?, y = ?, width = ?, height = ?, rotation = ?, updated_at = ?, dirty = 1 WHERE id = ?",
      [geometry.x, geometry.y, geometry.width, geometry.height, geometry.rotation, now, imageId])
  }

  func deletePageImage(_ imageId: String) throws {
    guard let row = try db.get(
      "SELECT i.*, p.hnote_id FROM hnote_page_images i JOIN hnote_pages p ON p.id = i.hnote_page_id WHERE i.id = ?", [imageId])
    else { return }
    try db.transaction {
      try db.run("DELETE FROM hnote_page_images WHERE id = ?", [imageId])
      try db.run(
        "INSERT OR REPLACE INTO tombstones (entity, id, hnote_id, page_id, deleted_at) VALUES ('image', ?, ?, ?, ?)",
        [imageId, row.string("hnote_id"), row.string("hnote_page_id"), now])
    }
    // Retain immutable bytes for session undo; deleting the page/notebook removes them.
    try touchPage(row.string("hnote_page_id"))
  }

  /// Restore media from native undo. Deleted image bytes remain in this page's
  /// directory, and are uploaded again if a previous deletion already synced.
  func restorePageImages(_ pageId: String, images: [HnoteImageRecord]) throws {
    guard let page = try getPageRow(pageId) else { return }
    let hnoteId = page.string("hnote_id")
    let before = try db.all("SELECT * FROM hnote_page_images WHERE hnote_page_id = ?", [pageId])
    let ids = Set(images.map(\.id))
    let ts = now
    try db.transaction {
      for image in before where !ids.contains(image.string("id")) {
        try db.run("DELETE FROM hnote_page_images WHERE id = ?", [image.string("id")])
        try db.run("INSERT OR REPLACE INTO tombstones (entity, id, hnote_id, page_id, deleted_at) VALUES ('image', ?, ?, ?, ?)", [image.string("id"), hnoteId, pageId, ts])
      }
      for image in images {
        try db.run("DELETE FROM tombstones WHERE entity = 'image' AND id = ?", [image.id])
        try db.run(
          """
          INSERT INTO hnote_page_images (id, hnote_page_id, image_path, x, y, width, height, rotation, created_at, updated_at, dirty, image_dirty)
          VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, 1, 1)
          ON CONFLICT(id) DO UPDATE SET x = excluded.x, y = excluded.y, width = excluded.width, height = excluded.height,
            rotation = excluded.rotation, updated_at = excluded.updated_at, dirty = 1, image_dirty = 1
          """,
          [image.id, pageId, HnotePaths.image(hnoteId, pageId, image.id), image.x, image.y, image.width, image.height, image.rotation, ts, ts])
      }
    }
    try touchPage(pageId)
  }

  private func touchPage(_ pageId: String) throws {
    try db.run("UPDATE hnote_pages SET updated_at = ? WHERE id = ?", [now, pageId])
  }

  // MARK: - Page-manager operations

  func reorderPage(_ pageId: String, to newPosition: Int) throws {
    guard let row = try getPageRow(pageId), row.int("position") != newPosition else { return }
    let hnoteId = row.string("hnote_id")
    let position = row.int("position")
    try db.transaction {
      if newPosition < position {
        try db.run("UPDATE hnote_pages SET position = position + 1, updated_at = ?, dirty = 1 WHERE hnote_id = ? AND position >= ? AND position < ?", [now, hnoteId, newPosition, position])
      } else {
        try db.run("UPDATE hnote_pages SET position = position - 1, updated_at = ?, dirty = 1 WHERE hnote_id = ? AND position > ? AND position <= ?", [now, hnoteId, position, newPosition])
      }
      try db.run("UPDATE hnote_pages SET position = ?, updated_at = ?, dirty = 1 WHERE id = ?", [newPosition, now, pageId])
      try refreshCoverPreview(hnoteId)
    }
  }
}
