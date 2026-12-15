import Foundation

/// The observer pattern's subject half: a list of weakly held observers.
/// Weak so a view that goes away never needs to unsubscribe, and the model
/// never keeps a view alive. Notification is synchronous, on the caller's
/// thread (everything in step 1 runs on the main thread).
///
/// `Observer` is meant to be a class-bound protocol (`DocumentObserver`, `CameraObserver`). Swift
/// does not let `any P` satisfy an `AnyObject` constraint, so the list stores `AnyObject` weakly
/// and casts back on the way out.
public final class ObserverList<Observer> {
  private struct Box { weak var ref: AnyObject? }
  private var boxes: [Box] = []

  public init() {}

  public func add(_ observer: Observer) {
    let ref = observer as AnyObject
    boxes.removeAll { $0.ref == nil }
    if !boxes.contains(where: { $0.ref === ref }) { boxes.append(Box(ref: ref)) }
  }

  public func remove(_ observer: Observer) {
    let ref = observer as AnyObject
    boxes.removeAll { $0.ref == nil || $0.ref === ref }
  }

  public func notify(_ call: (Observer) -> Void) {
    // `boxes` is a value: the loop walks a copy, so an observer may add or remove observers while it is told.
    for box in boxes {
      if let observer = box.ref as? Observer { call(observer) }
    }
  }

  public var count: Int { boxes.filter { $0.ref != nil }.count }
}
