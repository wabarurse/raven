import SwiftUI

/// Page overview / manager: a thumbnail grid of a notebook's pages. Tap to
/// jump; "select" enables multi-select with duplicate, move to another
/// notebook, export to PDF and delete. "+ add" appends a page in a template.
struct PageManagerScreen: View {
  @ObservedObject var model: NotebookModel
  @EnvironmentObject private var app: AppModel
  @Environment(\.dismiss) private var dismiss
  @State private var selecting = false
  @State private var selected = Set<String>()
  @State private var confirmingDelete = false
  @State private var exporting = false

  private let columns = [GridItem(.adaptive(minimum: 110), spacing: 14)]

  /// An infinite note is one canvas and never takes pages, so it is not a move target.
  private var moveTargets: [Hnote] { app.hnotes.filter { $0.id != model.hnoteId && $0.layout != .infinite } }

  var body: some View {
    NavigationStack {
      ScrollView {
        LazyVGrid(columns: columns, spacing: 16) {
          ForEach(Array(model.pages.enumerated()), id: \.element.id) { index, page in
            Button {
              if selecting { toggle(page.id) } else { model.jump(to: index); dismiss() }
            } label: {
              VStack(spacing: 6) {
                BlobThumbnail(url: page.previewUrl ?? page.backgroundUrl, template: page.template)
                  .aspectRatio(CanvasConstants.pageAspectRatio, contentMode: .fit)
                  .clipShape(RoundedRectangle(cornerRadius: 6))
                  .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(selected.contains(page.id) ? Color.accentColor : Color.secondary.opacity(0.3), lineWidth: selected.contains(page.id) ? 3 : 1))
                  .overlay(alignment: .topTrailing) {
                    if selecting {
                      Image(systemName: selected.contains(page.id) ? "checkmark.circle.fill" : "circle")
                        .font(.title3).foregroundStyle(selected.contains(page.id) ? Color.accentColor : .secondary)
                        .padding(6)
                    }
                  }
                Text("\(index + 1)").font(.caption).foregroundStyle(.secondary)
              }
            }
            .buttonStyle(.plain)
            .accessibilityLabel("page \(index + 1)")
          }
        }
        .padding(16)
      }
      .navigationTitle("pages")
      .navigationBarTitleDisplayMode(.inline)
      .toolbar {
        ToolbarItem(placement: .topBarLeading) {
          Menu {
            Button("same as current") { Task { await model.addPage(template: model.activePage?.template ?? "blank") } }
            ForEach(PageTemplate.all) { template in
              Button(template.label) { Task { await model.addPage(template: template.value) } }
            }
          } label: { Label("add", systemImage: "plus") }
        }
        ToolbarItemGroup(placement: .topBarTrailing) {
          Button(selecting ? "done" : "select") { if selecting { reset() } else { selecting = true } }
          Button("close") { dismiss() }
        }
        if selecting {
          ToolbarItemGroup(placement: .bottomBar) {
            Button("duplicate") { act { try $0.duplicatePages(model.hnoteId, pageIds: Array(selected)) } }
              .disabled(selected.isEmpty)
            Menu("move to") {
              if moveTargets.isEmpty { Text("no other notebook") }
              ForEach(moveTargets) { target in
                Button(target.displayTitle) { act { try $0.movePages(Array(selected), to: target.id) } }
              }
            }
            .disabled(selected.isEmpty)
            Button(exporting ? "exporting…" : "export") {
              exporting = true
              Task { await model.exportPdf(pageIds: selected); exporting = false }
            }
            .disabled(selected.isEmpty || exporting)
            Spacer()
            Button("delete", role: .destructive) { confirmingDelete = true }
              .disabled(selected.isEmpty)
          }
        }
      }
      .confirmationDialog("delete \(selected.count) page(s)? this cannot be undone.", isPresented: $confirmingDelete, titleVisibility: .visible) {
        Button("delete", role: .destructive) { act { try $0.deletePages(Array(selected)) } }
        Button("cancel", role: .cancel) {}
      }
      .sheet(item: $model.shareItem) { item in
        ShareSheet(url: item.url) { try? FileManager.default.removeItem(at: item.cleanup) }
      }
    }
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
