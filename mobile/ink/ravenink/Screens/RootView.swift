import SwiftUI
import InkLibrary

/// The library, or the notebook in front (its tab); the settings sheet; the sync's conflict notices on top.
struct RootView: View {
  @ObservedObject var app: AppModel

  var body: some View {
    ZStack {
      Mono.bg.ignoresSafeArea()
      if let model = app.active {
        NotebookScreen(app: app, model: model).id(model.id)
      } else {
        LibraryScreen(app: app)
      }
    }
    .overlay(alignment: .top) { NoticeBanner(app: app) }
    .modifier(ScanNoticeModifier(scans: app.scans))
    .modifier(GoodnotesImportPresenter(goodnotes: app.goodnotes))
    .sheet(isPresented: $app.showSettings) { SettingsScreen(app: app) }
    .sheet(isPresented: $app.showScanInbox) { ScanInboxSheet(app: app, scans: app.scans) }
    .animation(Mono.quick, value: app.active?.id)
  }
}

/// A conflict the sync resolved: said once, with the dismiss.
private struct NoticeBanner: View {
  @ObservedObject var app: AppModel

  var body: some View {
    if let notice = app.notices.first {
      HStack(alignment: .top, spacing: 12) {
        Text(notice.message).font(Mono.body(13)).foregroundStyle(Mono.fg).fixedSize(horizontal: false, vertical: true)
        Spacer(minLength: 0)
        Button { app.dismissNotice(notice.id) } label: { InkIcon(name: "x", size: 16).foregroundStyle(Mono.muted).frame(width: 30, height: 30) }
          .accessibilityIdentifier("notice-dismiss")
      }
      .padding(14).frame(maxWidth: 560)
      .background(Mono.p3, in: RoundedRectangle(cornerRadius: 12)).overlay(RoundedRectangle(cornerRadius: 12).stroke(Mono.line, lineWidth: 1))
      .padding(.top, 12).padding(.horizontal, 16)
      .transition(.move(edge: .top).combined(with: .opacity))
      .accessibilityIdentifier("sync-notice")
    }
  }
}
