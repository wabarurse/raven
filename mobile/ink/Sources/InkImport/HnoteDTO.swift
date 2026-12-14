import Foundation

/// The JSON of the server's /api/hnotes sync snapshot (backend/internal/hnotes), field for field: what ravenh stored.
public struct HnoteImageDTO: Decodable, Equatable {
  public var id: String
  /// Fractions of the page's size, top-left anchored (an infinite canvas: of its unit width), rotation in radians.
  public var x: Double
  public var y: Double
  public var width: Double
  public var height: Double
  public var rotation: Double
  public var url: String?

  public init(id: String, x: Double, y: Double, width: Double, height: Double, rotation: Double, url: String?) {
    self.id = id; self.x = x; self.y = y; self.width = width; self.height = height; self.rotation = rotation; self.url = url
  }
}

public struct HnotePageDTO: Decodable, Equatable {
  public var id: String
  public var position: Int
  public var drawingUrl: String?
  public var previewUrl: String?
  public var backgroundUrl: String?
  public var template: String
  public var images: [HnoteImageDTO]
  public var createdAt: Date?
  public var updatedAt: Date?

  enum CodingKeys: String, CodingKey { case id, position, drawingUrl, previewUrl, backgroundUrl, template, images, createdAt, updatedAt }

  public init(id: String, position: Int, drawingUrl: String? = nil, previewUrl: String? = nil, backgroundUrl: String? = nil, template: String = "blank", images: [HnoteImageDTO] = [], createdAt: Date? = nil, updatedAt: Date? = nil) {
    self.id = id; self.position = position; self.drawingUrl = drawingUrl; self.previewUrl = previewUrl; self.backgroundUrl = backgroundUrl
    self.template = template; self.images = images; self.createdAt = createdAt; self.updatedAt = updatedAt
  }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    id = try c.decode(String.self, forKey: .id)
    position = try c.decodeIfPresent(Int.self, forKey: .position) ?? 0
    drawingUrl = try c.decodeIfPresent(String.self, forKey: .drawingUrl)
    previewUrl = try c.decodeIfPresent(String.self, forKey: .previewUrl)
    backgroundUrl = try c.decodeIfPresent(String.self, forKey: .backgroundUrl)
    template = try c.decodeIfPresent(String.self, forKey: .template) ?? "blank"
    images = try c.decodeIfPresent([HnoteImageDTO].self, forKey: .images) ?? []
    createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt)
    updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt)
  }
}

public struct HnoteDTO: Decodable, Equatable {
  public enum Layout: String { case pages, infinite }

  public var id: String
  public var title: String?
  public var isPinned: Bool
  public var layout: String
  public var createdAt: Date
  public var updatedAt: Date
  public var pages: [HnotePageDTO]

  enum CodingKeys: String, CodingKey { case id, title, isPinned, layout, createdAt, updatedAt, pages }

  public init(id: String, title: String? = nil, isPinned: Bool = false, layout: String = "pages", createdAt: Date, updatedAt: Date, pages: [HnotePageDTO] = []) {
    self.id = id; self.title = title; self.isPinned = isPinned; self.layout = layout; self.createdAt = createdAt; self.updatedAt = updatedAt; self.pages = pages
  }

  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    id = try c.decode(String.self, forKey: .id)
    title = try c.decodeIfPresent(String.self, forKey: .title)
    isPinned = try c.decodeIfPresent(Bool.self, forKey: .isPinned) ?? false
    layout = try c.decodeIfPresent(String.self, forKey: .layout) ?? "pages"
    createdAt = try c.decode(Date.self, forKey: .createdAt)
    updatedAt = try c.decode(Date.self, forKey: .updatedAt)
    pages = try c.decodeIfPresent([HnotePageDTO].self, forKey: .pages) ?? []
  }

  public var isInfinite: Bool { layout == Layout.infinite.rawValue }
  /// The pages in the order ravenh showed them (position, then creation, then id).
  public var orderedPages: [HnotePageDTO] {
    pages.sorted { a, b in
      if a.position != b.position { return a.position < b.position }
      if let x = a.createdAt, let y = b.createdAt, x != y { return x < y }
      return a.id < b.id
    }
  }
}

enum ImportDates {
  static let fractional: ISO8601DateFormatter = {
    let f = ISO8601DateFormatter()
    f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return f
  }()
  static let plain = ISO8601DateFormatter()

  static func decoder() -> JSONDecoder {
    let d = JSONDecoder()
    d.dateDecodingStrategy = .custom { decoder in
      let text = try decoder.singleValueContainer().decode(String.self)
      guard let date = fractional.date(from: text) ?? plain.date(from: text) else {
        throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "bad date \(text)"))
      }
      return date
    }
    return d
  }
}
