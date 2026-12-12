import SwiftUI
import InkCore
import InkLibrary
import InkUI

/// A notebook: the navigation row, the tab row, the tool row, and the pages under them (the engine's view, full width), with the "n of m" pill over its
/// bottom-left corner and the page panel sliding in from the right. The structure of the owner's Goodnotes reference, in design G's black and white.
struct NotebookScreen: View {
  @ObservedObject var app: AppModel
  @ObservedObject var model: NotebookScreenModel

  var body: some View {
    VStack(spacing: 0) {
      NavigationRow(app: app, model: model)
      Divider().overlay(Mono.line)
      TabRow(app: app, model: model)
      Divider().overlay(Mono.line)
      ToolRow(app: app, model: model)
      Divider().overlay(Mono.line)
      ZStack(alignment: .bottomLeading) {
        NotebookCanvas(model: model)
        PagePill(index: model.pageIndex, count: model.pageCount).padding(16).allowsHitTesting(false)
      }
      .overlay(alignment: .trailing) {
        if app.showPages {
          PagePanel(app: app, model: model)
            .transition(.move(edge: .trailing).combined(with: .opacity))
        }
      }
      .clipped()
    }
    .background(Mono.bg)
    // The pages run under the home indicator; the rows keep to the top.
    .ignoresSafeArea(.container, edges: .bottom)
    .animation(Mono.smooth, value: app.showPages)
  }
}

/// The engine's view controller, hosted. Its visibility rules (HUD, latency) follow the model.
struct NotebookCanvas: UIViewControllerRepresentable {
  let model: NotebookScreenModel

  func makeUIViewController(context: Context) -> NotebookViewController { model.controller }

  func updateUIViewController(_ controller: NotebookViewController, context: Context) {
    if controller.isHUDVisible != model.hud { controller.setHUDVisible(model.hud) }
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
  @State private var renaming = false
  @State private var draft = ""
  @Environment(\.horizontalSizeClass) private var sizeClass

  var body: some View {
    ZStack {
      HStack(spacing: 0) {
        IconButton(icon: "back", identifier: "back-button", label: "library") { app.showLibrary() }
        IconButton(icon: "grid", color: app.showPages ? Mono.fg : Mono.navIcon, identifier: "pages-button", label: "pages") { app.showPages.toggle() }
        Spacer()
        IconButton(icon: "undo", enabled: model.canUndo, identifier: "undo-button", label: "undo") { model.undo() }
        IconButton(icon: "redo", enabled: model.canRedo, identifier: "redo-button", label: "redo") { model.redo() }
        if !app.scratch {
          IconButton(icon: "bm", color: app.library.record(model.id)?.bookmarked == true ? Mono.fg : Mono.navIcon, identifier: "bookmark-button", label: "bookmark") { app.toggleBookmark(model.id) }
        }
        IconButton(icon: "pdf", identifier: "add-page-button", label: "add page") { model.addPage() }
        MoreMenu(app: app, model: model, rename: { draft = app.title(of: model.id); renaming = true })
      }
      // On a phone the buttons take the whole row: the title is in the tab below, and "Rename" is in the more menu.
      if sizeClass != .compact {
      Button {
        draft = app.title(of: model.id)
        renaming = true
      } label: {
        HStack(spacing: 6) {
          Text(app.title(of: model.id)).font(Mono.body(14)).foregroundStyle(Mono.fg).lineLimit(1)
          InkIcon(name: "chev", size: 14).foregroundStyle(Mono.muted)
        }
        .frame(maxWidth: 360)
      }
      .buttonStyle(FlatButtonStyle())
      .accessibilityIdentifier("title-button")
      .accessibilityLabel("rename notebook")
      .disabled(app.scratch)
      }
    }
    .padding(.horizontal, 10)
    .frame(height: 56)
    .background(Mono.p1)
    .alert("Rename notebook", isPresented: $renaming) {
      TextField("Title", text: $draft)
      Button("Cancel", role: .cancel) {}
      Button("Rename") { app.rename(model.id, to: draft) }
    }
  }
}

/// "More": settings and sync, the finger-or-Pencil choice, and (Debug builds only) the engine's debug menus: sample content, latency, the HUD.
private struct MoreMenu: View {
  @ObservedObject var app: AppModel
  @ObservedObject var model: NotebookScreenModel
  let rename: () -> Void

  var body: some View {
    Menu {
      if !app.scratch { Button(action: rename) { Label("Rename", systemImage: "pencil") } }
      Button { app.showSettings = true } label: { Label("Settings", systemImage: "gearshape") }
      Button { app.syncNow() } label: { Label("Sync now", systemImage: "arrow.triangle.2.circlepath") }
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
        Toggle("hud", isOn: Binding(get: { model.hud }, set: { model.setHUD($0) }))
      }
      #endif
    } label: {
      InkIcon(name: "more", size: 21).foregroundStyle(Mono.navIcon).frame(width: 44, height: 44).contentShape(Rectangle())
    }
    .accessibilityIdentifier("more-menu")
    .accessibilityLabel("more")
  }
}

// MARK: The tab row

private struct TabRow: View {
  @ObservedObject var app: AppModel
  @ObservedObject var model: NotebookScreenModel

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
            HStack(spacing: 0) {
              Text(tab.title).font(Mono.body(13)).lineLimit(1).foregroundStyle(selected ? Mono.fg : Mono.muted)
              Spacer(minLength: 0)
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .onTapGesture { if !selected { app.open(tab.id) } }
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

private struct ToolRow: View {
  @ObservedObject var app: AppModel
  @ObservedObject var model: NotebookScreenModel
  @ObservedObject var presets: ToolPresets
  @State private var showPen = false
  @State private var showEraser = false
  @State private var showImages = false
  @Environment(\.horizontalSizeClass) private var sizeClass
  @State private var addingColour = false

  init(app: AppModel, model: NotebookScreenModel) {
    self.app = app
    self.model = model
    presets = app.presets
  }

  var body: some View {
    ScrollView(.horizontal, showsIndicators: false) {
      HStack(spacing: 6) {
        tools
        separator
        switch model.activeTool {
        case .pen: widths(ToolPresets.penWidths, current: model.configuration.thickness, id: "pen-width") { model.setThickness($0) }; separator; colours
        case .eraser: widths(ToolPresets.eraserSizes, current: model.eraser.size, id: "eraser-width", round: true) { model.setEraserSize($0) }
        default: EmptyView()
        }
        separator
        pencilToggle
      }
      .padding(.horizontal, 12)
      .frame(minWidth: UIScreen.main.bounds.width)
      .frame(height: 58)
    }
    .frame(height: 58)
    .background(Mono.p1)
  }

  private var separator: some View { Rectangle().fill(Mono.line).frame(width: 1, height: 26).padding(.horizontal, 8) }

  // MARK: Tools: the ones the engine has

  private var tools: some View {
    HStack(spacing: 2) {
      tool("pen", icon: "pen", id: "pen-button") {
        if model.activeTool == .pen { showPen.toggle() } else { model.selectTool(.pen) }
      }
      .popover(isPresented: $showPen, attachmentAnchor: .rect(.bounds), arrowEdge: .top) { PenSettings(model: model, presets: presets).presentationCompactAdaptation(.popover) }
      tool("eraser", icon: "er", id: "eraser-button") {
        if model.activeTool == .eraser { showEraser.toggle() } else { model.selectTool(.eraser) }
      }
      .popover(isPresented: $showEraser, attachmentAnchor: .rect(.bounds), arrowEdge: .top) { EraserSettings(model: model).presentationCompactAdaptation(.popover) }
      tool("lasso", icon: "las", id: "lasso-button") { model.selectTool(.lasso) }
      // Actions, not tools: the photo picker (a generated picture in a test run) and the document picker for a PDF.
      action(icon: "img", id: "image-button", label: "image") {
        if model.imageButtonOpensTool { showImages.toggle() } else { model.insertImage() }
      }
      // The photo strip, anchored to this button: the newest photos (prefetched when the notebook opened), "gallery" for any photo; 58 pt thumbnails on a phone.
      .popover(isPresented: $showImages, attachmentAnchor: .rect(.bounds), arrowEdge: .top) {
        if let photos = model.recentPhotos {
          ImageToolPopover(
            photos: photos,
            insert: { id in showImages = false; model.insertRecentPhoto(id) },
            gallery: { showImages = false; model.insertImage() },
            side: sizeClass == .compact ? 58 : RecentPhotosModel.thumbnailSide)
            .presentationCompactAdaptation(.popover)
        }
      }
      action(icon: "doc", id: "pdf-button", label: "pdf") { model.importPDF() }
      // Only where there is a camera (or a test's generated scanner): the pages scanned become pages after the one in view.
      if app.scans.isSupported {
        Button { app.scanIntoFrontNotebook() } label: {
          Image(systemName: "doc.viewfinder").font(.system(size: 21, weight: .regular)).foregroundStyle(Mono.toolIcon).frame(width: 46, height: 54).contentShape(Rectangle())
        }
        .buttonStyle(FlatButtonStyle())
        .accessibilityIdentifier("scan-button").accessibilityLabel("scan")
      }
      templateMenu
    }
  }

  private func tool(_ name: String, icon: String, id: String, action: @escaping () -> Void) -> some View {
    let selected = model.activeTool.rawValue == name
    return Button(action: action) {
      ZStack(alignment: .bottom) {
        InkIcon(name: icon, size: 23).foregroundStyle(selected ? Mono.fg : Mono.toolIcon).frame(width: 46, height: 50)
        Rectangle().fill(selected ? Mono.fg : Color.clear).frame(width: 28, height: 2)
      }
      .frame(width: 46, height: 54).contentShape(Rectangle())
    }
    .buttonStyle(FlatButtonStyle())
    .animation(Mono.quick, value: selected)
    .accessibilityIdentifier(id).accessibilityLabel(name)
    .accessibilityValue(selected ? "selected" : "")
  }

  private func action(icon: String, id: String, label: String, run: @escaping () -> Void) -> some View {
    Button(action: run) {
      InkIcon(name: icon, size: 23).foregroundStyle(Mono.toolIcon).frame(width: 46, height: 54).contentShape(Rectangle())
    }
    .buttonStyle(FlatButtonStyle())
    .accessibilityIdentifier(id).accessibilityLabel(label)
  }

  /// The page template of the page in view and of the pages added next.
  private var templateMenu: some View {
    Menu {
      ForEach(PageTemplate.picker, id: \.string) { option in
        Button { model.apply(template: option) } label: {
          if option == model.template { Label(option.label, systemImage: "checkmark") } else { Text(option.label) }
        }
        .accessibilityIdentifier(option.label)
      }
    } label: {
      InkIcon(name: "tpl", size: 23).foregroundStyle(Mono.toolIcon).frame(width: 46, height: 54).contentShape(Rectangle())
    }
    .accessibilityIdentifier("template-picker")
    .accessibilityLabel("page template")
  }

  // MARK: Widths and colours (they change with the tool)

  private func widths(_ values: [Double], current: Double, id: String, round: Bool = false, set: @escaping (Double) -> Void) -> some View {
    HStack(spacing: 6) {
      ForEach(Array(values.enumerated()), id: \.offset) { index, value in
        let selected = abs(current - value) < 0.05
        Button { set(value) } label: {
          ZStack {
            RoundedRectangle(cornerRadius: 6).stroke(selected ? Mono.fg : Color.clear, lineWidth: 1.5)
            if round {
              Circle().fill(Mono.fg).frame(width: 6 + CGFloat(index) * 5, height: 6 + CGFloat(index) * 5)
            } else {
              Capsule().fill(Mono.fg).frame(width: 22, height: 1.5 + CGFloat(index) * 2.2)
            }
          }
          .frame(width: 42, height: 34).contentShape(Rectangle())
        }
        .buttonStyle(FlatButtonStyle())
        .accessibilityIdentifier("\(id)-\(index)").accessibilityLabel(["thin", "medium", "thick"][index])
        .accessibilityValue(selected ? "selected" : "")
      }
    }
    .animation(Mono.quick, value: current)
  }

  private var colours: some View {
    HStack(spacing: 8) {
      ForEach(presets.colours, id: \.self) { hex in
        let selected = model.configuration.color == InkColor(hex: hex)
        Button { model.setColour(InkColor(hex: hex)) } label: {
          Circle().fill(Color(hex: hex)).frame(width: 24, height: 24)
            .padding(3)
            .overlay(Circle().stroke(selected ? Mono.fg : Color.white.opacity(0.18), lineWidth: selected ? 2 : 1))
            .frame(width: 36, height: 36).contentShape(Circle())
        }
        .buttonStyle(FlatButtonStyle())
        .contextMenu { Button("Remove colour", role: .destructive) { presets.remove(hex) } }
        .accessibilityIdentifier(String(format: "toolbar-swatch-%06X", hex))
        .accessibilityLabel(String(format: "ink colour %06X", hex))
        .accessibilityValue(selected ? "selected" : "")
      }
      // "+": the system colour picker; the colour picked joins the row ONCE, when the picker closes (the picker reports every colour on the
      // way while a finger drags across its spectrum or slider: adding each of those filled the row with stray swatches).
      Button { addingColour = true } label: {
        ZStack {
          RoundedRectangle(cornerRadius: 9).stroke(Mono.dim, style: StrokeStyle(lineWidth: 1, dash: [3, 3])).frame(width: 28, height: 28)
          InkIcon(name: "plus", size: 14).foregroundStyle(Mono.muted)
        }
        .frame(width: 36, height: 36).contentShape(Rectangle())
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

  /// Finger or Pencil: a switch of the input, not a tool (the tests, and the owner, flip it often). Lit when a finger draws.
  private var pencilToggle: some View {
    Button { model.setPencilOnly(!model.pencilOnly) } label: {
      InkIcon(name: "hand", size: 22).foregroundStyle(model.pencilOnly ? Mono.dim : Mono.fg).frame(width: 46, height: 46)
        .overlay(alignment: .bottom) { Rectangle().fill(model.pencilOnly ? Color.clear : Mono.fg).frame(width: 24, height: 2) }
        .contentShape(Rectangle())
    }
    .buttonStyle(FlatButtonStyle())
    .accessibilityIdentifier("pencil-only-toggle")
    .accessibilityLabel(model.pencilOnly ? "pencil only" : "finger draws")
    .accessibilityValue(model.pencilOnly ? "on" : "off")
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
