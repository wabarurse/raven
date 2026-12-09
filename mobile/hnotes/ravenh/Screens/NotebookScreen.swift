import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// The raven notebook screen (HnoteScreen.svelte): a 48pt header — back,
/// the title with its save state underneath, page controls — one scrolling
/// tool row (pen / eraser / lasso, swatches, width stepper, undo / redo,
/// + image / + pdf / export) over the PencilKit canvas. Saves locally, then
/// syncs. An "infinite" notebook is one canvas that grows as you write: no
/// page indicator, page manager or PDF import; "template" styles that canvas.
struct NotebookScreen: View {
  @EnvironmentObject private var app: AppModel
  @Environment(\.scenePhase) private var scenePhase
  @StateObject private var model: NotebookModel
  @State private var managing = false
  @State private var photo: PhotosPickerItem?
  @State private var importingPdf = false
  @State private var exporting = false
  @State private var actionSheet: ActionSheetRequest?
  @State private var colorSettings = false
  @State private var widthSettings = false
  @State private var nibSettings = false
  @State private var eraserSettings = false
  @State private var imageInsert = false
  @State private var gallery = false
  /// The "+ scan" sheet: pick scanned pages to import.
  @State private var scanSheet = false
  /// The image tool's recent photos, prefetched as the notebook opens.
  @StateObject private var photos = RecentPhotosProvider.makeDefault()

  /// Back to the library (the notebook's tab stays open).
  private let onBack: () -> Void

  init(hnoteId: String, app: AppModel, onBack: @escaping () -> Void) {
    // StateObject's autoclosure runs once, on the first body evaluation.
    _model = StateObject(wrappedValue: NotebookModel(hnoteId: hnoteId, app: app))
    self.onBack = onBack
  }

  var body: some View {
    VStack(spacing: 0) {
      header
      if let error = model.saveError {
        HStack(spacing: 8) {
          Text(error).font(Type.error).foregroundStyle(Theme.errorText)
          Button("retry") { model.retrySave() }.font(Type.error).foregroundStyle(Theme.accent).buttonStyle(.raven)
          Spacer(minLength: 0)
        }
        .padding(.horizontal, 16).padding(.vertical, 10)
        .background(Theme.bg)
        .accessibilityElement(children: .combine)
      }
      VStack(spacing: 0) {
        toolbar
        HnoteCanvasView(controller: model.canvas)
          .ignoresSafeArea(edges: .bottom)
          .accessibilityIdentifier("hnote-canvas")
      }
      // While the title is being renamed, a tap or stroke anywhere below the
      // header ends it (and dismisses the keyboard) instead of drawing under it.
      .overlay { TitleEditShield(editor: model.titleEditor, onCommit: model.commitTitle) }
    }
    .background(Theme.canvas)
    .toolbar(.hidden, for: .navigationBar)
    .navigationBarBackButtonHidden(true)
    // The page manager is a layer over the whole screen (`.mobile-page-manager`), shown at once.
    .overlay { if managing && !model.infinite { PageManagerScreen(source: model) { managing = false } } }
    .ravenSheet(presented: scanSheet) {
      ScanImportSheet(scans: app.scans, infinite: model.infinite, onClose: { scanSheet = false }) { ids in
        scanSheet = false
        Task { await model.importScans(ids) }
      }
    }
    .ravenActionSheet($actionSheet)
    // While the page manager is up it presents the share sheet itself.
    .sheet(item: Binding(get: { managing ? nil : model.shareItem }, set: { model.shareItem = $0 })) { item in
      ShareSheet(url: item.url) { try? FileManager.default.removeItem(at: item.cleanup) }
    }
    // A Pencil double-tap / squeeze set to "show colour palette" / "ink attributes".
    .onChange(of: model.requestedPopover) { _, popover in
      guard let popover else { return }
      model.requestedPopover = nil
      switch popover {
      case .colors: colorSettings = true
      case .widths: widthSettings = true
      }
    }
    .onChange(of: model.pageLongPressed) { _, pageId in
      guard let pageId else { return }
      actionSheet = .confirmDestructive("delete page", "delete this page? this cannot be undone.", "delete") {
        Task { await model.deletePage(pageId) }
      }
      model.pageLongPressed = nil
    }
    .alert("something went wrong", isPresented: Binding(get: { model.toast != nil }, set: { if !$0 { model.toast = nil } })) {
      Button("ok", role: .cancel) {}
    } message: { Text(model.toast ?? "") }
    .fileImporter(isPresented: $importingPdf, allowedContentTypes: [.pdf]) { result in
      if case .success(let url) = result { Task { await model.importPdf(url) } }
    }
    .photosPicker(isPresented: $gallery, selection: $photo, matching: .images)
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
      if phase != .active { model.commitTitle(); model.rememberViewport(); Task { try? await model.flushAll() } }
    }
    .onDisappear { model.leave() }
    // Thumbnails decoded now, so the image tool opens with them in place.
    .onAppear { photos.prefetch() }
    .task {
      // UI-test readout of the viewport (XCUITest cannot see inside PencilKit).
      guard AppConfig.isUITest else { return }
      while !Task.isCancelled {
        model.refreshViewportReadout()
        try? await Task.sleep(nanoseconds: 250_000_000)
      }
    }
  }

  // MARK: Header (`.mobile-header` + `.mobile-hnote-heading`)

  private var header: some View {
    ScreenHeader {
      BackButton(label: "handwritten", accessibilityLabel: "back to handwritten notes") { onBack() }
    } center: {
      VStack(spacing: 0) {
        NotebookTitleField(editor: model.titleEditor, title: model.title, onBegin: model.beginTitleEdit, onCommit: model.commitTitle)
        Text(model.saveError != nil ? "save failed" : model.saving ? "saving…" : "saved")
          .font(Type.saveState).foregroundStyle(model.saveError != nil ? Theme.errorText : Theme.muted)
          .padding(.bottom, 3)
          .accessibilityIdentifier("save-state")
      }
    } trailing: {
      if model.infinite {
        HnoteAction(action: { model.jumpToContent() }) { LucideIcon(name: "scan-search", size: 17) }
          .accessibilityLabel("jump to content")
          .accessibilityIdentifier("jump-to-content-button")
        HnoteAction("template") {
          actionSheet = ActionSheetRequest(title: "canvas template", options: PageTemplate.all.map { template in
            SheetOption(text: template.label) { model.setCanvasTemplate(template.value) }
          })
        }
        .ravenDisabled(model.activePageId == nil)
        .accessibilityLabel("canvas template")
      } else {
        HnoteAction("+ page") {
          actionSheet = ActionSheetRequest(title: "add page", options: PageTemplate.all.map { template in
            SheetOption(text: template.label) { Task { await model.addPage(template: template.value) } }
          })
        }
        .accessibilityLabel("add page")
        HnoteAction(action: { Task { try? await model.flushAll(); managing = true } }) {
          Text("pages")
          Text("\(model.pages.isEmpty ? 0 : model.activePageIndex + 1)/\(model.pages.count)").font(Type.count).foregroundStyle(Theme.muted)
        }
        .ravenDisabled(model.pages.isEmpty)
        .accessibilityLabel("pages")
        .accessibilityValue("page \(model.activePageIndex + 1) of \(model.pages.count)")
        .accessibilityIdentifier("pages-button")
      }
    }
  }

  // MARK: Tool row (`.mobile-hnote-toolbar` / `.mobile-hnote-row`)

  private var toolbar: some View {
    GeometryReader { geo in
      ScrollView(.horizontal, showsIndicators: false) {
        HStack(spacing: 1) {
          if AppConfig.isUITest {
            // Leading, so it is on screen (hittable) at any phone width.
            HnoteAction("test ink") { Task { await model.drawTestStroke() } }
              .accessibilityIdentifier("test-ink-button")
            HnoteAction("hold stroke") { model.holdTestStroke() }
              .accessibilityIdentifier("test-hold-stroke-button")
            // The real undo / redo sit at the row's far end, off a phone's width.
            HnoteAction("u") { model.undo() }.accessibilityIdentifier("test-undo-button")
            HnoteAction("r") { model.redo() }.accessibilityIdentifier("test-redo-button")
            if model.infinite {
              HnoteAction("test pan") { Task { await model.panTestViewportAway() } }
                .accessibilityIdentifier("test-pan-button")
              Text(model.viewportReadout).font(Type.widthLabel).foregroundStyle(Theme.muted).lineLimit(1).fixedSize()
                .accessibilityIdentifier("viewport-readout")
            }
          }
          ForEach(CanvasTool.allCases) { tool in
            ToolButton(pressed: model.tool == tool, label: tool.rawValue, action: {
              // Tapping the tool in hand again opens its popover: the pen's
              // settings, the eraser's options.
              guard model.tool == tool else { model.tool = tool; return }
              switch tool {
              case .pen: nibSettings = true
              case .eraser: eraserSettings = true
              case .lasso: break
              }
            }) {
              LucideIcon(name: tool.lucide, size: 19)
            }
            .accessibilityIdentifier("tool-\(tool.rawValue)")
            .popover(isPresented: popoverBinding(for: tool), arrowEdge: .top) {
              switch tool {
              case .pen: PenNibSettingsView(model: model).presentationCompactAdaptation(.popover)
              case .eraser: EraserSettingsView(prefs: model.prefs).presentationCompactAdaptation(.popover)
              default: EmptyView()
              }
            }
          }
          divider
          // GoodNotes-style: the colour swatches and the width presets are
          // separate rows, each with its own popover button (colour: swatches +
          // wheel; width: the three presets + slider). The pen in hand is the
          // selected colour × width. Tapping the selected colour / width again
          // opens that row's popover.
          ForEach(model.colorStore.colors) { preset in
            let selected = model.colorStore.selectedID == preset.id
            Button {
              if selected && model.tool.inks { colorSettings = true } else { model.selectColor(preset) }
            } label: {
              ColorSwatch(hex: preset.hex, selected: selected && model.tool.inks)
                .padding(.horizontal, 1)
                .frame(height: 40)
            }
            .buttonStyle(.raven)
            .accessibilityLabel(preset.displayName)
            .accessibilityIdentifier("color-swatch")
            .accessibilityAddTraits(selected ? .isSelected : [])
            .contextMenu {
              if model.colorStore.canRemove {
                Button(role: .destructive) { model.removeColor(preset) } label: { Text("remove colour") }
              }
            }
          }
          // The colour popover: swatches + wheel.
          ToolButton(pressed: colorSettings, label: "colours", action: { colorSettings = true }) {
            ZStack {
              Circle().strokeBorder(
                AngularGradient(colors: stride(from: 0.0, through: 1.0, by: 1.0 / 6).map { Color(hue: $0, saturation: 0.7, brightness: 1) }, center: .center),
                lineWidth: 3)
                .frame(width: 26, height: 26)
              Circle().fill(Color(hex: model.color)).frame(width: 16, height: 16)
            }
          }
          .accessibilityIdentifier("color-settings")
          .popover(isPresented: $colorSettings, arrowEdge: .top) {
            ColorSettingsView(model: model)
              .presentationCompactAdaptation(.popover)
          }
          divider
          ForEach(model.widths.widths) { preset in
            let selected = model.widths.selectedID == preset.id
            Button {
              if selected && model.tool.inks { widthSettings = true } else { model.selectWidth(preset) }
            } label: {
              WidthSwatch(width: preset.width, selected: selected && model.tool.inks, size: 28)
                .padding(.horizontal, 2)
                .frame(height: 40)
            }
            .buttonStyle(.raven)
            .accessibilityLabel(preset.displayName)
            .accessibilityIdentifier("width-preset")
            .accessibilityAddTraits(selected ? .isSelected : [])
          }
          // The width popover: only widths (the three presets + slider).
          ToolButton(pressed: widthSettings, label: "stroke width", action: { widthSettings = true }) {
            Image(systemName: "lineweight").font(.system(size: 18, weight: .medium))
          }
          .accessibilityIdentifier("width-settings")
          .popover(isPresented: $widthSettings, arrowEdge: .top) {
            WidthSettingsView(model: model)
              .presentationCompactAdaptation(.popover)
          }
          Spacer(minLength: 0)
          ToolButton(disabled: !model.canUndo, label: "undo", action: { model.undo() }) { LucideIcon(name: "undo-2", size: 19) }
          ToolButton(disabled: !model.canRedo, label: "redo", action: { model.redo() }) { LucideIcon(name: "redo-2", size: 19) }
          divider
          HnoteAction("+ image") { imageInsert = true }
            .ravenDisabled(model.activePageId == nil)
            .accessibilityLabel("add image")
            .accessibilityIdentifier("add-image-button")
            .popover(isPresented: $imageInsert, arrowEdge: .top) {
              ImageInsertView(
                photos: photos,
                insert: { recent in
                  imageInsert = false
                  Task {
                    if let data = await photos.imageData(for: recent) { await model.addImage(data: data) }
                    else { model.toast = "add image failed — could not read this photo." }
                  }
                },
                openGallery: {
                  imageInsert = false
                  // After the popover is gone: one presentation at a time.
                  DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { gallery = true }
                })
              .presentationCompactAdaptation(.popover)
            }
          // Beside the image tool: scanned pages from the pool (or a new scan).
          HnoteAction("+ scan") { scanSheet = true }
            .ravenDisabled(model.activePageId == nil)
            .accessibilityLabel("import scanned page")
            .accessibilityIdentifier("import-scan-button")
          if !model.infinite {
            HnoteAction("+ pdf") { importingPdf = true }.accessibilityLabel("import pdf")
          }
          HnoteAction(exporting ? "exporting…" : "export") {
            exporting = true
            Task { await model.exportPdf(); exporting = false }
          }
          .ravenDisabled(exporting || model.pages.isEmpty)
          .accessibilityLabel("export pdf")
          if AppConfig.isUITest {
            // Trailing (long; scrolled off the right edge): the gesture matrix
            // reads it, nobody needs to see it.
            Text(model.gestureReadout).font(Type.widthLabel).foregroundStyle(Theme.muted).lineLimit(1).fixedSize()
              .accessibilityIdentifier("gesture-readout")
          }
        }
        .padding(.horizontal, 6).padding(.vertical, 2)
        .frame(minWidth: geo.size.width, minHeight: 48)
      }
    }
    .frame(height: 48)
    .background(Theme.bg)
    .overlay(alignment: .bottom) { Rectangle().fill(Theme.border).frame(height: 1) }
    // The page's resting fit hangs from this bar's bottom edge (the UI test
    // measures it).
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("tool-bar")
  }

  private func popoverBinding(for tool: CanvasTool) -> Binding<Bool> {
    switch tool {
    case .pen: return $nibSettings
    case .eraser: return $eraserSettings
    default: return .constant(false)
    }
  }

  /// `.mobile-divider`
  private var divider: some View {
    Rectangle().fill(Theme.border).frame(width: 1, height: 24).padding(.horizontal, 6).accessibilityHidden(true)
  }

}

extension CanvasTool {
  /// The Lucide glyph HnoteScreen.svelte uses for the tool.
  var lucide: String {
    switch self {
    case .pen: return "pen"
    case .eraser: return "eraser"
    case .lasso: return "lasso"
    }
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

// MARK: - Title rename

/// The header title: a button showing the stored title, swapped in place for
/// a text field over `TitleEditor`'s draft while renaming. Observes the
/// editor itself, so a keystroke re-renders only this view. Both states share
/// one frame (height, padding, centring), so the swap doesn't shift anything.
private struct NotebookTitleField: View {
  @ObservedObject var editor: TitleEditor
  let title: String
  let onBegin: () -> Void
  let onCommit: () -> Void
  @FocusState private var focused: Bool

  var body: some View {
    Group {
      if editor.isEditing {
        TextField("untitled", text: $editor.draft)
          .font(Type.headerTitle).foregroundStyle(Theme.text)
          .multilineTextAlignment(.center)
          .textFieldStyle(.plain)
          .submitLabel(.done)
          .autocorrectionDisabled()
          .focused($focused)
          .onSubmit(onCommit)
          .onChange(of: focused) { _, isFocused in if !isFocused { onCommit() } }
          .accessibilityLabel("notebook title")
      } else {
        Button(action: begin) {
          Text(title).font(Type.headerTitle).foregroundStyle(Theme.text).lineLimit(1).truncationMode(.tail)
            .frame(maxWidth: .infinity)
        }
        .buttonStyle(.raven)
        .accessibilityLabel("rename notebook")
        .accessibilityValue(title)
        .accessibilityIdentifier("hnote-title")
      }
    }
    .frame(maxWidth: .infinity, minHeight: 28)
    .padding(.horizontal, 4)
    // Ended from outside the field (a canvas tap, leaving): drop the keyboard too.
    .onChange(of: editor.isEditing) { _, editing in if !editing { focused = false } }
  }

  private func begin() {
    onBegin()
    focused = true
  }
}

/// Over the tool row and canvas while renaming: the first touch there commits
/// the title, the way tapping outside a text field does elsewhere in iOS.
private struct TitleEditShield: View {
  @ObservedObject var editor: TitleEditor
  let onCommit: () -> Void

  var body: some View {
    if editor.isEditing {
      Color.white.opacity(0.001)
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 0).onChanged { _ in onCommit() })
        .accessibilityHidden(true)
        .ignoresSafeArea(edges: .bottom)
    }
  }
}
