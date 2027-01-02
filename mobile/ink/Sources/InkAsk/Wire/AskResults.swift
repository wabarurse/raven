import Foundation

public enum DrawFailure: String, Error, Equatable {
  case unsupported
  case outside
  case invalid
}

/// The answer to one draw line, told to the agent in a batch.
public struct DrawResult: Encodable, Equatable {
  public var id: String
  public var ok: Bool
  public var bounds: WireRect?
  public var error: String?

  public static func drawn(id: String, bounds: WireRect) -> DrawResult { DrawResult(id: id, ok: true, bounds: bounds, error: nil) }
  public static func failed(id: String, _ failure: DrawFailure) -> DrawResult { DrawResult(id: id, ok: false, bounds: nil, error: failure.rawValue) }
}

/// One picture sent back for a need. `page` is the page number (0 for an overview sheet); the units are the page's size, so the agent can draw on it;
/// `free` is where that page is empty (at most 5).
public struct PageImage: Encodable, Equatable {
  public var page: Int
  public var png: Data
  public var width: Int
  public var height: Int
  public var unitsWidth: Double
  public var unitsHeight: Double
  public var free: [WireRect]

  public init(page: Int, png: Data, width: Int, height: Int, unitsWidth: Double, unitsHeight: Double, free: [WireRect] = []) {
    self.page = page
    self.png = png
    self.width = width
    self.height = height
    self.unitsWidth = unitsWidth
    self.unitsHeight = unitsHeight
    self.free = Array(free.prefix(5))
  }
}

/// The body of POST /v1/ask/{id}/result for a need.
struct NeedResult: Encodable {
  var id: String
  var ok: Bool
  var images: [PageImage]?
  var error: String?
}

/// The body of POST /v1/ask/{id}/result for draws.
struct DrawBatch: Encodable {
  var draws: [DrawResult]
}

struct OutcomeBody: Encodable {
  var kept: Bool
}
