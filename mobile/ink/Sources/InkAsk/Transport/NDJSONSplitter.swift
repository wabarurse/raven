import Foundation

/// Cuts a byte stream into lines at 0x0A. It works on bytes, never on text, so a chunk boundary may fall anywhere, inside a
/// multi-byte character too: a line is decoded only when it is whole.
public struct NDJSONSplitter {
  /// A line longer than this is dropped (the contract allows 16 KB).
  public let maximumLineLength: Int
  private var buffer = Data()
  private var dropping = false
  public private(set) var droppedLines = 0

  public init(maximumLineLength: Int = 64 * 1024) {
    self.maximumLineLength = maximumLineLength
  }

  /// The whole lines the chunk completes, without their newline (and without a closing carriage return); empty lines are skipped.
  public mutating func feed(_ chunk: Data) -> [Data] {
    var lines: [Data] = []
    for byte in chunk {
      if byte == 0x0A {
        if dropping {
          dropping = false
        } else if let line = take() {
          lines.append(line)
        }
        buffer.removeAll(keepingCapacity: true)
      } else if !dropping {
        buffer.append(byte)
        if buffer.count > maximumLineLength {
          dropping = true
          droppedLines += 1
          buffer.removeAll(keepingCapacity: true)
        }
      }
    }
    return lines
  }

  /// What is left when the stream ends without a final newline: a last line, if it is one.
  public mutating func finish() -> Data? {
    defer {
      buffer.removeAll()
      dropping = false
    }
    return dropping ? nil : take()
  }

  private func take() -> Data? {
    var line = buffer
    if line.last == 0x0D { line.removeLast() }
    return line.isEmpty ? nil : line
  }
}
