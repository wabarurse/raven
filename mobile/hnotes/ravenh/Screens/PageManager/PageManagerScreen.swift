import SwiftUI
import UniformTypeIdentifiers

/// The page manager, after GoodNotes' page overview and its "Select pages"
/// sheet. A card over the notebook (a centred sheet on iPad, full screen on
/// iPhone) with two modes, both on `PageManagerModel`:
/// - browse: "close" · "pages" · + / "select". Tap a thumbnail to open that
///   page, long-press and drag to reorder; the current page is ringed violet.
/// - select: "select all" · "select pages" · "done", the action row (copy,
///   rotate, export, mark as seen, move, trash — icon over label), blue ring
///   and check badge on each selected page.
/// The view only lays out and forwards intents; state and writes live in the model.
struct PageManagerScreen: View {
  @StateObject private var model: PageManagerModel
  let onClose: () -> Void
  @Environment(\.horizontalSizeClass) private var sizeClass
  @State private var actionSheet: ActionSheetRequest?

  init(source: PageManagerSource, onClose: @escaping () -> Void) {
    _model = StateObject(wrappedValue: PageManagerModel(source: source))
    self.onClose = onClose
  }

  private var regular: Bool { sizeClass == .regular }
  private var selecting: Bool { model.mode == .select }

  var body: some View {
    ZStack {
      if regular {
        Theme.backdrop.ignoresSafeArea()
          .onTapGesture(perform: onClose)
          .accessibilityHidden(true)
      }
      card
        .frame(maxWidth: regular ? 900 : .infinity, maxHeight: .infinity)
        .clipShape(RoundedRectangle(cornerRadius: regular ? Theme.radiusSheet : 0, style: .continuous))
        .shadow(color: regular ? Theme.shadow : .clear, radius: 24, y: 8)
        .padding(regular ? EdgeInsets(top: 24, leading: 28, bottom: 24, trailing: 28) : EdgeInsets())
    }
    // Full screen on iPhone: paint the home-indicator strip too (the card's clip stops at the safe area).
    .background { if !regular { Theme.panel.ignoresSafeArea() } }
    .ravenActionSheet($actionSheet)
    .sheet(item: $model.shareItem) { item in
      ShareSheet(url: item.url) { try? FileManager.default.removeItem(at: item.cleanup) }
    }
  }

  private var card: some View {
    VStack(spacing: 0) {
      header
      if selecting { actionRow }
      grid
    }
    .background(Theme.panel.ignoresSafeArea(edges: regular ? [] : .all))
    .accessibilityElement(children: .contain)
    .accessibilityLabel(selecting ? "select pages" : "pages")
  }

  // MARK: Header

  private var header: some View {
    ZStack {
      Text(selecting ? "select pages" : "pages")
        .font(Type.sheetTitle).foregroundStyle(Theme.text)
        .accessibilityAddTraits(.isHeader)
        .accessibilityIdentifier("page-manager-title")
      HStack(spacing: 4) {
        if selecting {
          SheetTextButton(title: model.allSelected ? "deselect all" : "select all") { model.toggleSelectAll() }
            .accessibilityIdentifier("select-all-button")
        } else {
          SheetTextButton(title: "close", action: onClose)
        }
        Spacer(minLength: 8)
        if selecting {
          SheetTextButton(title: "done", bold: true) { model.endSelecting() }
        } else {
          Button(action: add) {
            LucideIcon(name: "plus", size: 22).foregroundStyle(Theme.selection).frame(width: 44, height: 44)
          }
          .buttonStyle(.raven)
          .accessibilityLabel("add page")
          .accessibilityIdentifier("page-manager-add")
          SheetTextButton(title: "select") { model.beginSelecting() }
        }
      }
    }
    .padding(.horizontal, 12)
    .frame(height: 56)
    .overlay(alignment: .bottom) { Rectangle().fill(Theme.border).frame(height: 1) }
  }

  // MARK: Action row (icon over label)

  private var actionRow: some View {
    HStack(spacing: 0) {
      ForEach(PageAction.allCases) { action in
        let enabled = model.isEnabled(action)
        Button { perform(action) } label: {
          VStack(spacing: 6) {
            LucideIcon(name: action.icon, size: regular ? 28 : 24, strokeWidth: 1.6)
            Text(action == .export && model.exporting ? "exporting…" : action.title)
              .font(Type.pageAction).lineLimit(1).minimumScaleFactor(0.7)
          }
          .foregroundStyle(enabled ? (action.isDestructive ? Theme.selectionDestructive : Theme.selection) : Theme.muted.opacity(0.5))
          .frame(maxWidth: .infinity, minHeight: 60)
        }
        .buttonStyle(.raven)
        .disabled(!enabled)
        .accessibilityLabel(action.title)
        .accessibilityHint(action.isSupported ? "" : "not available yet")
        .accessibilityIdentifier("page-action-\(action.rawValue)")
      }
    }
    .padding(.horizontal, regular ? 24 : 4).padding(.vertical, 10)
    .overlay(alignment: .bottom) { Rectangle().fill(Theme.border).frame(height: 1).padding(.horizontal, regular ? 24 : 0) }
  }

  // MARK: Grid

  /// Four columns on iPad (GoodNotes' sheet); as many ~100 pt columns as fit on iPhone.
  private var columns: [GridItem] {
    regular
      ? Array(repeating: GridItem(.flexible(), spacing: 36, alignment: .top), count: 4)
      : [GridItem(.adaptive(minimum: 96, maximum: 180), spacing: 18, alignment: .top)]
  }

  private var grid: some View {
    ScrollView {
      LazyVGrid(columns: columns, alignment: .leading, spacing: regular ? 30 : 20) {
        ForEach(Array(model.pages.enumerated()), id: \.element.id) { index, page in
          thumb(page, number: index + 1)
        }
      }
      .padding(.horizontal, regular ? 48 : 18).padding(.vertical, regular ? 28 : 18)
    }
    // A drop between thumbnails still lands the drag.
    .onDrop(of: [.text], delegate: PageDropDelegate(target: nil, model: model))
  }

  private func thumb(_ page: HnotePage, number: Int) -> some View {
    let isSelected = selecting && model.isSelected(page.id)
    let isCurrent = page.id == model.currentPageId
    return Button {
      if model.tap(page.id) { onClose() }
    } label: {
      PageThumbnail(page: page, number: number, isCurrent: isCurrent && !selecting, isSelected: isSelected, badgeSize: regular ? 36 : 28)
        .opacity(model.dragging == page.id ? 0.4 : 1)
    }
    .buttonStyle(.raven)
    .onDrag {
      model.beginDrag(page.id)
      return NSItemProvider(object: page.id as NSString)
    }
    .onDrop(of: [.text], delegate: PageDropDelegate(target: page.id, model: model))
    .accessibilityElement(children: .ignore)
    .accessibilityAddTraits(.isButton)
    .accessibilityLabel("page \(number)")
    .accessibilityValue(isCurrent ? "current page" : "")
    .accessibilityAddTraits(isSelected ? .isSelected : [])
    .accessibilityIdentifier("page-thumb")
  }

  // MARK: Intents that need a confirmation or a choice

  private func perform(_ action: PageAction) {
    switch action {
    case .copy: Task { await model.copySelected() }
    case .export: Task { await model.exportSelected() }
    case .move:
      let count = model.selectedIds.count
      actionSheet = ActionSheetRequest(title: "move \(count) page\(count == 1 ? "" : "s") to…", options: model.moveTargets.map { target in
        SheetOption(text: target.displayTitle) { Task { await model.moveSelected(to: target) } }
      })
    case .trash:
      let count = model.selectedIds.count
      actionSheet = .confirmDestructive("delete pages", "delete \(count) page\(count == 1 ? "" : "s")? this cannot be undone.", "delete") {
        Task { await model.trashSelected() }
      }
    case .rotate, .markSeen: break // disabled: needs a schema/sync change
    }
  }

  private func add() {
    let current = model.source.activePage?.template ?? "blank"
    actionSheet = ActionSheetRequest(title: "new page template", options:
      [SheetOption(text: "same as current") { Task { await model.addPage(template: current) } }]
      + PageTemplate.all.map { template in SheetOption(text: template.label) { Task { await model.addPage(template: template.value) } } })
  }
}

/// A sheet header's text button ("select all", "done", "close"): the
/// selection blue of GoodNotes' sheet, lowercase like the rest of raven.
struct SheetTextButton: View {
  let title: String
  var bold = false
  let action: () -> Void

  var body: some View {
    Button(action: action) {
      Text(title).font(bold ? Type.sheetButton.weight(.semibold) : Type.sheetButton)
        .foregroundStyle(Theme.selection)
        .padding(.horizontal, 8).frame(minHeight: 44)
    }
    .buttonStyle(.raven)
    .accessibilityLabel(title)
  }
}

/// Drag-to-reorder: hovering a thumbnail moves the dragged page there in the
/// live order; the drop writes it.
struct PageDropDelegate: DropDelegate {
  let target: String?
  let model: PageManagerModel

  func dropEntered(info: DropInfo) {
    guard let target else { return }
    withAnimation(.easeInOut(duration: 0.18)) { model.dragEntered(target) }
  }

  func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .move) }

  func performDrop(info: DropInfo) -> Bool {
    Task { await model.endDrag() }
    return true
  }
}
