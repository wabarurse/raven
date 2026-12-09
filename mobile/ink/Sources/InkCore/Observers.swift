import Foundation

/// The observer pattern's subject half: a list of weakly held observers.
/// Weak so a view that goes away never needs to unsubscribe, and the model
/// never keeps a view alive. Notification is synchronous, on the caller's
/// thread (everything in step 1 runs on the main thread).
public final class ObserverList<Observer: AnyObject> {
  private struct Box { weak var observer: Observer? }
  private var boxes: [Box] = []

  public init() {}

  public func add(_ observer: Observer) {
    boxes.removeAll { $0.observer == nil }
    if !boxes.contains(where: { $0.observer === observer }) { boxes.append(Box(observer: observer)) }
  }

  public func remove(_ observer: Observer) {
    boxes.removeAll { $0.observer == nil || $0.observer === observer }
  }

  public func notify(_ call: (Observer) -> Void) {
    // Iterate a copy: an observer may add or remove observers while it is told.
    for box in boxes {
      if let observer = box.observer { call(observer) }
    }
  }

  public var count: Int { boxes.filter { $0.observer != nil }.count }
}
