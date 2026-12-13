import SwiftUI
import UniformTypeIdentifiers
import InkCore

/// The page overview (the header's grid button): every page as a thumbnail with its number, the page in view outlined; tap one to go to it; a chevron
/// menu per page (Copy, Duplicate, Export, Delete); a dashed "+" tile adds a page (the new-page choices). "Select" picks pages for an action bar: Copy,
/// Duplicate, Export (PDF or images), Move (to the start or the end), Trash. Pages can also be dragged to reorder. Every change is an undo step of the notebook.
struct PageOverviewSheet: View {
  @ObservedObject var app: AppModel
  @ObservedObject var model: NotebookScreenModel
  @ObservedObject var export: PageExportModel
  @State private var selecting = false
  @State private var selection: Set<PageID> = []
  @State private var deleting: Set<PageID>?
  @State private var dragging: PageID?
  @Environment(\.dismiss) private var dismiss
  @Environment(\.horizontalSizeClass) private var sizeClass

  private var pages: [Page] { model.document.pages }
  private var compact: Bool { sizeClass == .compact }
  /// The selection in page order.
  private var ordered: [PageID] { pages.map { $0.id }.filter { selection.contains($0) } }

  var body: some View {
    VStack(spacing: 0) {
      header
      Divider().overlay(Mono.line)
      if selecting { actionBar; Divider().overlay(Mono.line) }
      ScrollView {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 18, alignment: .top), count: compact ? 2 : 4), spacing: 22) {
          ForEach(Array(pages.enumerated()), id: \.element.id) { index, page in tile(page: page, index: index) }
          addTile
        }
        .padding(.horizontal, compact ? 16 : 26).padding(.vertical, 20)
      }
    }
    .background(Mono.p1)
    .foregroundStyle(Mono.fg)
    .preferredColorScheme(.dark)
    .overlay { if export.preparing { ProgressView().controlSize(.large).tint(.white).padding(26).background(Mono.p2, in: RoundedRectangle(cornerRadius: 14)) } }
    .onAppear { model.close() }   // the thumbnails are drawn from the saved files
    .shareSheet(items: $export.items)
    .confirmationDialog("Delete \(deleting?.count ?? 0) page\((deleting?.count ?? 0) == 1 ? "" : "s")?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible) {
      Button("Delete", role: .destructive) {
        if let ids = deleting, model.deletePages(ids) { selection.subtract(ids); model.close() }
        deleting = nil
      }
      Button("Cancel", role: .cancel) { deleting = nil }
    } message: { Text("You can undo it.") }
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("page-overview")
  }

  // MARK: Header and action bar

  private var header: some View {
    HStack {
      if selecting {
        Button(selection.count == pages.count ? "Deselect All" : "Select All") {
          selection = selection.count == pages.count ? [] : Set(pages.map { $0.id })
        }
        .accessibilityIdentifier("overview-select-all")
      } else {
        Button("Close") { dismiss() }.accessibilityIdentifier("overview-close")
      }
      Spacer()
      Text(selecting ? (selection.isEmpty ? "Select pages" : "\(selection.count) selected") : "Pages").font(Mono.title(17))
      Spacer()
      Button(selecting ? "Done" : "Select") { selecting.toggle(); selection = [] }.accessibilityIdentifier(selecting ? "overview-done" : "overview-select")
    }
    .font(Mono.title(15))
    .padding(.horizontal, 24).frame(height: 60)
  }

  private var actionBar: some View {
    let none = selection.isEmpty
    return HStack(spacing: 0) {
      barButton("Copy", "copy", id: "overview-copy", disabled: none) { export.copy(model, ids: ordered) }
      barButton("Duplicate", "newpage", id: "overview-duplicate", disabled: none) { if model.duplicatePages(selection) { selection = []; model.close() } }
      Menu {
        Button("PDF") { export.export(model, title: app.title(of: model.id), ids: ordered, as: .pdf) }.accessibilityIdentifier("overview-export-pdf")
        Button("Images") { export.export(model, title: app.title(of: model.id), ids: ordered, as: .images) }.accessibilityIdentifier("overview-export-images")
      } label: { barLabel("Export", "share", disabled: none) }
        .disabled(none).accessibilityIdentifier("overview-export")
      Menu {
        Button("To the start") { if model.movePages(selection, toStart: true) { model.close() } }.accessibilityIdentifier("overview-move-start")
        Button("To the end") { if model.movePages(selection, toStart: false) { model.close() } }.accessibilityIdentifier("overview-move-end")
      } label: { barLabel("Move", "enter", disabled: none) }
        .disabled(none).accessibilityIdentifier("overview-move")
      barButton("Trash", "trash", id: "overview-trash", disabled: none || selection.count >= pages.count) { deleting = selection }
    }
    .padding(.horizontal, 16).padding(.vertical, 8)
  }

  private func barButton(_ title: String, _ icon: String, id: String, disabled: Bool, _ run: @escaping () -> Void) -> some View {
    Button(action: run) { barLabel(title, icon, disabled: disabled) }
      .buttonStyle(FlatButtonStyle()).disabled(disabled).accessibilityIdentifier(id)
  }

  private func barLabel(_ title: String, _ icon: String, disabled: Bool) -> some View {
    VStack(spacing: 4) {
      InkIcon(name: icon, size: 22)
      Text(title).font(Mono.caption(12))
    }
    .foregroundStyle(disabled ? Mono.dim : Mono.fg)
    .frame(maxWidth: .infinity, minHeight: 50).contentShape(Rectangle())
  }

  // MARK: Tiles

  private func tile(page: Page, index: Int) -> some View {
    let current = index == model.pageIndex
    let picked = selection.contains(page.id)
    return VStack(spacing: 8) {
      Button {
        if selecting { if picked { selection.remove(page.id) } else { selection.insert(page.id) } } else { model.jump(to: index); dismiss() }
      } label: {
        PageThumbnail(app: app, notebook: model.id, page: page, revision: model.pagesRevision)
          .aspectRatio(page.size.x / page.size.y, contentMode: .fit)
          .overlay(Rectangle().stroke(current ? Mono.fg : Color.white.opacity(0.14), lineWidth: current ? 2.5 : 1))
          .overlay(alignment: .bottomTrailing) {
            if selecting {
              ZStack {
                Circle().fill(picked ? Color.white : Color.black.opacity(0.55)).frame(width: 26, height: 26)
                Circle().stroke(Color.white, lineWidth: 1.5).frame(width: 26, height: 26)
                if picked { InkIcon(name: "check", size: 13, strokeWidth: 2.4).foregroundStyle(.black) }
              }
              .padding(8)
            }
          }
      }
      .buttonStyle(FlatButtonStyle())
      .accessibilityIdentifier("overview-page-\(index + 1)")
      .accessibilityValue(selecting ? (picked ? "selected" : "not selected") : (current ? "current" : ""))
      HStack {
        Text("\(index + 1)").font(Mono.title(14)).accessibilityIdentifier("overview-number-\(index + 1)")
        Spacer()
        if !selecting { pageMenu(page: page, index: index) }
      }
    }
    .onDrag {
      dragging = page.id
      return NSItemProvider(object: page.id.raw.uuidString as NSString)
    }
    .onDrop(of: [.text], delegate: PageDropDelegate(target: page.id, model: model, dragging: $dragging))
  }

  /// The per-page chevron: Copy, Duplicate, Export, Delete.
  private func pageMenu(page: Page, index: Int) -> some View {
    Menu {
      Button { export.copy(model, ids: [page.id]) } label: { Label("Copy", systemImage: "doc.on.doc") }.accessibilityIdentifier("page-copy-\(index + 1)")
      Button { if model.duplicatePages([page.id]) { model.close() } } label: { Label("Duplicate", systemImage: "plus.square.on.square") }.accessibilityIdentifier("page-duplicate-\(index + 1)")
      Menu {
        Button("PDF") { export.export(model, title: app.title(of: model.id), ids: [page.id], as: .pdf) }
        Button("Images") { export.export(model, title: app.title(of: model.id), ids: [page.id], as: .images) }
      } label: { Label("Export", systemImage: "square.and.arrow.up") }
      if pages.count > 1 { Button(role: .destructive) { deleting = [page.id] } label: { Label("Delete", systemImage: "trash") }.accessibilityIdentifier("page-delete-\(index + 1)") }
    } label: {
      InkIcon(name: "chev", size: 16, strokeWidth: 2).foregroundStyle(Mono.muted).frame(width: 36, height: 28).contentShape(Rectangle())
    }
    .accessibilityIdentifier("page-menu-\(index + 1)")
    .accessibilityLabel("page \(index + 1) actions")
  }

  /// The dashed "+": the new-page choices (a page after the one in view).
  private var addTile: some View {
    Menu {
      newPageChoices(app: app, model: model, beforePicker: { dismiss() })
    } label: {
      RoundedRectangle(cornerRadius: 3)
        .stroke(Color.white.opacity(0.45), style: StrokeStyle(lineWidth: 1.5, dash: [6, 5]))
        .aspectRatio(PageSize.standard.x / PageSize.standard.y, contentMode: .fit)
        .overlay { InkIcon(name: "plus", size: 30, strokeWidth: 1.6).foregroundStyle(Mono.fg) }
    } primaryAction: {
      model.quickNewPage()
      model.close()
    }
    .accessibilityIdentifier("overview-add-tile")
    .accessibilityLabel("new page")
  }
}

/// Moves the dragged page to where the page it is dropped on sits.
private struct PageDropDelegate: DropDelegate {
  let target: PageID
  let model: NotebookScreenModel
  @Binding var dragging: PageID?

  func dropEntered(info: DropInfo) {
    guard let dragging, dragging != target else { return }
    let pages = model.document.pages
    guard let from = pages.firstIndex(where: { $0.id == dragging }), let to = pages.firstIndex(where: { $0.id == target }) else { return }
    model.movePage(from: from, to: to)
  }

  func dropUpdated(info: DropInfo) -> DropProposal? { DropProposal(operation: .move) }

  func performDrop(info: DropInfo) -> Bool {
    dragging = nil
    model.close()
    return true
  }
}

/// One page's picture, drawn by the engine from the saved notebook; the paper colour stands in until it is ready.
struct PageThumbnail: View {
  let app: AppModel
  let notebook: UUID
  let page: Page
  let revision: Int
  @State private var image: UIImage?

  var body: some View {
    ZStack {
      Rectangle().fill(Color(red: page.paper.fill.r, green: page.paper.fill.g, blue: page.paper.fill.b))
      if let image { Image(uiImage: image).resizable() }
    }
    .task(id: "\(page.id.raw)-\(revision)-\(page.background.templateString ?? "pdf")") {
      image = await app.previews.thumbnail(of: page, in: notebook, width: 360)
      // A page added a moment ago is not in the saved notebook yet (the autosave waits for a quiet second): ask again once.
      if image == nil {
        try? await Task.sleep(nanoseconds: 1_800_000_000)
        image = await app.previews.thumbnail(of: page, in: notebook, width: 360)
      }
    }
  }
}
