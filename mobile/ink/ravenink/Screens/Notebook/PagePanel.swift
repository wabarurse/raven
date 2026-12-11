import SwiftUI
import UniformTypeIdentifiers
import InkCore

/// The page panel (and the page overview): every page as a thumbnail with its number and kind, the page in view lit; tap a page to go to it, tap its circle to
/// select it (for delete), drag a row to reorder, "+" adds a page after the one in view. Delete and reorder are undoable (the notebook's undo stack).
struct PagePanel: View {
  @ObservedObject var app: AppModel
  @ObservedObject var model: NotebookScreenModel
  @State private var selection: Set<PageID> = []
  @State private var dragging: PageID?
  @State private var confirmDelete = false

  var body: some View {
    let pages = model.document.pages
    VStack(spacing: 0) {
      HStack(spacing: 4) {
        Text("Pages").font(Mono.title(15))
        Spacer()
        IconButton(icon: "plus", identifier: "panel-add", label: "add page") { model.addPage() }
        IconButton(icon: "trash", color: selection.isEmpty ? Mono.dim : Mono.fg, enabled: !selection.isEmpty && selection.count < pages.count, identifier: "panel-delete", label: "delete selected pages") { confirmDelete = true }
        IconButton(icon: "x", identifier: "panel-close", label: "close") { app.showPages = false }
      }
      .padding(.leading, 20).padding(.trailing, 6).frame(height: 56)
      Divider().overlay(Mono.line)
      ScrollView {
        LazyVStack(spacing: 6) {
          ForEach(Array(pages.enumerated()), id: \.element.id) { index, page in
            row(page: page, index: index)
          }
        }
        .padding(10)
      }
    }
    .frame(width: 300)
    .background(Mono.p1)
    .overlay(alignment: .leading) { Rectangle().fill(Mono.line).frame(width: 1) }
    .shadow(color: .black.opacity(0.8), radius: 20, x: -10)
    .onAppear { model.close() }   // the thumbnails are drawn from the saved files
    .confirmationDialog("Delete \(selection.count) page\(selection.count == 1 ? "" : "s")?", isPresented: $confirmDelete, titleVisibility: .visible) {
      Button("Delete", role: .destructive) { if model.deletePages(selection) { selection = [] } }
      Button("Cancel", role: .cancel) {}
    } message: { Text("You can undo it.") }
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("page-panel")
  }

  private func row(page: Page, index: Int) -> some View {
    let current = index == model.pageIndex
    let picked = selection.contains(page.id)
    return HStack(spacing: 12) {
      Button { model.jump(to: index) } label: {
        PageThumbnail(app: app, notebook: model.id, page: page, revision: model.pagesRevision).frame(width: 88, height: 88 * page.size.y / page.size.x)
      }
      .buttonStyle(FlatButtonStyle())
      VStack(alignment: .leading, spacing: 2) {
        Text("\(index + 1)").font(Mono.title(14))
        Text(label(of: page)).font(Mono.caption(12)).foregroundStyle(Mono.muted).lineLimit(2)
      }
      Spacer(minLength: 0)
      InkIcon(name: "grip", size: 18).foregroundStyle(Mono.dim)
      Button {
        if picked { selection.remove(page.id) } else { selection.insert(page.id) }
      } label: {
        ZStack {
          Circle().stroke(picked ? Mono.fg : Mono.dim, lineWidth: 1.5)
          if picked { Circle().fill(Mono.fg).padding(3); InkIcon(name: "check", size: 12, strokeWidth: 2.4).foregroundStyle(.black) }
        }
        .frame(width: 24, height: 24).frame(width: 40, height: 44).contentShape(Rectangle())
      }
      .buttonStyle(FlatButtonStyle())
      .accessibilityIdentifier("page-select-\(index + 1)")
    }
    .padding(8)
    .background(current ? Color(hex: 0x1A1A1A) : Color.clear, in: RoundedRectangle(cornerRadius: 12))
    .contentShape(RoundedRectangle(cornerRadius: 12))
    .onDrag {
      dragging = page.id
      return NSItemProvider(object: page.id.raw.uuidString as NSString)
    }
    .onDrop(of: [.text], delegate: PageDropDelegate(target: page.id, model: model, dragging: $dragging))
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("page-row-\(index + 1)")
  }

  private func label(of page: Page) -> String {
    if let pdf = page.background.pdfPage { return "PDF · page \(pdf.index + 1)" }
    return page.background.template.map { $0.label.capitalized } ?? "Custom"
  }
}

/// Moves the dragged page to where the row it is over sits.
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
    .clipShape(RoundedRectangle(cornerRadius: 3))
    .task(id: "\(page.id.raw)-\(revision)-\(page.background.templateString ?? "pdf")") {
      image = await app.previews.thumbnail(of: page, in: notebook)
      // A page added a moment ago is not in the saved notebook yet (the autosave waits for a quiet second): ask again once.
      if image == nil {
        try? await Task.sleep(nanoseconds: 1_800_000_000)
        image = await app.previews.thumbnail(of: page, in: notebook)
      }
    }
  }
}
