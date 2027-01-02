import Foundation

/// The limits of every picture sent (the selection, a page), and the way to get under them. The model takes at most 5 MB of base64 a picture.
public enum AskPicture {
  /// The longest side, pixels.
  public static let maximumSide = 2000
  /// The PNG file: 4.93 MB once it is base64.
  public static let maximumPNGBytes = 3_700_000
  /// Below this the writing cannot be read: the picture counts as not available.
  public static let minimumSide = 300

  public struct DoesNotFit: Error {}

  /// Calls `render` with the longest side to draw at, smaller and smaller until the PNG is small enough. Runs off the main thread (and so does `render`);
  /// stops between two tries when its task is cancelled. Throws `DoesNotFit` when even the smallest is too large.
  public static func fit(longSide: Int, maximumBytes: Int = maximumPNGBytes, render: @Sendable (_ longSide: Int) async throws -> Data) async throws -> Data {
    let limit = min(maximumBytes, maximumPNGBytes)
    var side = min(longSide, maximumSide)
    while side >= 1 {
      try Task.checkCancellation()
      let png = try await render(side)
      if isAllowed(png, maximumBytes: limit) { return png }
      if side <= minimumSide { break }
      // The bytes go with the area, roughly.
      let guess = Double(side) * (Double(limit) / Double(max(png.count, 1))).squareRoot() * 0.95
      side = max(Int(min(guess, Double(side) * 0.85)), minimumSide)
    }
    throw DoesNotFit()
  }

  static func isAllowed(_ png: Data, maximumBytes: Int = maximumPNGBytes) -> Bool {
    guard png.count <= maximumBytes, let size = pixelSize(of: png) else { return false }
    return max(size.width, size.height) <= maximumSide
  }

  /// From the PNG's header, without decoding it; nil when it is not a PNG.
  static func pixelSize(of data: Data) -> (width: Int, height: Int)? {
    let bytes = [UInt8](data.prefix(24))
    guard bytes.count == 24, bytes.starts(with: [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]), bytes[12..<16].elementsEqual("IHDR".utf8) else { return nil }
    func word(_ at: Int) -> Int { bytes[at..<(at + 4)].reduce(0) { $0 << 8 | Int($1) } }
    return (word(16), word(20))
  }
}
