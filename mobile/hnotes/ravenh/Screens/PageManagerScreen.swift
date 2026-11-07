import SwiftUI

/// The raven page manager (PageManager.svelte): a layer over the notebook
/// with "pages" and three pill buttons (+ add, select / done, close), a
/// three-column thumbnail grid — tap to jump; in select mode tap to pick —
/// and, while selecting, the action bar: "n selected", duplicate, move to…,
/// export, delete.
struct PageManagerScreen: View {
  @ObservedObject var model: NotebookModel
  let onClose: () -> Void
  @EnvironmentObject private var app: AppModel
  @State private var selecting = false
  @State private var selected = Set<String>()
  @State private var exporting = false
  @State private var actionSheet: ActionSheetRequest?

  private let columns = Array(repeating: GridItem(.flexible(), spacing: 14), count: 3)

  /// An infinite note is one canvas and never takes pages, so it is not a move target.
  private var moveTargets: [Hnote] { app.hnotes.filter { $0.id != model.hnoteId && $0.layout != .infinite } }

  var body: some View {
    VStack(spacing: 0) {
      // `.mobile-list-header`
      HStack(spacing: 8) {
        Text("pages").font(Type.sheetTitle).foregroundStyle(Theme.text)
          .frame(maxWidth: .infinity, alignment: .leading)
          .accessibilityAddTraits(.isHeader)
          .accessibilityIdentifier("page-manager-title")
        PillButton(title: "+ add", action: add)
        PillButton(title: selecting ? "done" : "select", pressed: selecting) { if selecting { reset() } else { selecting = true } }
        PillButton(title: "close", action: onClose)
      }
      .padding(.top, 10).padding(.horizontal, 16).padding(.bottom, 6)

      // `.mobile-page-grid`
      ScrollView {
        LazyVGrid(columns: columns, alignment: .leading, spacing: 14) {
          ForEach(Array(model.pages.enumerated()), id: \.element.id) { index, page in
            thumb(page, index: index)
          }
        }
        .padding(.horizontal, 16).padding(.vertical, 12)
      }

      if selecting { actions }
    }
    .background(Theme.bg.ignoresSafeArea())
    .accessibilityElement(children: .contain)
    .accessibilityLabel("pages")
    .ravenActionSheet($actionSheet)
    .sheet(item: $model.shareItem) { item in
      ShareSheet(url: item.url) { try? FileManager.default.removeItem(at: item.cleanup) }
    }
  }

  /// `.mobile-page-thumb` / `.mobile-page-image` / `.mobile-check`
  private func thumb(_ page: HnotePage, index: Int) -> some View {
    let isSelected = selected.contains(page.id)
    return Button {
      if selecting { toggle(page.id) } else { model.jump(to: index); onClose() }
    } label: {
      VStack(spacing: 4) {
        BlobThumbnail(url: page.previewUrl ?? page.backgroundUrl, template: page.template)
          .aspectRatio(CanvasConstants.pageAspectRatio, contentMode: .fit)
          .clipShape(RoundedRectangle(cornerRadius: 4))
          .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(isSelected ? Theme.accent : Color.clear, lineWidth: 2))
          .overlay(alignment: .topTrailing) {
            if selecting {
              ZStack {
                Circle().fill(isSelected ? Theme.accent : Color.black.opacity(0.3))
                Circle().strokeBorder(isSelected ? Theme.accent : Color.white, lineWidth: 2)
                if isSelected { LucideIcon(name: "check", size: 13, strokeWidth: 2.5).foregroundStyle(Theme.onAccent) }
              }
              .frame(width: 22, height: 22)
              .padding(6)
            }
          }
        Text("\(index + 1)").font(Type.thumb).foregroundStyle(Theme.thumbLabel)
      }
    }
    .buttonStyle(.raven)
    .accessibilityLabel("page \(index + 1)")
    .accessibilityAddTraits(isSelected ? .isSelected : [])
  }

  /// `.mobile-page-actions`
  private var actions: some View {
    GeometryReader { geo in
    ScrollView(.horizontal, showsIndicators: false) {
      HStack(spacing: 8) {
        Text("\(selected.count) selected").font(Type.action).foregroundStyle(Theme.thumbLabel).lineLimit(1)
          .frame(maxWidth: .infinity, alignment: .leading)
        Chip(title: "duplicate", disabled: selected.isEmpty) { act { try $0.duplicatePages(model.hnoteId, pageIds: Array(selected)) } }
        Chip(title: "move to…", disabled: selected.isEmpty || moveTargets.isEmpty) {
          actionSheet = ActionSheetRequest(title: "move \(selected.count) page(s) to…", options: moveTargets.map { target in
            SheetOption(text: target.displayTitle) { act { try $0.movePages(Array(selected), to: target.id) } }
          })
        }
        Chip(title: exporting ? "exporting…" : "export", disabled: selected.isEmpty || exporting) {
          exporting = true
          Task { await model.exportPdf(pageIds: selected); exporting = false }
        }
        Chip(title: "delete", destructive: true, disabled: selected.isEmpty) {
          actionSheet = .confirmDestructive("delete pages", "delete \(selected.count) page(s)? this cannot be undone.", "delete") {
            act { try $0.deletePages(Array(selected)) }
          }
        }
      }
      .padding(.horizontal, 16).padding(.vertical, 10)
      .frame(minWidth: geo.size.width)
    }
    }
    .frame(height: 56)
    .overlay(alignment: .top) { Rectangle().fill(Theme.border).frame(height: 1) }
  }

  private func add() {
    actionSheet = ActionSheetRequest(title: "new page template", options:
      [SheetOption(text: "same as current") { Task { await model.addPage(template: model.activePage?.template ?? "blank") } }]
      + PageTemplate.all.map { template in SheetOption(text: template.label) { Task { await model.addPage(template: template.value) } } })
  }

  private func toggle(_ id: String) {
    if selected.contains(id) { selected.remove(id) } else { selected.insert(id) }
  }

  private func reset() {
    selecting = false
    selected = []
  }

  /// Flush pending ink first (page copies and moves read the saved blobs), then write.
  private func act(_ body: @escaping (HnoteRepo) throws -> Void) {
    Task {
      do {
        try await model.flushAll()
        model.edit(body)
        reset()
      } catch { /* flushAll already surfaced the save error */ }
    }
  }
}
