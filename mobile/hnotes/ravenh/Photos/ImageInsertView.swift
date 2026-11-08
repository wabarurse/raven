import SwiftUI

/// The image tool's popover: the three most recent photos (prefetched — no
/// spinner in the normal case), tap one to place it on the page; "all photos"
/// opens the system gallery (PHPicker). Limited access adds "choose photos";
/// denied leaves only the gallery, with a line saying why.
struct ImageInsertView: View {
  @ObservedObject var photos: RecentPhotosProvider
  let insert: (RecentPhoto) -> Void
  let openGallery: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text("recent photos").font(Type.pill).foregroundStyle(Theme.text)
      if photos.access.canRead || photos.access == .notDetermined {
        HStack(spacing: 8) {
          ForEach(photos.recents) { photo in
            Button { insert(photo) } label: {
              Image(uiImage: photo.thumbnail).resizable().scaledToFill()
                .frame(width: side, height: side)
                .clipShape(RoundedRectangle(cornerRadius: Theme.radiusTool))
                .overlay(RoundedRectangle(cornerRadius: Theme.radiusTool).strokeBorder(Theme.thumbBorder, lineWidth: 1))
            }
            .buttonStyle(.raven)
            .accessibilityIdentifier("recent-photo")
            .accessibilityLabel("insert recent photo")
          }
          // Placeholders hold the strip's size while the first load runs.
          ForEach(photos.recents.count..<RecentPhotosProvider.count, id: \.self) { _ in
            RoundedRectangle(cornerRadius: Theme.radiusTool).fill(Theme.hover)
              .frame(width: side, height: side)
              .overlay { if photos.loading { ProgressView().tint(Theme.muted) } }
              .accessibilityHidden(true)
          }
        }
        if photos.access.canRead && !photos.loading && photos.recents.isEmpty {
          Text(photos.access == .limited ? "no photos selected for ravenh." : "no photos in your library yet.")
            .font(Type.action).foregroundStyle(Theme.muted)
        }
      } else {
        Text("photos access is off — pick from the gallery, or allow access in settings.")
          .font(Type.action).foregroundStyle(Theme.muted).fixedSize(horizontal: false, vertical: true)
          .accessibilityIdentifier("photos-denied")
      }
      HStack(spacing: 16) {
        Button(action: openGallery) {
          Label("all photos", systemImage: "photo.on.rectangle")
            .font(Type.action).foregroundStyle(Theme.accent).frame(minHeight: 36)
        }
        .buttonStyle(.raven)
        .accessibilityIdentifier("photo-gallery-button")
        if photos.access == .limited {
          Button("choose photos") { photos.manageLimitedSelection() }
            .font(Type.action).foregroundStyle(Theme.muted).buttonStyle(.raven)
            .accessibilityIdentifier("photos-manage-limited")
        }
      }
    }
    .padding(16)
    .frame(width: side * 3 + 16 + 32, alignment: .leading)
    .background(Theme.panel)
    .task { await photos.prepareForPicker() }
  }

  private var side: CGFloat { RecentPhotosProvider.thumbnailSide }
}
