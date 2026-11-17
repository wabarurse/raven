import SwiftUI

@main
struct RavenhApp: App {
  @Environment(\.scenePhase) private var scenePhase
  @StateObject private var model: AppModel
  @StateObject private var tabs: NotebookTabs
  private let openError: String?

  init() {
    // The canvas is UIKit and never imports SwiftUI tokens: hand it the theme
    // before the first notebook (and its pages' templates) can exist.
    CanvasPalette.current = Theme.UIKit.canvasPalette
    #if DEBUG
    // `-RAVENH_FRAME_HUD 1`: the on-device frame-time overlay (App/FrameHUD.swift). Off by default.
    FrameHUD.installIfRequested()
    #endif
    do {
      let opened = try AppModel()
      _model = StateObject(wrappedValue: opened)
      openError = nil
    } catch {
      // An unopenable database is unrecoverable from the UI; show why instead
      // of crashing at launch.
      _model = StateObject(wrappedValue: AppModel.fallback())
      openError = error.localizedDescription
    }
    // The open tabs are device-local UI state; a test reset starts with none.
    let persistence = UserDefaultsTabPersistence()
    if AppConfig.resetAtLaunch { persistence.clear() }
    _tabs = StateObject(wrappedValue: NotebookTabs(persistence: persistence))
  }

  var body: some Scene {
    WindowGroup {
      Group {
        if let openError {
          VStack(spacing: 8) {
            Text("could not open the local store").font(Type.sheetTitle).foregroundStyle(Theme.text)
            Text(openError).font(Type.empty).foregroundStyle(Theme.muted).multilineTextAlignment(.center)
          }
          .padding(24)
          .frame(maxWidth: .infinity, maxHeight: .infinity)
          .background(Theme.bg)
        } else {
          RootScreen(app: model, tabs: tabs)
            .environmentObject(model)
            .tint(Theme.accent)
        }
      }
      // raven is a dark-only app (color-scheme: dark): the system pieces that
      // remain — keyboard, pickers, share sheet, alerts — come out dark too.
      .preferredColorScheme(.dark)
    }
    .onChange(of: scenePhase) { _, phase in
      model.onScenePhase(phase)
    }
  }
}

extension AppModel {
  /// An in-memory-ish stand-in (temp dir) used only when the real store failed to open.
  static func fallback() -> AppModel {
    let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("ravenh-fallback-\(UUID().uuidString)")
    // A temp dir on the app's own sandbox always opens; if even that fails there is nothing left to do.
    // swiftlint:disable:next force_try
    return try! AppModel(root: tmp)
  }
}
