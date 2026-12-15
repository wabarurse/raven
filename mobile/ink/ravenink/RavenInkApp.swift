import SwiftUI
import InkCore
import InkUI

/// ravenink: the host app for the ink engine (mobile/ink). Its own bundle id, its own (empty)
/// storage: it installs beside ravenh and touches nothing of it.
@main
struct RavenInkApp: App {
  var body: some Scene {
    WindowGroup {
      NotebookHost()
        .ignoresSafeArea()
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
        .preferredColorScheme(.dark)
    }
  }
}

/// The notebook and, in Debug builds, a switch for the frame HUD and a menu of sample content.
private struct NotebookHost: View {
  @State private var hud = InkLaunchOptions.current.hud
  @State private var handle = ControllerHandle()

  var body: some View {
    NotebookRepresentable(hud: hud, handle: handle)
      .overlay(alignment: .topTrailing) {
        #if DEBUG
        HStack(spacing: 8) {
          Menu {
            Section("this page") {
              ForEach([300, 3000, 10000], id: \.self) { n in
                Button("fill with \(n) strokes") { handle.controller?.fillCurrentPage(strokeCount: n) }
              }
              Button("calibration") { handle.controller?.addCalibrationToCurrentPage() }
            }
            Section("every page") {
              ForEach([300, 3000, 10000], id: \.self) { n in
                Button("fill with \(n) strokes each") { handle.controller?.fillAllPages(strokeCount: n) }
              }
            }
            Section("notebook") {
              Button("clear all strokes") { handle.controller?.clearAllStrokes() }
              Button("save to Documents") { try? handle.controller?.saveNotebook() }
              Button("load from Documents") { try? handle.controller?.loadNotebook() }
            }
          } label: {
            Text("ink")
              .font(.system(size: 12, weight: .medium, design: .monospaced))
              .padding(.horizontal, 10).padding(.vertical, 6)
              .background(Color.black.opacity(0.55), in: Capsule())
              .foregroundStyle(.white.opacity(0.85))
          }
          .accessibilityIdentifier("ink-menu")
          Button(hud ? "hud on" : "hud") { hud.toggle() }
            .font(.system(size: 12, weight: .medium, design: .monospaced))
            .padding(.horizontal, 10).padding(.vertical, 6)
            .background(Color.black.opacity(0.55), in: Capsule())
            .foregroundStyle(.white.opacity(0.85))
            .accessibilityIdentifier("hud-toggle")
        }
        .padding(.top, 14).padding(.trailing, 14)
        #endif
      }
  }
}

/// Lets the SwiftUI menu reach the view controller it hosts.
private final class ControllerHandle {
  weak var controller: NotebookViewController?
}

private struct NotebookRepresentable: UIViewControllerRepresentable {
  let hud: Bool
  let handle: ControllerHandle

  func makeUIViewController(context: Context) -> NotebookViewController {
    let options = InkLaunchOptions.current
    let controller = NotebookViewController(document: options.makeDocument(), strokes: StrokeStore(), options: options)
    handle.controller = controller
    return controller
  }

  func updateUIViewController(_ controller: NotebookViewController, context: Context) {
    if controller.isHUDVisible != hud { controller.setHUDVisible(hud) }
  }
}
