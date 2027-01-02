import SwiftUI
import InkAsk
import InkImport
import InkLibrary

/// Settings (from "more" in a notebook or the library's header): the server address (your server on the tailnet; there is no key to enter), "sync now",
/// and the sync's status.
struct SettingsScreen: View {
  @ObservedObject var app: AppModel
  @ObservedObject private var hnoteImport: ImportModel
  @State private var url = ""
  @State private var askURL = ""
  @Environment(\.dismiss) private var dismiss

  init(app: AppModel) {
    self.app = app
    hnoteImport = app.hnoteImport
  }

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
            note("Your server on the tailnet. Turn Tailscale on to sync; there is no key to enter.")
          }
          askSection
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
          importSection
          section("Licences") {
            DisclosureGroup("Fonts used for drawn text") {
              Text(StrokeFontLicenses.all).font(.system(size: 10, design: .monospaced)).foregroundStyle(Mono.muted).textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 8).accessibilityIdentifier("settings-licences-text")
            }
            .font(Mono.body(14)).tint(Mono.muted).accessibilityIdentifier("settings-licences")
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
      askURL = app.askSettings.address
      hnoteImport.refresh()
    }
    .onDisappear {
      commit()
      app.askNeedsAddress = false
    }
  }

  // MARK: Import from ravenh

  private var importSection: some View {
    section("Import from ravenh") {
      note("Copies every notebook ravenh sent to the server into ravenink: the pen strokes, pages, templates, backgrounds, pictures, bookmarks and dates. ravenh's notebooks on the server are only read, never changed or deleted, and you can run this again: what is already here is left alone.")
      note("A notebook in ravenh's trash is not on the server's list, so it is not imported: restore it in ravenh first if you want it.")
      HStack(spacing: 10) {
        Button { commit(); hnoteImport.scan() } label: { pill("Check the server") }
          .buttonStyle(FlatButtonStyle()).disabled(hnoteImport.isRunning || !(app.settings.isSyncAvailable || app.options.fakeHnotes)).accessibilityIdentifier("import-scan")
        Button { commit(); hnoteImport.start() } label: { pill("Import notebooks", filled: true) }
          .buttonStyle(FlatButtonStyle()).disabled(hnoteImport.isRunning || !(app.settings.isSyncAvailable || app.options.fakeHnotes)).accessibilityIdentifier("import-start")
        if hnoteImport.phase == .running {
          Button { hnoteImport.cancel() } label: { pill("Stop") }.buttonStyle(FlatButtonStyle()).accessibilityIdentifier("import-cancel")
        }
        Spacer(minLength: 0)
      }
      if hnoteImport.phase == .running || hnoteImport.phase == .scanning { ProgressView(value: hnoteImport.progress).tint(.white).accessibilityIdentifier("import-progress") }
      if !hnoteImport.status.isEmpty { Text(hnoteImport.status).font(Mono.body(13)).foregroundStyle(Mono.fg).accessibilityIdentifier("import-status") }
      if let summary = hnoteImport.summary {
        ForEach(summary.items, id: \.hnoteID) { item in
          VStack(alignment: .leading, spacing: 4) {
            HStack {
              Text(item.title).font(Mono.body(14)).foregroundStyle(Mono.fg)
              Spacer()
              Text(Self.outcome(item.outcome)).font(Mono.caption(12)).foregroundStyle(Mono.muted)
              if item.outcome == .changedSinceImport {
                Button { hnoteImport.importAgain(item.hnoteID) } label: { Text("Import again as a copy").font(Mono.caption(12)).underline() }.buttonStyle(FlatButtonStyle())
              }
            }
            ForEach(Array(item.warnings.enumerated()), id: \.offset) { _, w in
              Text("\(w.page.map { "page \($0): " } ?? "")\(w.message)").font(Mono.caption(12)).foregroundStyle(Mono.muted)
            }
          }
          .accessibilityElement(children: .combine).accessibilityIdentifier("import-item-\(item.title)")
        }
        Button { UIPasteboard.general.string = hnoteImport.report } label: { Text("Copy the report").font(Mono.caption(12)).underline() }.buttonStyle(FlatButtonStyle())
      } else if !hnoteImport.earlier.isEmpty {
        note("Imported earlier: \(hnoteImport.earlier.map { $0.title }.joined(separator: ", ")).")
      }
    }
  }

  private func pill(_ title: String, filled: Bool = false) -> some View {
    Text(title).font(Mono.title(14)).foregroundStyle(filled ? Color.black : Mono.fg).padding(.horizontal, 16).frame(height: 38)
      .background(filled ? Color.white : Mono.p2, in: Capsule())
  }

  static func outcome(_ o: ImportOutcome) -> String {
    switch o {
    case .imported(let partial): return partial ? "imported, with warnings" : "imported"
    case .alreadyImported: return "already here"
    case .changedSinceImport: return "changed in ravenh since"
    case .removedSinceImport: return "removed since, not brought back"
    case .onServer: return "already on the server, arrives with the sync"
    case .failed(let why): return "failed: \(why)"
    }
  }

  /// Saves what was typed (the addresses).
  private func commit() {
    if url != app.settings.serverURL { app.settings.serverURL = url }
    if askURL != app.askSettings.address { app.askSettings.address = askURL }
    if app.askSettings.isSet { app.askNeedsAddress = false }
  }

  // MARK: Ask

  /// Where orca listens: one field, empty until typed (nothing is guessed). "Ask" in the lasso's menu opens this screen when it is empty.
  private var askSection: some View {
    section("Ask") {
      if app.askNeedsAddress && !app.askSettings.isSet {
        Text("Ask needs orca's address first. Type it below, then lasso something and ask again.")
          .font(Mono.body(13)).foregroundStyle(Mono.fg).fixedSize(horizontal: false, vertical: true)
          .padding(12).frame(maxWidth: .infinity, alignment: .leading)
          .background(Mono.p3, in: RoundedRectangle(cornerRadius: 10)).accessibilityIdentifier("settings-ask-needed")
      }
      field("orca address") {
        TextField("https://…", text: $askURL).textInputAutocapitalization(.never).autocorrectionDisabled().keyboardType(.URL).submitLabel(.done).onSubmit(commit)
          .accessibilityIdentifier("settings-ask-url")
      }
      if app.askSettings.isPinnedToLaunchAddress { note("Pinned by a launch argument to this machine's test server.") }
      note("Your orca on the tailnet (for example https://devserver.tailXXXX.ts.net:8443). Ask sends the area you lassoed, your question and the pages orca asks for to it, and nowhere else. No key to enter.")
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
