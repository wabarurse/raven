import SwiftUI
import InkAsk

/// The question bar: a text field and a send button at the bottom of the notebook, above the keyboard. Nothing else of a chat: no history, no bubbles.
///
/// - Open: `[ ask about this area…            ↑ ] [x]`. Send (or the keyboard's Send) asks.
/// - Waiting: a calm line ("thinking", or "in the queue · 2 before you"; the first stroke often takes 4 to 24 s, that is not an error) and the close button.
/// - Drawing: the same line; once something is drawn, Keep and Clear are on offer (the drawing is a draft until one is pressed) and the field takes a follow-up.
/// - Rare text from the agent is one short line over the bar.
/// - A problem is one short line with "Try again"; the typed question stays in the field.
struct AskBar: View {
  @ObservedObject var model: AskBarModel
  @FocusState private var focused: Bool

  var body: some View {
    if model.state.stage != .closed {
      VStack(spacing: 8) {
        if let line = model.state.textLine, !line.isEmpty {
          Text(line).font(Mono.body(13)).foregroundStyle(Mono.fg).lineLimit(1).truncationMode(.head)
            .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 6)
            .accessibilityIdentifier("ask-text-line")
        }
        if case .failed(let problem) = model.state.stage {
          Text(problem.message).font(Mono.body(13)).foregroundStyle(Mono.fg).lineLimit(2)
            .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 6)
            .accessibilityIdentifier("ask-error")
        }
        if model.state.hasDraft { decision }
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
    }
  }

  // MARK: The field, or what is going on

  @ViewBuilder
  private var inputOrStatus: some View {
    if model.state.stage.isRunning {
      HStack(spacing: 10) {
        Pulse()
        Text(statusText).font(Mono.body(15)).foregroundStyle(Mono.muted).lineLimit(1)
        Spacer(minLength: 0)
      }
      .frame(height: 44)
      .accessibilityElement(children: .combine)
      .accessibilityIdentifier("ask-status")
      .accessibilityLabel(statusText)
    } else {
      TextField("ask about this area", text: Binding(get: { model.question }, set: { model.question = $0 }))
        .font(Mono.body(15)).foregroundStyle(Mono.fg)
        .focused($focused)
        .submitLabel(.send)
        .onSubmit { if model.state.canSend { model.send() } }
        .autocorrectionDisabled(false)
        .frame(height: 44)
        .accessibilityIdentifier("ask-field")
      sendButton
    }
  }

  private var sendButton: some View {
    let retry: Bool = { if case .failed = model.state.stage { return true } else { return false } }()
    return Button { model.send() } label: {
      if retry {
        Text("Try again").font(Mono.title(13)).foregroundStyle(.black).padding(.horizontal, 12).frame(height: 32).background(Color.white, in: Capsule())
      } else {
        InkIcon(name: "up", size: 18, strokeWidth: 2).foregroundStyle(.black).frame(width: 32, height: 32).background(Color.white, in: Circle())
      }
    }
    .buttonStyle(FlatButtonStyle())
    .disabled(!model.state.canSend)
    .opacity(model.state.canSend ? 1 : 0.35)
    .accessibilityIdentifier(retry ? "ask-retry" : "ask-send")
    .accessibilityLabel(retry ? "try again" : "send")
  }

  private var statusText: String {
    switch model.state.stage {
    case .queued(let ahead): return "in the queue · \(ahead) before you"
    case .drawing: return model.state.reconnecting ? "getting the connection back…" : "drawing…"
    default: return model.state.reconnecting ? "getting the connection back…" : "thinking…"
    }
  }

  // MARK: Keep or clear

  private var decision: some View {
    HStack(spacing: 8) {
      Text("a draft — not in your notebook yet").font(Mono.caption(12)).foregroundStyle(Mono.muted).lineLimit(1)
      Spacer(minLength: 0)
      Button { model.clear() } label: {
        Text("Clear").font(Mono.title(14)).foregroundStyle(Mono.fg).padding(.horizontal, 16).frame(height: 36).background(Mono.p3, in: Capsule())
      }
      .buttonStyle(FlatButtonStyle()).accessibilityIdentifier("ask-clear")
      Button { model.keep() } label: {
        Text("Keep").font(Mono.title(14)).foregroundStyle(.black).padding(.horizontal, 18).frame(height: 36).background(Color.white, in: Capsule())
      }
      .buttonStyle(FlatButtonStyle()).accessibilityIdentifier("ask-keep")
    }
    .padding(.horizontal, 6)
  }
}

/// A dot that breathes: the calm "working" state (no spinner, no bounce).
private struct Pulse: View {
  @State private var dim = false

  var body: some View {
    Circle().fill(Mono.fg).frame(width: 8, height: 8).opacity(dim ? 0.25 : 0.9)
      .animation(.easeInOut(duration: 0.9).repeatForever(autoreverses: true), value: dim)
      .onAppear { dim = true }
  }
}

/// "drawing on page 3": shown while the answer is being drawn out of view; a tap takes the view there (nothing ever moves it by itself).
struct AskHintChip: View {
  @ObservedObject var model: AskBarModel

  var body: some View {
    if let hint = model.hint {
      Button { model.goToHint() } label: {
        HStack(spacing: 6) {
          InkIcon(name: "up", size: 14, strokeWidth: 2).foregroundStyle(Mono.fg).rotationEffect(rotation(hint.direction))
          Text("drawing on page \(hint.pageNumber)").font(Mono.body(13)).foregroundStyle(Mono.fg)
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(Color.black, in: Capsule())
        .overlay(Capsule().stroke(Color(hex: 0x4A4A4A), lineWidth: 1))
      }
      .buttonStyle(FlatButtonStyle())
      .transition(.opacity)
      .accessibilityIdentifier("ask-hint")
      .accessibilityLabel("drawing on page \(hint.pageNumber)")
    }
  }

  private func rotation(_ direction: OffViewHint.Direction) -> Angle {
    switch direction {
    case .above: return .degrees(0)
    case .below: return .degrees(180)
    case .left: return .degrees(-90)
    case .right: return .degrees(90)
    }
  }
}
