import SwiftUI
import InkCore
import InkLibrary

/// The library's "scanned pages" section: every scan kept, newest session first, as covers (the scan itself, no border); a tap opens it in a sheet (add to
/// a notebook, delete). Scans are kept on this device only; a scan that became a page of a notebook syncs with the notebook.
struct ScannedPagesSection: View {
  @ObservedObject var app: AppModel
  @ObservedObject var scans: ScansModel
  let compact: Bool
  @State private var opened: ScanItem?
  @State private var deleting: ScanItem?

  var body: some View {
    VStack(alignment: .leading, spacing: 14) {
      if scans.isSupported {
        Button { app.scanIntoPool() } label: {
          Label("Scan", systemImage: "doc.viewfinder").font(Mono.title(14)).foregroundStyle(.black).padding(.horizontal, 18).frame(height: 38).background(Color.white, in: Capsule())
        }
        .buttonStyle(FlatButtonStyle())
        .padding(.horizontal, compact ? 16 : 34).padding(.top, 6)
        .accessibilityIdentifier("library-scan-button")
      }
      pool
    }
  }

  @ViewBuilder
  private var pool: some View {
    Group {
      if scans.items.isEmpty {
        VStack(spacing: 10) {
          InkIcon(name: "scan", size: 34, strokeWidth: 1.2).foregroundStyle(Mono.dim)
          Text("No scanned pages yet").font(Mono.title(16)).foregroundStyle(Mono.fg)
          Text(scans.isSupported ? "Tap Scan to photograph pages." : "Scanning needs a device with a camera.").font(Mono.body(14)).foregroundStyle(Mono.muted)
        }
        .frame(maxWidth: .infinity).padding(.top, 120)
        .accessibilityIdentifier("scans-empty")
      } else {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: compact ? 110 : 140, maximum: 190), spacing: compact ? 14 : 22, alignment: .top)], alignment: .leading, spacing: compact ? 18 : 26) {
          ForEach(scans.items) { item in
            Button { opened = item } label: { ScanCover(scans: scans, item: item) }
              .buttonStyle(FlatButtonStyle())
              .contextMenu {
                Button(role: .destructive) { deleting = item } label: { Label("Delete", systemImage: "trash") }
              }
              .accessibilityIdentifier("scan-\(item.page + 1)-\(Int(item.createdAt.timeIntervalSince1970))")
              .accessibilityLabel("scanned page \(item.page + 1)")
          }
        }
        .padding(.horizontal, compact ? 16 : 34).padding(.top, 10).padding(.bottom, 40)
      }
    }
    .sheet(item: $opened) { item in ScanDetailSheet(app: app, scans: scans, item: item) }
    .confirmationDialog("Delete this scan?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible) {
      Button("Delete scan", role: .destructive) { if let deleting { scans.delete(deleting) } }
      Button("Cancel", role: .cancel) {}
    } message: { Text("Pages already made from it keep their own copy.") }
  }
}

/// One scan as a cover: the picture in its own proportion on a white sheet.
private struct ScanCover: View {
  @ObservedObject var scans: ScansModel
  let item: ScanItem
  @State private var image: UIImage?

  var body: some View {
    Rectangle().fill(Color.white)
      .overlay { if let image { Image(uiImage: image).resizable().scaledToFill() } }
      .aspectRatio(item.aspect, contentMode: .fit)
      .clipShape(RoundedRectangle(cornerRadius: 4))
      .task(id: item.id) { image = await scans.image(for: item, side: 420) }
  }
}

/// A scan opened: the picture large, "Add to notebook" (an open notebook, or a new one) and "Delete" (asks first).
struct ScanDetailSheet: View {
  @ObservedObject var app: AppModel
  @ObservedObject var scans: ScansModel
  let item: ScanItem
  @State private var image: UIImage?
  @State private var confirmDelete = false
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    VStack(spacing: 0) {
      HStack {
        Text("Scanned page").font(Mono.title(17))
        Spacer()
        Button("Done") { dismiss() }.font(Mono.title(15)).accessibilityIdentifier("scan-done")
      }
      .padding(.horizontal, 24).frame(height: 60)
      Divider().overlay(Mono.line)
      ZStack {
        Mono.p1
        if let image { Image(uiImage: image).resizable().scaledToFit().padding(20) } else { ProgressView() }
      }
      Divider().overlay(Mono.line)
      HStack(spacing: 14) {
        Menu {
          ForEach(app.tabItems) { tab in
            Button(tab.title) { add(.notebook(tab.id)) }
          }
          Button { add(.new) } label: { Label("New notebook", systemImage: "plus") }
        } label: {
          Text("Add to notebook").font(Mono.title(14)).foregroundStyle(.black).padding(.horizontal, 20).frame(height: 42).background(Color.white, in: Capsule())
        }
        .accessibilityIdentifier("scan-add-to-notebook")
        Button { confirmDelete = true } label: {
          Text("Delete").font(Mono.title(14)).foregroundStyle(Mono.fg).padding(.horizontal, 20).frame(height: 42).overlay(Capsule().stroke(Mono.line, lineWidth: 1))
        }
        .buttonStyle(FlatButtonStyle())
        .accessibilityIdentifier("scan-delete")
        Spacer()
      }
      .padding(20)
    }
    .background(Mono.bg)
    .foregroundStyle(Mono.fg)
    .preferredColorScheme(.dark)
    .task { image = await scans.image(for: item, side: 1600) }
    .confirmationDialog("Delete this scan?", isPresented: $confirmDelete, titleVisibility: .visible) {
      Button("Delete scan", role: .destructive) { scans.delete(item); dismiss() }
      Button("Cancel", role: .cancel) {}
    } message: { Text("Pages already made from it keep their own copy.") }
  }

  private func add(_ target: AppModel.ScanTarget) {
    dismiss()
    app.addScans([item], to: target)
  }
}

/// The scanner's notice (no camera, access refused, a failure) as an alert wherever the person is.
struct ScanNoticeModifier: ViewModifier {
  @ObservedObject var scans: ScansModel

  func body(content: Content) -> some View {
    content.alert("Scanning", isPresented: Binding(get: { scans.notice != nil }, set: { if !$0 { scans.notice = nil } })) {
      Button("OK", role: .cancel) {}
    } message: { Text(scans.notice ?? "") }
  }
}
