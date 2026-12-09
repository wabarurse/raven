import Foundation
import PencilKit

/// Debug-only diagnostics (never compiled into Release): one line per committed
/// pen stroke and per erase gesture, appended to `Documents/ravenh-stroke-log.txt`
/// so a device test can be read back with
/// `xcrun devicectl device copy from … --domain-type appDataContainer
///  --domain-identifier com.twozero.ravenh --source Documents/ravenh-stroke-log.txt`.
/// Always on in Debug builds; the file is cut back to its newer half past 1 MB.
/// It records numbers only (widths, forces, zooms), never stroke positions.
enum StrokeLog {
  #if DEBUG
  static let enabled = true
  #else
  static let enabled = false
  #endif

  static let fileName = "ravenh-stroke-log.txt"
  static var url: URL? {
    FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first?.appendingPathComponent(fileName)
  }

  /// min / median / max of `values` (0s when empty).
  static func spread(_ values: [CGFloat]) -> (min: CGFloat, median: CGFloat, max: CGFloat) {
    guard !values.isEmpty else { return (0, 0, 0) }
    let s = values.sorted()
    return (s[0], s[s.count / 2], s[s.count - 1])
  }

  /// A stroke's recorded point widths in its drawing's coordinates (its own
  /// transform's scale applied) and its forces.
  static func measure(_ stroke: PKStroke) -> (widths: (min: CGFloat, median: CGFloat, max: CGFloat), forces: (min: CGFloat, median: CGFloat, max: CGFloat)) {
    let t = stroke.transform
    let k = sqrt(abs(t.a * t.d - t.b * t.c))
    return (spread(stroke.path.map { $0.size.width * k }), spread(stroke.path.map(\.force)))
  }

  static func write(_ fields: [(String, String)]) {
    guard enabled, let url else { return }
    let time = ISO8601DateFormatter().string(from: Date())
    let line = ([("t", time)] + fields).map { "\($0.0)=\($0.1)" }.joined(separator: " ") + "\n"
    let fm = FileManager.default
    if let attrs = try? fm.attributesOfItem(atPath: url.path), let size = attrs[.size] as? Int, size > 1_000_000,
       let data = try? Data(contentsOf: url) {
      try? data.suffix(from: data.count / 2).write(to: url, options: .atomic)
    }
    if let handle = try? FileHandle(forWritingTo: url) {
      defer { try? handle.close() }
      _ = try? handle.seekToEnd()
      try? handle.write(contentsOf: Data(line.utf8))
    } else {
      try? Data(line.utf8).write(to: url, options: .atomic)
    }
  }

  static func f(_ v: CGFloat) -> String { String(format: "%.3f", v) }
  static func f3(_ s: (min: CGFloat, median: CGFloat, max: CGFloat)) -> String { "\(f(s.min))/\(f(s.median))/\(f(s.max))" }
}
