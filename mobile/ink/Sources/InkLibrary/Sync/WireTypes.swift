import Foundation

// The JSON of the ink notebooks API (backend/internal/inknotes), field for field.

public struct WirePageRef: Codable, Equatable {
  public var id: String
  public var hash: String
  public init(id: String, hash: String) { self.id = id; self.hash = hash }
}

public struct WireNotebook: Codable, Equatable {
  public var id: String
  public var title: String
  public var bookmarked: Bool
  public var pageCount: Int
  public var coverTone: String
  public var hasCover: Bool
  public var manifestHash: String
  public var pages: [WirePageRef]
  public var assets: [String]
  public var createdAt: Date
  public var editedAt: Date
  public var revision: Int64
  public var baseRevision: Int64
  public var deleted: Bool
  /// The folder the notebook is in (nil: the top of the library). Always sent (null is "the top"); a server from before folders ignores it and does not send it.
  public var folderId: String?

  public init(
    id: String, title: String, bookmarked: Bool = false, pageCount: Int = 1, coverTone: String = "dark", hasCover: Bool = false, manifestHash: String = "",
    pages: [WirePageRef] = [], assets: [String] = [], createdAt: Date, editedAt: Date, revision: Int64 = 0, baseRevision: Int64 = 0, deleted: Bool = false, folderId: String? = nil
  ) {
    self.folderId = folderId
    self.id = id; self.title = title; self.bookmarked = bookmarked; self.pageCount = pageCount; self.coverTone = coverTone; self.hasCover = hasCover
    self.manifestHash = manifestHash; self.pages = pages; self.assets = assets; self.createdAt = createdAt; self.editedAt = editedAt
    self.revision = revision; self.baseRevision = baseRevision; self.deleted = deleted
  }

  /// Tolerant of a field the server leaves out (an older or newer server).
  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    id = try c.decode(String.self, forKey: .id)
    title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
    bookmarked = try c.decodeIfPresent(Bool.self, forKey: .bookmarked) ?? false
    pageCount = try c.decodeIfPresent(Int.self, forKey: .pageCount) ?? 1
    coverTone = try c.decodeIfPresent(String.self, forKey: .coverTone) ?? "dark"
    hasCover = try c.decodeIfPresent(Bool.self, forKey: .hasCover) ?? false
    manifestHash = try c.decodeIfPresent(String.self, forKey: .manifestHash) ?? ""
    pages = try c.decodeIfPresent([WirePageRef].self, forKey: .pages) ?? []
    assets = try c.decodeIfPresent([String].self, forKey: .assets) ?? []
    createdAt = try c.decode(Date.self, forKey: .createdAt)
    editedAt = try c.decode(Date.self, forKey: .editedAt)
    revision = try c.decodeIfPresent(Int64.self, forKey: .revision) ?? 0
    baseRevision = try c.decodeIfPresent(Int64.self, forKey: .baseRevision) ?? 0
    deleted = try c.decodeIfPresent(Bool.self, forKey: .deleted) ?? false
    folderId = try c.decodeIfPresent(String.self, forKey: .folderId)
  }

  enum CodingKeys: String, CodingKey {
    case id, title, bookmarked, pageCount, coverTone, hasCover, manifestHash, pages, assets, createdAt, editedAt, revision, baseRevision, deleted, folderId
  }

  /// `folderId` is written even when it is nil (JSON null): an absent key means "leave the folder alone" to the server.
  public func encode(to encoder: Encoder) throws {
    var c = encoder.container(keyedBy: CodingKeys.self)
    try c.encode(id, forKey: .id)
    try c.encode(title, forKey: .title)
    try c.encode(bookmarked, forKey: .bookmarked)
    try c.encode(pageCount, forKey: .pageCount)
    try c.encode(coverTone, forKey: .coverTone)
    try c.encode(hasCover, forKey: .hasCover)
    try c.encode(manifestHash, forKey: .manifestHash)
    try c.encode(pages, forKey: .pages)
    try c.encode(assets, forKey: .assets)
    try c.encode(createdAt, forKey: .createdAt)
    try c.encode(editedAt, forKey: .editedAt)
    try c.encode(revision, forKey: .revision)
    try c.encode(baseRevision, forKey: .baseRevision)
    try c.encode(deleted, forKey: .deleted)
    try c.encode(folderId, forKey: .folderId)
  }
}

public struct WireFolder: Codable, Equatable {
  public var id: String
  public var parentId: String?
  public var name: String
  public var createdAt: Date
  public var editedAt: Date
  public var revision: Int64
  public var baseRevision: Int64
  public var deleted: Bool
  public var deleteContents: Bool

  public init(id: String, parentId: String? = nil, name: String, createdAt: Date, editedAt: Date, revision: Int64 = 0, baseRevision: Int64 = 0, deleted: Bool = false, deleteContents: Bool = false) {
    self.id = id; self.parentId = parentId; self.name = name; self.createdAt = createdAt; self.editedAt = editedAt
    self.revision = revision; self.baseRevision = baseRevision; self.deleted = deleted; self.deleteContents = deleteContents
  }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    id = try c.decode(String.self, forKey: .id)
    parentId = try c.decodeIfPresent(String.self, forKey: .parentId)
    name = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
    createdAt = try c.decode(Date.self, forKey: .createdAt)
    editedAt = try c.decode(Date.self, forKey: .editedAt)
    revision = try c.decodeIfPresent(Int64.self, forKey: .revision) ?? 0
    baseRevision = try c.decodeIfPresent(Int64.self, forKey: .baseRevision) ?? 0
    deleted = try c.decodeIfPresent(Bool.self, forKey: .deleted) ?? false
    deleteContents = try c.decodeIfPresent(Bool.self, forKey: .deleteContents) ?? false
  }

  enum CodingKeys: String, CodingKey { case id, parentId, name, createdAt, editedAt, revision, baseRevision, deleted, deleteContents }

  /// `parentId` is written even when it is nil (the top of the library).
  public func encode(to encoder: Encoder) throws {
    var c = encoder.container(keyedBy: CodingKeys.self)
    try c.encode(id, forKey: .id)
    try c.encode(parentId, forKey: .parentId)
    try c.encode(name, forKey: .name)
    try c.encode(createdAt, forKey: .createdAt)
    try c.encode(editedAt, forKey: .editedAt)
    try c.encode(revision, forKey: .revision)
    try c.encode(baseRevision, forKey: .baseRevision)
    try c.encode(deleted, forKey: .deleted)
    try c.encode(deleteContents, forKey: .deleteContents)
  }
}

public struct WireFolderResult: Codable, Equatable {
  public var id: String
  public var status: String
  public var revision: Int64
  public var conflict: Bool
  /// The row the server holds when it differs from what was pushed (a suffixed name, a parent that was deleted meanwhile), or the winner of a rejected push.
  public var server: WireFolder?

  public var isApplied: Bool { status == "applied" }

  public init(id: String, status: String, revision: Int64, conflict: Bool = false, server: WireFolder? = nil) {
    self.id = id; self.status = status; self.revision = revision; self.conflict = conflict; self.server = server
  }
}

public struct WirePushRequest: Codable, Equatable {
  public var clientTime: Date
  public var folders: [WireFolder]
  public var notebooks: [WireNotebook]

  public init(clientTime: Date, folders: [WireFolder] = [], notebooks: [WireNotebook] = []) {
    self.clientTime = clientTime; self.folders = folders; self.notebooks = notebooks
  }
}

public struct WirePushResult: Codable, Equatable {
  public var id: String
  /// "applied" or "rejected".
  public var status: String
  public var revision: Int64
  public var conflict: Bool
  public var server: WireNotebook?
  /// The folder the server stored the notebook in (it differs from the pushed one when that folder was deleted meanwhile).
  public var folderId: String?

  public var isApplied: Bool { status == "applied" }

  public init(id: String, status: String, revision: Int64, conflict: Bool, server: WireNotebook? = nil, folderId: String? = nil) {
    self.id = id; self.status = status; self.revision = revision; self.conflict = conflict; self.server = server; self.folderId = folderId
  }
}

public struct WirePushResponse: Codable, Equatable {
  public var results: [WirePushResult]
  public var folderResults: [WireFolderResult]

  public init(results: [WirePushResult] = [], folderResults: [WireFolderResult] = []) { self.results = results; self.folderResults = folderResults }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    results = try c.decodeIfPresent([WirePushResult].self, forKey: .results) ?? []
    folderResults = try c.decodeIfPresent([WireFolderResult].self, forKey: .folderResults) ?? []
  }
}

public struct WireTombstone: Codable, Equatable {
  public var id: String
  public var revision: Int64
  public var editedAt: Date?
}

public struct WirePullResponse: Codable, Equatable {
  public var notebooks: [WireNotebook]
  public var deleted: [WireTombstone]
  /// The folders that changed, flat (the library builds the tree), and the folders deleted; a server from before folders sends neither.
  public var folders: [WireFolder]
  public var deletedFolders: [WireTombstone]
  public var revision: Int64

  public init(notebooks: [WireNotebook] = [], deleted: [WireTombstone] = [], folders: [WireFolder] = [], deletedFolders: [WireTombstone] = [], revision: Int64 = 0) {
    self.notebooks = notebooks; self.deleted = deleted; self.folders = folders; self.deletedFolders = deletedFolders; self.revision = revision
  }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    notebooks = try c.decodeIfPresent([WireNotebook].self, forKey: .notebooks) ?? []
    deleted = try c.decodeIfPresent([WireTombstone].self, forKey: .deleted) ?? []
    folders = try c.decodeIfPresent([WireFolder].self, forKey: .folders) ?? []
    deletedFolders = try c.decodeIfPresent([WireTombstone].self, forKey: .deletedFolders) ?? []
    revision = try c.decodeIfPresent(Int64.self, forKey: .revision) ?? 0
  }
}

/// `{"data": …}`: the server's success envelope.
struct WireEnvelope<T: Decodable>: Decodable { let data: T }

/// `{"code": …, "message": …}`: its error body.
struct WireError: Decodable { let code: String?; let message: String? }

enum WireDates {
  static let fractional: ISO8601DateFormatter = {
    let f = ISO8601DateFormatter()
    f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return f
  }()
  static let plain = ISO8601DateFormatter()

  static func decode(_ text: String) -> Date? { fractional.date(from: text) ?? plain.date(from: text) }
  static func encode(_ date: Date) -> String { fractional.string(from: date) }

  static func decoder() -> JSONDecoder {
    let d = JSONDecoder()
    d.dateDecodingStrategy = .custom { decoder in
      let text = try decoder.singleValueContainer().decode(String.self)
      guard let date = decode(text) else { throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "bad date \(text)")) }
      return date
    }
    return d
  }

  static func encoder() -> JSONEncoder {
    let e = JSONEncoder()
    e.dateEncodingStrategy = .custom { date, encoder in
      var c = encoder.singleValueContainer()
      try c.encode(encode(date))
    }
    return e
  }
}

/// One page picture the server holds: the page, the hash of the page file it was drawn from, its size in bytes.
public struct WirePreview: Codable, Equatable {
  public var pageId: String
  public var hash: String
  public var size: Int

  public init(pageId: String, hash: String, size: Int) {
    self.pageId = pageId
    self.hash = hash
    self.size = size
  }
}
