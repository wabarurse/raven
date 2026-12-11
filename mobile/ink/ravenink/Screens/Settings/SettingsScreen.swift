import SwiftUI
import InkLibrary

/// Settings (from "more" in a notebook or the library's header): the server address, the API token (kept in the Keychain, never shown again after it
/// is typed), "sync now", and the sync's status.
struct SettingsScreen: View {
  @ObservedObject var app: AppModel
  @State private var url = ""
  @State private var token = ""
  @State private var tokenSaved = false
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    VStack(spacing: 0) {
      HStack {
        Text("Settings").font(Mono.title(17))
        Spacer()
        Button("Done") { commit(); dismiss() }.font(Mono.title(15)).accessibilityIdentifier("settings-done")
      }
      .padding(.horizontal, 24).frame(height: 60)
      Divider().overlay(Mono.line)
      ScrollView {
        VStack(alignment: .leading, spacing: 26) {
          section("Server") {
            field("Server address") {
              TextField("https://…", text: $url).textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL).submitLabel(.done).onSubmit(commit)
                .accessibilityIdentifier("settings-url")
            }
            if app.settings.isTestRun { note("A test run: the server is pinned to \(app.settings.testURL ?? "none (sync is off)").") }
            field("API token") {
              SecureField(tokenSaved ? "Saved in the Keychain — type to replace" : "Paste the token", text: $token).textInputAutocapitalization(.never).autocorrectionDisabled().submitLabel(.done).onSubmit(commit)
                .accessibilityIdentifier("settings-token")
            }
            note("The token goes in the Keychain of this device and is sent as a bearer token with every sync request.")
          }
          section("Sync") {
            HStack(spacing: 10) {
              SyncChip(app: app)
              Spacer()
              Button { commit(); app.syncNow() } label: {
                Text("Sync now").font(Mono.title(14)).foregroundStyle(.black).padding(.horizontal, 18).frame(height: 38).background(Color.white, in: Capsule())
              }
              .buttonStyle(FlatButtonStyle())
              .disabled(!app.settings.isSyncAvailable)
              .opacity(app.settings.isSyncAvailable ? 1 : 0.35)
              .accessibilityIdentifier("settings-sync-now")
            }
            if let report = app.sync.lastReport {
              note("Last run: \(report.pulled) received, \(report.pushed) sent\(report.removed > 0 ? ", \(report.removed) removed" : "").")
            }
            ForEach(app.notices) { notice in
              HStack(alignment: .top, spacing: 10) {
                Text(notice.message).font(Mono.body(13)).foregroundStyle(Mono.fg).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                Button { app.dismissNotice(notice.id) } label: { InkIcon(name: "x", size: 15).foregroundStyle(Mono.muted) }
              }
              .padding(12).background(Mono.p2, in: RoundedRectangle(cornerRadius: 10))
            }
          }
          section("This build") {
            note("Notebooks are kept on this device first and sent to the server in the background; nothing waits on the network.")
          }
        }
        .padding(24)
      }
    }
    .background(Mono.bg)
    .foregroundStyle(Mono.fg)
    .preferredColorScheme(.dark)
    .onAppear {
      url = app.settings.serverURL
      tokenSaved = !app.settings.token.isEmpty
    }
  }

  /// Saves what was typed (the address; a token only when something was typed).
  private func commit() {
    if url != app.settings.serverURL { app.settings.serverURL = url }
    if !token.isEmpty {
      app.settings.token = token
      token = ""
      tokenSaved = true
    }
  }

  private func section<Content: View>(_ title: String, @ViewBuilder _ content: () -> Content) -> some View {
    VStack(alignment: .leading, spacing: 12) {
      Text(title.uppercased()).font(Mono.caption(12)).tracking(1).foregroundStyle(Mono.muted)
      content()
    }
  }

  private func field<Content: View>(_ title: String, @ViewBuilder _ content: () -> Content) -> some View {
    VStack(alignment: .leading, spacing: 6) {
      Text(title).font(Mono.caption(12)).foregroundStyle(Mono.muted)
      content().font(Mono.body(15)).padding(.horizontal, 14).frame(height: 44)
        .background(Mono.p2, in: RoundedRectangle(cornerRadius: 10)).overlay(RoundedRectangle(cornerRadius: 10).stroke(Mono.line, lineWidth: 1))
    }
  }

  private func note(_ text: String) -> some View { Text(text).font(Mono.caption(12)).foregroundStyle(Mono.muted).fixedSize(horizontal: false, vertical: true) }
}
