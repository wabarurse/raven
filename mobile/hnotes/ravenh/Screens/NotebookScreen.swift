import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// Native PencilKit canvas with page controls in the navigation bar and the
/// writing tools in a row above it. Saves locally, then syncs. An "infinite"
/// notebook is one page whose canvas grows as you write: no page indicator,
/// page manager, pull-to-add or PDF import; "template" styles that whole canvas.
struct NotebookScreen: View {
  @EnvironmentObject private var app: AppModel
  @Environment(\.scenePhase) private var scenePhase
  @StateObject private var model: NotebookModel
  @State private var managing = false
  @State private var renaming = false
  @State private var titleDraft = ""
  @State private var photo: PhotosPickerItem?
  @State private var importingPdf = false
  @State private var exporting = false

  init(hnoteId: String, app: AppModel) {
    // StateObject's autoclosure runs once, on the first body evaluation.
    _model = StateObject(wrappedValue: NotebookModel(hnoteId: hnoteId, app: app))
  }

  var body: some View {
    VStack(spacing: 0) {
      if let error = model.saveError {
        HStack {
          Text(error).font(.footnote).foregroundStyle(.red)
          Spacer()
          Button("retry") { model.retrySave() }.font(.footnote)
        }
        .padding(.horizontal, 12).padding(.vertical, 6)
        .background(.red.opacity(0.08))
      }
      toolbar
      Divider()
      HnoteCanvasView(controller: model.canvas)
        .ignoresSafeArea(edges: .bottom)
        .accessibilityIdentifier("hnote-canvas")
    }
    .navigationTitle(model.title)
    .navigationBarTitleDisplayMode(.inline)
    .toolbar { navigationItems }
    .toolbarRole(.editor)
    .sheet(isPresented: $managing) {
      PageManagerScreen(model: model)
    }
    // While the page manager is up it presents the share sheet itself.
    .sheet(item: Binding(get: { managing ? nil : model.shareItem }, set: { model.shareItem = $0 })) { item in
      ShareSheet(url: item.url) { try? FileManager.default.removeItem(at: item.cleanup) }
    }
    .alert("rename notebook", isPresented: $renaming) {
      TextField("untitled", text: $titleDraft)
      Button("save") { model.rename(titleDraft.trimmingCharacters(in: .whitespacesAndNewlines)) }
      Button("cancel", role: .cancel) {}
    }
    .confirmationDialog("delete this page? this cannot be undone.", isPresented: Binding(get: { model.pageLongPressed != nil }, set: { if !$0 { model.pageLongPressed = nil } }), titleVisibility: .visible) {
      Button("delete", role: .destructive) {
        if let id = model.pageLongPressed { Task { await model.deletePage(id) } }
        model.pageLongPressed = nil
      }
      Button("cancel", role: .cancel) { model.pageLongPressed = nil }
    }
    .alert("something went wrong", isPresented: Binding(get: { model.toast != nil }, set: { if !$0 { model.toast = nil } })) {
      Button("ok", role: .cancel) {}
    } message: { Text(model.toast ?? "") }
    .fileImporter(isPresented: $importingPdf, allowedContentTypes: [.pdf]) { result in
      if case .success(let url) = result { Task { await model.importPdf(url) } }
    }
    .onChange(of: photo) { _, item in
      guard let item else { return }
      Task {
        if let data = try? await item.loadTransferable(type: Data.self) { await model.addImage(data: data) }
        photo = nil
      }
    }
    .onChange(of: scenePhase) { _, phase in
      // Backgrounding doesn't leave this screen; flush so debounced saves aren't
      // lost, and remember the viewport in case the app is killed back there.
      if phase != .active { model.rememberViewport(); Task { try? await model.flushAll() } }
    }
    .onDisappear { model.leave() }
    .task {
      // UI-test readout of the viewport (XCUITest cannot see inside PencilKit).
      guard AppConfig.isUITest else { return }
      while !Task.isCancelled {
        model.refreshViewportReadout()
        try? await Task.sleep(nanoseconds: 250_000_000)
      }
    }
  }

  @ToolbarContentBuilder private var navigationItems: some ToolbarContent {
    ToolbarItem(placement: .principal) {
      Button {
        titleDraft = model.hnote?.title ?? ""
        renaming = true
      } label: {
        VStack(spacing: 0) {
          Text(model.title).font(.headline).lineLimit(1)
          Text(model.saveError != nil ? "save failed" : model.saving ? "saving…" : "saved")
            .font(.caption2).foregroundStyle(model.saveError != nil ? .red : .secondary)
            .accessibilityIdentifier("save-state")
        }
      }
      .buttonStyle(.plain)
      .accessibilityLabel("rename notebook")
      .accessibilityIdentifier("hnote-title")
    }
    ToolbarItemGroup(placement: .topBarTrailing) {
      if model.infinite {
        Button { model.jumpToContent() } label: { Image(systemName: "scope") }
          .accessibilityLabel("jump to content")
          .accessibilityIdentifier("jump-to-content-button")
        Menu {
          ForEach(PageTemplate.all) { template in
            Button(template.label) { model.setCanvasTemplate(template.value) }
          }
        } label: { Text("template") }
          .accessibilityLabel("canvas template")
      } else {
        Menu {
          ForEach(PageTemplate.all) { template in
            Button(template.label) { Task { await model.addPage(template: template.value) } }
          }
        } label: { Label("page", systemImage: "plus") }
          .accessibilityLabel("add page")
        Button {
          Task { try? await model.flushAll(); managing = true }
        } label: {
          Text("\(model.pages.isEmpty ? 0 : model.activePageIndex + 1)/\(model.pages.count)")
            .monospacedDigit()
        }
        .accessibilityLabel("pages")
        .accessibilityIdentifier("pages-button")
      }
    }
  }

  private var toolbar: some View {
    ScrollView(.horizontal, showsIndicators: false) {
      HStack(spacing: 10) {
        if AppConfig.isUITest {
          // Leading, so it is on screen (hittable) at any phone width.
          Button("test ink") { Task { await model.drawTestStroke() } }
            .accessibilityIdentifier("test-ink-button")
          if model.infinite {
            Button("test pan") { Task { await model.panTestViewportAway() } }
              .accessibilityIdentifier("test-pan-button")
            Text(model.viewportReadout).font(.caption2).lineLimit(1).fixedSize()
              .accessibilityIdentifier("viewport-readout")
          }
        }
        ForEach(CanvasTool.allCases) { tool in
          Button { model.tool = tool } label: {
            Image(systemName: tool.symbol)
              .frame(width: 34, height: 34)
              .background(model.tool == tool ? Color.accentColor.opacity(0.18) : .clear, in: RoundedRectangle(cornerRadius: 8))
          }
          .accessibilityLabel(tool.rawValue)
          .accessibilityAddTraits(model.tool == tool ? .isSelected : [])
        }
        Divider().frame(height: 22)
        ForEach(CanvasConstants.colors, id: \.hex) { swatch in
          Button { model.color = swatch.hex } label: {
            Circle().fill(Color(hex: swatch.hex))
              .frame(width: 22, height: 22)
              .overlay(Circle().strokeBorder(model.color == swatch.hex ? Color.accentColor : .clear, lineWidth: 2).padding(-3))
          }
          .accessibilityLabel(swatch.label)
        }
        Button { stepWidth() } label: {
          HStack(spacing: 4) {
            Circle().fill(.primary).frame(width: currentWidth.value + 4, height: currentWidth.value + 4)
            Text(String(currentWidth.label.prefix(1))).font(.caption2)
          }
          .frame(width: 44, height: 34)
        }
        .accessibilityLabel("stroke width: \(currentWidth.label) (tap to change)")
        Divider().frame(height: 22)
        Button { model.undo() } label: { Image(systemName: "arrow.uturn.backward").frame(width: 34, height: 34) }
          .disabled(!model.canUndo).accessibilityLabel("undo")
        Button { model.redo() } label: { Image(systemName: "arrow.uturn.forward").frame(width: 34, height: 34) }
          .disabled(!model.canRedo).accessibilityLabel("redo")
        Divider().frame(height: 22)
        PhotosPicker(selection: $photo, matching: .images) { Text("+ image") }
          .disabled(model.activePageId == nil)
          .accessibilityLabel("add image")
        if !model.infinite {
          Button("+ pdf") { importingPdf = true }.accessibilityLabel("import pdf")
        }
        Button(exporting ? "exporting…" : "export") {
          exporting = true
          Task { await model.exportPdf(); exporting = false }
        }
        .disabled(exporting || model.pages.isEmpty)
        .accessibilityLabel("export pdf")
      }
      .font(.subheadline)
      .padding(.horizontal, 12).padding(.vertical, 6)
    }
    .background(.bar)
  }

  private var currentWidth: (label: String, value: Double) {
    CanvasConstants.strokeWidths.first { $0.value == model.strokeWidth } ?? CanvasConstants.strokeWidths[1]
  }

  private func stepWidth() {
    let widths = CanvasConstants.strokeWidths
    let index = widths.firstIndex { $0.value == model.strokeWidth } ?? 1
    model.strokeWidth = widths[(index + 1) % widths.count].value
  }
}

extension Color {
  init(hex: String) {
    var value: UInt64 = 0
    Scanner(string: hex.replacingOccurrences(of: "#", with: "")).scanHexInt64(&value)
    self.init(red: Double((value >> 16) & 0xFF) / 255, green: Double((value >> 8) & 0xFF) / 255, blue: Double(value & 0xFF) / 255)
  }
}

/// UIActivityViewController for a file URL (PDF export, selection screenshots).
struct ShareSheet: UIViewControllerRepresentable {
  let url: URL
  var onDismiss: () -> Void = {}

  func makeUIViewController(context: Context) -> UIActivityViewController {
    let controller = UIActivityViewController(activityItems: [url], applicationActivities: nil)
    controller.completionWithItemsHandler = { _, _, _, _ in onDismiss() }
    return controller
  }

  func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
