import SwiftUI

/// The library's "scanned pages" place: every scan as a thumbnail, newest
/// first, a scan button in the header (`NotebookListScreen`), and the empty
/// line. Tap a scan to see it larger; the corner trash deletes it (asked
/// first — a scan has no trash to come back from).
struct ScannedPagesView: View {
  @ObservedObject var scans: ScansModel
  /// Shows the scan large (the screen hosts the viewer over its header too).
  let open: (ScanItem) -> Void
  /// Asks the screen's action sheet to confirm deleting this scan.
  let confirmDelete: (ScanItem) -> Void
  @Environment(\.horizontalSizeClass) private var sizeClass

  private var columns: [GridItem] {
    sizeClass == .regular
      ? [GridItem(.adaptive(minimum: 170, maximum: 230), spacing: 28, alignment: .top)]
      : [GridItem(.adaptive(minimum: 140, maximum: 200), spacing: 18, alignment: .top)]
  }

  var body: some View {
    ScrollView {
      if let notice = scans.notice {
        Text(notice).font(Type.error).foregroundStyle(Theme.errorText)
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(.horizontal, 16).padding(.top, 4).padding(.bottom, 8)
          .fixedSize(horizontal: false, vertical: true)
          .accessibilityIdentifier("scan-notice")
      }
      if scans.items.isEmpty {
        Text(Self.emptyText)
          .font(Type.empty).foregroundStyle(Theme.muted)
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(.horizontal, 16).padding(.vertical, 18)
          .fixedSize(horizontal: false, vertical: true)
          .accessibilityIdentifier("scans-empty")
      }
      LazyVGrid(columns: columns, alignment: .leading, spacing: sizeClass == .regular ? 30 : 22) {
        ForEach(scans.items) { item in card(item) }
      }
      .padding(.horizontal, sizeClass == .regular ? 28 : 18).padding(.top, 8).padding(.bottom, 24)
    }
  }

  static let emptyText = "no scanned pages yet. tap scan to add some."

  private func card(_ item: ScanItem) -> some View {
    VStack(alignment: .leading, spacing: 8) {
      ZStack(alignment: .topTrailing) {
        Button { open(item) } label: {
          ScanThumbnail(scans: scans, item: item, maxPixel: 480)
        }
        .buttonStyle(.raven)
        .accessibilityLabel("scanned page, \(Self.dateLabel(item))")
        .accessibilityIdentifier("scan-thumb")
        Button { confirmDelete(item) } label: {
          LucideIcon(name: "trash-2", size: 15).foregroundStyle(Theme.icon)
            .frame(width: 32, height: 32)
            .background(Circle().fill(Theme.bg))
            .frame(width: 44, height: 44)
            .contentShape(Rectangle())
        }
        .buttonStyle(.raven)
        .offset(x: 6, y: -6)
        .accessibilityLabel("delete scanned page")
        .accessibilityIdentifier("scan-delete")
      }
      Text(Self.dateLabel(item)).font(Type.rowSmall).foregroundStyle(Theme.muted)
    }
  }

  static func dateLabel(_ item: ScanItem) -> String {
    Date(timeIntervalSince1970: item.createdAt).formatted(.dateTime.month(.abbreviated).day().hour().minute()).lowercased()
  }
}

/// A scan on its paper, decoded off the main thread through `ThumbnailProvider`.
struct ScanThumbnail: View {
  @ObservedObject var scans: ScansModel
  let item: ScanItem
  var maxPixel = 480

  var body: some View {
    BlobThumbnail(url: scans.store.thumbnailKey(for: item), template: nil, maxPixel: maxPixel)
      .aspectRatio(CGFloat(item.aspectRatio), contentMode: .fit)
      .clipShape(RoundedRectangle(cornerRadius: 4))
      .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Theme.thumbBorder, lineWidth: 1))
      .shadow(color: Theme.shadow, radius: 4, y: 2)
  }
}

/// A scan shown large over the library: close and delete in a header.
struct ScanViewer: View {
  @ObservedObject var scans: ScansModel
  let item: ScanItem
  let confirmDelete: (ScanItem) -> Void
  let close: () -> Void

  var body: some View {
    VStack(spacing: 0) {
      ScreenHeader {
        IconButton(icon: "x", label: "close scanned page", action: close)
          .accessibilityIdentifier("scan-viewer-close")
      } center: {
        Text(ScannedPagesView.dateLabel(item)).font(Type.headerTitle).foregroundStyle(Theme.text).lineLimit(1)
      } trailing: {
        IconButton(icon: "trash-2", label: "delete scanned page") { confirmDelete(item) }
          .accessibilityIdentifier("scan-viewer-delete")
      }
      GeometryReader { geo in
        ScanThumbnail(scans: scans, item: item, maxPixel: 2200)
          .padding(16)
          .frame(width: geo.size.width, height: geo.size.height)
      }
      .accessibilityIdentifier("scan-viewer-image")
    }
    .background(Theme.panel)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("scan-viewer")
  }
}
