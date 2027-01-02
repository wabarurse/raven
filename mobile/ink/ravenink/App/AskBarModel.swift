import SwiftUI
import InkAsk
import InkLibrary
import InkUI

/// The question bar as the screen shows it: the state of the conversation it is open on (stage, question, error) and which card that is. The bar's buttons call back
/// through it; it decides nothing (the card's session and the notebook's `AskController` do).
@MainActor
final class AskBarModel: ObservableObject, AskControllerObserver {
  let controller: AskController
  @Published private(set) var state: AskSessionState
  /// Changes whenever the bar should take the keyboard (a card was made or picked).
  @Published private(set) var focusToken: Int

  init(controller: AskController) {
    self.controller = controller
    state = controller.barState
    focusToken = controller.focusToken
    controller.observers.add(self)
  }

  func askController(_ controller: AskController, didChangeBar state: AskSessionState) {
    self.state = state
    focusToken = controller.focusToken
  }

  var question: String {
    get { state.question }
    set { controller.setQuestion(newValue) }
  }

  func send() { controller.send() }
  /// The bar goes; the card stays (and goes too when nothing was asked on it).
  func close() { controller.closeBar() }

  /// Where orca listens, for the notebook's "Ask": read every time (the owner may have typed it since).
  func configure(settings: AskSettings, notebook: @escaping () -> (id: String, title: String), needsAddress: @escaping () -> Void) {
    controller.baseURL = { settings.baseURL }
    controller.notebook = notebook
    controller.onNeedsAddress = needsAddress
  }
}
