import SwiftUI
import UIKit

/// The toolbar's two pen popovers (round 4: colour and width are separate
/// controls, each with its own popover, nothing combined), plus the pen
/// tool's own nib popover. Every change applies to the pen in hand immediately.
/// Neither popover scrolls: each is laid out at its content's height, which
/// fits any iPad (and an iPhone in portrait) under the tool bar.

/// The colour popover (toolbar "colour" button): the colour swatches (pick,
/// add, remove) and the wheel + brightness + system picker that recolour the
/// selected swatch.
struct ColorSettingsView: View {
  @ObservedObject var model: NotebookModel

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      PenPopoverSection(title: "colours")
      LazyVGrid(columns: [GridItem(.adaptive(minimum: 44), spacing: 6)], spacing: 6) {
        ForEach(model.colorStore.colors) { preset in
          ZStack(alignment: .topTrailing) {
            Button { model.selectColor(preset) } label: {
              ColorSwatch(hex: preset.hex, selected: model.colorStore.selectedID == preset.id, size: 28)
                .frame(width: 42, height: 42)
            }
            .buttonStyle(.raven)
            .accessibilityLabel(preset.displayName)
            .accessibilityIdentifier("color-option")
            .accessibilityAddTraits(model.colorStore.selectedID == preset.id ? .isSelected : [])
            if model.colorStore.canRemove {
              Button { model.removeColor(preset) } label: {
                Image(systemName: "xmark.circle.fill").font(.system(size: 13))
                  .foregroundStyle(Theme.muted, Theme.hover)
              }
              .buttonStyle(.raven)
              .accessibilityLabel("remove colour \(preset.displayName)")
            }
          }
        }
        Button { model.addColor() } label: {
          Image(systemName: "plus").font(.system(size: 15, weight: .semibold))
            .foregroundStyle(Theme.accent)
            .frame(width: 34, height: 34)
            .overlay(Circle().strokeBorder(Theme.border, style: StrokeStyle(lineWidth: 1.5, dash: [3, 3])))
            .frame(width: 42, height: 42)
        }
        .buttonStyle(.raven)
        .ravenDisabled(model.colorStore.isFull)
        .accessibilityLabel("add colour")
        .accessibilityIdentifier("add-color")
      }

      ColorWheel(hex: colorBinding)
        .frame(width: 180, height: 180)
        .frame(maxWidth: .infinity)

      PenPopoverLabelled(title: "brightness") {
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
    }
    .padding(16)
    .frame(width: 300)
    .fixedSize(horizontal: false, vertical: true)
    .background(Theme.panel)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("color-popover")
  }

  private var colorBinding: Binding<String> {
    Binding(get: { model.color }, set: { model.editColor($0) })
  }

  private var brightness: Binding<Double> {
    Binding(
      get: { HSB(hex: model.color).brightness },
      set: { value in
        var hsb = HSB(hex: model.color)
        hsb.brightness = value
        model.editColor(hsb.hex)
      })
  }

  private var systemColor: Binding<Color> {
    Binding(
      get: { Color(hex: model.color) },
      set: { model.editColor(UIColor($0).hexString) })
  }
}

/// The width popover (toolbar "width" button): only widths — the nib's three
/// width presets and the slider that resizes the selected one, with a live
/// stroke preview.
struct WidthSettingsView: View {
  @ObservedObject var model: NotebookModel

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      PenPopoverSection(title: model.currentPen.nib == .highlighter ? "highlighter widths" : "widths")
      HStack(spacing: 8) {
        ForEach(model.widths.widths) { preset in
          let selected = model.widths.selectedID == preset.id
          Button { model.selectWidth(preset) } label: {
            WidthSwatch(width: preset.width, selected: selected)
              .frame(maxWidth: .infinity).frame(height: 40)
          }
          .buttonStyle(.raven)
          .accessibilityLabel(preset.displayName)
          .accessibilityIdentifier("width-option")
          .accessibilityAddTraits(selected ? .isSelected : [])
        }
      }
      PenPopoverLabelled(title: "width \(String(format: "%.1f", model.strokeWidth)) pt") {
        Slider(value: widthBinding, in: WidthPresetStore.widthRange, step: 0.5)
          .tint(Theme.accent)
          .accessibilityLabel("stroke width")
          .accessibilityIdentifier("pen-width")
      }
      StrokePreview(pen: model.currentPen).frame(height: 34)
    }
    .padding(16)
    .frame(width: 280)
    .fixedSize(horizontal: false, vertical: true)
    .background(Theme.panel)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("width-popover")
  }

  private var widthBinding: Binding<Double> {
    Binding(get: { model.strokeWidth }, set: { model.editWidth($0) })
  }
}

/// The pen tool's own popover (tap the selected pen tool again): the nib.
/// The highlighter is its own toolbar tool with its own colours and widths.
struct PenNibSettingsView: View {
  @ObservedObject var model: NotebookModel

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      PenPopoverSection(title: "pen")
      Picker("nib", selection: $model.nib) {
        ForEach(PenNib.penNibs, id: \.self) { nib in Text(nib.shortLabel).tag(nib) }
      }
      .pickerStyle(.segmented)
      .accessibilityIdentifier("pen-nib")
      StrokePreview(pen: model.currentPen).frame(height: 34)
    }
    .padding(16)
    .frame(width: 280)
    .fixedSize(horizontal: false, vertical: true)
    .background(Theme.panel)
  }
}

private struct PenPopoverSection: View {
  let title: String
  var body: some View { Text(title).font(Type.pill).foregroundStyle(Theme.text) }
}

private struct PenPopoverLabelled<Content: View>: View {
  let title: String
  @ViewBuilder var content: Content
  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      Text(title).font(Type.action).foregroundStyle(Theme.muted)
      content
    }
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

/// A colour swatch as the toolbar and popover show it.
struct ColorSwatch: View {
  let hex: String
  let selected: Bool
  var size: CGFloat = 24

  var body: some View {
    Circle().fill(Color(hex: hex))
      .overlay(Circle().strokeBorder(Theme.swatchRing, lineWidth: 1))
      .padding(3)
      .overlay(Circle().strokeBorder(selected ? Theme.accent : Color.clear, lineWidth: 2))
      .frame(width: size + 6, height: size + 6)
  }
}

/// A width preset: a dot sized by its width (the slider's range mapped onto the button).
struct WidthSwatch: View {
  let width: Double
  let selected: Bool
  var size: CGFloat = 30

  var body: some View {
    Circle().fill(selected ? Theme.text : Theme.muted)
      .frame(width: dot, height: dot)
      .frame(width: size, height: size)
      .overlay(Circle().strokeBorder(selected ? Theme.accent : Color.clear, lineWidth: 2))
  }

  private var dot: CGFloat {
    let range = WidthPresetStore.widthRange
    let t = (width - range.lowerBound) / (range.upperBound - range.lowerBound)
    return 3 + CGFloat(t) * (size * 0.7 - 3)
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

extension UIColor {
  /// "#RRGGBB" (sRGB, clamped).
  var hexString: String {
    var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
    getRed(&r, green: &g, blue: &b, alpha: &a)
    func byte(_ v: CGFloat) -> Int { Int((min(max(v, 0), 1) * 255).rounded()) }
    return String(format: "#%02X%02X%02X", byte(r), byte(g), byte(b))
  }
}

/// The eraser's own popover (tap the selected eraser again): whole stroke or
/// partial, the tip size, what it erases, and auto-return. The same choices
/// live in Settings → pencil; both write `InkPreferences`.
struct EraserSettingsView: View {
  @ObservedObject var prefs: InkPreferences

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      PenPopoverSection(title: "eraser")
      Picker("eraser", selection: $prefs.eraserMode) {
        ForEach(EraserMode.allCases) { mode in Text(mode.label).tag(mode) }
      }
      .pickerStyle(.segmented)
      .accessibilityIdentifier("eraser-mode")
      PenPopoverLabelled(title: "size") {
        HStack(spacing: 10) {
          ForEach(EraserSize.allCases) { size in
            let selected = prefs.eraserSize == size
            Button { prefs.eraserSize = size } label: {
              Circle().strokeBorder(selected ? Theme.accent : Theme.muted, lineWidth: selected ? 2 : 1.5)
                .frame(width: min(34, size.width * 0.8 + 8), height: min(34, size.width * 0.8 + 8))
                .frame(width: 44, height: 40)
                .background(RoundedRectangle(cornerRadius: Theme.radiusTool).fill(selected ? Theme.hover : Color.clear))
            }
            .buttonStyle(.raven)
            .accessibilityLabel("\(size.rawValue) eraser")
            .accessibilityIdentifier("eraser-size-\(size.rawValue)")
            .accessibilityAddTraits(selected ? .isSelected : [])
          }
        }
      }
      PenPopoverLabelled(title: "erases") {
        Picker("erases", selection: $prefs.eraserFilter) {
          ForEach(EraserFilter.allCases) { filter in Text(filter == .everything ? "all" : filter == .highlighterOnly ? "highlighter" : "pen").tag(filter) }
        }
        .pickerStyle(.segmented)
        .accessibilityIdentifier("eraser-filter")
      }
      Button { prefs.autoReturn.toggle() } label: {
        HStack(spacing: 10) {
          VStack(alignment: .leading, spacing: 2) {
            Text("return to previous tool").font(Type.settingName).foregroundStyle(Theme.text)
            Text("after erasing or a lasso, like goodnotes' auto-deselect").font(Type.settingDescription).foregroundStyle(Theme.muted)
          }
          Spacer(minLength: 0)
          RavenToggle(on: prefs.autoReturn)
        }
      }
      .buttonStyle(.raven)
      .accessibilityElement(children: .combine)
      .accessibilityIdentifier("eraser-auto-return")
      .accessibilityValue(prefs.autoReturn ? "on" : "off")
    }
    .padding(16)
    .frame(width: 300)
    .fixedSize(horizontal: false, vertical: true)
    .background(Theme.panel)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("eraser-popover")
  }
}
