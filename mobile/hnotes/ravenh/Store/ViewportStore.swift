import Foundation

/// Where an infinite canvas was looking: the canvas point (natural
/// coordinates) under the centre of the screen and the baked zoom.
struct CanvasViewport: Equatable {
  var centerX: Double
  var centerY: Double
  var zoom: Double

  var isValid: Bool { centerX.isFinite && centerY.isFinite && zoom.isFinite && zoom > 0 }
}

/// The last viewport of each infinite notebook, remembered on THIS device only
/// (UserDefaults keyed by hnote id). Deliberately not part of the synced
/// schema: where you were looking on a phone is not something the server or
/// another device needs, and the synced tables stay exactly as `store.ts` has
/// them. Dropped with the notebook and by `-RAVENH_RESET 1`.
struct ViewportStore {
  static let keyPrefix = "ravenh.viewport."

  let defaults: UserDefaults

  init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
  }

  func load(_ hnoteId: String) -> CanvasViewport? {
    guard let raw = defaults.dictionary(forKey: Self.key(hnoteId)) else { return nil }
    guard let x = raw["x"] as? Double, let y = raw["y"] as? Double, let zoom = raw["zoom"] as? Double else { return nil }
    let viewport = CanvasViewport(centerX: x, centerY: y, zoom: zoom)
    return viewport.isValid ? viewport : nil
  }

  func save(_ viewport: CanvasViewport, for hnoteId: String) {
    guard viewport.isValid else { return }
    defaults.set(["x": viewport.centerX, "y": viewport.centerY, "zoom": viewport.zoom], forKey: Self.key(hnoteId))
  }

  func forget(_ hnoteId: String) {
    defaults.removeObject(forKey: Self.key(hnoteId))
  }

  /// Every remembered viewport (a reset launch, which wipes the notebooks too).
  func removeAll() {
    for key in defaults.dictionaryRepresentation().keys where key.hasPrefix(Self.keyPrefix) {
      defaults.removeObject(forKey: key)
    }
  }

  private static func key(_ hnoteId: String) -> String { keyPrefix + hnoteId }
}
