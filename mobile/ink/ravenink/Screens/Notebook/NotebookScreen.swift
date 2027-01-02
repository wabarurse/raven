import SwiftUI
import InkCore
import InkLibrary
import InkUI

/// A notebook: the navigation row, the tab row, the tool row (which, with the image tool open, shows the recent photos in the place of the sizes and colours), and the pages under them (the engine's
/// view, full width), with the "n of m" pill over its bottom-left corner. The page overview is a sheet. Design G's black and white.
struct NotebookScreen: View {
  @ObservedObject var app: AppModel
  @ObservedObject var model: NotebookScreenModel
  @ObservedObject var export: PageExportModel
  @ObservedObject private var askBar: AskBarModel
  @State private var renaming = false
  @State private var draft = ""

  init(app: AppModel, model: NotebookScreenModel) {
    self.app = app
    self.model = model
    export = app.export
    askBar = model.askBar
  }

  private func startRename() {
    draft = app.title(of: model.id)
    renaming = true
  }

  var body: some View {
    VStack(spacing: 0) {
      NavigationRow(app: app, model: model, export: export, startRename: startRename)
      Divider().overlay(Mono.line)
      TabRow(app: app, model: model, startRename: startRename)
      Divider().overlay(Mono.line)
      ToolRow(app: app, model: model)
      Divider().overlay(Mono.line)
      ZStack(alignment: .bottomLeading) {
        NotebookCanvas(model: model, hud: app.hud)
        PagePill(index: model.pageIndex, count: model.pageCount).padding(16).allowsHitTesting(false)
      }
      .overlay(alignment: .top) { AskHintChip(model: model.askBar).padding(.top, 12) }
      .clipped()
      // The question bar sits under the pages and over the keyboard (the pages shrink to what is left; his view is never moved by it).
      AskBar(model: model.askBar)
    }
    .animation(Mono.smooth, value: model.askBar.state.stage == .closed)
    .background(Mono.bg)
    // The pages run under the home indicator (the question bar stays above it); the rows keep to the top.
    .ignoresSafeArea(.container, edges: askBar.state.stage == .closed ? .bottom : [])
    .overlay { if export.preparing { PreparingOverlay() } }
    .alert("Rename notebook", isPresented: $renaming) {
      TextField("Title", text: $draft)
      Button("Cancel", role: .cancel) {}
      Button("Rename") { app.rename(model.id, to: draft) }
    }
    .fullScreenCover(isPresented: $app.showPages) { PageOverviewSheet(app: app, model: model, export: export) }
    .shareSheet(items: Binding(get: { app.showPages ? nil : export.items }, set: { export.items = $0 }))
    .alert("Export", isPresented: Binding(get: { export.notice != nil }, set: { if !$0 { export.notice = nil } })) {
      Button("OK", role: .cancel) {}
    } message: { Text(export.notice ?? "") }
  }
}

/// The engine's view controller, hosted. The performance HUD follows the header's gauge button.
struct NotebookCanvas: UIViewControllerRepresentable {
  let model: NotebookScreenModel
  let hud: Bool

  func makeUIViewController(context: Context) -> NotebookViewController { model.controller }

  func updateUIViewController(_ controller: NotebookViewController, context: Context) {
    if controller.isHUDVisible != hud { controller.setHUDVisible(hud) }
  }
}

/// A picture of the work in progress ("Preparing…") over the screen while pages are drawn for export.
private struct PreparingOverlay: View {
  var body: some View {
    ZStack {
      Color.black.opacity(0.4).ignoresSafeArea()
      VStack(spacing: 12) {
        ProgressView().tint(.white)
        Text("Preparing pages…").font(Mono.body(14)).foregroundStyle(Mono.fg)
      }
      .padding(24).background(Mono.p2, in: RoundedRectangle(cornerRadius: 14))
    }
    .accessibilityIdentifier("export-preparing")
  }
}

/// "3 of 5": the page in the middle of the screen.
struct PagePill: View {
  let index: Int
  let count: Int

  var body: some View {
    HStack(spacing: 4) {
      Text("\(index + 1)").foregroundStyle(Mono.fg)
      Text("of").foregroundStyle(Mono.muted)
      Text("\(count)").foregroundStyle(Mono.fg)
    }
    .font(Mono.body(13).monospacedDigit())
    .padding(.horizontal, 12).padding(.vertical, 8)
    .background(Color.black, in: RoundedRectangle(cornerRadius: 10))
    .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color(hex: 0x4A4A4A), lineWidth: 1))
    .accessibilityElement(children: .ignore)
    .accessibilityIdentifier("page-pill")
    .accessibilityLabel("page \(index + 1) of \(count)")
  }
}

// MARK: The navigation row

private struct NavigationRow: View {
  @ObservedObject var app: AppModel
  @ObservedObject var model: NotebookScreenModel
  @ObservedObject var export: PageExportModel
  let startRename: () -> Void
  @Environment(\.horizontalSizeClass) private var sizeClass

  var body: some View {
    ZStack {
      HStack(spacing: 0) {
        IconButton(icon: "back", identifier: "back-button", label: "library") { app.showLibrary() }
        IconButton(icon: "grid", color: app.showPages ? Mono.fg : Mono.navIcon, identifier: "pages-button", label: "pages") { app.showPages.toggle() }
        if !app.scratch { exportMenu }
        Spacer()
        IconButton(icon: "undo", enabled: model.canUndo, identifier: "undo-button", label: "undo") { model.undo() }
        IconButton(icon: "redo", enabled: model.canRedo, identifier: "redo-button", label: "redo") { model.redo() }
        if !app.scratch {
          let marked = app.library.record(model.id)?.bookmarked == true
          Button { app.toggleBookmark(model.id) } label: {
            InkIcon(name: "bm", size: 21, filled: marked).foregroundStyle(marked ? Mono.fg : Mono.navIcon).frame(width: 44, height: 44).contentShape(Rectangle())
          }
          .buttonStyle(FlatButtonStyle())
          .accessibilityIdentifier("bookmark-button").accessibilityLabel("bookmark").accessibilityValue(marked ? "bookmarked" : "")
        }
        NewPageMenu(app: app, model: model)
        IconButton(icon: "gauge", color: app.hud ? Mono.fg : Mono.navIcon, identifier: "hud-button", label: "performance") { app.toggleHUD() }
      }
      // On a phone the buttons take the whole row: the title is in the tab below (its menu has Rename).
      if sizeClass != .compact {
        NotebookMenu(app: app, model: model, startRename: startRename) {
          HStack(spacing: 6) {
            Text(app.title(of: model.id)).font(.system(size: 17, weight: .bold)).foregroundStyle(Mono.fg).lineLimit(1)
            InkIcon(name: "chev", size: 14, strokeWidth: 2).foregroundStyle(Mono.muted)
          }
          .frame(maxWidth: 360).frame(height: 44).contentShape(Rectangle())
        }
        .accessibilityIdentifier("title-button")
        .accessibilityLabel("notebook menu")
      }
    }
    .padding(.horizontal, 10).padding(.top, 10)
    .frame(height: 64)
    .background(Mono.p1)
  }

  /// Share: the whole notebook as a PDF or as pictures (the page overview exports chosen pages).
  private var exportMenu: some View {
    Menu {
      Button { export.export(model, title: app.title(of: model.id), as: .pdf) } label: { Label("Export notebook as PDF", systemImage: "doc") }
        .accessibilityIdentifier("export-notebook-pdf")
      Button { export.export(model, title: app.title(of: model.id), as: .images) } label: { Label("Export notebook as images", systemImage: "photo.on.rectangle") }
        .accessibilityIdentifier("export-notebook-images")
    } label: {
      InkIcon(name: "share", size: 21).foregroundStyle(Mono.navIcon).frame(width: 44, height: 44).contentShape(Rectangle())
    }
    .accessibilityIdentifier("share-button")
    .accessibilityLabel("export")
  }
}

/// The header's "new page": a tap adds a page after the one in view with the same paper; a long press opens the choices: a template, an image, a PDF, a scan
/// (each makes page(s) after the current one, one undo step).
struct NewPageMenu: View {
  @ObservedObject var app: AppModel
  @ObservedObject var model: NotebookScreenModel
  /// Run before an action that opens a picker over the screen (the page overview closes first).
  var beforePicker: (() -> Void)?

  var body: some View {
    Menu {
      newPageChoices(app: app, model: model, beforePicker: beforePicker)
    } label: {
      InkIcon(name: "newpage", size: 21).foregroundStyle(Mono.navIcon).frame(width: 44, height: 44).contentShape(Rectangle())
    } primaryAction: {
      model.quickNewPage()
    }
    .accessibilityIdentifier("add-page-button")
    .accessibilityLabel("new page")
  }
}

/// The choices of a new page, shared by the header button and the page overview's "+" tile.
@MainActor @ViewBuilder
func newPageChoices(app: AppModel, model: NotebookScreenModel, beforePicker: (() -> Void)? = nil) -> some View {
  Button { model.quickNewPage() } label: { Label("Blank page like this one", systemImage: "plus") }
    .accessibilityIdentifier("new-page-quick")
  Menu {
    ForEach(PageTemplate.picker, id: \.string) { option in
      Button { model.newPage(template: option) } label: { Text(option.label.capitalized) }
        .accessibilityIdentifier("new-page-template-\(option.string)")
    }
  } label: { Label("Template", systemImage: "square.grid.3x3") }
  Button { run(beforePicker) { model.newPageWithImage() } } label: { Label("Image", systemImage: "photo") }
    .accessibilityIdentifier("new-page-image")
  Button { run(beforePicker) { model.importPDF() } } label: { Label("PDF", systemImage: "doc.richtext") }
    .accessibilityIdentifier("new-page-pdf")
  if app.scans.isSupported {
    Button { run(beforePicker) { app.scanIntoFrontNotebook() } } label: { Label("Scan", systemImage: "doc.viewfinder") }
      .accessibilityIdentifier("new-page-scan")
  }
}

/// Runs `action` at once, or (when something must close first) a moment after it.
private func run(_ before: (() -> Void)?, _ action: @escaping () -> Void) {
  guard let before else { action(); return }
  before()
  DispatchQueue.main.asyncAfter(deadline: .now() + 0.55, execute: action)
}

/// The notebook's menu (the title; on a phone the front tab's title): rename, the finger-or-Pencil switch, settings, sync, and (Debug builds only) the
/// engine's debug menus: sample content and latency.
struct NotebookMenu<Label: View>: View {
  @ObservedObject var app: AppModel
  @ObservedObject var model: NotebookScreenModel
  let startRename: () -> Void
  @ViewBuilder let label: () -> Label

  var body: some View {
    Menu {
      if !app.scratch { Button(action: startRename) { SwiftUI.Label("Rename", systemImage: "pencil") }.accessibilityIdentifier("menu-rename") }
      Button { model.goToContent() } label: { SwiftUI.Label("Go to content", systemImage: "scope") }.accessibilityIdentifier("menu-go-to-content")
      // A finger draws only when this is on; the Apple Pencil always draws, and two fingers move the page either way.
      Toggle(isOn: Binding(get: { !model.pencilOnly }, set: { model.setPencilOnly(!$0) })) { SwiftUI.Label("Draw with finger", systemImage: "hand.draw") }
        .accessibilityIdentifier("pencil-only-toggle")
      Button { app.showSettings = true } label: { SwiftUI.Label("Settings", systemImage: "gearshape") }
      Button { app.syncNow() } label: { SwiftUI.Label("Sync now", systemImage: "arrow.triangle.2.circlepath") }
        .disabled(!app.settings.isSyncAvailable)
      #if DEBUG
      Menu("Debug") {
        Menu("ink") {
          Section("this page") {
            ForEach([300, 3000, 10000], id: \.self) { n in Button("fill with \(n) strokes") { model.controller.fillCurrentPage(strokeCount: n) } }
            Button("calibration") { model.controller.addCalibrationToCurrentPage() }
          }
          Section("every page") {
            ForEach([300, 3000, 10000], id: \.self) { n in Button("fill with \(n) strokes each") { model.controller.fillAllPages(strokeCount: n) } }
          }
          Section("notebook") {
            Button("paste at the middle of the view") { model.controller.pasteAtViewCentre() }
            Button("paste a picture from the pasteboard") { model.controller.pasteImageAtViewCentre() }
            Button("clear all strokes") { model.controller.clearAllStrokes() }
            Button("save to Documents") { try? model.controller.saveNotebook() }
            Button("load from Documents") { try? model.controller.loadNotebook() }
          }
        }
        Menu("latency") {
          Button("low latency (default)") { model.setLatency(.lowLatency) }
          Button("baseline (no prediction, 3 drawables)") { model.setLatency(.baseline) }
          Toggle("predicted touches", isOn: Binding(get: { model.latency.usePredictedTouches }, set: { var p = model.latency; p.usePredictedTouches = $0; model.setLatency(p) }))
          Toggle("consume samples at frame start", isOn: Binding(get: { model.latency.consumeAtFrameStart }, set: { var p = model.latency; p.consumeAtFrameStart = $0; model.setLatency(p) }))
          Toggle("two drawables", isOn: Binding(get: { model.latency.maximumDrawableCount == 2 }, set: { var p = model.latency; p.maximumDrawableCount = $0 ? 2 : 3; model.setLatency(p) }))
        }
      }
      #endif
    } label: { label() }
  }
}

// MARK: The tab row

private struct TabRow: View {
  @ObservedObject var app: AppModel
  @ObservedObject var model: NotebookScreenModel
  let startRename: () -> Void
  @Environment(\.horizontalSizeClass) private var sizeClass

  var body: some View {
    HStack(spacing: 0) {
      ForEach(app.tabItems) { tab in
        let selected = tab.id == model.id
        ZStack(alignment: .bottom) {
          HStack(spacing: 6) {
            Button { app.closeTab(tab.id) } label: {
              InkIcon(name: "x", size: 15, strokeWidth: 1.8).foregroundStyle(Mono.dim).frame(width: 32, height: 40).contentShape(Rectangle())
            }
            .buttonStyle(FlatButtonStyle())
            .accessibilityIdentifier("tab-close-\(tab.title)")
            .accessibilityLabel("close \(tab.title)")
            // The title and the room after it are their own tap target: with the tap on the whole tab, a touch on the title of a narrow tab
            // (four on a phone: 100 points each) was given to the x beside it (the nearest small target), and the tab closed instead of opening.
            if selected && sizeClass == .compact {
              // On a phone the notebook's menu is the front tab's title (the header has no room for a title).
              NotebookMenu(app: app, model: model, startRename: startRename) {
                HStack(spacing: 0) {
                  Text(tab.title).font(Mono.body(13).weight(.semibold)).lineLimit(1).foregroundStyle(Mono.fg)
                  Spacer(minLength: 0)
                }
                .frame(maxHeight: .infinity).contentShape(Rectangle())
              }
              .accessibilityIdentifier("title-button")
            } else {
              HStack(spacing: 0) {
                Text(tab.title).font(Mono.body(13)).lineLimit(1).foregroundStyle(selected ? Mono.fg : Mono.muted)
                Spacer(minLength: 0)
              }
              .frame(maxHeight: .infinity)
              .contentShape(Rectangle())
              .onTapGesture { if !selected { app.open(tab.id) } }
            }
          }
          .padding(.leading, 6).padding(.trailing, 8)
          Rectangle().fill(selected ? Mono.fg : Color.clear).frame(height: 2)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("tab-\(tab.title)")
        if tab.id != app.tabItems.last?.id { Rectangle().fill(Mono.line).frame(width: 1, height: 24) }
      }
    }
    .frame(height: 40)
    .background(Mono.p1)
    .animation(Mono.quick, value: model.id)
  }
}

// MARK: The tool row

/// Pen, eraser, lasso, image (each in a slot that never moves), then the tool's two sizes and, for the pen, its colours, each in an area of fixed width: what
/// appears or goes when the tool changes only fades in its own place, so nothing shifts. Tap a tool to take it; tap the one in hand again for its settings
/// (pen and eraser) or, for a size, its slider.
private struct ToolRow: View {
  @ObservedObject var app: AppModel
  @ObservedObject var model: NotebookScreenModel
  @ObservedObject var presets: ToolPresets
  @State private var showPen = false
  @State private var showEraser = false
  @State private var editingSize: Int?
  @State private var addingColour = false

  init(app: AppModel, model: NotebookScreenModel) {
    self.app = app
    self.model = model
    presets = app.presets
  }

  private static let slot: CGFloat = 46
  private static let sizeSlot: CGFloat = 44
  private static let swatchSlot: CGFloat = 38

  var body: some View {
    // The four tools stay put (outside the scroll view): on a phone, where the sizes and colours do not fit, only those scroll, never the tools.
    HStack(spacing: 6) {
      tools.padding(.leading, 12)
      separator
      ScrollView(.horizontal, showsIndicators: false) {
        // The image tool's photos take the place of the sizes and colours: the same area of the row, so nothing around it moves.
        ZStack(alignment: .leading) {
          HStack(spacing: 6) {
            sizes.frame(width: CGFloat(ToolPresets.sizeCount) * (Self.sizeSlot + 6))
            separator
            colours.frame(width: CGFloat(ToolPresets.maximumColours + 1) * Self.swatchSlot, alignment: .leading)
              .opacity(model.activeTool == .pen ? 1 : 0).allowsHitTesting(model.activeTool == .pen && !photosShown).accessibilityHidden(model.activeTool != .pen || photosShown)
          }
          .opacity(photosShown ? 0 : 1)
          if photosShown, let photos = model.recentPhotos {
            PhotoStrip(
              photos: photos,
              pageMode: model.photoStrip == .page,
              insert: { id in
                let asPage = model.photoStrip == .page
                model.photoStrip = nil
                if asPage { model.insertRecentPhotoAsPage(id) } else { model.insertRecentPhoto(id) }
              },
              gallery: {
                let asPage = model.photoStrip == .page
                model.photoStrip = nil
                if asPage { model.insertImageAsPage() } else { model.insertImage() }
              })
              .transition(.opacity)
          }
        }
        .padding(.trailing, 12)
        .frame(height: 58)
        .animation(Mono.quick, value: photosShown)
      }
    }
    // Any other tool in hand closes the photos.
    .onChange(of: model.activeTool) { _ in model.photoStrip = nil }
    .frame(maxWidth: .infinity, alignment: .leading)
    .frame(height: 58)
    .background(Mono.p1)
  }

  /// The image button is a tool of the row, not of the engine: while its photos are shown, they (and not the engine's tool) carry the underline.
  private var photosShown: Bool { model.photoStrip != nil && model.recentPhotos != nil }

  private var separator: some View { Rectangle().fill(Mono.line).frame(width: 1, height: 26).padding(.horizontal, 8) }

  // MARK: Tools: the ones the engine has

  private var tools: some View {
    HStack(spacing: 2) {
      tool("pen", icon: "pen", id: "pen-button") {
        if model.activeTool == .pen { if photosShown { model.photoStrip = nil } else { showPen.toggle() } } else { model.selectTool(.pen) }
      }
      .popover(isPresented: $showPen, attachmentAnchor: .rect(.bounds), arrowEdge: .top) { PenSettings(model: model, presets: presets).presentationCompactAdaptation(.popover) }
      tool("eraser", icon: "er", id: "eraser-button") {
        if model.activeTool == .eraser { if photosShown { model.photoStrip = nil } else { showEraser.toggle() } } else { model.selectTool(.eraser) }
      }
      .popover(isPresented: $showEraser, attachmentAnchor: .rect(.bounds), arrowEdge: .top) { EraserSettings(model: model).presentationCompactAdaptation(.popover) }
      tool("lasso", icon: "las", id: "lasso-button") { model.photoStrip = nil; model.selectTool(.lasso) }
      // The image button shows the photos in the place of the sizes and colours (no row of its own, the page is not touched); the strip's "gallery" is the
      // system's picker. Where there is no strip (a test's generated picture) it goes straight to the picker.
      Button {
        if model.imageButtonOpensTool { model.photoStrip = model.photoStrip == nil ? .picture : nil } else { model.insertImage() }
      } label: {
        ZStack(alignment: .bottom) {
          InkIcon(name: "img", size: 23).foregroundStyle(photosShown ? Mono.fg : Mono.toolIcon).frame(width: Self.slot, height: 50)
          Rectangle().fill(photosShown ? Mono.fg : Color.clear).frame(width: 28, height: 2)
        }
        .frame(width: Self.slot, height: 54).contentShape(Rectangle())
      }
      .buttonStyle(FlatButtonStyle())
      .accessibilityIdentifier("image-button").accessibilityLabel("image")
      .accessibilityValue(photosShown ? "selected" : "")
    }
  }

  private func tool(_ name: String, icon: String, id: String, action: @escaping () -> Void) -> some View {
    let selected = model.activeTool.rawValue == name && !photosShown
    return Button(action: action) {
      ZStack(alignment: .bottom) {
        InkIcon(name: icon, size: 23).foregroundStyle(selected ? Mono.fg : Mono.toolIcon).frame(width: Self.slot, height: 50)
        Rectangle().fill(selected ? Mono.fg : Color.clear).frame(width: 28, height: 2)
      }
      .frame(width: Self.slot, height: 54).contentShape(Rectangle())
    }
    .buttonStyle(FlatButtonStyle())
    .animation(Mono.quick, value: selected)
    .accessibilityIdentifier(id).accessibilityLabel(name)
    .accessibilityValue(selected ? "selected" : "")
  }

  // MARK: The two sizes (pen and eraser)

  @ViewBuilder
  private var sizes: some View {
    let pen = model.activeTool == .pen, eraser = model.activeTool == .eraser
    HStack(spacing: 6) {
      ForEach(0..<ToolPresets.sizeCount, id: \.self) { index in
        let value = pen ? presets.penSizes[index] : presets.eraserSizes[index]
        let current = pen ? model.configuration.thickness : model.eraser.size
        let selected = SizePresets.isSelected(value, current: current)
        Button {
          if selected { editingSize = index } else if pen { model.setThickness(value) } else { model.setEraserSize(value) }
        } label: {
          ZStack {
            RoundedRectangle(cornerRadius: 6).stroke(selected ? Mono.fg : Color.clear, lineWidth: 1.5)
            if pen {
              Capsule().fill(Mono.fg).frame(width: 22, height: max(1.2, min(value, 5) * 1.5))
            } else {
              Circle().fill(Mono.fg).frame(width: 5 + min(value, 60) * 0.35, height: 5 + min(value, 60) * 0.35)
            }
          }
          .frame(width: Self.sizeSlot, height: 34).contentShape(Rectangle())
        }
        .buttonStyle(FlatButtonStyle())
        .accessibilityIdentifier("\(pen ? "pen" : "eraser")-width-\(index)").accessibilityLabel("size \(index + 1)")
        .accessibilityValue(selected ? "selected" : "")
        .popover(isPresented: Binding(get: { editingSize == index && (pen || eraser) }, set: { if !$0 && editingSize == index { editingSize = nil } }), attachmentAnchor: .rect(.bounds), arrowEdge: .top) {
          SizeSlider(model: model, presets: presets, index: index, pen: pen).presentationCompactAdaptation(.popover)
        }
      }
    }
    .opacity(pen || eraser ? 1 : 0).allowsHitTesting((pen || eraser) && !photosShown).accessibilityHidden(!(pen || eraser) || photosShown)
    .animation(Mono.quick, value: model.activeTool)
  }

  // MARK: Colours (the pen's)

  private var colours: some View {
    HStack(spacing: 0) {
      ForEach(presets.colours, id: \.self) { hex in
        let selected = model.configuration.color == InkColor(hex: hex)
        Button { model.setColour(InkColor(hex: hex)) } label: {
          Circle().fill(Color(hex: hex)).frame(width: 24, height: 24)
            .padding(3)
            .overlay(Circle().stroke(selected ? Mono.fg : Color.white.opacity(0.18), lineWidth: selected ? 2 : 1))
            .frame(width: Self.swatchSlot, height: 36).contentShape(Circle())
        }
        .buttonStyle(FlatButtonStyle())
        .contextMenu { Button("Remove colour", role: .destructive) { presets.remove(hex) } }
        .accessibilityIdentifier(String(format: "toolbar-swatch-%06X", hex))
        .accessibilityLabel(String(format: "ink colour %06X", hex))
        .accessibilityValue(selected ? "selected" : "")
      }
      // "+": the system colour picker; the colour picked joins the row ONCE, when the picker closes (the picker reports every colour on the
      // way while a finger drags across its spectrum or slider: adding each of those filled the row with stray swatches).
      if presets.colours.count < ToolPresets.maximumColours {
        Button { addingColour = true } label: {
          ZStack {
            RoundedRectangle(cornerRadius: 9).stroke(Mono.dim, style: StrokeStyle(lineWidth: 1, dash: [3, 3])).frame(width: 28, height: 28)
            InkIcon(name: "plus", size: 14).foregroundStyle(Mono.muted)
          }
          .frame(width: Self.swatchSlot, height: 36).contentShape(Rectangle())
        }
        .buttonStyle(FlatButtonStyle())
        .accessibilityIdentifier("add-colour")
        .accessibilityLabel("add ink colour")
        .popover(isPresented: $addingColour) {
          ColourPickerSheet(initial: UIColor(Color(ink: model.configuration.color))) { picked in
            let ink = Color(uiColor: picked).inkColor
            presets.add(ink.hexValue)
            model.setColour(ink)
          }
          .frame(minWidth: 320, minHeight: 480)
        }
      }
    }
  }
}

/// A size preset's slider (a tap on the size in hand): the preset's value, which is also the tool's size while it is edited. Pen: 0.1 to 5 page units;
/// eraser: its own range, on the logarithmic scale of its popover.
private struct SizeSlider: View {
  @ObservedObject var model: NotebookScreenModel
  @ObservedObject var presets: ToolPresets
  let index: Int
  let pen: Bool

  var body: some View {
    let value = pen ? presets.penSizes[index] : presets.eraserSizes[index]
    VStack(alignment: .leading, spacing: 8) {
      HStack {
        Text(pen ? "Pen size" : "Eraser size").font(Mono.title(14))
        Spacer()
        Text(String(format: "%.1f", value)).font(Mono.body(13).monospacedDigit()).foregroundStyle(Mono.muted)
      }
      Slider(
        value: Binding(
          get: { pen ? PenConfiguration.thicknessScale.position(of: value) : EraserConfiguration.sizeScale.position(of: value) },
          set: { position in
            if pen {
              let v = PenConfiguration.thicknessScale.value(at: position)
              presets.setPenSize(at: index, to: v)
              model.setThickness(presets.penSizes[index])
            } else {
              let v = EraserConfiguration.sizeScale.value(at: position)
              presets.setEraserSize(at: index, to: v)
              model.setEraserSize(presets.eraserSizes[index])
            }
          }),
        in: 0...1)
        .tint(Mono.fg)
        .accessibilityIdentifier(pen ? "pen-size-slider" : "eraser-size-slider")
    }
    .padding(18).frame(width: 300)
    .foregroundStyle(Mono.fg)
    .background(Color(hex: 0x101010))
    .preferredColorScheme(.dark)
  }
}

/// The recent photos, in the tool row's own area for sizes and colours (prefetched when the notebook opened): square rounded thumbnails the height of the
/// row's buttons; tap one to put it on the page. "Gallery" is the system's photo picker for any photo (it needs no access). Denied access leaves the gallery
/// only, limited access adds "Choose photos". No close button: another tool in hand closes it.
private struct PhotoStrip: View {
  @ObservedObject var photos: RecentPhotosModel
  /// The photos make a page of their own (the new-page menu's Image), not a picture on the page: said in a word at the strip's start.
  var pageMode = false
  let insert: (String) -> Void
  let gallery: () -> Void

  private static let side: CGFloat = 44

  var body: some View {
    HStack(spacing: 8) {
      if pageMode {
        Text("New page from").font(Mono.caption(11)).foregroundStyle(Mono.muted).lineLimit(2).frame(width: 52, alignment: .leading)
          .accessibilityIdentifier("photo-strip-page-mode")
      }
      if photos.access.canRead || photos.access == .notDetermined {
        ForEach(photos.items) { item in
          Button { insert(item.id) } label: {
            // The picture fills a square of exactly the side; clipped, so the element is that square and not the picture's overflow.
            Image(uiImage: item.thumbnail).resizable().scaledToFill()
              .frame(width: Self.side, height: Self.side).clipped()
              .clipShape(RoundedRectangle(cornerRadius: 8))
              .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.white.opacity(0.25), lineWidth: 1))
          }
          .buttonStyle(FlatButtonStyle())
          .accessibilityIdentifier("recent-photo").accessibilityLabel("insert recent photo")
        }
        ForEach(photos.items.count..<RecentPhotosModel.count, id: \.self) { _ in
          RoundedRectangle(cornerRadius: 8).fill(Color.white.opacity(0.08)).frame(width: Self.side, height: Self.side)
            .overlay { if photos.loading { ProgressView() } }
            .accessibilityHidden(true)
        }
      } else {
        Text("Photos access is off: pick from the gallery, or allow access in Settings.").font(Mono.caption(11)).foregroundStyle(Mono.muted).lineLimit(2)
          .frame(width: 230, alignment: .leading)
          .accessibilityIdentifier("photos-denied")
      }
      Button(action: gallery) {
        Label("Gallery", systemImage: "photo.on.rectangle").font(Mono.body(13)).padding(.horizontal, 10).frame(height: Self.side)
          .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.white.opacity(0.25), lineWidth: 1))
          .contentShape(Rectangle())
      }
      .buttonStyle(FlatButtonStyle())
      .accessibilityIdentifier("photo-gallery-button")
      if photos.access == .limited {
        Button("Choose photos") { photos.manageLimitedSelection() }.font(Mono.body(13)).fixedSize().accessibilityIdentifier("photos-manage-limited")
      }
    }
    .foregroundStyle(Mono.fg)
    .onAppear { photos.prepareForPicker() }
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("photo-strip")
  }
}

/// The system colour picker, reporting ONE colour: the last one chosen, when it closes (by its own close button or a tap outside its popover).
/// Nothing is reported when the colour was not changed.
struct ColourPickerSheet: UIViewControllerRepresentable {
  let initial: UIColor
  let onPick: (UIColor) -> Void

  final class Coordinator: NSObject, UIColorPickerViewControllerDelegate {
    let onPick: (UIColor) -> Void
    var picked: UIColor?
    init(onPick: @escaping (UIColor) -> Void) { self.onPick = onPick }

    func colorPickerViewController(_ viewController: UIColorPickerViewController, didSelect color: UIColor, continuously: Bool) { picked = color }
    func colorPickerViewControllerDidFinish(_ viewController: UIColorPickerViewController) { commit() }

    /// Once per session.
    func commit() {
      guard let picked else { return }
      self.picked = nil
      onPick(picked)
    }
  }

  func makeCoordinator() -> Coordinator { Coordinator(onPick: onPick) }

  func makeUIViewController(context: Context) -> UIColorPickerViewController {
    let picker = UIColorPickerViewController()
    picker.supportsAlpha = false
    picker.selectedColor = initial
    picker.delegate = context.coordinator
    return picker
  }

  func updateUIViewController(_ picker: UIColorPickerViewController, context: Context) {}

  static func dismantleUIViewController(_ picker: UIColorPickerViewController, coordinator: Coordinator) { coordinator.commit() }
}

extension InkColor {
  /// 0xRRGGBB.
  var hexValue: UInt32 { UInt32(red) << 16 | UInt32(green) << 8 | UInt32(blue) }
}
