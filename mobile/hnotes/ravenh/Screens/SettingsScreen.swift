import SwiftUI

/// Settings in raven's settings language (shared/ui features/settings +
/// `.knowledge-settings`): "settings", then "server" / "sync" / "about"
/// sections of name + description rows with their control underneath (the
/// phone stacks what the desktop puts side by side). Server URL, the api
/// token (the server's RAVEN_API_TOKEN, Keychain-backed — the same rows as the
/// desktop's server section), "sync now" and the sync status (last push,
/// pending changes, syncing, last error).
struct SettingsScreen: View {
  @EnvironmentObject private var model: AppModel
  /// The writing-feel preferences ("pencil" section; also the eraser popover).
  @ObservedObject private var prefs = InkPreferences.shared
  @Environment(\.dismiss) private var dismiss
  @State private var draft = ""
  @State private var tokenDraft = ""
  @State private var tokenNote: String?
  @FocusState private var editing: Bool
  @FocusState private var editingToken: Bool

  var body: some View {
    VStack(spacing: 0) {
      ScreenHeader {
        BackButton(label: "handwritten", accessibilityLabel: "back to handwritten notes") { dismiss() }
      } center: {
        Text("settings").font(Type.headerTitle).foregroundStyle(Theme.text)
      } trailing: {
        // Keeps the title centred (the back control's width).
        Color.clear.frame(width: 44, height: 44)
      }
      ScrollView {
        VStack(alignment: .leading, spacing: 0) {
          heading("server").padding(.top, -28)
          setting("raven server", "handwritten notes sync with this address. the default comes from the build (\(AppConfig.defaultServerUrl)); a change applies to this device.", first: true) {
            if model.serverUrlIsOverridden {
              Text(AppConfig.testServerUrl ?? "").font(Type.settingControl).foregroundStyle(Theme.text)
                .accessibilityIdentifier("server-url")
              note("pinned by RAVEN_TEST_API_URL for this run.")
            } else {
              TextField("https://…", text: $draft)
                .font(Type.settingControl).foregroundStyle(Theme.text)
                .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                .focused($editing)
                .onSubmit(commit)
                .padding(.horizontal, 10).padding(.vertical, 8)
                .background(Theme.bg, in: RoundedRectangle(cornerRadius: 5))
                .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(editing ? Theme.accent : Theme.border))
                .accessibilityLabel("server url")
                .accessibilityIdentifier("server-url-field")
            }
          }
          if !model.serverUrlIsOverridden {
            setting(nil, "now using \(model.serverUrlSetting)") {
              HStack(spacing: 8) {
                SettingsButton(title: "use this server", disabled: draft == model.serverUrlSetting, action: commit)
                SettingsButton(title: "use default", disabled: model.serverUrlSetting == AppConfig.defaultServerUrl) {
                  draft = AppConfig.defaultServerUrl
                  commit()
                }
              }
            }
          }
          note("every notebook is saved on this device first; the server keeps a mirror for your other devices.")

          // The api token rows, as the desktop's server section has them.
          setting("api token", "the server's RAVEN_API_TOKEN, sent with every sync and file transfer. leave empty for a server without one; the same token goes on each device.") {
            SecureField("the server's RAVEN_API_TOKEN", text: $tokenDraft)
              .font(Type.settingControl).foregroundStyle(Theme.text)
              .textInputAutocapitalization(.never).autocorrectionDisabled()
              .focused($editingToken)
              .onSubmit { commitToken(tokenDraft) }
              .padding(.horizontal, 10).padding(.vertical, 8)
              .background(Theme.bg, in: RoundedRectangle(cornerRadius: 5))
              .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(editingToken ? Theme.accent : Theme.border))
              .accessibilityLabel("api token")
              .accessibilityIdentifier("api-token-field")
          }
          setting(nil, model.apiTokenSetting.isEmpty ? "no token stored on this device" : "a token is stored on this device", descriptionIdentifier: "api-token-stored") {
            HStack(spacing: 8) {
              SettingsButton(title: "clear", disabled: model.apiTokenSetting.isEmpty) { commitToken("") }
                .accessibilityIdentifier("clear-token-button")
              SettingsButton(title: "save token", disabled: tokenDraft.trimmingCharacters(in: .whitespacesAndNewlines) == model.apiTokenSetting) { commitToken(tokenDraft) }
                .accessibilityIdentifier("save-token-button")
            }
          }
          if let tokenNote { note(tokenNote) }

          heading("sync")
          setting("sync now", "push what changed here and pull what changed elsewhere.", first: true) {
            HStack(spacing: 8) {
              SettingsButton(title: model.status.syncing ? "syncing…" : "sync now", disabled: model.status.syncing) {
                Task { await model.runSync(active: true) }
              }
              .accessibilityIdentifier("sync-now-button")
              if model.status.syncing { Spinner() }
            }
          }
          value("status", statusText).accessibilityIdentifier("sync-status")
          value("pending changes", "\(model.status.pendingChanges)")
          value("last push", model.status.lastPushAt.map(RelativeDate.string) ?? "never")
          value("hydrated", model.hydrated ? "yes" : "not yet")
          if let error = model.status.lastError {
            Text(error).font(Type.settingDescription).foregroundStyle(Theme.errorText).padding(.bottom, 14)
              .fixedSize(horizontal: false, vertical: true)
              .accessibilityIdentifier("sync-error")
          }

          heading("pencil")
          setting("eraser", "whole stroke removes every stroke the tip touches; partial erases only what is under the tip.", first: true) {
            Picker("eraser", selection: $prefs.eraserMode) {
              ForEach(EraserMode.allCases) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented).frame(maxWidth: 320)
            .accessibilityIdentifier("settings-eraser-mode")
          }
          setting("eraser size", "the tip's size on screen, at any zoom.") {
            HStack(spacing: 8) {
              ForEach(EraserSize.allCases) { size in
                choice(size.rawValue, selected: prefs.eraserSize == size) { prefs.eraserSize = size }
                  .accessibilityIdentifier("settings-eraser-size-\(size.rawValue)")
              }
            }
          }
          setting("erases", "erase only the highlighter (to clear highlights over writing) or only pen ink.") {
            Picker("erases", selection: $prefs.eraserFilter) {
              ForEach(EraserFilter.allCases) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented).frame(maxWidth: 420)
            .accessibilityIdentifier("settings-eraser-filter")
          }
          toggle("return to previous tool", "after an eraser stroke or a lasso, go back to the tool you had (goodnotes' auto-deselect).", on: $prefs.autoReturn)
            .accessibilityIdentifier("settings-auto-return")
          toggle("scribble to erase", "scribble back and forth over writing to remove it, with the pen. new — off by default.", on: $prefs.scribbleToErase)
            .accessibilityIdentifier("settings-scribble")
          toggle("pencil double-tap follows system", "on: double-tap (and squeeze on apple pencil pro) does what settings → apple pencil says — now \(Self.describe(UIPencilInteraction.preferredTapAction)). off: double-tap always switches between pen and eraser.", on: $prefs.pencilFollowsSystem)
            .accessibilityIdentifier("settings-pencil-system")

          heading("about")
          value("version", Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "–", first: true)
          value("local store", "Documents/SQLite/hnotes.db")
          if !model.schemaRepairs.isEmpty {
            value("schema repaired", model.schemaRepairs.joined(separator: ", "))
          }
        }
        .padding(.top, 28).padding(.horizontal, 16).padding(.bottom, 48)
        .frame(maxWidth: 720)
        .frame(maxWidth: .infinity)
      }
      .scrollDismissesKeyboard(.immediately)
    }
    .background(Theme.bg)
    .toolbar(.hidden, for: .navigationBar)
    .navigationBarBackButtonHidden(true)
    .onAppear { draft = model.serverUrlSetting; tokenDraft = model.apiTokenSetting }
  }

  // MARK: `.knowledge-settings` pieces

  private func heading(_ title: String) -> some View {
    Text(title).font(Type.settingsH2).foregroundStyle(Theme.text).padding(.top, 28).padding(.bottom, 4)
      .accessibilityAddTraits(.isHeader)
  }

  /// `.knowledge-setting`: name + description, then the control.
  private func setting<Control: View>(_ name: String?, _ description: String, first: Bool = false, descriptionIdentifier: String? = nil, @ViewBuilder control: () -> Control) -> some View {
    VStack(alignment: .leading, spacing: 10) {
      VStack(alignment: .leading, spacing: 3) {
        if let name { Text(name).font(Type.settingName).foregroundStyle(Theme.text) }
        Text(description).font(Type.settingDescription).foregroundStyle(Theme.muted).lineSpacing(3)
          .fixedSize(horizontal: false, vertical: true)
          .accessibilityIdentifier(descriptionIdentifier ?? "")
      }
      control()
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(.vertical, 14)
    .overlay(alignment: .top) { if !first { Rectangle().fill(Theme.border).frame(height: 1) } }
  }

  /// A name / description row with a raven toggle on the right.
  private func toggle(_ name: String, _ description: String, on: Binding<Bool>) -> some View {
    Button { on.wrappedValue.toggle() } label: {
      HStack(alignment: .center, spacing: 16) {
        VStack(alignment: .leading, spacing: 3) {
          Text(name).font(Type.settingName).foregroundStyle(Theme.text)
          Text(description).font(Type.settingDescription).foregroundStyle(Theme.muted).lineSpacing(3)
            .fixedSize(horizontal: false, vertical: true)
            .multilineTextAlignment(.leading)
        }
        Spacer(minLength: 0)
        RavenToggle(on: on.wrappedValue)
      }
      .padding(.vertical, 14)
      .contentShape(Rectangle())
    }
    .buttonStyle(.raven)
    .overlay(alignment: .top) { Rectangle().fill(Theme.border).frame(height: 1) }
    .accessibilityElement(children: .combine)
    .accessibilityValue(on.wrappedValue ? "on" : "off")
    .accessibilityAddTraits(.isButton)
  }

  /// One of a few mutually exclusive small buttons (settings' grey button, accent when chosen).
  private func choice(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
    Button(action: action) {
      Text(title).font(Type.settingControl).foregroundStyle(selected ? Theme.onAccent : Theme.text)
        .padding(.horizontal, 14).padding(.vertical, 6)
        .frame(minHeight: 32)
        .background(RoundedRectangle(cornerRadius: 5).fill(selected ? Theme.accent : Theme.button))
    }
    .buttonStyle(.raven)
    .accessibilityAddTraits(selected ? .isSelected : [])
  }

  static func describe(_ action: UIPencilPreferredAction) -> String {
    switch action {
    case .switchEraser: return "switch to the eraser"
    case .switchPrevious: return "switch to the previous tool"
    case .showColorPalette: return "show the colours"
    case .showInkAttributes: return "show ink widths"
    case .ignore: return "nothing"
    default: return "show the colours"
    }
  }

  /// A read-only name / value row.
  private func value(_ name: String, _ value: String, first: Bool = false) -> some View {
    HStack(alignment: .firstTextBaseline, spacing: 24) {
      Text(name).font(Type.settingName).foregroundStyle(Theme.text)
      Spacer(minLength: 0)
      Text(value).font(Type.settingControl).foregroundStyle(Theme.muted).multilineTextAlignment(.trailing)
    }
    .padding(.vertical, 14)
    .overlay(alignment: .top) { if !first { Rectangle().fill(Theme.border).frame(height: 1) } }
    .accessibilityElement(children: .combine)
  }

  /// `.knowledge-setting-note`
  private func note(_ text: String) -> some View {
    Text(text).font(Type.settingDescription).foregroundStyle(Theme.muted).padding(.bottom, 14)
      .fixedSize(horizontal: false, vertical: true)
  }

  private var statusText: String {
    if model.status.syncing { return "syncing…" }
    if model.status.tokenRejected { return "api token rejected" }
    if model.status.lastError != nil { return "failed" }
    return model.status.pendingChanges > 0 ? "pending" : "up to date"
  }

  /// Saves the token (""/whitespace = none) and syncs at once, so an
  /// "api token rejected" pass recovers without waiting for the next foreground.
  private func commitToken(_ value: String) {
    let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
    tokenDraft = trimmed
    editingToken = false
    model.apiTokenSetting = trimmed
    tokenNote = trimmed.isEmpty ? "api token cleared — syncs are sent without one." : "api token saved — syncing now."
    Task { await model.runSync(active: true) }
  }

  private func commit() {
    let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    guard !trimmed.isEmpty else { return }
    draft = trimmed
    editing = false
    model.serverUrlSetting = trimmed
    Task { await model.runSync(active: true) }
  }
}
