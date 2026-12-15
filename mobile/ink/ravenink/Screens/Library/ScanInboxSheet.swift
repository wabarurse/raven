import SwiftUI
import InkCore
import InkLibrary

/// The scan inbox: the scans not yet added to a notebook (what the scanner just returned, and anything left from an earlier scan). Pick the pages (all are
/// picked), then "Add to notebook": an existing notebook, or a new one; the pages go after that notebook's page in view and leave the inbox. A scan stays here
/// until it is added or discarded (which asks first), so nothing scanned is lost on the way.
struct ScanInboxSheet: View {
  @ObservedObject var app: AppModel
  @ObservedObject var scans: ScansModel
  @State private var picked: Set<UUID> = []
  @State private var confirmDiscard = false
  @Environment(\.dismiss) private var dismiss
  @Environment(\.horizontalSizeClass) private var sizeClass

  private var chosen: [ScanItem] { scans.pending.filter { picked.contains($0.id) } }

  var body: some View {
    VStack(spacing: 0) {
      HStack {
        Button("Close") { dismiss() }.font(Mono.title(15)).accessibilityIdentifier("scan-inbox-close")
        Spacer()
        Text("Scanned pages").font(Mono.title(17))
        Spacer()
        Button(picked.count == scans.pending.count ? "None" : "All") {
          picked = picked.count == scans.pending.count ? [] : Set(scans.pending.map { $0.id })
        }
        .font(Mono.title(15))
      }
      .padding(.horizontal, 24).frame(height: 60)
      Divider().overlay(Mono.line)
      if scans.pending.isEmpty {
        VStack(spacing: 10) {
          InkIcon(name: "scan", size: 34, strokeWidth: 1.2).foregroundStyle(Mono.dim)
          Text("No scans waiting").font(Mono.title(16))
          Text("Pages you scan wait here until you add them to a notebook.").font(Mono.body(14)).foregroundStyle(Mono.muted).multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity).padding(30)
        .accessibilityIdentifier("scan-inbox-empty")
      } else {
        ScrollView {
          LazyVGrid(columns: [GridItem(.adaptive(minimum: sizeClass == .compact ? 100 : 130, maximum: 180), spacing: 16, alignment: .top)], spacing: 18) {
            ForEach(Array(scans.pending.enumerated()), id: \.element.id) { number, item in
              ScanTile(scans: scans, item: item, picked: picked.contains(item.id)) {
                if picked.contains(item.id) { picked.remove(item.id) } else { picked.insert(item.id) }
              }
              .accessibilityIdentifier("scan-cover-\(number + 1)")
            }
          }
          .padding(20)
        }
        Divider().overlay(Mono.line)
        HStack(spacing: 14) {
          Menu {
            Button { add(.new) } label: { Label("New notebook", systemImage: "plus") }.accessibilityIdentifier("scan-add-new")
            if !app.records.isEmpty { Divider() }
            ForEach(app.records) { record in
              Button(record.title) { add(.notebook(record.id)) }.accessibilityIdentifier("scan-add-to-\(record.title)")
            }
          } label: {
            Text(chosen.isEmpty ? "Add to notebook" : "Add \(chosen.count) page\(chosen.count == 1 ? "" : "s") to…").font(Mono.title(14)).foregroundStyle(.black)
              .padding(.horizontal, 20).frame(height: 42).background(Color.white.opacity(chosen.isEmpty ? 0.4 : 1), in: Capsule())
          }
          .disabled(chosen.isEmpty)
          .accessibilityIdentifier("scan-add-to-notebook")
          Button { confirmDiscard = true } label: {
            Text("Discard").font(Mono.title(14)).foregroundStyle(Mono.fg).padding(.horizontal, 20).frame(height: 42).overlay(Capsule().stroke(Mono.line, lineWidth: 1))
          }
          .buttonStyle(FlatButtonStyle())
          .disabled(chosen.isEmpty)
          .accessibilityIdentifier("scan-discard")
          Spacer()
        }
        .padding(20)
      }
    }
    .background(Mono.bg)
    .foregroundStyle(Mono.fg)
    .preferredColorScheme(.dark)
    .onAppear { picked = Set(scans.pending.map { $0.id }) }
    .onChange(of: scans.pending.map { $0.id }) { old, new in
      // Pages that arrive while the sheet is open are picked; pages that left are not.
      picked = picked.intersection(new).union(Set(new).subtracting(old))
    }
    .confirmationDialog("Discard \(chosen.count) scan\(chosen.count == 1 ? "" : "s")?", isPresented: $confirmDiscard, titleVisibility: .visible) {
      Button("Discard", role: .destructive) { chosen.forEach { scans.delete($0) } }
      Button("Cancel", role: .cancel) {}
    } message: { Text("They have not been added to a notebook, and this cannot be undone.") }
  }

  private func add(_ target: AppModel.ScanTarget) {
    let items = chosen
    dismiss()
    app.addScans(items, to: target)
  }
}

private struct ScanTile: View {
  @ObservedObject var scans: ScansModel
  let item: ScanItem
  let picked: Bool
  let toggle: () -> Void
  @State private var image: UIImage?

  var body: some View {
    Button(action: toggle) {
      Rectangle().fill(Color.white)
        .overlay { if let image { Image(uiImage: image).resizable().scaledToFill() } }
        .aspectRatio(item.aspect, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 4))
        .overlay(alignment: .bottomTrailing) {
          ZStack {
            Circle().fill(picked ? Color.white : Color.black.opacity(0.55)).frame(width: 24, height: 24)
            Circle().stroke(Color.white, lineWidth: 1.5).frame(width: 24, height: 24)
            if picked { InkIcon(name: "check", size: 12, strokeWidth: 2.4).foregroundStyle(.black) }
          }
          .padding(8)
        }
    }
    .buttonStyle(FlatButtonStyle())
    .accessibilityValue(picked ? "selected" : "")
    .task(id: item.id) { image = await scans.image(for: item, side: 420) }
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
