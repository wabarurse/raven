import Foundation

/// What the client needs from the pages: one page, or one numbered contact sheet of several.
public struct NeedRequest: Equatable {
  public enum Kind: String { case page, overview }

  public var id: String
  public var kind: Kind
  public var pages: [Int]
  public var width: Int

  public init(id: String, kind: Kind, pages: [Int], width: Int) {
    self.id = id
    self.kind = kind
    self.pages = pages
    self.width = width
  }
}

/// One line of the answer's stream. Decoding never fails for a line that is JSON: an unknown type, or a known one with fields
/// that are missing or of the wrong type, is `.unknown` (it still carries its `n`, so the counter has no hole).
public struct AskLine: Equatable, Decodable {
  public enum Payload: Equatable {
    case queued(ahead: Int)
    case start
    case draw(id: String, op: AskOp)
    case text(String)
    case need(NeedRequest)
    case done(cancelled: Bool)
    case error(message: String)
    case ping
    case unknown
  }

  public var n: Int?
  public var payload: Payload

  public init(n: Int?, payload: Payload) {
    self.n = n
    self.payload = payload
  }

  public init(from decoder: Decoder) throws {
    let json = try JSONValue(from: decoder)
    self.init(json: json)
  }

  public init(json: JSONValue) {
    n = json["n"]?.int
    payload = AskLine.readPayload(json)
  }

  /// One line of bytes, without its newline; nil when it is not a JSON object (garbage is skipped by the client).
  public static func parse(_ data: Data) -> AskLine? {
    guard let value = JSONValue.parse(data), value.object != nil else { return nil }
    return AskLine(json: value)
  }

  private static func readPayload(_ json: JSONValue) -> Payload {
    switch json["t"]?.string {
    case "ping":
      return .ping
    case "queued":
      return .queued(ahead: json["ahead"]?.int ?? 0)
    case "start":
      return .start
    case "draw":
      guard let id = json["id"]?.string, let op = json["op"], op.object != nil else { return .unknown }
      return .draw(id: id, op: AskOp(json: op))
    case "text":
      guard let text = json["text"]?.string else { return .unknown }
      return .text(text)
    case "need":
      guard let id = json["id"]?.string else { return .unknown }
      let kind = json["kind"]?.string.flatMap(NeedRequest.Kind.init(rawValue:)) ?? .page
      let pages = (json["pages"]?.array ?? []).compactMap { $0.int }
      return .need(NeedRequest(id: id, kind: kind, pages: pages, width: json["width"]?.int ?? 1200))
    case "done":
      return .done(cancelled: json["cancelled"]?.bool ?? false)
    case "error":
      return .error(message: json["message"]?.string ?? "the agent failed")
    default:
      return .unknown
    }
  }
}
