import SwiftUI

/// Settings (direction D): the server address and the api token (the server's RAVEN_API_TOKEN, kept in the Keychain),
/// the sync state, the notes' sort order and the trash. A bottom sheet on a phone, a panel from the right on an iPad
/// (`EditorShell` places it). Saving hands the token to the next request at once, so a sync that failed with "api
/// token rejected" recovers straight away.
struct SettingsSheet: View {
  @EnvironmentObject private var app: AppModel
  @EnvironmentObject private var shell: ShellModel
  @ObservedObject var list: NotesListModel
  let onClose: () -> Void

  @State private var server = ""
  @State private var token = ""
  @State private var note: String?
  @FocusState private var focus: Field?
  private enum Field { case server, token }

  var body: some View {
    VStack(spacing: 0) {
      HStack {
        Text("Settings").font(.system(size: 17, weight: .semibold)).foregroundStyle(Theme.strong).accessibilityAddTraits(.isHeader)
        Spacer()
        Button(action: onClose) {
          Text("Done").font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.strong).padding(.horizontal, 8).frame(minHeight: 44)
        }
        .buttonStyle(FlatPressStyle())
        .accessibilityLabel("done")
        .accessibilityIdentifier("done-button")
      }
      .padding(.horizontal, 24).frame(height: 60)
      .overlay(alignment: .bottom) { Rectangle().fill(Theme.border).frame(height: 1) }
      ScrollView {
        VStack(alignment: .leading, spacing: 26) {
          serverSection
          syncSection
          notesSection
          section("This build") {
            Text("Notes are kept on this device first and sent to the server in the background; nothing waits on the network.")
              .font(Type.rowSmall).foregroundStyle(Theme.muted)
          }
        }
        .padding(.horizontal, 24).padding(.vertical, 20)
      }
      .scrollDismissesKeyboard(.interactively)
    }
    .background(Theme.bg)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("sheet")
    .onAppear {
      server = app.serverUrlSetting
      token = app.apiTokenSetting
    }
  }

  // MARK: Server

  private var serverSection: some View {
    section("Server") {
      VStack(alignment: .leading, spacing: 6) {
        label("Server address")
        if app.serverUrlIsOverridden {
          Text(app.serverUrl).font(Type.settingsValue).foregroundStyle(Theme.muted)
            .accessibilityIdentifier("server-url")
          small("A test run: the server is pinned by RAVEN_TEST_API_URL.")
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
          pillButton("Use this server", solid: true, disabled: AppConfig.normalizedServerUrl(server) == nil || AppConfig.normalizedServerUrl(server) == app.serverUrlSetting, id: "save-server-button", action: saveServer)
        }
      }
      VStack(alignment: .leading, spacing: 6) {
        label("API token")
        field {
          SecureField("Paste the token", text: $token)
            .textInputAutocapitalization(.never).autocorrectionDisabled()
            .submitLabel(.done)
            .focused($focus, equals: .token)
            .onSubmit { saveToken(token) }
            .accessibilityLabel("api token")
            .accessibilityIdentifier("api-token-field")
        }
        small((app.apiTokenSetting.isEmpty ? "No token stored on this device" : "A token is stored on this device") + ". The token goes in the Keychain of this device and is sent as a bearer token with every sync request; leave it empty for a server without one.")
          .accessibilityIdentifier("api-token-stored")
        HStack(spacing: 10) {
          pillButton("Save token", solid: true, id: "save-token-button") { saveToken(token) }
          pillButton("Clear token", disabled: app.apiTokenSetting.isEmpty, id: "clear-token-button") { saveToken(nil) }
        }
        if let note {
          small(note).accessibilityIdentifier("settings-note")
        }
      }
    }
  }

  // MARK: Sync, notes

  private var syncSection: some View {
    section("Sync") {
      HStack {
        SyncPill(sync: app.sync, identifier: "settings-sync-pill") { Task { await app.syncNow() } }
        Spacer()
        pillButton("Sync now", solid: true, disabled: app.sync.busy, id: "sync-now-button") { Task { await app.syncNow() } }
      }
    }
  }

  private var notesSection: some View {
    section("Notes") {
      VStack(spacing: 0) {
        Menu {
          ForEach(NoteSort.allCases, id: \.self) { option in
            Button { list.sort = option } label: { Label(option.label, systemImage: option == list.sort ? "checkmark" : "") }
          }
        } label: {
          row(icon: "arrow-up-down", title: "Sort notes", value: list.sort.label.components(separatedBy: " (").first ?? "")
        }
        .accessibilityIdentifier("settings-sort")
        Rectangle().fill(Theme.border).frame(height: 1)
        Button {
          onClose()
          shell.openTrash()
        } label: {
          row(icon: "trash-2", title: "Trash", value: "\(app.trashed.count) \(app.trashed.count == 1 ? "note" : "notes")", chevron: true)
        }
        .buttonStyle(FlatPressStyle())
        .accessibilityIdentifier("settings-trash")
      }
      .background(Theme.field, in: RoundedRectangle(cornerRadius: 12))
    }
  }

  private func row(icon: String, title: String, value: String, chevron: Bool = false) -> some View {
    HStack(spacing: 12) {
      LucideIcon(name: icon, size: 20, strokeWidth: 1.7).foregroundStyle(Theme.icon)
      Text(title).font(.system(size: 15)).foregroundStyle(Theme.strong)
      Spacer()
      Text(value).font(.system(size: 14)).foregroundStyle(Theme.muted).lineLimit(1)
      if chevron { LucideIcon(name: "chevron-right", size: 14, strokeWidth: 2).foregroundStyle(Theme.dim) }
    }
    .padding(.horizontal, 16).frame(minHeight: 50)
    .contentShape(Rectangle())
  }

  private var serverHint: String {
    let fallback = AppConfig.defaultServerUrl
    return app.serverUrlSetting == fallback
      ? "Notes sync with this address (this build's default)."
      : "Notes sync with this address. This build's default is \(fallback)."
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

  // MARK: Pieces (`.set` in the prototype)

  private func section<Content: View>(_ title: String, @ViewBuilder _ content: () -> Content) -> some View {
    VStack(alignment: .leading, spacing: 12) {
      Text(title.uppercased()).font(.system(size: 12)).tracking(1).foregroundStyle(Theme.muted).accessibilityAddTraits(.isHeader)
      content()
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  private func label(_ text: String) -> some View {
    Text(text).font(Type.settingsLabel).foregroundStyle(Theme.muted)
  }

  private func small(_ text: String) -> some View {
    Text(text).font(Type.rowSmall).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
  }

  /// `.set .in`: 44pt, rounded, on the field fill.
  private func field<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
    content()
      .font(.system(size: 15)).foregroundStyle(Theme.strong).tint(Theme.strong)
      .padding(.horizontal, 14).frame(height: 44)
      .background(Theme.field, in: RoundedRectangle(cornerRadius: 10))
      .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.border))
  }

  /// `.btn`: a 38pt capsule, white or dark.
  private func pillButton(_ title: String, solid: Bool = false, disabled: Bool = false, id: String, action: @escaping () -> Void) -> some View {
    Button(action: action) {
      Text(title).font(.system(size: 14, weight: .semibold))
        .foregroundStyle(solid ? Theme.onAccent : Theme.strong)
        .padding(.horizontal, 18).frame(height: 38)
        .background(Capsule().fill(solid ? Theme.strong : Theme.field))
        .frame(minHeight: 44)
        .contentShape(Rectangle())
    }
    .buttonStyle(FlatPressStyle())
    .ravenDisabled(disabled, opacity: 0.4)
    .accessibilityLabel(title.lowercased())
    .accessibilityIdentifier(id)
  }
}
