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

  public init(
    id: String, title: String, bookmarked: Bool = false, pageCount: Int = 1, coverTone: String = "dark", hasCover: Bool = false, manifestHash: String = "",
    pages: [WirePageRef] = [], assets: [String] = [], createdAt: Date, editedAt: Date, revision: Int64 = 0, baseRevision: Int64 = 0, deleted: Bool = false
  ) {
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
  }
}

public struct WirePushRequest: Codable, Equatable {
  public var clientTime: Date
  public var notebooks: [WireNotebook]
}

public struct WirePushResult: Codable, Equatable {
  public var id: String
  /// "applied" or "rejected".
  public var status: String
  public var revision: Int64
  public var conflict: Bool
  public var server: WireNotebook?

  public var isApplied: Bool { status == "applied" }
}

public struct WirePushResponse: Codable, Equatable {
  public var results: [WirePushResult]
}

public struct WireTombstone: Codable, Equatable {
  public var id: String
  public var revision: Int64
  public var editedAt: Date?
}

public struct WirePullResponse: Codable, Equatable {
  public var notebooks: [WireNotebook]
  public var deleted: [WireTombstone]
  public var revision: Int64

  public init(notebooks: [WireNotebook] = [], deleted: [WireTombstone] = [], revision: Int64 = 0) {
    self.notebooks = notebooks; self.deleted = deleted; self.revision = revision
  }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    notebooks = try c.decodeIfPresent([WireNotebook].self, forKey: .notebooks) ?? []
    deleted = try c.decodeIfPresent([WireTombstone].self, forKey: .deleted) ?? []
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
