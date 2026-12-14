import SwiftUI
import UIKit
import InkLibrary
import InkUI

/// ravenink: the app around the ink engine (mobile/ink). Its own bundle id, its own storage: it installs beside ravenh and touches nothing of it.
///
/// Layers: the engine (InkCore, InkRender, InkUI) draws and edits one notebook; InkLibrary keeps the notebooks, the tabs, the settings and the sync;
/// this target is the screens: `App/` the view models and the wiring, `Screens/` the library, the notebook, the settings, `Theme/` the look.
@main
struct RavenInkApp: App {
  @StateObject private var boot = Boot()
  @Environment(\.scenePhase) private var scenePhase

  var body: some Scene {
    WindowGroup {
      Group {
        if let app = boot.app {
          RootView(app: app)
            // A PDF another app hands over (Files, the share sheet: "open in"): its pages go into the open notebook, or a new one. A .goodnotes file is
            // imported as a new notebook.
            .onOpenURL { url in
              if url.pathExtension.lowercased() == "goodnotes" { app.goodnotes.importFiles([url]) } else { app.openPDF(url) }
            }
            .onChange(of: scenePhase) { _, phase in
              if phase == .active { app.appBecameActive() }
              // (The engine's view controller also saves when the app resigns; this covers a tab's notebook the moment the app is in the background.)
              if phase == .background { app.saveAll() }
            }
        } else {
          FailureView(message: boot.failure ?? "")
        }
      }
      .statusBarHidden()
      .persistentSystemOverlays(.hidden)
      .preferredColorScheme(.dark)
    }
  }
}

/// Builds the app's model once. A library that cannot be read is shown as an error and never replaced.
@MainActor
final class Boot: ObservableObject {
  let app: AppModel?
  let failure: String?

  init() {
    do {
      app = AppModel(environment: try AppEnvironment.make())
      failure = nil
    } catch {
      app = nil
      failure = "\(error)"
    }
  }
}

private struct FailureView: View {
  let message: String

  var body: some View {
    VStack(spacing: 12) {
      Text("The library could not be opened").font(Mono.title(18)).foregroundStyle(Mono.fg)
      Text(message).font(Mono.body(13)).foregroundStyle(Mono.muted).multilineTextAlignment(.center)
      Text("Nothing was changed: your notebooks are still on this device.").font(Mono.caption(12)).foregroundStyle(Mono.dim)
    }
    .padding(40).frame(maxWidth: .infinity, maxHeight: .infinity).background(Mono.bg)
    .accessibilityIdentifier("boot-failure")
  }
}
