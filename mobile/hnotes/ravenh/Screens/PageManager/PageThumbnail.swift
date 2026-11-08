import SwiftUI

/// One page in the page manager: the rendered preview on its paper, a
/// hairline round it, the page number underneath. Selected → GoodNotes' blue
/// ring and check badge; the current page (browse mode) → raven's violet ring.
struct PageThumbnail: View {
  let page: HnotePage
  let number: Int
  var isCurrent = false
  var isSelected = false
  var badgeSize: CGFloat = 32

  private var ring: Color { isSelected ? Theme.selection : isCurrent ? Theme.accent : .clear }

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      BlobThumbnail(url: page.previewUrl ?? page.backgroundUrl, template: page.template)
        .aspectRatio(CanvasConstants.pageAspectRatio, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 3))
        .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(Theme.thumbBorder, lineWidth: 1))
        .shadow(color: Theme.shadow, radius: 3, y: 1)
        .padding(5)
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(ring, lineWidth: 3))
        .overlay(alignment: .bottom) {
          if isSelected { CheckBadge(size: badgeSize).padding(.bottom, badgeSize * 0.4) }
        }
      Text("\(number)")
        .font(Type.pageNumber)
        .foregroundStyle(isCurrent ? Theme.accent : Theme.text)
        .padding(.leading, 5)
    }
  }
}

/// The blue check badge on a selected page.
struct CheckBadge: View {
  var size: CGFloat = 32

  var body: some View {
    ZStack {
      Circle().fill(Theme.selection)
      Circle().strokeBorder(Color.white, lineWidth: max(1.5, size / 16))
      LucideIcon(name: "check", size: size * 0.5, strokeWidth: 3).foregroundStyle(Color.white)
    }
    .frame(width: size, height: size)
    .shadow(color: Theme.shadow, radius: 2, y: 1)
  }
}
