import SwiftUI
import InkCore

/// The three widths and the ink colours of the tool row. Widths are fixed per tool (thin, medium, thick); colours are the owner's list (a few to start,
/// "+" adds the colour picked, a long press removes one) and are remembered between launches.
final class ToolPresets: ObservableObject {
  static let penWidths: [Double] = [1.0, 2.2, 4.5]
  static let eraserSizes: [Double] = [8, 18, 40]
  static let maximumColours = 10
  /// White, orange, red, blue, pink, green: the mockup's row (red is the one the UI tests tap).
  static let defaultColours: [UInt32] = [0xF3F3F3, 0xF7B382, 0xFF6B5E, 0x56B8FF, 0xFF85C8, 0x6BDB7C]

  @Published private(set) var colours: [UInt32]
  private let defaults: UserDefaults
  private let key = "ravenink.colours.v1"

  init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
    let saved = (defaults.array(forKey: key) as? [Int])?.map { UInt32($0) } ?? []
    colours = saved.isEmpty ? Self.defaultColours : saved
  }

  func add(_ hex: UInt32) {
    guard !colours.contains(hex), colours.count < Self.maximumColours else { return }
    colours.append(hex)
    save()
  }

  /// The row never goes empty.
  func remove(_ hex: UInt32) {
    guard colours.count > 1 else { return }
    colours.removeAll { $0 == hex }
    save()
  }

  private func save() { defaults.set(colours.map { Int($0) }, forKey: key) }
}
