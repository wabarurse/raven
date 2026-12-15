import SwiftUI
import UIKit
import InkCore
import InkUI

/// ravenink: the host app for the ink engine (mobile/ink). Its own bundle id, its own storage:
/// it installs beside ravenh and touches nothing of it.
@main
struct RavenInkApp: App {
  @StateObject private var model = InkAppModel()

  var body: some Scene {
    WindowGroup {
      NotebookHost(model: model)
        .ignoresSafeArea()
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
        .preferredColorScheme(.dark)
        // A PDF another app hands over (Files, the share sheet: "open in"): its pages go into the notebook.
        .onOpenURL { model.open($0) }
    }
  }
}

/// What the toolbar shows and changes: the pen in hand, undo and redo, the Pencil-only switch. It watches the
/// same objects the notebook view controller uses (they are built once, in `InkNotebookContext`), and the
/// controller reaches back to it only through them.
final class InkAppModel: ObservableObject, PenConfigurationObserver, EraserConfigurationObserver, CommandStackObserver, InkPreferencesObserver, ToolControllerObserver {
  let context = InkNotebookContext.open()
  @Published private(set) var configuration: PenConfiguration
  @Published private(set) var eraser: EraserConfiguration
  @Published private(set) var activeTool = ToolID.pen
  @Published private(set) var canUndo = false
  @Published private(set) var canRedo = false
  @Published private(set) var pencilOnly: Bool
  @Published var latency = LatencyPolicy.lowLatency
  /// PDFs handed over before the notebook's screen exists (a cold launch from "open in"): imported as soon as it does.
  private var pendingURLs: [URL] = []
  weak var controller: NotebookViewController? {
    didSet { if let controller, !pendingURLs.isEmpty { pendingURLs.forEach { controller.importPDF(at: $0) }; pendingURLs = [] } }
  }

  init() {
    configuration = context.configuration.configuration
    eraser = context.eraser.configuration
    activeTool = context.options.tool.map { ToolID($0) } ?? .pen
    pencilOnly = context.preferences.drawWithPencilOnly
    context.configuration.observers.add(self)
    context.eraser.observers.add(self)
    context.commands.observers.add(self)
    context.preferences.observers.add(self)
    // A test's stand-in for a saturated pick in the system colour picker on a wide-gamut screen (Display P3 green: extended sRGB -0.51, 1.02, -0.31):
    // the same conversion the picker's binding runs.
    if UserDefaults.standard.bool(forKey: "RAVENINK_TEST_P3_PICK") { setColor(Color(.displayP3, red: 0, green: 1, blue: 0).inkColor) }
  }

  func penConfigurationDidChange(_ store: PenConfigurationStore) { configuration = store.configuration }

  func eraserConfigurationDidChange(_ store: EraserConfigurationStore) { eraser = store.configuration }

  /// The tool changed (a toolbar button, or the Pencil's double tap).
  func toolControllerDidSelect(_ controller: ToolController) { activeTool = controller.active.identifier }

  func commandStackDidChange(_ stack: CommandStack) {
    canUndo = stack.canUndo
    canRedo = stack.canRedo
  }

  func inkPreferencesDidChange(_ preferences: InkPreferences) { pencilOnly = preferences.drawWithPencilOnly }

  func setThickness(_ v: Double) { context.configuration.configuration.thickness = v }
  func setSensitivity(_ v: Double) { context.configuration.configuration.pressureSensitivity = v }
  func setSharpness(_ v: Double) { context.configuration.configuration.tipSharpness = v }
  func setColor(_ color: InkColor) { context.configuration.configuration.color = color }
  func setEraserSize(_ v: Double) { context.eraser.configuration.size = v }
  func setEraserMode(_ mode: EraserMode) { context.eraser.configuration.mode = mode }
  func selectTool(_ identifier: ToolID) { controller?.selectTool(identifier) }
  func setPencilOnly(_ on: Bool) { context.preferences.drawWithPencilOnly = on }
  /// The gallery: the system's photo picker (a generated picture in a test run that inserts those).
  func insertImage() { controller?.presentImagePicker() }
  var imageButtonOpensTool: Bool { controller?.imageButtonOpensTool ?? false }
  var recentPhotos: RecentPhotosModel? { controller?.recentPhotos }
  func insertRecentPhoto(_ id: String) { controller?.insertRecentPhoto(id: id) }
  func importPDF() { controller?.presentPDFPicker() }
  func open(_ url: URL) {
    guard url.pathExtension.lowercased() == "pdf" else { return }
    if let controller { controller.importPDF(at: url) } else { pendingURLs.append(url) }
  }
  func undo() { controller?.undo() }
  func redo() { controller?.redo() }
}

private let chrome = Color.black.opacity(0.55)
private let labelColor = Color.white.opacity(0.85)

private struct CapsuleLabel: ViewModifier {
  var active = false
  func body(content: Content) -> some View {
    content
      .font(.system(size: 12, weight: .medium, design: .monospaced))
      .padding(.horizontal, 10).padding(.vertical, 6)
      .background(active ? Color.white.opacity(0.28) : chrome, in: Capsule())
      .foregroundStyle(labelColor)
  }
}

/// The image tool's popover, as ravenh's: the newest photos (prefetched when the notebook opened, so they are there when it opens), tap one to
/// put it on the page; "gallery" opens the system's photo picker for any photo (it needs no access). Denied access leaves only the gallery,
/// limited access adds "choose photos". The first time it opens it asks for access.
private struct ImageToolPopover: View {
  @ObservedObject var photos: RecentPhotosModel
  let insert: (String) -> Void
  let gallery: () -> Void
  /// The thumbnails' side: 72 points, 58 on a phone (five of 72 made the popover 416 points wide, wider than an iPhone 17 Pro's 402: its left
  /// edge was cut off).
  let side: CGFloat

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text("recent photos").font(.system(size: 12, weight: .medium, design: .monospaced))
      if photos.access.canRead || photos.access == .notDetermined {
        HStack(spacing: 6) {
          ForEach(photos.items) { item in
            Button { insert(item.id) } label: {
              Image(uiImage: item.thumbnail).resizable().scaledToFill()
                .frame(width: side, height: side)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.white.opacity(0.25), lineWidth: 1))
            }
            .accessibilityIdentifier("recent-photo").accessibilityLabel("insert recent photo")
          }
          // Placeholders hold the strip's size while the first load runs.
          ForEach(photos.items.count..<RecentPhotosModel.count, id: \.self) { _ in
            RoundedRectangle(cornerRadius: 8).fill(Color.white.opacity(0.08)).frame(width: side, height: side)
              .overlay { if photos.loading { ProgressView() } }
              .accessibilityHidden(true)
          }
        }
        if photos.access.canRead && !photos.loading && photos.items.isEmpty {
          Text(photos.access == .limited ? "no photos selected for ravenink." : "no photos in your library yet.")
            .font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary)
        }
      } else {
        Text("photos access is off: pick from the gallery, or allow access in settings.")
          .font(.system(size: 11, design: .monospaced)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
          .accessibilityIdentifier("photos-denied")
      }
      HStack(spacing: 16) {
        Button(action: gallery) { Label("gallery", systemImage: "photo.on.rectangle").frame(minHeight: 36) }
          .accessibilityIdentifier("photo-gallery-button")
        if photos.access == .limited {
          Button("choose photos") { photos.manageLimitedSelection() }.accessibilityIdentifier("photos-manage-limited")
        }
      }
    }
    .padding(16)
    .frame(width: side * CGFloat(RecentPhotosModel.count) + 6 * CGFloat(RecentPhotosModel.count - 1) + 32, alignment: .leading)
    .onAppear { photos.prepareForPicker() }
  }
}

/// The notebook, the pen toolbar (always), and, in Debug builds, the HUD switch, the sample-content menu and the latency menu.
private struct NotebookHost: View {
  @ObservedObject var model: InkAppModel
  @State private var hud = InkLaunchOptions.current.hud
  @State private var showPen = false
  @State private var showEraser = false
  @State private var showImages = false
  @Environment(\.horizontalSizeClass) private var sizeClass

  var body: some View {
    NotebookRepresentable(model: model, hud: hud)
      // On a phone the notebook runs under the Dynamic Island, which swallows taps (the "pencil only" button sat
      // under it), and the two rows do not fit side by side (the debug menu covered "pencil only"): the toolbar
      // goes below the island and the debug controls move to the bottom.
      .overlay(alignment: .topLeading) { toolbar.padding(.top, sizeClass == .compact ? 54 : 14).padding(.leading, 14) }
      .overlay(alignment: sizeClass == .compact ? .bottomTrailing : .topTrailing) {
        #if DEBUG
        debugControls.padding(sizeClass == .compact ? .bottom : .top, sizeClass == .compact ? 34 : 14).padding(.trailing, 14)
        #endif
      }
  }

  private var toolbar: some View {
    // Tighter on a phone: with the image button the row is within a few points of the screen's width.
    HStack(spacing: sizeClass == .compact ? 5 : 8) {
      // A tool button selects the tool; tapping the tool in hand again opens its settings.
      Button {
        if model.activeTool == "pen" { showPen.toggle() } else { model.selectTool("pen") }
      } label: {
        HStack(spacing: 5) {
          Image(systemName: "pencil.tip")
          if sizeClass != .compact { Text("pen") }
        }.modifier(CapsuleLabel(active: model.activeTool == "pen"))
      }
      .accessibilityIdentifier("pen-button").accessibilityLabel("pen")
      .accessibilityValue(model.activeTool == "pen" ? "selected" : "")
      .popover(isPresented: $showPen, attachmentAnchor: .rect(.bounds), arrowEdge: .top) {
        PenSettings(model: model)
          .presentationCompactAdaptation(.popover)
      }
      Button {
        if model.activeTool == "eraser" { showEraser.toggle() } else { model.selectTool("eraser") }
      } label: {
        HStack(spacing: 5) {
          Image(systemName: "eraser")
          if sizeClass != .compact { Text("eraser") }
        }.modifier(CapsuleLabel(active: model.activeTool == "eraser"))
      }
      .accessibilityIdentifier("eraser-button").accessibilityLabel("eraser")
      .accessibilityValue(model.activeTool == "eraser" ? "selected" : "")
      .popover(isPresented: $showEraser, attachmentAnchor: .rect(.bounds), arrowEdge: .top) {
        EraserSettings(model: model)
          .presentationCompactAdaptation(.popover)
      }
      Button { model.selectTool(.lasso) } label: {
        HStack(spacing: 5) {
          Image(systemName: "lasso")
          if sizeClass != .compact { Text("lasso") }
        }.modifier(CapsuleLabel(active: model.activeTool == "lasso"))
      }
      .accessibilityIdentifier("lasso-button").accessibilityLabel("lasso")
      .accessibilityValue(model.activeTool == "lasso" ? "selected" : "")
      // Opens the photo picker (no Photos permission: the system hands over only the picture the user picks); a test run inserts a
      // generated picture instead (-RAVENINK_TEST_IMAGE). The picture lands in the middle of the view, selected.
      Button {
        if model.imageButtonOpensTool { showImages.toggle() } else { model.insertImage() }
      } label: {
        HStack(spacing: 5) {
          Image(systemName: "photo")
          if sizeClass != .compact { Text("image") }
        }.modifier(CapsuleLabel())
      }
      .accessibilityIdentifier("image-button").accessibilityLabel("image")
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
      // Opens the document picker; the PDF's pages go in after the page in the middle of the view, one undo step. A test run imports a generated
      // PDF instead (-RAVENINK_TEST_PDF).
      Button { model.importPDF() } label: {
        HStack(spacing: 5) {
          Image(systemName: "doc.richtext")
          if sizeClass != .compact { Text("pdf") }
        }.modifier(CapsuleLabel())
      }
      .accessibilityIdentifier("pdf-button").accessibilityLabel("pdf")
      Button { model.undo() } label: { Image(systemName: "arrow.uturn.backward").modifier(CapsuleLabel()) }
        .disabled(!model.canUndo).opacity(model.canUndo ? 1 : 0.4)
        .accessibilityIdentifier("undo-button").accessibilityLabel("undo")
      Button { model.redo() } label: { Image(systemName: "arrow.uturn.forward").modifier(CapsuleLabel()) }
        .disabled(!model.canRedo).opacity(model.canRedo ? 1 : 0.4)
        .accessibilityIdentifier("redo-button").accessibilityLabel("redo")
      Button { model.setPencilOnly(!model.pencilOnly) } label: {
        Text(model.pencilOnly ? "pencil only" : "finger draws").modifier(CapsuleLabel(active: !model.pencilOnly))
      }
      .accessibilityIdentifier("pencil-only-toggle")
      .accessibilityValue(model.pencilOnly ? "on" : "off")
    }
  }

  #if DEBUG
  private var debugControls: some View {
    HStack(spacing: 8) {
      Menu {
        Section("this page") {
          ForEach([300, 3000, 10000], id: \.self) { n in
            Button("fill with \(n) strokes") { model.controller?.fillCurrentPage(strokeCount: n) }
          }
          Button("calibration") { model.controller?.addCalibrationToCurrentPage() }
        }
        Section("every page") {
          ForEach([300, 3000, 10000], id: \.self) { n in
            Button("fill with \(n) strokes each") { model.controller?.fillAllPages(strokeCount: n) }
          }
        }
        Section("notebook") {
          Button("paste at the middle of the view") { model.controller?.pasteAtViewCentre() }
          Button("paste a picture from the pasteboard") { model.controller?.pasteImageAtViewCentre() }
          Button("clear all strokes") { model.controller?.clearAllStrokes() }
          Button("save to Documents") { try? model.controller?.saveNotebook() }
          Button("load from Documents") { try? model.controller?.loadNotebook() }
        }
      } label: {
        Text("ink").modifier(CapsuleLabel())
      }
      .accessibilityIdentifier("ink-menu")
      Menu {
        Section("presets") {
          Button("low latency (default)") { model.latency = .lowLatency }
          Button("baseline (step 2: no prediction, 3 drawables)") { model.latency = .baseline }
        }
        Section("each one") {
          Toggle("predicted touches", isOn: Binding(get: { model.latency.usePredictedTouches }, set: { model.latency.usePredictedTouches = $0 }))
          Toggle("consume samples at frame start", isOn: Binding(get: { model.latency.consumeAtFrameStart }, set: { model.latency.consumeAtFrameStart = $0 }))
          Toggle("two drawables", isOn: Binding(get: { model.latency.maximumDrawableCount == 2 }, set: { model.latency.maximumDrawableCount = $0 ? 2 : 3 }))
        }
      } label: {
        Text("latency").modifier(CapsuleLabel())
      }
      .accessibilityIdentifier("latency-menu")
      Button(hud ? "hud on" : "hud") { hud.toggle() }
        .modifier(CapsuleLabel())
        .accessibilityIdentifier("hud-toggle")
    }
  }
  #endif
}

/// The eraser's popover: its size (the diameter in page units, logarithmic like the pen's thickness) and what it takes away.
private struct EraserSettings: View {
  @ObservedObject var model: InkAppModel

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      VStack(alignment: .leading, spacing: 4) {
        HStack {
          Text("size")
          Spacer()
          Text(String(format: "%.1f", model.eraser.size)).foregroundStyle(.secondary)
        }
        .font(.system(size: 12, design: .monospaced))
        Slider(
          value: Binding(get: { EraserConfiguration.sizeScale.position(of: model.eraser.size) }, set: { model.setEraserSize(EraserConfiguration.sizeScale.value(at: $0)) }),
          in: 0...1)
          .accessibilityIdentifier("eraser-size")
      }
      VStack(alignment: .leading, spacing: 6) {
        Text("erases").font(.system(size: 12, design: .monospaced)).foregroundStyle(.secondary)
        Picker("erases", selection: Binding(get: { model.eraser.mode }, set: { model.setEraserMode($0) })) {
          Text("precise").tag(EraserMode.precise)
          Text("stroke").tag(EraserMode.stroke)
        }
        .pickerStyle(.segmented)
        .accessibilityIdentifier("eraser-mode")
        Text(model.eraser.mode == .precise ? "cuts the ink under the ring; the rest of the stroke stays" : "removes every stroke the ring touches")
          .font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
      }
    }
    .padding(18)
    .frame(width: 340)
  }
}

/// The pen's popover: thickness (page units), pressure sensitivity, tip sharpness, colour.
private struct PenSettings: View {
  @ObservedObject var model: InkAppModel

  static let swatches: [UInt32] = [0xF3F3F3, 0xFF6B5E, 0xFFB340, 0xFFE066, 0x6BDB7C, 0x56B8FF, 0x9C86FF, 0xFF85C8]

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      scaledSlider("thickness", value: model.configuration.thickness, scale: PenConfiguration.thicknessScale, format: "%.1f", id: "pen-thickness") { model.setThickness($0) }
      slider("pressure sensitivity", value: model.configuration.pressureSensitivity, range: 0...1, format: "%.2f", id: "pen-pressure") { model.setSensitivity($0) }
      slider("tip sharpness", value: model.configuration.tipSharpness, range: 0...1, format: "%.2f", id: "pen-sharpness") { model.setSharpness($0) }
      VStack(alignment: .leading, spacing: 8) {
        Text("colour").font(.system(size: 12, design: .monospaced)).foregroundStyle(.secondary)
        HStack(spacing: 8) {
          ForEach(Self.swatches, id: \.self) { hex in
            Button { model.setColor(InkColor(hex: hex)) } label: {
              Circle().fill(Color(hex: hex)).frame(width: 28, height: 28)
                .overlay(Circle().stroke(Color.white.opacity(model.configuration.color == InkColor(hex: hex) ? 0.95 : 0.25), lineWidth: model.configuration.color == InkColor(hex: hex) ? 2.5 : 1))
            }
            .accessibilityIdentifier(String(format: "pen-swatch-%06X", hex))
          }
          ColorPicker("", selection: Binding(get: { Color(ink: model.configuration.color) }, set: { model.setColor($0.inkColor) }), supportsOpacity: false)
            .labelsHidden()
            .accessibilityIdentifier("pen-color-picker")
        }
      }
    }
    .padding(18)
    .frame(width: 340)
  }

  /// A slider whose position maps to the setting through a scale (thickness: logarithmic).
  private func scaledSlider(_ title: String, value: Double, scale: SliderScale, format: String, id: String, set: @escaping (Double) -> Void) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      HStack {
        Text(title)
        Spacer()
        Text(String(format: format, value)).foregroundStyle(.secondary)
      }
      .font(.system(size: 12, design: .monospaced))
      Slider(value: Binding(get: { scale.position(of: value) }, set: { set(scale.value(at: $0)) }), in: 0...1)
        .accessibilityIdentifier(id)
    }
  }

  private func slider(_ title: String, value: Double, range: ClosedRange<Double>, format: String, id: String, set: @escaping (Double) -> Void) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      HStack {
        Text(title)
        Spacer()
        Text(String(format: format, value)).foregroundStyle(.secondary)
      }
      .font(.system(size: 12, design: .monospaced))
      Slider(value: Binding(get: { value }, set: set), in: range)
        .accessibilityIdentifier(id)
    }
  }
}

private extension Color {
  init(hex: UInt32) {
    self.init(red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
  }

  init(ink: InkColor) {
    self.init(red: Double(ink.red) / 255, green: Double(ink.green) / 255, blue: Double(ink.blue) / 255)
  }

  var inkColor: InkColor {
    var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
    UIColor(self).getRed(&r, green: &g, blue: &b, alpha: &a)
    // The system picker hands over extended sRGB: a saturated pick on a P3 screen has components below 0 and above 1, which `UInt8(_:)` traps on.
    return InkColor(extendedRed: Double(r), green: Double(g), blue: Double(b))
  }
}

private struct NotebookRepresentable: UIViewControllerRepresentable {
  let model: InkAppModel
  let hud: Bool

  func makeUIViewController(context: Context) -> NotebookViewController {
    let controller = NotebookViewController(context: model.context)
    model.controller = controller
    controller.tools.observers.add(model)
    return controller
  }

  func updateUIViewController(_ controller: NotebookViewController, context: Context) {
    if controller.isHUDVisible != hud { controller.setHUDVisible(hud) }
    if controller.latencyPolicy != model.latency { controller.latencyPolicy = model.latency }
  }
}
