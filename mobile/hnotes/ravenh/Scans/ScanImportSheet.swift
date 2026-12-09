import SwiftUI

/// The notebook's "+ scan" sheet (raven's bottom sheet): the pool as a grid
/// with multi-select, a "scan new" row that opens the scanner and selects what
/// was just scanned, and the import row. The selection is kept in the order
/// the pages were chosen (the number on each check), which is the order they
/// land in the notebook.
struct ScanImportSheet: View {
  @ObservedObject var scans: ScansModel
  /// An infinite notebook places the scans on its canvas instead of adding pages.
  let infinite: Bool
  let onClose: () -> Void
  /// Imports the scans (ids, in order) and closes the sheet.
  let onImport: ([String]) -> Void
  @State private var selection: [String] = []

  private let columns = [GridItem(.adaptive(minimum: 96, maximum: 140), spacing: 12, alignment: .top)]

  var body: some View {
    BottomSheet(title: "scanned pages", doneTitle: "cancel", onClose: onClose) {
      SheetRow(
        scans.busy ? "scanning…" : "scan new",
        detail: scans.isSupported ? "open the scanner; what you scan is selected" : "not available on this device: it has no camera.",
        disabled: scans.busy, first: true
      ) {
        Task {
          let added = await scans.scanNew()
          selection.append(contentsOf: added.map(\.id).filter { !selection.contains($0) })
        }
      } trailing: { LucideIcon(name: "scan-line", size: 18).foregroundStyle(Theme.accent) }
        .accessibilityIdentifier("scan-new-button")
      if let notice = scans.notice {
        Text(notice).font(Type.error).foregroundStyle(Theme.errorText)
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(.horizontal, 20).padding(.vertical, 8)
          .fixedSize(horizontal: false, vertical: true)
          .accessibilityIdentifier("scan-notice")
      }
      if scans.items.isEmpty {
        Text("no scanned pages yet.").font(Type.empty).foregroundStyle(Theme.muted)
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(.horizontal, 20).padding(.vertical, 14)
          .accessibilityIdentifier("scans-empty")
      } else {
        ScrollView {
          LazyVGrid(columns: columns, alignment: .leading, spacing: 14) {
            ForEach(scans.items) { item in pick(item) }
          }
          .padding(.horizontal, 20).padding(.vertical, 10)
        }
        .frame(height: 320)
      }
      SheetRow(importTitle, primary: true, disabled: selection.isEmpty) { onImport(selection) }
        .accessibilityIdentifier("import-scans-button")
    }
    // A scan deleted elsewhere drops out of the selection.
    .onChange(of: scans.items) { _, items in
      let live = Set(items.map(\.id))
      selection.removeAll { !live.contains($0) }
    }
  }

  private var importTitle: String {
    let n = selection.count
    if n == 0 { return infinite ? "place on canvas" : "add as pages" }
    let noun = infinite ? "scan" : "page"
    return infinite ? "place \(n) \(noun)\(n == 1 ? "" : "s") on canvas" : "add \(n) \(noun)\(n == 1 ? "" : "s")"
  }

  private func pick(_ item: ScanItem) -> some View {
    let order = selection.firstIndex(of: item.id)
    return Button {
      if let order { selection.remove(at: order) } else { selection.append(item.id) }
    } label: {
      ScanThumbnail(scans: scans, item: item, maxPixel: 320)
        .overlay(alignment: .topTrailing) {
          ZStack {
            Circle().fill(order == nil ? Theme.bg : Theme.accent)
            Circle().strokeBorder(Theme.thumbBorder, lineWidth: 1)
            if let order {
              Text("\(order + 1)").font(Type.check).foregroundStyle(Theme.onAccent)
            }
          }
          .frame(width: 24, height: 24)
          .padding(6)
          .accessibilityHidden(true)
        }
    }
    .buttonStyle(.raven)
    .accessibilityLabel("scanned page, \(ScannedPagesView.dateLabel(item))")
    .accessibilityValue(order.map { "selected, \($0 + 1)" } ?? "not selected")
    .accessibilityAddTraits(order == nil ? [] : .isSelected)
    .accessibilityIdentifier("scan-pick")
  }
}
