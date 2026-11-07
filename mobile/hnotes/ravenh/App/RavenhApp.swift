import SwiftUI

@main
struct RavenhApp: App {
  @Environment(\.scenePhase) private var scenePhase
  @StateObject private var model: AppModel
  private let openError: String?

  init() {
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
      if let openError {
        ContentUnavailableView("could not open the local store", systemImage: "externaldrive.badge.xmark", description: Text(openError))
      } else {
        NotebookListScreen()
          .environmentObject(model)
      }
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
