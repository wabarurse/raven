import Combine
import Foundation
import UIKit

// Pen presets, GoodNotes-style (canvas feedback round 3): colours and stroke
// widths are separate, independent rows. The pen in hand is the selected
// colour × the selected width (of the nib's width set; the highlighter has its
// own). Each row is an observable store persisted as JSON in `UserDefaults`
// (this device's pens, no sync); `NotebookModel` composes them into the active
// tool. Round 2's combined nib + colour + width presets are migrated once.

/// One colour swatch.
struct ColorPreset: Codable, Equatable, Identifiable {
  var id: UUID
  var hex: String

  init(id: UUID = UUID(), hex: String) {
    self.id = id
    self.hex = hex.uppercased()
  }

  /// "white" for a shipped ink, else the hex ("#ff0000").
  var displayName: String {
    CanvasPalette.inks.first { $0.hex.caseInsensitiveCompare(hex) == .orderedSame }?.label ?? hex.lowercased()
  }
}

/// One stroke-width preset (nominal page points at zoom 1, `Pen.width`).
struct WidthPreset: Codable, Equatable, Identifiable {
  var id: UUID
  var width: Double

  init(id: UUID = UUID(), width: Double) {
    self.id = id
    self.width = width
  }

  /// "5 pt", "12.5 pt".
  var displayName: String { String(format: "%g pt", width) }
}

/// What a store persists: the row and which entry is in hand.
struct PresetRow<Item: Codable & Equatable>: Codable, Equatable {
  var items: [Item]
  var selected: UUID?
}

/// Round 2's combined preset (nib + colour + width), read only to migrate
/// `ravenh.toolPresets.v1`.
struct LegacyToolPreset: Codable, Equatable {
  var nib: PenNib
  var colorHex: String
  var width: Double

  static let defaultsKey = "ravenh.toolPresets.v1"

  static func load(from defaults: UserDefaults) -> [LegacyToolPreset]? {
    defaults.data(forKey: defaultsKey).flatMap { try? JSONDecoder().decode([LegacyToolPreset].self, from: $0) }
  }
}

/// Load / save of one `PresetRow` under a key (shared by both stores).
private struct PresetPersistence<Item: Codable & Equatable> {
  let defaults: UserDefaults
  let key: String

  func load() -> PresetRow<Item>? {
    defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(PresetRow<Item>.self, from: $0) }
  }

  func save(_ row: PresetRow<Item>) {
    guard let data = try? JSONEncoder().encode(row) else { return }
    defaults.set(data, forKey: key)
  }
}

// MARK: - Colours

/// The colour swatch row: select, add, edit (the wheel recolours the selected
/// swatch in place), remove. Never empty — the pen always has a colour.
@MainActor
final class ColorPresetStore: ObservableObject {
  nonisolated static let defaultsKey = "ravenh.colorPresets.v1"
  /// Round 2 kept the pen in hand's colour here; read once to pick the first selection.
  nonisolated static let legacyColorKey = "ravenh.color"
  /// Enough for one toolbar row.
  nonisolated static let limit = 12

  /// White first (it reads on the dark page), then the sample's orange, blue, pink.
  static func defaultColors() -> [ColorPreset] {
    ["white", "orange", "blue", "pink"].compactMap { name in
      CanvasPalette.inks.first { $0.label == name }.map { ColorPreset(hex: $0.hex) }
    }
  }

  /// The legacy presets' colours, deduplicated (case-insensitive), in their order.
  static func migratedColors(from legacy: [LegacyToolPreset]) -> [ColorPreset] {
    var seen = Set<String>()
    var colors: [ColorPreset] = []
    for preset in legacy where colors.count < limit && seen.insert(preset.colorHex.uppercased()).inserted {
      colors.append(ColorPreset(hex: preset.colorHex))
    }
    return colors
  }

  @Published private(set) var colors: [ColorPreset]
  @Published private(set) var selectedID: UUID?
  private let persistence: PresetPersistence<ColorPreset>

  /// The highlighter's own swatches (D5: the highlighter keeps its own colour memory).
  nonisolated static let highlighterDefaultsKey = "ravenh.highlighterColorPresets.v1"
  static func highlighterDefaultColors() -> [ColorPreset] {
    ["#FFE45C", "#8CE99A", "#FFA8C5", "#8BD3FF"].map { ColorPreset(hex: $0) }
  }
  /// The highlighter's store: own key, own defaults, no legacy pen migration.
  static func highlighter(defaults: UserDefaults = .standard) -> ColorPresetStore {
    ColorPresetStore(defaults: defaults, key: highlighterDefaultsKey, fallback: highlighterDefaultColors(), migrateLegacy: false)
  }

  init(defaults: UserDefaults = .standard, key: String = ColorPresetStore.defaultsKey,
       fallback: [ColorPreset]? = nil, migrateLegacy: Bool = true) {
    persistence = PresetPersistence(defaults: defaults, key: key)
    if let saved = persistence.load(), !saved.items.isEmpty {
      colors = saved.items
      selectedID = saved.selected
    } else if !migrateLegacy {
      colors = fallback ?? Self.defaultColors()
      selectedID = colors.first?.id
    } else {
      let migrated = LegacyToolPreset.load(from: defaults).map(Self.migratedColors) ?? []
      colors = migrated.isEmpty ? (fallback ?? Self.defaultColors()) : migrated
      // The pen in hand's colour stays in hand (added if it was never saved).
      if let hand = defaults.string(forKey: Self.legacyColorKey).map({ ColorPreset(hex: $0) }) {
        if let match = colors.first(where: { $0.hex == hand.hex }) { selectedID = match.id }
        else if colors.count < Self.limit { colors.append(hand); selectedID = hand.id }
      }
      if !colors.contains(where: { $0.id == selectedID }) { selectedID = colors.first?.id }
      save()
    }
    if !colors.contains(where: { $0.id == selectedID }) { selectedID = colors.first?.id }
  }

  var selected: ColorPreset? { colors.first { $0.id == selectedID } ?? colors.first }
  var selectedHex: String { selected?.hex ?? CanvasPalette.inks[0].hex }
  var isFull: Bool { colors.count >= Self.limit }
  var canRemove: Bool { colors.count > 1 }

  func select(id: UUID) {
    guard colors.contains(where: { $0.id == id }), selectedID != id else { return }
    selectedID = id
    save()
  }

  /// Adds `hex` and selects it — or selects the swatch that already has it.
  /// Nil when the row is full.
  @discardableResult
  func add(hex: String) -> ColorPreset? {
    let preset = ColorPreset(hex: hex)
    if let existing = colors.first(where: { $0.hex == preset.hex }) { select(id: existing.id); return existing }
    guard !isFull else { return nil }
    colors.append(preset)
    selectedID = preset.id
    save()
    return preset
  }

  /// A new swatch near the one in hand (its hue turned until it is not in the
  /// row yet), selected so the wheel edits it next. Nil when the row is full.
  @discardableResult
  func addVariant() -> ColorPreset? {
    guard !isFull else { return nil }
    var hsb = HSB(hex: selectedHex)
    // White / grey has no hue to turn: start from a saturated colour.
    if hsb.saturation < 0.2 { hsb = HSB(hue: 0, saturation: 0.75, brightness: 0.95) }
    for _ in 0..<24 {
      hsb.hue = (hsb.hue + 1.0 / 12).truncatingRemainder(dividingBy: 1)
      if !colors.contains(where: { $0.hex == hsb.hex }) { return add(hex: hsb.hex) }
    }
    return nil
  }

  /// Recolours a swatch in place (the colour wheel on the selected swatch).
  func update(id: UUID, hex: String) {
    guard let index = colors.firstIndex(where: { $0.id == id }) else { return }
    let hex = hex.uppercased()
    guard colors[index].hex != hex else { return }
    colors[index].hex = hex
    save()
  }

  /// Removes a swatch (never the last one); the selection moves to a neighbour.
  func remove(id: UUID) {
    guard canRemove, let index = colors.firstIndex(where: { $0.id == id }) else { return }
    colors.remove(at: index)
    if selectedID == id { selectedID = colors[min(index, colors.count - 1)].id }
    save()
  }

  func resetToDefaults() {
    colors = Self.defaultColors()
    selectedID = colors.first?.id
    save()
  }

  private func save() { persistence.save(PresetRow(items: colors, selected: selectedID)) }
}

// MARK: - Widths

/// A fixed set of stroke widths (thin / medium / thick by default), each
/// editable by slider. The pen nibs share one set; the highlighter has its own.
@MainActor
final class WidthPresetStore: ObservableObject {
  enum Kind: String, CaseIterable {
    case pen
    case highlighter

    init(nib: PenNib) { self = nib == .highlighter ? .highlighter : .pen }

    var defaultsKey: String { "ravenh.widthPresets.\(rawValue).v1" }

    /// Nominal widths. The highlighter's are multiplied by its nib (×3 in PencilKit).
    var defaultWidths: [Double] {
      switch self {
      case .pen: return [2, 5, 10]
      case .highlighter: return [3, 5, 8]
      }
    }
  }

  /// One button per width in the toolbar, like GoodNotes.
  nonisolated static let count = 3
  /// The slider's range (nominal points at zoom 1).
  nonisolated static let widthRange: ClosedRange<Double> = 1...20
  /// Round 2 kept the pen in hand's width here; read once to pick the first selection.
  nonisolated static let legacyWidthKey = "ravenh.strokeWidth"

  nonisolated static func clamped(_ width: Double) -> Double {
    min(max(width, widthRange.lowerBound), widthRange.upperBound)
  }

  /// The legacy presets' widths for this kind, deduplicated and sorted; topped
  /// up from the defaults to `count`, or thinned to smallest / middle / largest.
  static func migratedWidths(from legacy: [LegacyToolPreset], kind: Kind) -> [WidthPreset] {
    var widths: [Double] = []
    func isNew(_ width: Double) -> Bool { !widths.contains { abs($0 - width) < 0.05 } }
    for preset in legacy where Kind(nib: preset.nib) == kind {
      let width = clamped(preset.width)
      if isNew(width) { widths.append(width) }
    }
    widths.sort()
    if widths.count > count { widths = [widths[0], widths[widths.count / 2], widths[widths.count - 1]] }
    for width in kind.defaultWidths where widths.count < count && isNew(width) { widths.append(width) }
    return widths.sorted().map { WidthPreset(width: $0) }
  }

  let kind: Kind
  @Published private(set) var widths: [WidthPreset]
  @Published private(set) var selectedID: UUID?
  private let persistence: PresetPersistence<WidthPreset>

  init(kind: Kind, defaults: UserDefaults = .standard) {
    self.kind = kind
    persistence = PresetPersistence(defaults: defaults, key: kind.defaultsKey)
    if let saved = persistence.load(), saved.items.count == Self.count {
      widths = saved.items
      selectedID = saved.selected
    } else {
      widths = Self.migratedWidths(from: LegacyToolPreset.load(from: defaults) ?? [], kind: kind)
      // The pen in hand keeps (nearly) its width: the nearest preset.
      if kind == .pen, let hand = defaults.object(forKey: Self.legacyWidthKey) as? Double {
        selectedID = widths.min { abs($0.width - hand) < abs($1.width - hand) }?.id
      } else {
        selectedID = widths[widths.count / 2].id
      }
      save()
    }
    if selected == nil { selectedID = widths[widths.count / 2].id }
  }

  var selected: WidthPreset? { widths.first { $0.id == selectedID } }
  var selectedWidth: Double { selected?.width ?? kind.defaultWidths[1] }

  func select(id: UUID) {
    guard widths.contains(where: { $0.id == id }), selectedID != id else { return }
    selectedID = id
    save()
  }

  /// The slider on a width preset (clamped to `widthRange`).
  func update(id: UUID, width: Double) {
    guard let index = widths.firstIndex(where: { $0.id == id }) else { return }
    let width = Self.clamped(width)
    guard widths[index].width != width else { return }
    widths[index].width = width
    save()
  }

  func resetToDefaults() {
    widths = kind.defaultWidths.map { WidthPreset(width: $0) }
    selectedID = widths[widths.count / 2].id
    save()
  }

  private func save() { persistence.save(PresetRow(items: widths, selected: selectedID)) }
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
