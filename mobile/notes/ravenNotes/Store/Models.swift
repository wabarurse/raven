import Foundation

/// A note as the UI sees it (the former TypeScript engine's `types.ts` `Note`). The
/// title is its own column, never part of the Markdown body. "Bookmarked" is
/// stored and synced as `is_pinned` (WAB-233: renaming the column would break
/// sync against a deployed backend).
struct Note: Identifiable, Equatable {
  let id: String
  var title: String
  var content: String
  var isBookmarked: Bool
  /// WAB-45: only a public note has a read-only web page at <public domain>/{id}.
  var isPublic: Bool
  var createdAt: String
  var updatedAt: String

  init(row: Row) {
    id = row.string("id")
    title = row.string("title")
    content = row.string("content")
    isBookmarked = row.bool("is_pinned")
    isPublic = row.bool("is_public")
    createdAt = row.string("created_at")
    updatedAt = row.string("updated_at")
  }
}

/// An attachment (types.ts `FileAsset`). The stable proxy URL is what note
/// Markdown embeds, so it resolves on every device; the local blob cache
/// (`NotePaths`) serves it offline.
struct FileAsset: Identifiable, Equatable {
  let id: String
  var name: String
  var ext: String
  var mimeType: String
  var sizeBytes: Int
  var hasThumbnail: Bool
  var storageCached: Bool
  var isBookmarked: Bool
  var createdAt: String
  var updatedAt: String

  init(row: Row) {
    id = row.string("id")
    name = row.string("name")
    ext = row.string("ext")
    mimeType = row.string("mime_type")
    sizeBytes = row.int("size_bytes")
    hasThumbnail = row.bool("has_thumbnail")
    storageCached = row.bool("storage_cached")
    isBookmarked = row.bool("is_pinned")
    createdAt = row.string("created_at")
    updatedAt = row.string("updated_at")
  }

  func url(base: String) -> String { "\(base)/api/files/\(id)/content" }
  func thumbnailUrl(base: String) -> String? { hasThumbnail ? "\(base)/api/files/\(id)/thumbnail" : nil }
}

/// Canonical blob paths, relative to the store root and identical to the
/// server's MinIO keys (repo.ts `originalRel` / `thumbnailRel`).
enum NotePaths {
  static func original(_ id: String, _ ext: String) -> String { "files/\(id)/original.\(ext.isEmpty ? "bin" : ext)" }
  static func thumbnail(_ id: String) -> String { "files/\(id)/thumbnail.png" }
}

/// What a note write may change (repo.ts `NoteWrite`); nil = leave as is.
struct NoteWrite {
  /// A blank title takes the next default one ("new note (n)").
  var title: String?
  var content: String?
  var isBookmarked: Bool?
  var isPublic: Bool?
}

struct RepoError: Error, LocalizedError {
  let message: String
  var errorDescription: String? { message }
}
