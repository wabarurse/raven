import Foundation

/// The rules of the tool row's size presets (pure: the app's `ToolPresets` keeps the values, this decides what a stored list becomes).
public enum SizePresets {
  /// The pen and the eraser each have two sizes.
  public static let count = 2

  /// Exactly two sizes inside `range`: the stored ones; a stored list of more than two (an earlier build kept three) keeps the one in hand and the nearest
  /// other; missing ones come from `defaults`.
  public static func normalised(_ stored: [Double]?, defaults: [Double], keeping selected: Double?, range: ClosedRange<Double>) -> [Double] {
    var list = (stored ?? []).filter { $0.isFinite }.map { min(max($0, range.lowerBound), range.upperBound) }
    if list.count > count {
      let keep = selected.flatMap { s in list.min { abs($0 - s) < abs($1 - s) } } ?? list[0]
      let other = list.filter { $0 != keep }.min { abs($0 - keep) < abs($1 - keep) } ?? list[1]
      list = [keep, other].sorted()
    }
    for fallback in defaults where list.count < count && !list.contains(fallback) { list.append(fallback) }
    while list.count < count { list.append(defaults[list.count]) }
    return Array(list.prefix(count))
  }

  /// Whether a tool's current size is this preset (a slider's float noise does not matter).
  public static func isSelected(_ preset: Double, current: Double) -> Bool { abs(current - preset) <= max(0.05, preset * 0.02) }
}
