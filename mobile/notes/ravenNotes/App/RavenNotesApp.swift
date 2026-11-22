import SwiftUI

@main
struct RavenNotesApp: App {
  @Environment(\.scenePhase) private var scenePhase
  @StateObject private var model: AppModel
  private let openError: String?

  init() {
    // System screens shown over the app (the photo picker) take raven's violet. The find bar over a
    // note does NOT follow it (its done button stays blue, checked 2026-11-22): it would need a bar of our own.
    UIWindow.appearance().tintColor = Theme.UIKit.accent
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
          RootScreen()
            .environmentObject(model)
            .tint(Theme.accent)
        }
      }
      // raven is a dark-only app (color-scheme: dark): the system pieces that
      // remain (keyboard, pickers, share sheet, alerts) come out dark too.
      .preferredColorScheme(.dark)
    }
    .onChange(of: scenePhase) { _, phase in
      model.onScenePhase(phase)
    }
  }
}

extension AppModel {
  /// A stand-in on a temp dir, used only when the real store failed to open.
  static func fallback() -> AppModel {
    let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("raven-fallback-\(UUID().uuidString)")
    // A temp dir in the app's own sandbox always opens; if even that fails there is nothing left to do.
    // swiftlint:disable:next force_try
    return try! AppModel(root: tmp)
  }
}
