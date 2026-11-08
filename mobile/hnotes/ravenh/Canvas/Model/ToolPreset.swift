import Combine
import Foundation
import UIKit

/// A saved pen: nib + colour + width, one tap from the toolbar (GoodNotes'
/// "favourites"). Value type, Codable — the store persists the list as JSON.
struct ToolPreset: Codable, Equatable, Identifiable {
  var id: UUID
  var nib: PenNib
  var colorHex: String
  /// Nominal width in page points at zoom 1 (`Pen.width`).
  var width: Double

  init(id: UUID = UUID(), nib: PenNib, colorHex: String, width: Double) {
    self.id = id
    self.nib = nib
    self.colorHex = colorHex.uppercased()
    self.width = width
  }

  var pen: Pen { Pen(nib: nib, colorHex: colorHex, width: CGFloat(width)) }

  /// Same nib, colour (case-insensitive) and width — what the toolbar marks as selected.
  func matches(_ pen: Pen) -> Bool {
    nib == pen.nib && colorHex.caseInsensitiveCompare(pen.colorHex) == .orderedSame && abs(width - Double(pen.width)) < 0.05
  }
}

/// Factory: the one place presets are made — the shipped defaults and a
/// preset from whatever pen is in hand.
enum ToolPresetFactory {
  /// The toolbar's default nominal width (the old "medium").
  static let defaultWidth: Double = 5
  /// The width slider's range (nominal points at zoom 1).
  static let widthRange: ClosedRange<Double> = 1...20

  /// White first (it reads on the dark page), then the sample's orange, blue, pink.
  static func defaults() -> [ToolPreset] {
    ["white", "orange", "blue", "pink"].compactMap { name in
      CanvasPalette.inks.first { $0.label == name }.map { ToolPreset(nib: .fountain, colorHex: $0.hex, width: defaultWidth) }
    }
  }

  static func preset(from pen: Pen) -> ToolPreset {
    ToolPreset(nib: pen.nib, colorHex: pen.colorHex, width: clampedWidth(Double(pen.width)))
  }

  static func clampedWidth(_ width: Double) -> Double {
    min(max(width, widthRange.lowerBound), widthRange.upperBound)
  }
}

/// The saved presets, observable, persisted as JSON in `UserDefaults` (no
/// sync — they are this device's pens). Injectable defaults + key so tests
/// use a throwaway suite. Removing the last preset is allowed; a store that
/// has never saved starts from `ToolPresetFactory.defaults()`.
@MainActor
final class ToolPresetStore: ObservableObject {
  nonisolated static let defaultsKey = "ravenh.toolPresets.v1"
  /// Enough for one toolbar row.
  nonisolated static let limit = 12

  @Published private(set) var presets: [ToolPreset]
  private let defaults: UserDefaults
  private let key: String

  init(defaults: UserDefaults = .standard, key: String = ToolPresetStore.defaultsKey) {
    self.defaults = defaults
    self.key = key
    if let data = defaults.data(forKey: key), let saved = try? JSONDecoder().decode([ToolPreset].self, from: data) {
      presets = saved
    } else {
      presets = ToolPresetFactory.defaults()
    }
  }

  var isFull: Bool { presets.count >= Self.limit }

  /// Adds `preset` unless an identical pen is already saved (returns that one)
  /// or the row is full (nil).
  @discardableResult
  func add(_ preset: ToolPreset) -> ToolPreset? {
    if let existing = presets.first(where: { $0.matches(preset.pen) }) { return existing }
    guard !isFull else { return nil }
    presets.append(preset)
    save()
    return preset
  }

  func remove(id: UUID) {
    presets.removeAll { $0.id == id }
    save()
  }

  func preset(matching pen: Pen) -> ToolPreset? { presets.first { $0.matches(pen) } }

  func resetToDefaults() {
    presets = ToolPresetFactory.defaults()
    save()
  }

  private func save() {
    guard let data = try? JSONEncoder().encode(presets) else { return }
    defaults.set(data, forKey: key)
  }
}

/// Colour helpers for the wheel: hex ⇄ hue/saturation/brightness.
struct HSB: Equatable {
  var hue: Double
  var saturation: Double
  var brightness: Double

  init(hue: Double, saturation: Double, brightness: Double) {
    self.hue = hue; self.saturation = saturation; self.brightness = brightness
  }

  init(hex: String) {
    var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
    (UIColor(hexString: hex) ?? .white).getHue(&h, saturation: &s, brightness: &b, alpha: &a)
    self.init(hue: Double(h), saturation: Double(s), brightness: Double(b))
  }

  var hex: String {
    let color = UIColor(hue: CGFloat(hue), saturation: CGFloat(saturation), brightness: CGFloat(brightness), alpha: 1)
    var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
    color.getRed(&r, green: &g, blue: &b, alpha: &a)
    func byte(_ v: CGFloat) -> Int { Int((min(max(v, 0), 1) * 255).rounded()) }
    return String(format: "#%02X%02X%02X", byte(r), byte(g), byte(b))
  }
}
