import Foundation

/// An answer that was received earlier, drawn again: the way a card that comes back (its deletion was undone) gets its ink, and the way a saved card will.
/// The same lines, the same reader and the same draft as a live answer; only the network is missing.
public enum AskAnswerReplay {
  /// Hands every op line of `answer` to `sink`. Returns the answer's short text line, if it had one.
  @discardableResult
  public static func apply(_ answer: String, to sink: AskDrawSink, maximumTextLength: Int = AskClientConfiguration().maximumTextLength) -> String? {
    var reader = OpLineReader()
    var count = 0
    var said: String?
    for line in reader.feed(answer) + reader.finish() {
      switch line {
      case .text(let text): said = text.count > maximumTextLength ? String(text.prefix(maximumTextLength - 1)) + "…" : text
      case .op(let given, let op):
        count += 1
        sink.applyDraw(id: given ?? "o\(count)", op: op)
      }
    }
    return said
  }
}
