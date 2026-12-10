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

/// The notebook and, in Debug builds, a switch for the frame HUD.
private struct NotebookHost: View {
  @State private var hud = InkLaunchOptions.current.hud

  var body: some View {
    NotebookRepresentable(hud: hud)
      .overlay(alignment: .topTrailing) {
        #if DEBUG
        Button(hud ? "hud on" : "hud") { hud.toggle() }
          .font(.system(size: 12, weight: .medium, design: .monospaced))
          .padding(.horizontal, 10).padding(.vertical, 6)
          .background(Color.black.opacity(0.55), in: Capsule())
          .foregroundStyle(.white.opacity(0.85))
          .padding(.top, 14).padding(.trailing, 14)
          .accessibilityIdentifier("hud-toggle")
        #endif
      }
  }
}

private struct NotebookRepresentable: UIViewControllerRepresentable {
  let hud: Bool

  func makeUIViewController(context: Context) -> NotebookViewController {
    let options = InkLaunchOptions.current
    let controller = NotebookViewController(document: Document(pageCount: options.pageCount, template: options.initialTemplate()), options: options)
    return controller
  }

  func updateUIViewController(_ controller: NotebookViewController, context: Context) {
    if controller.isHUDVisible != hud { controller.setHUDVisible(hud) }
  }
}
