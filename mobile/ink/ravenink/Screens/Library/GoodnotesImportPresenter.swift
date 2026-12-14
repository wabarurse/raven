import SwiftUI
import GoodnotesImport

/// The Goodnotes import's progress ("3 of 12: name", with Cancel) and its one result for the whole batch (a row per file), over whatever is in front: an import handed over
/// by Files or AirDrop arrives while a notebook may be open, so this sits on the root view, not on the library.
struct GoodnotesImportPresenter: ViewModifier {
  @ObservedObject var goodnotes: GoodnotesImportModel

  func body(content: Content) -> some View {
    content.overlay {
      switch goodnotes.status {
      case .working(let progress)?: card { progressCard(progress) }
      case .done(let items)?: card { resultCard(items) }
      case nil: EmptyView()
      }
    }
  }

  private func card<V: View>(@ViewBuilder _ inner: () -> V) -> some View {
    inner()
      .padding(24).frame(maxWidth: 460)
      .background(Mono.p2, in: RoundedRectangle(cornerRadius: 18)).overlay(RoundedRectangle(cornerRadius: 18).stroke(Mono.line, lineWidth: 1))
      .padding(24)
      .frame(maxWidth: .infinity, maxHeight: .infinity).background(Color.black.opacity(0.45))
  }

  private func progressCard(_ p: BatchProgress) -> some View {
    VStack(spacing: 14) {
      ProgressView(value: Double(max(p.current - 1, 0)), total: Double(max(p.total, 1))).tint(Mono.fg)
      Text("Importing from Goodnotes").font(Mono.title(15)).foregroundStyle(Mono.fg)
      Text(p.current == 0 ? p.name : p.text).font(Mono.body(14)).foregroundStyle(Mono.muted).multilineTextAlignment(.center).lineLimit(2)
        .accessibilityIdentifier("goodnotes-progress-text")
      Button { goodnotes.cancel() } label: {
        Text(p.cancelling ? "Stopping after this file…" : "Cancel").font(Mono.body(14)).foregroundStyle(p.cancelling ? Mono.muted : Mono.fg)
          .padding(.horizontal, 22).frame(height: 40).background(Mono.p3, in: Capsule())
      }
      .buttonStyle(FlatButtonStyle()).disabled(p.cancelling).accessibilityIdentifier("goodnotes-import-cancel")
    }
    .accessibilityElement(children: .contain).accessibilityIdentifier("goodnotes-importing")
  }

  private func resultCard(_ items: [BatchItem]) -> some View {
    VStack(alignment: .leading, spacing: 14) {
      Text(items.title).font(Mono.title(16)).foregroundStyle(Mono.fg).accessibilityIdentifier("goodnotes-result-title")
      ScrollView {
        VStack(alignment: .leading, spacing: 12) {
          ForEach(Array(items.enumerated()), id: \.offset) { _, item in row(item) }
        }
      }
      .frame(maxHeight: 420)
      HStack {
        Spacer()
        Button { goodnotes.dismiss() } label: {
          Text(items.count == 1 && items[0].notebook != nil ? "Later" : "Done").font(Mono.body(14)).foregroundStyle(Mono.fg).padding(.horizontal, 22).frame(height: 40).background(Mono.p3, in: Capsule())
        }
        .buttonStyle(FlatButtonStyle()).accessibilityIdentifier("goodnotes-result-done")
        if items.count == 1, let id = items[0].notebook {
          Button { goodnotes.open(id) } label: {
            Text("Open").font(Mono.body(14)).foregroundStyle(.black).padding(.horizontal, 22).frame(height: 40).background(Color.white, in: Capsule())
          }
          .buttonStyle(FlatButtonStyle()).accessibilityIdentifier("goodnotes-result-open")
        }
      }
    }
    .accessibilityElement(children: .contain).accessibilityIdentifier("goodnotes-result")
  }

  @ViewBuilder
  private func row(_ item: BatchItem) -> some View {
    let content = VStack(alignment: .leading, spacing: 3) {
      HStack(spacing: 8) {
        Text(item.name).font(Mono.title(14)).foregroundStyle(item.notebook == nil ? Mono.muted : Mono.fg).lineLimit(1)
        if item.notebook != nil { Spacer(); Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold)).foregroundStyle(Mono.dim) }
      }
      Text(item.line).font(Mono.body(13)).foregroundStyle(Mono.muted).fixedSize(horizontal: false, vertical: true)
      ForEach(item.details.prefix(3), id: \.self) { Text($0).font(Mono.caption(12)).foregroundStyle(Mono.dim).fixedSize(horizontal: false, vertical: true) }
      if let summary = item.summary, !summary.leftOut.isEmpty {
        ForEach(summary.leftOut.prefix(3), id: \.self) { Text("• " + $0).font(Mono.caption(12)).foregroundStyle(Mono.dim).fixedSize(horizontal: false, vertical: true) }
        if summary.leftOut.count > 3 { Text("• and \(summary.leftOut.count - 3) more").font(Mono.caption(12)).foregroundStyle(Mono.dim) }
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
    if let id = item.notebook {
      Button { goodnotes.open(id) } label: { content }.buttonStyle(FlatButtonStyle()).accessibilityIdentifier("goodnotes-result-row-\(item.name)")
    } else {
      content.accessibilityElement(children: .combine).accessibilityIdentifier("goodnotes-result-row-\(item.name)")
    }
  }
}
