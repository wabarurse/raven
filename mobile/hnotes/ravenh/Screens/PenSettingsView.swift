import SwiftUI
import UIKit

/// The pen popover off the toolbar's pen-settings button: nib, a colour wheel
/// (hue round, saturation out from the centre) with a brightness slider, the
/// system colour picker for exact values, a width slider with a live stroke
/// preview, and the saved presets (save the pen in hand / remove one). Every
/// change applies to the pen in hand immediately.
struct PenSettingsView: View {
  @ObservedObject var model: NotebookModel
  @ObservedObject var presets: ToolPresetStore

  init(model: NotebookModel) {
    self.model = model
    self.presets = model.presets
  }

  var body: some View {
    ScrollView {
      VStack(alignment: .leading, spacing: 14) {
        Picker("nib", selection: $model.nib) {
          ForEach(PenNib.allCases, id: \.self) { nib in Text(nib.shortLabel).tag(nib) }
        }
        .pickerStyle(.segmented)
        .accessibilityIdentifier("pen-nib")

        ColorWheel(hex: $model.color)
          .frame(width: 210, height: 210)
          .frame(maxWidth: .infinity)

        labelled("brightness") {
          Slider(value: brightness, in: 0...1)
            .tint(Theme.accent)
            .accessibilityIdentifier("pen-brightness")
        }

        HStack {
          ColorPicker("more colours", selection: systemColor, supportsOpacity: false)
            .font(Type.action).foregroundStyle(Theme.text)
          Text(model.color).font(Type.count).foregroundStyle(Theme.muted)
            .accessibilityIdentifier("pen-color-hex")
        }

        labelled("width \(String(format: "%.1f", model.strokeWidth)) pt") {
          Slider(value: $model.strokeWidth, in: ToolPresetFactory.widthRange, step: 0.5)
            .tint(Theme.accent)
            .accessibilityLabel("stroke width")
            .accessibilityIdentifier("pen-width")
        }
        StrokePreview(pen: model.currentPen).frame(height: 34)

        Rectangle().fill(Theme.border).frame(height: 1)
        HStack {
          Text("presets").font(Type.pill).foregroundStyle(Theme.text)
          Spacer()
          Button(model.selectedPreset != nil ? "saved" : "save pen") { model.saveCurrentAsPreset() }
            .font(Type.action).foregroundStyle(Theme.accent).buttonStyle(.raven)
            .ravenDisabled(model.selectedPreset != nil || presets.isFull)
            .accessibilityIdentifier("save-preset")
        }
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 52), spacing: 8)], spacing: 8) {
          ForEach(presets.presets) { preset in
            ZStack(alignment: .topTrailing) {
              Button { model.apply(preset) } label: {
                PresetSwatch(preset: preset, selected: model.selectedPreset?.id == preset.id, size: 34)
                  .frame(width: 48, height: 48)
              }
              .buttonStyle(.raven)
              .accessibilityLabel(preset.displayName)
              .accessibilityIdentifier("preset-option")
              Button { model.removePreset(preset) } label: {
                Image(systemName: "xmark.circle.fill").font(.system(size: 15))
                  .foregroundStyle(Theme.muted, Theme.hover)
              }
              .buttonStyle(.raven)
              .accessibilityLabel("remove preset \(preset.displayName)")
            }
          }
        }
        if presets.presets.isEmpty {
          Text("no presets — save the pen in hand to keep it here.").font(Type.action).foregroundStyle(Theme.muted)
        }
      }
      .padding(16)
    }
    .frame(width: 300)
    .frame(minHeight: 520, maxHeight: 640)
    .background(Theme.panel)
  }

  private func labelled<Content: View>(_ title: String, @ViewBuilder _ content: () -> Content) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      Text(title).font(Type.action).foregroundStyle(Theme.muted)
      content()
    }
  }

  private var brightness: Binding<Double> {
    Binding(
      get: { HSB(hex: model.color).brightness },
      set: { value in
        var hsb = HSB(hex: model.color)
        hsb.brightness = value
        model.color = hsb.hex
      })
  }

  private var systemColor: Binding<Color> {
    Binding(
      get: { Color(hex: model.color) },
      set: { model.color = UIColor($0).hexString })
  }
}

/// Hue round the rim (0 at three o'clock, clockwise), saturation from white at
/// the centre to full at the rim; the current brightness dims the whole wheel.
struct ColorWheel: View {
  @Binding var hex: String

  var body: some View {
    GeometryReader { geo in
      let radius = min(geo.size.width, geo.size.height) / 2
      let center = CGPoint(x: geo.size.width / 2, y: geo.size.height / 2)
      let hsb = HSB(hex: hex)
      let angle = hsb.hue * 2 * .pi
      let knob = CGPoint(
        x: center.x + cos(angle) * hsb.saturation * radius,
        y: center.y + sin(angle) * hsb.saturation * radius)
      ZStack {
        Circle().fill(AngularGradient(
          gradient: Gradient(colors: stride(from: 0.0, through: 1.0, by: 1.0 / 12).map { Color(hue: $0, saturation: 1, brightness: 1) }),
          center: .center))
        Circle().fill(RadialGradient(colors: [.white, .white.opacity(0)], center: .center, startRadius: 0, endRadius: radius))
        Circle().fill(Color.black.opacity(1 - hsb.brightness))
        Circle().strokeBorder(Theme.swatchRing, lineWidth: 1)
        Circle().fill(Color(hex: hex))
          .overlay(Circle().strokeBorder(.white, lineWidth: 2.5))
          .shadow(color: Theme.shadow, radius: 2)
          .frame(width: 24, height: 24)
          .position(knob)
      }
      .contentShape(Circle())
      .gesture(DragGesture(minimumDistance: 0).onChanged { value in
        let dx = value.location.x - center.x, dy = value.location.y - center.y
        var hue = atan2(dy, dx) / (2 * .pi)
        if hue < 0 { hue += 1 }
        // A dimmed-to-black pen picked on the wheel would stay black; lift it.
        let brightness = hsb.brightness < 0.15 ? 1 : hsb.brightness
        hex = HSB(hue: hue, saturation: min(hypot(dx, dy) / radius, 1), brightness: brightness).hex
      })
    }
    .accessibilityElement()
    .accessibilityLabel("colour wheel")
    .accessibilityValue(hex)
    .accessibilityIdentifier("pen-color-wheel")
    .accessibilityAdjustableAction { direction in
      var hsb = HSB(hex: hex)
      hsb.hue = (hsb.hue + (direction == .increment ? 1.0 / 24 : -1.0 / 24) + 1).truncatingRemainder(dividingBy: 1)
      if hsb.saturation < 0.2 { hsb.saturation = 1 }
      hex = hsb.hex
    }
  }
}

/// A preset as the toolbar shows it: its colour, a dot sized by its width.
struct PresetSwatch: View {
  let preset: ToolPreset
  let selected: Bool
  var size: CGFloat = 26

  var body: some View {
    Circle().fill(Color(hex: preset.colorHex))
      .overlay(Circle().strokeBorder(Theme.swatchRing, lineWidth: 1))
      .overlay(
        Circle().fill(Theme.onAccent.opacity(0.55))
          .frame(width: dot, height: dot))
      .padding(3)
      .overlay(Circle().strokeBorder(selected ? Theme.accent : Color.clear, lineWidth: 2))
      .frame(width: size + 6, height: size + 6)
  }

  private var dot: CGFloat {
    let range = ToolPresetFactory.widthRange
    let t = (preset.width - range.lowerBound) / (range.upperBound - range.lowerBound)
    return 3 + CGFloat(t) * (size * 0.55 - 3)
  }
}

/// A short wavy stroke in the pen's colour and on-page width.
private struct StrokePreview: View {
  let pen: Pen

  var body: some View {
    Canvas { context, size in
      var path = Path()
      let mid = size.height / 2
      path.move(to: CGPoint(x: 8, y: mid))
      path.addCurve(
        to: CGPoint(x: size.width - 8, y: mid),
        control1: CGPoint(x: size.width * 0.35, y: mid - 14),
        control2: CGPoint(x: size.width * 0.65, y: mid + 14))
      let color = Color(hex: pen.colorHex).opacity(pen.nib == .highlighter ? 0.45 : 1)
      context.stroke(path, with: .color(color), style: StrokeStyle(lineWidth: pen.nib.pencilKitWidth(nominal: pen.width), lineCap: .round))
    }
    .background(RoundedRectangle(cornerRadius: Theme.radiusTool).fill(Theme.pageDark))
    .accessibilityHidden(true)
  }
}

extension ToolPreset {
  /// "white", "orange highlighter 12pt" — the ink's name when it is a shipped one.
  var displayName: String {
    let colour = CanvasPalette.inks.first { $0.hex.caseInsensitiveCompare(colorHex) == .orderedSame }?.label ?? colorHex.lowercased()
    let isDefaultPen = nib == .fountain && abs(width - ToolPresetFactory.defaultWidth) < 0.05
    return isDefaultPen ? colour : "\(colour) \(nib.label) \(String(format: "%g", width))pt"
  }
}

extension UIColor {
  /// "#RRGGBB" (sRGB, clamped).
  var hexString: String {
    var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
    getRed(&r, green: &g, blue: &b, alpha: &a)
    func byte(_ v: CGFloat) -> Int { Int((min(max(v, 0), 1) * 255).rounded()) }
    return String(format: "#%02X%02X%02X", byte(r), byte(g), byte(b))
  }
}
