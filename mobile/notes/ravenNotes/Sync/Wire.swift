import Foundation

// Wire shapes for GET /api/sync/pull and POST /api/sync/push: port of
// the former TypeScript engine's `wire.ts`. Must stay in step with
// backend/internal/sync/types.go.
//
// Note content crosses the wire only through `SyncNoteWire`, so end-to-end
// encryption (plan 2026-11-15, not wired here) has one place to seal and open it.

struct SyncNoteWire: Codable, Equatable {
  var baseUpdatedAt: String?
  var id: String
  var title: String?
  var content: String
  var isPinned: Bool
  /// WAB-45: the note's web page is served only while this is true.
  var isPublic: Bool
  var isDeleted: Bool
  var createdAt: String
  var updatedAt: String

  enum CodingKeys: String, CodingKey { case baseUpdatedAt, id, title, content, isPinned, isPublic, isDeleted, createdAt, updatedAt }

  init(baseUpdatedAt: String?, id: String, title: String?, content: String, isPinned: Bool, isPublic: Bool, isDeleted: Bool, createdAt: String, updatedAt: String) {
    self.baseUpdatedAt = baseUpdatedAt
    self.id = id
    self.title = title
    self.content = content
    self.isPinned = isPinned
    self.isPublic = isPublic
    self.isDeleted = isDeleted
    self.createdAt = createdAt
    self.updatedAt = updatedAt
  }

  /// Lenient like the TypeScript engine: an older server may omit a field.
  init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    baseUpdatedAt = try c.decodeIfPresent(String.self, forKey: .baseUpdatedAt)
    id = try c.decode(String.self, forKey: .id)
    title = try c.decodeIfPresent(String.self, forKey: .title)
    content = try c.decodeIfPresent(String.self, forKey: .content) ?? ""
    isPinned = try c.decodeIfPresent(Bool.self, forKey: .isPinned) ?? false
    isPublic = try c.decodeIfPresent(Bool.self, forKey: .isPublic) ?? false
    isDeleted = try c.decodeIfPresent(Bool.self, forKey: .isDeleted) ?? false
    createdAt = try c.decodeIfPresent(String.self, forKey: .createdAt) ?? ""
    updatedAt = try c.decodeIfPresent(String.self, forKey: .updatedAt) ?? ""
  }

  /// `baseUpdatedAt` is always present (null when the row was never acknowledged).
  func encode(to encoder: Encoder) throws {
    var c = encoder.container(keyedBy: CodingKeys.self)
    try c.encode(id, forKey: .id)
    try c.encode(title ?? "", forKey: .title)
    try c.encode(content, forKey: .content)
    try c.encode(isPinned, forKey: .isPinned)
    try c.encode(isPublic, forKey: .isPublic)
    try c.encode(isDeleted, forKey: .isDeleted)
    try c.encode(createdAt, forKey: .createdAt)
    try c.encode(updatedAt, forKey: .updatedAt)
    try c.encode(baseUpdatedAt, forKey: .baseUpdatedAt)
  }
}

struct SyncFilePullWire: Decodable {
  var id: String
  var name: String
  var mimeType: String
  var sizeBytes: Int
  var url: String
  var thumbnailUrl: String?
  var isPinned: Bool
  var isDeleted: Bool
  var createdAt: String
  var updatedAt: String
}

struct SyncFilePushWire: Encodable {
  var id: String
  var name: String
  var ext: String
  var mimeType: String
  var sizeBytes: Int
  var hasThumbnail: Bool
  var isPinned: Bool
  var isDeleted: Bool
  var createdAt: String
  var updatedAt: String
}

struct PullResponse: Decodable {
  var cursor: String?
  var notes: [SyncNoteWire]
  var files: [SyncFilePullWire]

  enum CodingKeys: String, CodingKey { case cursor, notes, files }

  init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    cursor = try c.decodeIfPresent(String.self, forKey: .cursor)
    notes = try c.decodeIfPresent([SyncNoteWire].self, forKey: .notes) ?? []
    files = try c.decodeIfPresent([SyncFilePullWire].self, forKey: .files) ?? []
  }
}

struct PushRequest: Encodable {
  var clientTime: String
  var notes: [SyncNoteWire]
  var files: [SyncFilePushWire]
}

struct PushResponse: Decodable {
  struct Applied: Decodable {
    var notes: Int?
    var files: Int?
  }
  var applied: Applied?
  /// Canonical rows let a client reconcile a rejected edit immediately. Absent on a legacy server.
  var notes: [SyncNoteWire]?
}
