import SwiftUI

/// Server URL, "sync now" and the sync status (last push, pending changes,
/// syncing, last error). Lowercase like the rest of the app.
struct SettingsScreen: View {
  @EnvironmentObject private var model: AppModel
  @Environment(\.dismiss) private var dismiss
  @State private var draft = ""
  @State private var tokenDraft = ""

  var body: some View {
    Form {
      Section {
        if model.serverUrlIsOverridden {
          LabeledContent("server", value: AppConfig.testServerUrl ?? "")
          Text("pinned by RAVEN_TEST_API_URL for this run.").font(.footnote).foregroundStyle(.secondary)
        } else {
          TextField("https://…", text: $draft)
            .keyboardType(.URL)
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .accessibilityLabel("server url")
            .accessibilityIdentifier("server-url-field")
            .onSubmit(commit)
          if draft != model.serverUrlSetting {
            Button("use this server", action: commit)
          }
          if model.serverUrlSetting != AppConfig.defaultServerUrl {
            Button("reset to default") { draft = AppConfig.defaultServerUrl; commit() }
          }
        }
      } header: { Text("server") } footer: {
        Text("every notebook is saved on this device first; the server keeps a mirror for your other devices.")
      }

      Section {
        SecureField("the server's RAVEN_API_TOKEN", text: $tokenDraft)
          .textInputAutocapitalization(.never)
          .autocorrectionDisabled()
          .accessibilityLabel("api token")
          .accessibilityIdentifier("api-token-field")
          .onSubmit(commitToken)
        if tokenDraft.trimmingCharacters(in: .whitespacesAndNewlines) != model.apiTokenSetting {
          Button("save token", action: commitToken).accessibilityIdentifier("save-token-button")
        }
        if !model.apiTokenSetting.isEmpty {
          Button("clear token", role: .destructive) { tokenDraft = ""; commitToken() }.accessibilityIdentifier("clear-token-button")
        }
        LabeledContent("stored", value: model.apiTokenSetting.isEmpty ? "no token on this device" : "a token is on this device")
          .accessibilityIdentifier("api-token-stored")
      } header: { Text("api token") } footer: {
        Text("sent with every sync and file transfer, kept in the keychain. leave empty for a server without one; the same token goes on each device.")
      }

      Section("sync") {
        Button {
          Task { await model.runSync(active: true) }
        } label: {
          HStack {
            Text("sync now")
            Spacer()
            if model.status.syncing { ProgressView().controlSize(.small) }
          }
        }
        .disabled(model.status.syncing)
        .accessibilityIdentifier("sync-now-button")
        LabeledContent("status", value: statusText).accessibilityIdentifier("sync-status")
        LabeledContent("pending changes", value: "\(model.status.pendingChanges)")
        LabeledContent("last push", value: model.status.lastPushAt.map(RelativeDate.string) ?? "never")
        LabeledContent("hydrated", value: model.hydrated ? "yes" : "not yet")
        if let error = model.status.lastError {
          Text(error).font(.footnote).foregroundStyle(.red).accessibilityIdentifier("sync-error")
        }
      }

      Section("about") {
        LabeledContent("version", value: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "–")
        LabeledContent("local store", value: "Documents/SQLite/hnotes.db")
        if !model.schemaRepairs.isEmpty {
          LabeledContent("schema repaired", value: model.schemaRepairs.joined(separator: ", "))
        }
      }
    }
    .navigationTitle("settings")
    .navigationBarTitleDisplayMode(.inline)
    .toolbar { ToolbarItem(placement: .confirmationAction) { Button("done") { dismiss() } } }
    .onAppear { draft = model.serverUrlSetting; tokenDraft = model.apiTokenSetting }
  }

  private var statusText: String {
    if model.status.syncing { return "syncing…" }
    if model.status.tokenRejected { return "api token rejected" }
    if model.status.lastError != nil { return "failed" }
    return model.status.pendingChanges > 0 ? "pending" : "up to date"
  }

  private func commitToken() {
    let trimmed = tokenDraft.trimmingCharacters(in: .whitespacesAndNewlines)
    tokenDraft = trimmed
    model.apiTokenSetting = trimmed
    Task { await model.runSync(active: true) }
  }

  private func commit() {
    let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    guard !trimmed.isEmpty else { return }
    draft = trimmed
    model.serverUrlSetting = trimmed
    Task { await model.runSync(active: true) }
  }
}
