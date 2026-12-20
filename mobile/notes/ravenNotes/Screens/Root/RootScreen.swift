import SwiftUI

/// The app's root: the editor-first shell, or, on a cold start on a new phone with nothing local yet, the first pull
/// (App.svelte `firstRun`).
struct RootScreen: View {
  @EnvironmentObject private var app: AppModel
  /// Once the shell has been shown, the first-pull screen does not come back (trashing the last note on a phone that
  /// never synced would otherwise swap the whole shell away).
  @State private var settled = false

  /// A cold start on a new phone has nothing local to show yet, and an empty
  /// list reads as "you have no notes": show the first pull instead, until it
  /// lands or fails.
  private var firstRun: Bool {
    app.sync.lastSyncedAt == nil && app.sync.status != .error && app.notes.isEmpty && !AppConfig.isUnitTestHost
  }

  var body: some View {
    Group {
      if firstRun && !settled {
        FirstRunScreen(sync: app.sync)
      } else {
        EditorShell(app: app).onAppear { settled = true }
      }
    }
    .alert("something went wrong", isPresented: Binding(get: { app.error != nil }, set: { if !$0 { app.error = nil } })) {
      Button("ok", role: .cancel) {}
    } message: { Text(app.error ?? "") }
  }
}

/// FirstRun.svelte: the first pull, with how far it has got.
struct FirstRunScreen: View {
  let sync: SyncSnapshot

  private var detail: String {
    if let progress = sync.progress, progress.total > 0 { return "\(progress.done) of \(progress.total)" }
    return sync.busy ? "fetching your notes…" : "connecting…"
  }

  var body: some View {
    VStack(spacing: 14) {
      LucideIcon(name: "notebook-pen", size: 34, strokeWidth: 1.6)
        .foregroundStyle(Theme.onAccent)
        .frame(width: 76, height: 76)
        .background(Theme.accent, in: RoundedRectangle(cornerRadius: 18))
      Text("setting up your notes…").font(Type.firstRunTitle).foregroundStyle(Theme.text)
      Text(detail).font(Type.rowSmall).foregroundStyle(Theme.muted).accessibilityIdentifier("first-run-detail")
      SyncBar(ratio: LibraryView.ratio(sync), height: 3, track: Theme.hover)
        .clipShape(RoundedRectangle(cornerRadius: 2))
        .frame(width: 240)
    }
    .padding(32)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(Theme.bg)
    .accessibilityIdentifier("first-run")
  }
}
