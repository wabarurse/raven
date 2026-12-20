import SwiftUI

/// The pill that floats over the bottom of the editor while it is being edited (direction D): undo, redo, heading,
/// bold, italic, list, checklist, wiki link, picture, and the keyboard's "down". It steps aside while typing and
/// comes back when the hand rests; a button that fits the caret's line is lit white. Buttons take no focus from the
/// text.
struct FormatPill: View {
  let state: EditorCommands.FormatState
  let compactWidth: Bool
  let run: (EditorCommand) -> Void
  let attach: () -> Void
  let dismiss: () -> Void

  var body: some View {
    HStack(spacing: 0) {
      icon("undo-2", "undo") { run(.undo) }
      icon("redo-2", "redo") { run(.redo) }
      letter("H", "heading", on: state.heading) { run(.heading) }
      letter("B", "bold", on: state.bold, weight: .heavy) { run(.bold) }
      letter("I", "italic", on: state.italic, italic: true) { run(.italic) }
      icon("list", "list", on: state.list) { run(.bullet) }
      icon("list-todo", "checklist", on: state.task) { run(.task) }
      icon("link", "link", on: state.link) { run(.link) }
      icon("image", "attach file") { attach() }
      Rectangle().fill(Theme.ring).frame(width: 1, height: 20).padding(.horizontal, 2)
      icon("chevrons-down", "dismiss keyboard", color: Theme.strong) { dismiss() }
    }
    .padding(.horizontal, 6).frame(height: 44)
    .background(Capsule().fill(Theme.hover))
    .overlay(Capsule().strokeBorder(Theme.ring))
    .shadow(color: Theme.shadow, radius: 14, y: 8)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("formatting-bar")
  }

  private var size: CGFloat { compactWidth ? 32 : 36 }

  private func button<Content: View>(_ label: String, on: Bool, @ViewBuilder content: () -> Content, action: @escaping () -> Void) -> some View {
    Button(action: action) {
      content()
        .frame(width: size - 4, height: size - 4)
        .background(Circle().fill(on ? Theme.strong : Color.clear))
        .frame(width: size, height: 44)
        .contentShape(Rectangle())
    }
    .buttonStyle(FlatPressStyle())
    .accessibilityLabel(label)
    .accessibilityAddTraits(on ? .isSelected : [])
    .accessibilityIdentifier("format-" + label.replacingOccurrences(of: " ", with: "-"))
  }

  private func icon(_ name: String, _ label: String, on: Bool = false, color: Color? = nil, action: @escaping () -> Void) -> some View {
    button(label, on: on, content: {
      LucideIcon(name: name, size: 18, strokeWidth: 1.8).foregroundStyle(on ? Theme.onAccent : color ?? Theme.tool)
    }, action: action)
  }

  private func letter(_ text: String, _ label: String, on: Bool, weight: Font.Weight = .semibold, italic: Bool = false, action: @escaping () -> Void) -> some View {
    button(label, on: on, content: {
      Text(text).font(italic ? .system(size: 16, weight: weight, design: .serif).italic() : .system(size: 16, weight: weight))
        .foregroundStyle(on ? Theme.onAccent : Theme.tool)
    }, action: action)
  }
}
