import Foundation

/// How the eraser takes ink away.
public enum EraserMode: String, Codable, CaseIterable, Equatable {
  /// The ink under the eraser is cut away and the rest of each stroke stays (the default).
  case precise
  /// A stroke the eraser touches is removed whole.
  case stroke
}

/// What the user chooses about the eraser. `size` is the eraser's DIAMETER in page units: on the page it is the same at every
/// zoom (the ring is drawn through the camera like the ink, so it grows on screen with the zoom and covers the same ink).
public struct EraserConfiguration: Equatable, Codable {
  public var size: Double
  public var mode: EraserMode
  /// After an erase gesture the previous tool comes back into hand (see `EraserAutoDeselect`).
  public var autoDeselect: Bool

  public static let sizeRange = 3.0...150.0
  /// Logarithmic like the pen's thickness: fine control over the small sizes most erasing uses.
  public static let sizeScale = SliderScale.logarithmic(sizeRange)
  public static let `default` = EraserConfiguration(size: 18, mode: .precise)

  public init(size: Double, mode: EraserMode, autoDeselect: Bool = true) {
    self.size = size
    self.mode = mode
    self.autoDeselect = autoDeselect
  }

  /// A saved configuration from before `autoDeselect` existed has no such key: it keeps its size and mode and gets the default.
  public init(from decoder: Decoder) throws {
    let c = try decoder.container(keyedBy: CodingKeys.self)
    size = try c.decode(Double.self, forKey: .size)
    mode = try c.decode(EraserMode.self, forKey: .mode)
    autoDeselect = try c.decodeIfPresent(Bool.self, forKey: .autoDeselect) ?? Self.default.autoDeselect
  }

  public var radius: Double { size / 2 }

  public var sanitized: EraserConfiguration {
    let s = size.isFinite ? min(max(size, Self.sizeRange.lowerBound), Self.sizeRange.upperBound) : Self.default.size
    return EraserConfiguration(size: s, mode: mode, autoDeselect: autoDeselect)
  }
}

public protocol EraserConfigurationObserver: AnyObject {
  func eraserConfigurationDidChange(_ store: EraserConfigurationStore)
}

/// The eraser in hand, kept in `UserDefaults` (none: kept in memory only): a change is saved and the observers are told.
public final class EraserConfigurationStore {
  public static let defaultsKey = "ravenink.eraser.v1"
  private let defaults: UserDefaults?
  private let key: String
  public let observers = ObserverList<EraserConfigurationObserver>()

  public var configuration: EraserConfiguration {
    didSet {
      configuration = configuration.sanitized
      guard configuration != oldValue else { return }
      if let defaults, let data = try? JSONEncoder().encode(configuration) { defaults.set(data, forKey: key) }
      observers.notify { $0.eraserConfigurationDidChange(self) }
    }
  }

  public init(defaults: UserDefaults? = nil, key: String = EraserConfigurationStore.defaultsKey) {
    self.defaults = defaults
    self.key = key
    if let data = defaults?.data(forKey: key), let stored = try? JSONDecoder().decode(EraserConfiguration.self, from: data) {
      configuration = stored.sanitized
    } else {
      configuration = .default
    }
  }
}
