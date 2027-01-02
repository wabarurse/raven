import Foundation

/// Fewer colours for a page picture: median cut on a histogram of the page's own pixels (5 bits a channel), so the paper, the ink colours and the
/// anti-aliasing between them keep the values they have (each palette colour is the true average of the pixels that went to it, a flat paper colour comes
/// out exactly). Pure: bytes in, an index plane and a palette out.
enum PictureQuantizer {
  struct Result {
    /// One byte per pixel: an index into `palette`.
    var indices: [UInt8]
    /// r, g, b per entry.
    var palette: [UInt8]
    var count: Int { palette.count / 3 }
  }

  private struct Bin { var key: Int; var count: Int; var r: Int; var g: Int; var b: Int }

  /// `bgra`: the renderer's pixels (blue, green, red, skipped), `count` pixels; `colours` 2...256.
  static func quantize(bgra: [UInt8], colours: Int) -> Result {
    let pixels = bgra.count / 4
    var count = [Int32](repeating: 0, count: 32768)
    var sums = [Int](repeating: 0, count: 32768 * 3)
    bgra.withUnsafeBufferPointer { p in
      for i in 0..<pixels {
        let b = Int(p[i * 4]), g = Int(p[i * 4 + 1]), r = Int(p[i * 4 + 2])
        let key = (r >> 3) << 10 | (g >> 3) << 5 | (b >> 3)
        count[key] += 1
        sums[key * 3] += r; sums[key * 3 + 1] += g; sums[key * 3 + 2] += b
      }
    }
    var bins: [Bin] = []
    for key in 0..<32768 where count[key] > 0 { bins.append(Bin(key: key, count: Int(count[key]), r: sums[key * 3], g: sums[key * 3 + 1], b: sums[key * 3 + 2])) }

    // Split the box with the most pixels along its widest channel at the weighted median, until there are `colours` boxes (or nothing can be split).
    var boxes: [[Bin]] = [bins]
    while boxes.count < colours {
      guard let index = boxes.indices.filter({ boxes[$0].count > 1 }).max(by: { weight(boxes[$0]) < weight(boxes[$1]) }) else { break }
      let box = boxes[index]
      let channel = widestChannel(box)
      let sorted = box.sorted { value($0, channel) < value($1, channel) }
      let half = sorted.reduce(0) { $0 + $1.count } / 2
      var running = 0, cut = 1
      for (i, bin) in sorted.enumerated() {
        running += bin.count
        if running >= half { cut = min(max(i + 1, 1), sorted.count - 1); break }
      }
      boxes[index] = Array(sorted[..<cut])
      boxes.append(Array(sorted[cut...]))
    }

    var palette: [UInt8] = []
    var entries: [(r: Int, g: Int, b: Int)] = []
    for box in boxes {
      let n = box.reduce(0) { $0 + $1.count }
      let r = (box.reduce(0) { $0 + $1.r } + n / 2) / n, g = (box.reduce(0) { $0 + $1.g } + n / 2) / n, b = (box.reduce(0) { $0 + $1.b } + n / 2) / n
      entries.append((r, g, b))
      palette += [UInt8(r), UInt8(g), UInt8(b)]
    }
    // Each histogram bin goes to the nearest palette colour (its own box's, or a neighbour's when that is closer).
    var binToIndex = [UInt8](repeating: 0, count: 32768)
    for bin in bins {
      let r = bin.r / bin.count, g = bin.g / bin.count, b = bin.b / bin.count
      var best = 0, bestDistance = Int.max
      for (i, e) in entries.enumerated() {
        let d = (e.r - r) * (e.r - r) + (e.g - g) * (e.g - g) + (e.b - b) * (e.b - b)
        if d < bestDistance { bestDistance = d; best = i }
      }
      binToIndex[bin.key] = UInt8(best)
    }
    var indices = [UInt8](repeating: 0, count: pixels)
    bgra.withUnsafeBufferPointer { p in
      for i in 0..<pixels {
        let b = Int(p[i * 4]), g = Int(p[i * 4 + 1]), r = Int(p[i * 4 + 2])
        indices[i] = binToIndex[(r >> 3) << 10 | (g >> 3) << 5 | (b >> 3)]
      }
    }
    return Result(indices: indices, palette: palette)
  }

  private static func weight(_ box: [Bin]) -> Int { box.reduce(0) { $0 + $1.count } }

  private static func value(_ bin: Bin, _ channel: Int) -> Int { [bin.r, bin.g, bin.b][channel] / bin.count }

  private static func widestChannel(_ box: [Bin]) -> Int {
    var widest = 0, widestRange = -1
    for channel in 0..<3 {
      let values = box.map { value($0, channel) }
      let range = (values.max() ?? 0) - (values.min() ?? 0)
      if range > widestRange { widestRange = range; widest = channel }
    }
    return widest
  }
}
