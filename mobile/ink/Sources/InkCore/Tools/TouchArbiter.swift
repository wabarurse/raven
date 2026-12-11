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

/// What the arbiter saw of the last run of touches (from the first finger down to the next first finger down),
/// for the HUD: the radii the iPad really reports are what the palm rules are tuned against.
public struct TouchArbiterStatistics: Equatable {
  /// The largest `majorRadius` any finger reported.
  public var largestRadius = 0.0
  /// The most fingers moving the page at once.
  public var mostMoving = 0
  /// Times a finger was taken for a palm by its size, and times a held finger was brought back for a pinch.
  public var palms = 0
  public var revived = 0

  public init() {}
}

/// The palm-rejection and finger-versus-pencil rules, as a state machine over touch events, so they can be
/// tested without a screen. Both recognizers ask it what each touch is for; it is the only place that decides.
///
/// Rules:
///  1. A lone finger (no other finger moving the page or drawing) whose contact radius reaches `palmRadius` is
///     held as a palm: it neither moves the page nor draws.
///  2. Fingers that move the page together (a pinch, a two-finger pan) press, and a pressed thumb reads 41.6
///     points on an iPad: for them, and for a finger landing beside one already moving the page, the palm size is
///     `pinchPalmRadius`. A finger that has been part of a pinch keeps that bar until it lifts (the thumb left
///     after the index lifts goes on panning). Step 3 as first written used `palmRadius` here too: a pinch lost
///     its thumb as it pressed, the zoom stopped and the gesture went on as a one-finger pan.
///  3. A finger held as a palm by rule 1 (a thumb that pressed flat before the index landed) is brought back when
///     another finger lands: the two are a pinch. Not if it ever reached `pinchPalmRadius`, not with "draw with
///     Pencil only" off (a palm resting beside a drawing finger stays a palm), and never a finger
///     the Pencil rule holds (a hand resting between words must not pinch when a second contact lands).
///  4. While a Pencil touch is down every finger that lands is ignored for its whole life, and when the Pencil
///     lands every finger already down is ignored from then on: pans and pinches in progress stop. For `grace`
///     seconds after the Pencil lifts a finger that lands is ignored for its life too (a palm arriving with the
///     hand is not a pan when the grace ends).
///  5. "Draw with Pencil only" (`pencilOnly`, the default): every other finger moves the page.
///  6. With it off: a finger alone draws; when a second finger lands, both move the page (a stroke in progress is
///     the pen tool's to commit: the recognizer tells it), and they keep moving it until they lift.
///  7. With it on, a lone finger the tool in hand claims (`stylusClaim`: a finger on the lasso's selection) is the
///     tool's, not the page's; a second finger landing turns it back into a page mover (rule 2's pinch).
///  8. A lone finger on the selection's menu (`onMenu`) is the menu's (`.menu`), in either mode, before rule 7; a second
///     finger turns it into a page mover too, so a pinch that begins on the menu still zooms.
public final class TouchArbiter {
  public var pencilOnly: Bool
  /// Whether a lone finger at a view point (at a time) belongs to the tool in hand although "pencil only" is on (rule 7).
  public var stylusClaim: ((Vec2, TimeInterval) -> Bool)?
  public let grace: TimeInterval
  public let palmRadius: Double
  public let pinchPalmRadius: Double
  public let observers = ObserverList<TouchArbiterObserver>()
  public private(set) var statistics = TouchArbiterStatistics()

  /// Why a finger is ignored: the Pencil or its grace (for good), or its size (rule 3 may lift that).
  private enum Hold { case pencil, grace, palm }

  private struct Finger {
    var role: TouchRole
    var hold: Hold?
    /// The largest radius it reported.
    var radius: Double
    /// It moved the page together with another finger: rule 2's bar for the rest of its life.
    var pinched = false
  }

  private var fingersByID: [Int: Finger] = [:]
  private var pencilTouches: Set<Int> = []
  private var lastPencilEnd: TimeInterval?

  /// The contact radius (points) from which a lone touch is a palm. iPads report `majorRadius` in steps of about
  /// 10.4 points: a fingertip reads 10-21, a flat finger or a thumb pressing to pan 31, a palm 40 and more. 24
  /// (the first choice) turned every 31-point thumb into a palm, and the simulator's synthesized fingers
  /// (32.7) too, so no finger moved the page at all; a palm that lands before the Pencil is caught by the
  /// Pencil rule as soon as the Pencil lands.
  public static let defaultPalmRadius = 40.0
  /// The palm size for fingers moving the page together: a pinching thumb pressed flat reads 41.6 and can reach
  /// 52 or 62.4; from the step above (72.8) it is a palm.
  public static let defaultPinchPalmRadius = 70.0

  public init(pencilOnly: Bool = true, grace: TimeInterval = 0.4, palmRadius: Double = TouchArbiter.defaultPalmRadius,
              pinchPalmRadius: Double = TouchArbiter.defaultPinchPalmRadius) {
    self.pencilOnly = pencilOnly
    self.grace = grace
    self.palmRadius = palmRadius
    self.pinchPalmRadius = max(pinchPalmRadius, palmRadius)
  }

  public func role(of finger: Int) -> TouchRole { fingersByID[finger]?.role ?? .ignored }

  public func fingers(with role: TouchRole) -> [Int] { fingersByID.filter { $0.value.role == role }.map { $0.key }.sorted() }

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
    for (id, finger) in fingersByID where finger.hold != .pencil {
      if finger.role != .ignored { changed = true }
      fingersByID[id] = Finger(role: .ignored, hold: .pencil, radius: finger.radius, pinched: finger.pinched)
    }
    if changed { observers.notify { $0.touchArbiterDidChangeRoles(self) } }
  }

  public func pencilEnded(_ id: Int, at time: TimeInterval) {
    pencilTouches.remove(id)
    if pencilTouches.isEmpty { lastPencilEnd = time }
  }

  /// A finger landed: its role for now (rules 1-3 may change it while it is down). `onMenu`: it landed on the selection's menu.
  @discardableResult
  public func fingerBegan(_ id: Int, majorRadius: Double, at time: TimeInterval, position: Vec2? = nil, onMenu: Bool = false) -> TouchRole {
    // Both recognizers see every touch and each reports it: the first report decides, the second reads it back.
    if let known = fingersByID[id] { return known.role }
    if fingersByID.isEmpty { statistics = TouchArbiterStatistics() }
    statistics.largestRadius = max(statistics.largestRadius, majorRadius)

    if let hold = pencilHold(at: time) {
      fingersByID[id] = Finger(role: .ignored, hold: hold, radius: majorRadius)
      return .ignored
    }
    let partners = fingersByID.filter { isPartner($0.value) }
    // A finger joining fingers that move the page has rule 2's bar; one landing beside a drawing finger is
    // measured as a lone finger (a palm resting while a finger writes).
    let joinsMovement = pencilOnly ? !partners.isEmpty : partners.values.contains { $0.role == .movement }
    let bar = joinsMovement ? pinchPalmRadius : palmRadius
    if majorRadius >= bar {
      fingersByID[id] = Finger(role: .ignored, hold: .palm, radius: majorRadius)
      statistics.palms += 1
      return .ignored
    }
    if partners.isEmpty {
      var role: TouchRole = pencilOnly ? .movement : .stylus
      if onMenu {
        role = .menu
      } else if pencilOnly, let position, stylusClaim?(position, time) == true {
        role = .stylus
      }
      fingersByID[id] = Finger(role: role, radius: majorRadius)
      noteMoving()
      return role
    }
    // Beside other fingers: every partner (moving, drawing, or held by rule 1) moves the page with it.
    var changed = false
    for (partner, finger) in partners {
      if finger.role != .movement { changed = true }
      if finger.role == .ignored { statistics.revived += 1 }
      fingersByID[partner] = Finger(role: .movement, radius: finger.radius, pinched: true)
    }
    fingersByID[id] = Finger(role: .movement, radius: majorRadius, pinched: true)
    noteMoving()
    if changed { observers.notify { $0.touchArbiterDidChangeRoles(self) } }
    return .movement
  }

  /// A finger moved: a contact that grows to its palm size (rules 1 and 2) is held as a palm from now on.
  public func fingerMoved(_ id: Int, majorRadius: Double) {
    guard var finger = fingersByID[id] else { return }
    statistics.largestRadius = max(statistics.largestRadius, majorRadius)
    finger.radius = max(finger.radius, majorRadius)
    let becomesPalm = finger.role != .ignored && majorRadius >= (finger.pinched ? pinchPalmRadius : palmRadius)
    if becomesPalm {
      finger.role = .ignored
      finger.hold = .palm
      statistics.palms += 1
    }
    fingersByID[id] = finger
    if becomesPalm { observers.notify { $0.touchArbiterDidChangeRoles(self) } }
  }

  public func fingerEnded(_ id: Int) { fingersByID.removeValue(forKey: id) }

  /// Forgets everything (all touches were cancelled).
  public func reset() {
    fingersByID.removeAll()
    pencilTouches.removeAll()
    lastPencilEnd = nil
  }

  // MARK: Rules

  /// Rule 4: why a finger landing now is ignored, if it is.
  private func pencilHold(at time: TimeInterval) -> Hold? {
    if !pencilTouches.isEmpty { return .pencil }
    return isPencilActive(at: time) ? .grace : nil
  }

  /// A finger a new finger pairs with: one that moves or draws, or one held by a suspicion (rule 3).
  private func isPartner(_ finger: Finger) -> Bool {
    switch finger.hold {
    case nil: return finger.role != .ignored
    case .pencil, .grace: return false
    // With fingers drawing, a palm resting beside the drawing finger is the normal case: it stays a palm.
    case .palm: return pencilOnly && finger.radius < pinchPalmRadius
    }
  }

  private func noteMoving() {
    statistics.mostMoving = max(statistics.mostMoving, fingersByID.values.filter { $0.role == .movement }.count)
  }
}
