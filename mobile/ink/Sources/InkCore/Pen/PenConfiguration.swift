import Foundation

/// What the user chooses about the pen. Thickness is in PAGE units (never multiplied by zoom: a line is
/// the same width on the page at every zoom). Sensitivity and sharpness are 0...1 (see `ForceResponseCurve`
/// and `TipTaper` for what the numbers mean).
public struct PenConfiguration: Equatable, Codable {
  /// The width of a normal stroke (neutral force), page units: the line's diameter.
  public var thickness: Double
  public var colorPacked: UInt32
  public var pressureSensitivity: Double
  public var tipSharpness: Double

  public static let thicknessRange = 0.1...5.0
  /// The thickness slider. Linear: on 0.1...5 the 1-3 units most writing uses already have 41 % of the travel (a logarithmic
  /// scale, which step 4 used for the old 0.4...16, would give them 28 % and spend 59 % on hairlines under 1).
  public static let thicknessScale = SliderScale.linear(thicknessRange)
  public static let `default` = PenConfiguration(thickness: 2.2, colorPacked: InkColor(hex: 0xF3F3F3).packed, pressureSensitivity: 0.5, tipSharpness: 0.35)

  public init(thickness: Double, colorPacked: UInt32, pressureSensitivity: Double, tipSharpness: Double) {
    self.thickness = thickness
    self.colorPacked = colorPacked
    self.pressureSensitivity = pressureSensitivity
    self.tipSharpness = tipSharpness
  }

  public var color: InkColor {
    get { InkColor(packed: colorPacked) }
    set { colorPacked = newValue.packed }
  }

  /// The values clamped into their ranges (what a corrupt or hand-edited preference becomes).
  public var sanitized: PenConfiguration {
    func unit(_ v: Double) -> Double { v.isFinite ? min(max(v, 0), 1) : 0 }
    let t = thickness.isFinite ? min(max(thickness, Self.thicknessRange.lowerBound), Self.thicknessRange.upperBound) : Self.default.thickness
    return PenConfiguration(thickness: t, colorPacked: colorPacked, pressureSensitivity: unit(pressureSensitivity), tipSharpness: unit(tipSharpness))
  }

  public var taper: TipTaper { TipTaper(sharpness: tipSharpness, thickness: thickness) }
  public var curve: PressureCurve { PressureCurveFactory.make(sensitivity: pressureSensitivity) }
}

public protocol PenConfigurationObserver: AnyObject {
  func penConfigurationDidChange(_ store: PenConfigurationStore)
}

/// The pen in hand, kept in `UserDefaults`: a change is saved and the observers (the toolbar) are told.
public final class PenConfigurationStore {
  public static let defaultsKey = "ravenink.pen.v1"
  private let defaults: UserDefaults
  private let key: String
  public let observers = ObserverList<PenConfigurationObserver>()

  public var configuration: PenConfiguration {
    didSet {
      configuration = configuration.sanitized
      guard configuration != oldValue else { return }
      if let data = try? JSONEncoder().encode(configuration) { defaults.set(data, forKey: key) }
      observers.notify { $0.penConfigurationDidChange(self) }
    }
  }

  public init(defaults: UserDefaults = .standard, key: String = PenConfigurationStore.defaultsKey) {
    self.defaults = defaults
    self.key = key
    if let data = defaults.data(forKey: key), let stored = try? JSONDecoder().decode(PenConfiguration.self, from: data) {
      configuration = stored.sanitized
    } else {
      configuration = .default
    }
  }
}

public protocol InkPreferencesObserver: AnyObject {
  func inkPreferencesDidChange(_ preferences: InkPreferences)
}

/// The other persisted settings of the input: "draw with pencil only" (default on: fingers only move the
/// page; off lets one finger draw, two still move).
public final class InkPreferences {
  public static let pencilOnlyKey = "ravenink.pencilOnly"
  private let defaults: UserDefaults
  public let observers = ObserverList<InkPreferencesObserver>()

  public var drawWithPencilOnly: Bool {
    didSet {
      guard drawWithPencilOnly != oldValue else { return }
      defaults.set(drawWithPencilOnly, forKey: Self.pencilOnlyKey)
      observers.notify { $0.inkPreferencesDidChange(self) }
    }
  }

  public init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
    drawWithPencilOnly = defaults.object(forKey: Self.pencilOnlyKey) == nil ? true : defaults.bool(forKey: Self.pencilOnlyKey)
  }
}
