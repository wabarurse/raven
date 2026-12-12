import SwiftUI
import InkCore
import InkUI

/// The pen's popover (a second tap on the pen): the colours, the three widths, the thickness, pressure and sharpness sliders, and a preview of the line
/// those make. Black and white, like everything else; the swatches keep their colours.
struct PenSettings: View {
  @ObservedObject var model: NotebookScreenModel
  @ObservedObject var presets: ToolPresets

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      HStack {
        Text("Pen").font(Mono.title(14))
        Spacer()
        Text("Fountain tip").font(Mono.caption(11)).foregroundStyle(Mono.muted)
      }
      HStack(spacing: 8) {
        ForEach(presets.colours, id: \.self) { hex in
          let selected = model.configuration.color == InkColor(hex: hex)
          Button { model.setColour(InkColor(hex: hex)) } label: {
            Circle().fill(Color(hex: hex)).frame(width: 24, height: 24).padding(3)
              .overlay(Circle().stroke(selected ? Mono.fg : Color.white.opacity(0.18), lineWidth: selected ? 2 : 1))
          }
          .buttonStyle(FlatButtonStyle())
          .accessibilityIdentifier(String(format: "pen-swatch-%06X", hex))
        }
        ColorPicker("", selection: Binding(get: { Color(ink: model.configuration.color) }, set: { model.setColour($0.inkColor) }), supportsOpacity: false)
          .labelsHidden()
          .accessibilityIdentifier("pen-color-picker")
      }
      HStack(spacing: 10) {
        ForEach(Array(ToolPresets.penWidths.enumerated()), id: \.offset) { index, value in
          let selected = abs(model.configuration.thickness - value) < 0.05
          Button { model.setThickness(value) } label: {
            ZStack {
              RoundedRectangle(cornerRadius: 6).stroke(selected ? Mono.fg : Color.clear, lineWidth: 1.5)
              Capsule().fill(Mono.fg).frame(width: 22, height: 1.5 + CGFloat(index) * 2.2)
            }
            .frame(width: 48, height: 34)
          }
          .buttonStyle(FlatButtonStyle())
        }
      }
      scaledSlider("Thickness", value: model.configuration.thickness, scale: PenConfiguration.thicknessScale, format: "%.1f", id: "pen-thickness") { model.setThickness($0) }
      slider("Pressure", value: model.configuration.pressureSensitivity, format: "%.0f", percent: true, id: "pen-pressure") { model.setSensitivity($0) }
      slider("Sharpness", value: model.configuration.tipSharpness, format: "%.0f", percent: true, id: "pen-sharpness") { model.setSharpness($0) }
      StrokePreview(thickness: model.configuration.thickness, color: Color(ink: model.configuration.color))
        .frame(height: 56)
        .background(Mono.p1, in: RoundedRectangle(cornerRadius: 10))
    }
    .padding(18)
    .frame(width: 340)
    .foregroundStyle(Mono.fg)
    .background(Color(hex: 0x101010))
    .preferredColorScheme(.dark)
  }

  private func scaledSlider(_ title: String, value: Double, scale: SliderScale, format: String, id: String, set: @escaping (Double) -> Void) -> some View {
    VStack(alignment: .leading, spacing: 2) {
      HStack { Text(title); Spacer(); Text(String(format: format, value)).foregroundStyle(Mono.muted) }.font(Mono.caption(12))
      Slider(value: Binding(get: { scale.position(of: value) }, set: { set(scale.value(at: $0)) }), in: 0...1).tint(Mono.fg).accessibilityIdentifier(id)
    }
  }

  private func slider(_ title: String, value: Double, format: String, percent: Bool, id: String, set: @escaping (Double) -> Void) -> some View {
    VStack(alignment: .leading, spacing: 2) {
      HStack { Text(title); Spacer(); Text(String(format: format, value * (percent ? 100 : 1))).foregroundStyle(Mono.muted) }.font(Mono.caption(12))
      Slider(value: Binding(get: { value }, set: set), in: 0...1).tint(Mono.fg).accessibilityIdentifier(id)
    }
  }
}

/// A wave in the pen's colour and (relative) thickness.
private struct StrokePreview: View {
  let thickness: Double
  let color: Color

  var body: some View {
    GeometryReader { geo in
      Path { p in
        let w = geo.size.width, h = geo.size.height
        p.move(to: CGPoint(x: 14, y: h * 0.62))
        p.addCurve(to: CGPoint(x: w - 14, y: h * 0.4), control1: CGPoint(x: w * 0.3, y: h * 0.1), control2: CGPoint(x: w * 0.6, y: h * 1.05))
      }
      .stroke(color, style: StrokeStyle(lineWidth: max(1, thickness * 1.4), lineCap: .round))
    }
  }
}

/// The eraser's popover: its size (the diameter in page units, logarithmic like the pen's thickness) and what it takes away.
struct EraserSettings: View {
  @ObservedObject var model: NotebookScreenModel

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      Text("Eraser").font(Mono.title(14))
      VStack(alignment: .leading, spacing: 2) {
        HStack { Text("Size"); Spacer(); Text(String(format: "%.1f", model.eraser.size)).foregroundStyle(Mono.muted) }.font(Mono.caption(12))
        Slider(
          value: Binding(get: { EraserConfiguration.sizeScale.position(of: model.eraser.size) }, set: { model.setEraserSize(EraserConfiguration.sizeScale.value(at: $0)) }),
          in: 0...1)
          .tint(Mono.fg)
          .accessibilityIdentifier("eraser-size")
      }
      VStack(alignment: .leading, spacing: 6) {
        Text("Erases").font(Mono.caption(12)).foregroundStyle(Mono.muted)
        Picker("erases", selection: Binding(get: { model.eraser.mode }, set: { model.setEraserMode($0) })) {
          Text("precise").tag(EraserMode.precise)
          Text("stroke").tag(EraserMode.stroke)
        }
        .pickerStyle(.segmented)
        .accessibilityIdentifier("eraser-mode")
        Text(model.eraser.mode == .precise ? "Cuts the ink under the ring; the rest of the stroke stays." : "Removes every stroke the ring touches.")
          .font(Mono.caption(11)).foregroundStyle(Mono.muted).fixedSize(horizontal: false, vertical: true)
      }
    }
    .padding(18)
    .frame(width: 320)
    .foregroundStyle(Mono.fg)
    .background(Color(hex: 0x101010))
    .preferredColorScheme(.dark)
  }
}

/// The image tool's popover: the newest photos (prefetched when the notebook opened, so they are there when it opens), tap one to put it on the page;
/// "Gallery" opens the system's photo picker for any photo (it needs no access). Denied access leaves only the gallery, limited access adds "Choose
/// photos". The first time it opens it asks for access. Black and white like the rest; the photos are the only colour.
struct ImageToolPopover: View {
  @ObservedObject var photos: RecentPhotosModel
  let insert: (String) -> Void
  let gallery: () -> Void
  /// The thumbnails' side: 72 points, 58 on a phone (five of 72 are wider than an iPhone 17 Pro).
  let side: CGFloat

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text("Recent photos").font(Mono.title(14))
      if photos.access.canRead || photos.access == .notDetermined {
        HStack(spacing: 6) {
          ForEach(photos.items) { item in
            Button { insert(item.id) } label: {
              Image(uiImage: item.thumbnail).resizable().scaledToFill()
                .frame(width: side, height: side)
                .clipShape(RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.white.opacity(0.25), lineWidth: 1))
            }
            .buttonStyle(FlatButtonStyle())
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
          Text(photos.access == .limited ? "No photos selected for ravenink." : "No photos in your library yet.")
            .font(Mono.caption(11)).foregroundStyle(Mono.muted)
        }
      } else {
        Text("Photos access is off: pick from the gallery, or allow access in Settings.")
          .font(Mono.caption(11)).foregroundStyle(Mono.muted).fixedSize(horizontal: false, vertical: true)
          .accessibilityIdentifier("photos-denied")
      }
      HStack(spacing: 16) {
        Button(action: gallery) { Label("Gallery", systemImage: "photo.on.rectangle").frame(minHeight: 36) }
          .accessibilityIdentifier("photo-gallery-button")
        if photos.access == .limited {
          Button("Choose photos") { photos.manageLimitedSelection() }.accessibilityIdentifier("photos-manage-limited")
        }
      }
    }
    .padding(16)
    .frame(width: side * CGFloat(RecentPhotosModel.count) + 6 * CGFloat(RecentPhotosModel.count - 1) + 32, alignment: .leading)
    .foregroundStyle(Mono.fg)
    .background(Color(hex: 0x101010))
    .preferredColorScheme(.dark)
    .onAppear { photos.prepareForPicker() }
  }
}
