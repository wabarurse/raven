import SwiftUI
import InkCore
import InkLibrary

/// The tool row's presets: two sizes for the pen and two for the eraser (each editable: tap the selected one for its slider), and the ink colours (a few to
/// start, "+" adds the colour picked, a long press removes one). Remembered between launches.
final class ToolPresets: ObservableObject {
  static let defaultPenSizes: [Double] = [1.0, 2.2]
  static let defaultEraserSizes: [Double] = [8, 18]
  static let sizeCount = SizePresets.count
  static let maximumColours = 8
  /// White, orange, red, blue, pink, green: the mockup's row (red is the one the UI tests tap).
  static let defaultColours: [UInt32] = [0xF3F3F3, 0xF7B382, 0xFF6B5E, 0x56B8FF, 0xFF85C8, 0x6BDB7C]

  @Published private(set) var colours: [UInt32]
  @Published private(set) var penSizes: [Double]
  @Published private(set) var eraserSizes: [Double]
  private let defaults: UserDefaults
  private let colourKey = "ravenink.colours.v1"
  private let sizeKey = "ravenink.sizes.v1"

  /// `selectedPen` / `selectedEraser`: the size in hand, which survives when a stored list of more than two sizes is cut to two.
  init(defaults: UserDefaults = .standard, selectedPen: Double? = nil, selectedEraser: Double? = nil) {
    self.defaults = defaults
    let saved = (defaults.array(forKey: colourKey) as? [Int])?.map { UInt32($0) } ?? []
    colours = saved.isEmpty ? Self.defaultColours : Array(saved.prefix(Self.maximumColours))
    let stored = (defaults.dictionary(forKey: sizeKey) as? [String: [Double]]) ?? [:]
    penSizes = SizePresets.normalised(stored["pen"], defaults: Self.defaultPenSizes, keeping: selectedPen, range: PenConfiguration.thicknessRange)
    eraserSizes = SizePresets.normalised(stored["eraser"], defaults: Self.defaultEraserSizes, keeping: selectedEraser, range: EraserConfiguration.sizeRange)
  }

  func setPenSize(at index: Int, to value: Double) {
    guard penSizes.indices.contains(index) else { return }
    penSizes[index] = min(max(value, PenConfiguration.thicknessRange.lowerBound), PenConfiguration.thicknessRange.upperBound)
    saveSizes()
  }

  func setEraserSize(at index: Int, to value: Double) {
    guard eraserSizes.indices.contains(index) else { return }
    eraserSizes[index] = min(max(value, EraserConfiguration.sizeRange.lowerBound), EraserConfiguration.sizeRange.upperBound)
    saveSizes()
  }

  func add(_ hex: UInt32) {
    guard !colours.contains(hex), colours.count < Self.maximumColours else { return }
    colours.append(hex)
    saveColours()
  }

  /// The row never goes empty.
  func remove(_ hex: UInt32) {
    guard colours.count > 1 else { return }
    colours.removeAll { $0 == hex }
    saveColours()
  }

  private func saveColours() { defaults.set(colours.map { Int($0) }, forKey: colourKey) }
  private func saveSizes() { defaults.set(["pen": penSizes, "eraser": eraserSizes], forKey: sizeKey) }
}
