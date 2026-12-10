import Foundation

/// What a touch is for.
public enum TouchRole: Equatable {
  /// It moves the page (pan, pinch).
  case movement
  /// It draws (a finger, with "draw with Pencil only" off).
  case stylus
  /// It does nothing: a palm, a finger that landed while the Pencil was busy.
  case ignored
  /// It is on the selection's menu and alone: the menu's, not the page's. A second finger turns it into a moving one, so a pinch that
  /// begins with one finger on the menu still zooms.
  case menu
}

public protocol TouchArbiterObserver: AnyObject {
  /// The roles of touches that were already down changed (a finger became a pan finger, a palm was ignored).
  func touchArbiterDidChangeRoles(_ arbiter: TouchArbiter)
}

/// The palm-rejection and finger-versus-pencil rules, as a state machine over touch events, so they can be
/// tested without a screen. Both recognizers ask it what each touch is for; it is the only place that decides.
///
/// Rules:
///  1. A touch whose contact radius reaches `palmRadius` points never moves the page or draws, for as long as it lasts.
///  2. While a Pencil touch is down, and for `grace` seconds after it lifts, a finger that lands is ignored for its
///     whole life (a palm that arrives with the hand is not a pan when the grace ends), and when the Pencil lands,
///     every finger already down is ignored from then on: pans and pinches in progress stop.
///  3. "Draw with Pencil only" (`pencilOnly`, the default): every other finger moves the page.
///  4. With it off: a finger alone draws; when a second finger lands, both move the page (a stroke in progress is
///     the pen tool's to commit: the recognizer tells it), and they keep moving it until they lift.
public final class TouchArbiter {
  public var pencilOnly: Bool
  /// Whether a lone finger at a view point (at a time) belongs to the tool in hand although "pencil only" is on (see rule 5).
  public var stylusClaim: ((Vec2, TimeInterval) -> Bool)?
  public let grace: TimeInterval
  public let palmRadius: Double
  public let observers = ObserverList<TouchArbiterObserver>()

  private var roles: [Int: TouchRole] = [:]
  private var pencilTouches: Set<Int> = []
  private var lastPencilEnd: TimeInterval?

  /// The contact radius (points) from which a touch is a palm. iPads report `majorRadius` in steps of about
  /// 10.4 points: a fingertip reads 10-21, a flat finger or a thumb pressing to pan 31, a palm 40 and more. 24
  /// (the first choice) turned every 31-point thumb into a palm, and the simulator's synthesized fingers
  /// (32.7) too, so no finger moved the page at all; a palm that lands before the Pencil is caught by the
  /// grace rule as soon as the Pencil lands.
  public static let defaultPalmRadius = 40.0

  public init(pencilOnly: Bool = true, grace: TimeInterval = 0.4, palmRadius: Double = TouchArbiter.defaultPalmRadius) {
    self.pencilOnly = pencilOnly
    self.grace = grace
    self.palmRadius = palmRadius
  }

  public func role(of finger: Int) -> TouchRole { roles[finger] ?? .ignored }

  public func fingers(with role: TouchRole) -> [Int] { roles.filter { $0.value == role }.map { $0.key }.sorted() }

  /// A Pencil is on the glass, or was a moment ago.
  public func isPencilActive(at time: TimeInterval) -> Bool {
    if !pencilTouches.isEmpty { return true }
    if let end = lastPencilEnd { return time - end < grace }
    return false
  }

  public func pencilBegan(_ id: Int, at time: TimeInterval) {
    guard !pencilTouches.contains(id) else { return }
    pencilTouches.insert(id)
    var changed = false
    for (finger, role) in roles where role != .ignored {
      roles[finger] = .ignored
      changed = true
    }
    if changed { observers.notify { $0.touchArbiterDidChangeRoles(self) } }
  }

  public func pencilEnded(_ id: Int, at time: TimeInterval) {
    pencilTouches.remove(id)
    if pencilTouches.isEmpty { lastPencilEnd = time }
  }

  /// A finger landed: its role for the rest of its life (a finger may be promoted from drawing or the menu to moving). `onMenu`: it landed on
  /// the selection's menu.
  @discardableResult
  public func fingerBegan(_ id: Int, majorRadius: Double, at time: TimeInterval, position: Vec2? = nil, onMenu: Bool = false) -> TouchRole {
    // Both recognizers see every touch and each reports it: the first report decides, the second reads it back.
    if let known = roles[id] { return known }
    if majorRadius >= palmRadius || isPencilActive(at: time) {
      roles[id] = .ignored
      return .ignored
    }
    let others = roles.filter { $0.key != id && $0.value != .ignored }
    if others.isEmpty {
      let role: TouchRole
      if onMenu {
        role = .menu
      } else if pencilOnly {
        // A lone finger moves the page, unless the tool in hand claims it (a finger on the lasso's selection).
        if let position, stylusClaim?(position, time) == true { role = .stylus } else { role = .movement }
      } else {
        role = .stylus
      }
      roles[id] = role
      return role
    }
    // A second finger: every finger that was drawing, or waiting on the menu, moves the page now, together with this one.
    var changed = false
    for (finger, other) in others where other == .stylus || other == .menu {
      roles[finger] = .movement
      changed = true
    }
    roles[id] = .movement
    if changed { observers.notify { $0.touchArbiterDidChangeRoles(self) } }
    return .movement
  }

  /// A moving finger whose contact grew to palm size is a palm from now on.
  public func fingerMoved(_ id: Int, majorRadius: Double) {
    guard let role = roles[id], role != .ignored, majorRadius >= palmRadius else { return }
    roles[id] = .ignored
    observers.notify { $0.touchArbiterDidChangeRoles(self) }
  }

  public func fingerEnded(_ id: Int) { roles.removeValue(forKey: id) }

  /// Forgets everything (all touches were cancelled).
  public func reset() {
    roles.removeAll()
    pencilTouches.removeAll()
    lastPencilEnd = nil
  }
}
