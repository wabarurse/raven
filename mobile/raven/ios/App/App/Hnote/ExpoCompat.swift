import UIKit

// The PencilKit views (HnotePageView, TwozeroHnoteGroundView) were written
// against three ExpoModulesCore types when they lived in the Expo app's native
// module. These stand-ins keep that code unchanged under Capacitor;
// HnoteCanvasPlugin wires events to `notifyListeners` and promises to the
// plugin call.

/// ExpoView's role here: a plain UIView with Expo's designated initializer.
open class ExpoView: UIView {
  public required init(appContext: AppContext? = nil) {
    super.init(frame: .zero)
  }

  public required init?(coder: NSCoder) {
    fatalError("ExpoView does not support storyboard/XIB instantiation")
  }
}

/// Unused marker (Expo's per-app runtime context).
public final class AppContext {}

/// A view event: call it like a function with the payload, as Expo's was.
final class EventDispatcher {
  var handler: (([String: Any]) -> Void)?

  func callAsFunction(_ payload: [String: Any]) {
    handler?(payload)
  }
}

/// A one-shot async result, resolved or rejected exactly once.
final class Promise {
  private var settled = false
  private let onResolve: (Any?) -> Void
  private let onReject: (String, String) -> Void

  init(resolve: @escaping (Any?) -> Void, reject: @escaping (String, String) -> Void) {
    onResolve = resolve
    onReject = reject
  }

  func resolve(_ value: Any? = nil) {
    guard !settled else { return }
    settled = true
    onResolve(value)
  }

  func reject(_ code: String, _ message: String) {
    guard !settled else { return }
    settled = true
    onReject(code, message)
  }
}
