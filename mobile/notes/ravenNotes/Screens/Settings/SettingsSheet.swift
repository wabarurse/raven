import SwiftUI

/// The phone's settings (SettingsSheet.svelte): one bottom sheet, not a
/// screen. The server address and the api token (the server's
/// RAVEN_API_TOKEN, kept in the Keychain). Saving hands the token to the next
/// request at once, so a sync that failed with "api token rejected" recovers
/// straight away.
struct SettingsSheet: View {
  @EnvironmentObject private var app: AppModel
  let onClose: () -> Void

  @State private var server = ""
  @State private var token = ""
  @State private var note: String?
  @FocusState private var focus: Field?
  private enum Field { case server, token }

  var body: some View {
    BottomSheet(title: "settings", onClose: onClose) {
      row(first: true) {
        label("server")
        if app.serverUrlIsOverridden {
          Text(app.serverUrl).font(Type.settingsValue).foregroundStyle(Theme.muted)
            .accessibilityIdentifier("server-url")
          small("pinned by RAVEN_TEST_API_URL for this run.")
        } else {
          field {
            TextField("https://…", text: $server)
              .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
              .submitLabel(.done)
              .focused($focus, equals: .server)
              .onSubmit(saveServer)
              .accessibilityLabel("server")
              .accessibilityIdentifier("server-url-field")
          }
          small(serverHint)
        }
      }
      if !app.serverUrlIsOverridden {
        SheetRow("use this server", primary: true, disabled: AppConfig.normalizedServerUrl(server) == nil || AppConfig.normalizedServerUrl(server) == app.serverUrlSetting, action: saveServer)
          .accessibilityIdentifier("save-server-button")
      }
      row {
        label("api token")
        field {
          SecureField("the server's RAVEN_API_TOKEN", text: $token)
            .textInputAutocapitalization(.never).autocorrectionDisabled()
            .submitLabel(.done)
            .focused($focus, equals: .token)
            .onSubmit { saveToken(token) }
            .accessibilityLabel("api token")
            .accessibilityIdentifier("api-token-field")
        }
        small((app.apiTokenSetting.isEmpty ? "no token stored on this phone" : "a token is stored on this phone") + " · sent with every sync and file transfer; leave empty for a server without one.")
          .accessibilityIdentifier("api-token-stored")
      }
      SheetRow("save token", primary: true) { saveToken(token) }
        .accessibilityIdentifier("save-token-button")
      SheetRow("clear token", disabled: app.apiTokenSetting.isEmpty) { saveToken(nil) }
        .accessibilityIdentifier("clear-token-button")
      if let note {
        row { Text(note).font(Type.rowSmall).foregroundStyle(Theme.muted).accessibilityIdentifier("settings-note") }
      }
    }
    .onAppear {
      server = app.serverUrlSetting
      token = app.apiTokenSetting
    }
  }

  private var serverHint: String {
    let fallback = AppConfig.defaultServerUrl
    return app.serverUrlSetting == fallback
      ? "notes sync with this address (this build's default)."
      : "notes sync with this address. this build's default is \(fallback)."
  }

  private func saveServer() {
    UIImpactFeedbackGenerator(style: .light).impactOccurred()
    focus = nil
    if app.setServerUrl(server) {
      server = app.serverUrlSetting
      note = "server saved. syncing now."
    } else {
      note = "that is not a server address (https://…)."
    }
  }

  private func saveToken(_ value: String?) {
    UIImpactFeedbackGenerator(style: .light).impactOccurred()
    focus = nil
    app.setApiToken(value)
    token = app.apiTokenSetting
    note = app.apiTokenSetting.isEmpty ? "api token cleared. syncs are sent without one." : "api token saved. syncing now."
  }

  // MARK: Pieces (`.mobile-settings-row`)

  private func row<Content: View>(first: Bool = false, @ViewBuilder _ content: () -> Content) -> some View {
    VStack(alignment: .leading, spacing: 6) { content() }
      .frame(maxWidth: .infinity, alignment: .leading)
      .padding(.horizontal, 20).padding(.vertical, 13)
      .overlay(alignment: .top) { if !first { Rectangle().fill(Theme.border).frame(height: 1) } }
  }

  private func label(_ text: String) -> some View {
    Text(text).font(Type.settingsLabel).foregroundStyle(Theme.muted)
  }

  private func small(_ text: String) -> some View {
    Text(text).font(Type.rowSmall).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true).padding(.top, 2)
  }

  /// `.mobile-settings-input`.
  private func field<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
    content()
      .font(Type.search).foregroundStyle(Theme.text)
      .padding(.horizontal, 12).padding(.vertical, 10)
      .background(Theme.bg, in: RoundedRectangle(cornerRadius: 8))
      .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Theme.border))
  }
}
