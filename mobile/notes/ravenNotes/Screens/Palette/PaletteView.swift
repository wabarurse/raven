import SwiftUI

/// Search and commands over the editor (⌘K, or the search button): a field, then the notes that match (or the recent
/// ones) and the actions. ↑ ↓ move, return runs the highlighted line, esc closes. A phone shows it as a card under the
/// status bar, an iPad as a wider one.
struct PaletteView: View {
  @EnvironmentObject private var app: AppModel
  @EnvironmentObject private var shell: ShellModel
  @State private var query = ""
  @State private var selection = 0
  @FocusState private var focused: Bool
  @Environment(\.horizontalSizeClass) private var sizeClass

  private var items: [PaletteItem] {
    PaletteModel.items(query: query, notes: app.notes, index: { app.noteIndex }, commands: CommandCatalog.commands(shell: shell))
  }

  var body: some View {
    let items = items
    let clamped = min(selection, max(0, items.count - 1))
    VStack(spacing: 0) {
      HStack(spacing: 10) {
        LucideIcon(name: "search", size: 20, strokeWidth: 1.7).foregroundStyle(Theme.icon)
        TextField("", text: $query, prompt: Text("Search notes and commands").foregroundStyle(Theme.dim))
          .font(.system(size: 16)).foregroundStyle(Theme.strong).tint(Theme.strong)
          .textInputAutocapitalization(.never).autocorrectionDisabled()
          .submitLabel(.go)
          .focused($focused)
          .onSubmit { run(items, clamped) }
          .onKeyPress(.downArrow) { selection = min(items.count - 1, clamped + 1); return .handled }
          .onKeyPress(.upArrow) { selection = max(0, clamped - 1); return .handled }
          .onKeyPress(.escape) { shell.paletteOpen = false; return .handled }
          .accessibilityLabel("search notes and commands")
          .accessibilityIdentifier("palette-field")
        Text("esc").font(.system(size: 11)).foregroundStyle(Theme.muted).padding(.horizontal, 5)
          .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Color(hex: "#444444")))
      }
      .padding(.horizontal, 16).frame(height: 54)
      Rectangle().fill(Theme.border).frame(height: 1)
      list(items, clamped)
      if sizeClass == .regular {
        Rectangle().fill(Theme.border).frame(height: 1)
        HStack(spacing: 14) {
          hint("↑↓", "move"); hint("↵", "open"); hint("esc", "close")
          Spacer()
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
      }
    }
    .background(Theme.bg, in: RoundedRectangle(cornerRadius: 16))
    .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Theme.border))
    .shadow(color: Theme.shadow, radius: 30, y: 20)
    .onAppear { focused = true }
    .onChange(of: query) { _, _ in selection = 0 }
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("palette")
  }

  private func hint(_ key: String, _ text: String) -> some View {
    HStack(spacing: 6) {
      Text(key).padding(.horizontal, 5).overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Color(hex: "#444444")))
      Text(text)
    }
    .font(.system(size: 11.5)).foregroundStyle(Theme.dim)
  }

  private func list(_ items: [PaletteItem], _ selected: Int) -> some View {
    ScrollViewReader { proxy in
      ScrollView {
        LazyVStack(spacing: 0) {
          if items.isEmpty {
            Text("Nothing found").font(.system(size: 14)).foregroundStyle(Theme.muted).padding(26)
          }
          ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
            if index == 0 || items[index - 1].group != item.group {
              Text(item.group.uppercased()).font(.system(size: 11)).tracking(1).foregroundStyle(Theme.dim)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16).padding(.top, 12).padding(.bottom, 4)
            }
            line(item, selected: index == selected)
              .onTapGesture { run(items, index) }
          }
        }
      }
      .scrollDismissesKeyboard(.interactively)
      .frame(maxHeight: sizeClass == .regular ? 520 : 460)
      .fixedSize(horizontal: false, vertical: true)
      .onChange(of: selected) { _, next in if items.indices.contains(next) { proxy.scrollTo(items[next].id) } }
    }
  }

  private func line(_ item: PaletteItem, selected: Bool) -> some View {
    let (icon, title, detail, date, identifier): (String, String, String?, String?, String) = {
      switch item {
      case .note(let row):
        return ("file-text", row.note.title, row.excerpt, LibraryDate.short(row.note.updatedAt), "palette-note")
      case .command(let command):
        return (command.icon, command.title, nil, nil, "palette-command-" + command.id)
      case .create(let name):
        return ("plus", "New note \u{201C}\(name)\u{201D}", nil, nil, "palette-create")
      }
    }()
    return HStack(spacing: 12) {
      LucideIcon(name: icon, size: 19, strokeWidth: 1.7).foregroundStyle(Theme.icon)
      VStack(alignment: .leading, spacing: 2) {
        highlighted(title, font: .system(size: 15), color: Theme.strong)
        if let detail, !detail.isEmpty {
          highlighted(detail, font: .system(size: 12), color: Theme.muted)
        }
      }
      .padding(.vertical, 7)
      Spacer(minLength: 8)
      if let date, !selected { Text(date).font(.system(size: 12)).foregroundStyle(Theme.muted) }
      if selected { Text("↵").font(.system(size: 11)).foregroundStyle(Theme.muted).padding(.horizontal, 5).overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Color(hex: "#444444"))) }
    }
    .padding(.horizontal, 16).frame(minHeight: 50)
    .background(selected ? Theme.hover : Color.clear)
    .contentShape(Rectangle())
    .accessibilityElement(children: .ignore)
    .accessibilityAddTraits(.isButton)
    .accessibilityLabel(title)
    .accessibilityValue(detail ?? "")
    .accessibilityIdentifier(identifier)
  }

  /// The words typed, marked in a title or an excerpt.
  private func highlighted(_ text: String, font: Font, color: Color) -> some View {
    let parts = NotesListModel.highlight(text, term: query)
    let line = parts.reduce(Text("")) { result, part in
      var piece = AttributedString(part.text)
      if part.match {
        piece.backgroundColor = Theme.mark
        piece.foregroundColor = Theme.strong
      }
      return result + Text(piece)
    }
    return line.font(font).foregroundStyle(color).lineLimit(1).truncationMode(.tail)
  }

  private func run(_ items: [PaletteItem], _ index: Int) {
    guard items.indices.contains(index) else { return }
    UIImpactFeedbackGenerator(style: .light).impactOccurred()
    let item = items[index]
    shell.paletteOpen = false
    switch item {
    case .note(let row): shell.open(NoteRoute(id: row.id, offset: row.offset))
    case .command(let command): command.run()
    case .create(let title): shell.createNote(title: title)
    }
  }
}
