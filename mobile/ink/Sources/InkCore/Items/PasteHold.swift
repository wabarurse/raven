import Foundation
import simd

/// "Paste" is offered by HOLDING a finger on the page (as in ravenh), in any tool, not by a tap: about half a second without moving more
/// than 10 points, with ink on the clipboard, presents the native Paste menu at the held point. The view controller recognizes the hold
/// (a long-press recognizer that runs alongside the page's pan and pinch, so it never blocks them); this is the rule of when a hold counts,
/// pure so it is tested without UIKit.
public enum PasteHold {
  /// How long the finger rests (seconds) and how far it may travel (view points) for the hold to be recognized; travel past it afterwards
  /// takes the menu down again.
  public static let duration = 0.5
  public static let travel = 10.0

  /// Whether a hold that has just been recognized offers "paste".
  /// - It must be ONE finger the arbiter lets act (a palm, a finger held by the Pencil or its grace, and a second finger of a pinch are
  ///   not it): the arbiter's rules decide what is a hand and what is a finger.
  /// - Never while a stroke or an erase is in progress: a tool that is busy with a touch refuses it, except the lasso, whose busy touch is
  ///   only a loop that has not gone anywhere (and whose lift is told not to clear what the hold offered).
  /// - Never while a selection is up (`selectionUp`), on its area or anywhere else: a touch on the area is the selection's (its tap shows its
  ///   own menu), and a finger held elsewhere is as often a thumb holding the iPad as a request; it must not take the selection and its menu
  ///   away. A tap outside clears the selection; a hold then offers paste.
  public static func allows(arbiter: TouchArbiter, at time: TimeInterval, tool: ToolID, toolBusy: Bool, selectionUp: Bool, clipboardHasInk: Bool) -> Bool {
    guard clipboardHasInk, !selectionUp, !arbiter.isPencilActive(at: time) else { return false }
    guard arbiter.fingers(with: .movement).count + arbiter.fingers(with: .stylus).count == 1 else { return false }
    return !toolBusy || tool == .lasso
  }

  /// Whether a hold that has just been recognized may select the picture under it and open its menu: the lasso in hand, ONE finger the arbiter
  /// lets act, no Pencil at work. (Unlike paste, a selection being up does not stop it: the hold may be on a picture beside it.)
  public static func allowsPictureHold(arbiter: TouchArbiter, at time: TimeInterval, tool: ToolID) -> Bool {
    guard tool == .lasso, !arbiter.isPencilActive(at: time) else { return false }
    return arbiter.fingers(with: .movement).count + arbiter.fingers(with: .stylus).count == 1
  }

  /// A held finger that has gone this far from where it was recognized has become a drag: the menu goes away.
  public static func hasMoved(from origin: Vec2, to point: Vec2) -> Bool { simd_distance(origin, point) > travel }
}
