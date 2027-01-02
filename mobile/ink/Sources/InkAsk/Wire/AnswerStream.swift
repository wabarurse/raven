import Foundation

/// What the answer's stream says, read from the server-sent events of a chat completion (`data: {chunk}` lines, `: comment` heartbeats, `data: [DONE]`).
/// Bytes in, whole events out: it cuts at newlines on the bytes, so a chunk of the connection may end anywhere, inside a multi-byte character too.
struct AnswerStream {
  enum Item: Equatable {
    /// The first chunk's `raven.bubble`: who answers.
    case bubble(name: String, description: String?)
    /// A piece of the answer's text (`choices[0].delta.content`), cut anywhere.
    case content(String)
    /// The server's own error, inside the stream.
    case error(String)
    /// `finish_reason` arrived.
    case finished
    /// `data: [DONE]`.
    case done
  }

  /// Long enough for an answer sent as one event.
  private var splitter = NDJSONSplitter(maximumLineLength: 4 * 1024 * 1024)

  mutating func feed(_ chunk: Data) -> [Item] { splitter.feed(chunk).flatMap(Self.items) }

  mutating func finish() -> [Item] { splitter.finish().map(Self.items) ?? [] }

  private static func items(_ line: Data) -> [Item] {
    guard var text = String(data: line, encoding: .utf8) else { return [] }
    guard text.hasPrefix("data:") else { return [] }   // a comment (": …"), `event:`, `id:`, `retry:`: nothing to read
    text.removeFirst(5)
    text = text.trimmingCharacters(in: .whitespaces)
    if text == "[DONE]" { return [.done] }
    guard let json = JSONValue.parse(Data(text.utf8)), json.object != nil else { return [] }
    if let error = json["error"], error != .null {
      return [.error(error["message"]?.string ?? error.string ?? "orca could not answer")]
    }
    var out: [Item] = []
    if let bubble = json["raven"]?["bubble"], let name = bubble["name"]?.string { out.append(.bubble(name: name, description: bubble["desc"]?.string)) }
    if let choice = json["choices"]?.array?.first {
      if let content = choice["delta"]?["content"]?.string, !content.isEmpty { out.append(.content(content)) }
      if let reason = choice["finish_reason"], reason.string != nil { out.append(.finished) }
    }
    return out
  }
}

/// The answer's text as lines: one op per line (`{"k":"line",…}`, any "id" it carries is the id an `undo` names), `{"k":"say","text":…}` or any line that is not JSON
/// is the short text line. A line that starts like an op and is not one (cut, or broken) is skipped without a word.
struct OpLineReader {
  enum Line: Equatable {
    case op(id: String?, AskOp)
    case text(String)
  }

  private var splitter = NDJSONSplitter()

  mutating func feed(_ content: String) -> [Line] { splitter.feed(Data(content.utf8)).compactMap(Self.line) }

  /// The last line, when the answer ends without a newline.
  mutating func finish() -> [Line] { splitter.finish().flatMap(Self.line).map { [$0] } ?? [] }

  private static func line(_ raw: Data) -> Line? {
    let text = String(decoding: raw, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty, !text.hasPrefix("```") else { return nil }   // a model may fence its lines: the fence is no text
    guard text.hasPrefix("{") else { return .text(text) }
    guard let json = JSONValue.parse(Data(text.utf8)), json.object != nil else { return nil }
    if json["k"]?.string == "say" { return json["text"]?.string.map(Line.text) }
    return .op(id: json["id"]?.string, AskOp(json: json))
  }
}
