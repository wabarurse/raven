import SwiftUI
import InkAsk
import InkLibrary
import InkUI

/// The question bar as the screen shows it: the session's state (stage, question, error, text line, Keep and Clear on offer) and the hint that leads to a
/// drawing out of view. The bar's buttons call back through it; it decides nothing (the session and the notebook's `AskController` do).
@MainActor
final class AskBarModel: ObservableObject, AskSessionObserver, AskControllerObserver {
  let controller: AskController
  @Published private(set) var state: AskSessionState
  @Published private(set) var hint: OffViewHint?

  init(controller: AskController) {
    self.controller = controller
    state = controller.session.state
    hint = controller.hint
    controller.session.observers.add(self)
    controller.observers.add(self)
  }

  func askSession(_ session: AskSession, didChange state: AskSessionState) { self.state = state }
  func askController(_ controller: AskController, didChangeHint hint: OffViewHint?) { self.hint = hint }

  var question: String {
    get { state.question }
    set { controller.session.setQuestion(newValue) }
  }

  func send() { controller.session.send() }
  func close() { controller.close() }
  func keep() { controller.session.keep() }
  func clear() { controller.close() }
  func goToHint() { controller.goToHint() }

  /// Where orca listens, for the notebook's "Ask": read every time (the owner may have typed it since).
  func configure(settings: AskSettings, notebook: @escaping () -> (id: String, title: String), needsAddress: @escaping () -> Void) {
    controller.baseURL = { settings.baseURL }
    controller.notebook = notebook
    controller.onNeedsAddress = needsAddress
  }
}
