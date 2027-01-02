import SwiftUI
import InkAsk

/// The question bar: a text field and a send button at the bottom of the notebook, above the keyboard. Nothing else of a chat: no history, no bubbles. The answer is
/// drawn on a card on the page, with its own status line and delete button; the bar only asks.
///
/// - Open: `[ ask about this area…            ↑ ] [x]`. Send (or the keyboard's Send) asks.
/// - Waiting: the field is off and says "answering…" (the first stroke often takes 4 to 24 s, that is not an error).
/// - Answered: the field is back for a follow-up (its answer is drawn below the earlier one on the same card).
/// - A problem is one short line with "Ask again"; the typed question stays in the field.
/// - The close button takes the bar away; the card stays.
struct AskBar: View {
  @ObservedObject var model: AskBarModel
  @FocusState private var focused: Bool

  var body: some View {
    if model.state.stage != .closed {
      VStack(spacing: 8) {
        if case .failed(let problem) = model.state.stage {
          Text(problem.message).font(Mono.body(13)).foregroundStyle(Mono.fg).lineLimit(2)
            .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 6)
            .accessibilityIdentifier("ask-error")
        }
        HStack(spacing: 8) {
          inputOrStatus
          Button { model.close() } label: {
            InkIcon(name: "x", size: 18).foregroundStyle(Mono.muted).frame(width: 40, height: 44).contentShape(Rectangle())
          }
          .buttonStyle(FlatButtonStyle())
          .accessibilityIdentifier("ask-close").accessibilityLabel("close")
        }
        .padding(.leading, 14).padding(.trailing, 2)
        .background(Mono.p2, in: RoundedRectangle(cornerRadius: 16))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(Mono.line, lineWidth: 1))
      }
      .padding(.horizontal, 12).padding(.top, 8).padding(.bottom, 8)
      .frame(maxWidth: 640)
      .frame(maxWidth: .infinity)
      .background(Mono.bg)
      .transition(.move(edge: .bottom).combined(with: .opacity))
      .accessibilityElement(children: .contain)
      .accessibilityIdentifier("ask-bar")
      .onAppear { focused = model.state.stage == .composing }
      .onChange(of: model.state.stage) { _, stage in
        switch stage {
        case .composing, .answered, .failed: break
        default: focused = false
        }
      }
      .onChange(of: model.focusToken) { _, _ in focused = model.state.stage == .composing || model.state.stage == .answered }
    }
  }

  // MARK: The field, or what is going on

  @ViewBuilder
  private var inputOrStatus: some View {
    let running = model.state.stage.isRunning
    TextField(running ? "answering…" : "ask about this area", text: Binding(get: { model.question }, set: { model.question = $0 }))
      .font(Mono.body(15)).foregroundStyle(Mono.fg)
      .focused($focused)
      .submitLabel(.send)
      .onSubmit { if model.state.canSend { model.send() } }
      .autocorrectionDisabled(false)
      .disabled(running)
      .frame(height: 44)
      .accessibilityIdentifier("ask-field")
    sendButton
  }

  private var sendButton: some View {
    let retry: Bool = { if case .failed = model.state.stage { return true } else { return false } }()
    return Button { model.send() } label: {
      if retry {
        Text("Ask again").font(Mono.title(13)).foregroundStyle(.black).padding(.horizontal, 12).frame(height: 32).background(Color.white, in: Capsule())
      } else {
        InkIcon(name: "up", size: 18, strokeWidth: 2).foregroundStyle(.black).frame(width: 32, height: 32).background(Color.white, in: Circle())
      }
    }
    .buttonStyle(FlatButtonStyle())
    .disabled(!model.state.canSend)
    .opacity(model.state.canSend ? 1 : 0.35)
    .accessibilityIdentifier(retry ? "ask-retry" : "ask-send")
    .accessibilityLabel(retry ? "ask again" : "send")
  }
}
