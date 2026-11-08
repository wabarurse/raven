import SwiftUI

/// GoodNotes' document tabs: the library button, then one tab per open
/// notebook (title + ×). The front tab takes the colour of the screen under
/// it, so it reads as joined to it; the others sit back on the darker ground.
/// Scrolls sideways when the tabs outgrow the width. Pure view over
/// `NotebookTabs`; titles come from the caller.
struct NotebookTabStrip: View {
  @ObservedObject var tabs: NotebookTabs
  /// The notebook's display title.
  let title: (String) -> String
  /// The colour of the screen in front (library panel or notebook chrome).
  let frontColor: Color

  var body: some View {
    HStack(spacing: 4) {
      Button { tabs.showLibrary() } label: {
        LucideIcon(name: "layout-grid", size: 17)
          .foregroundStyle(tabs.isShowingLibrary ? Theme.text : Theme.muted)
          .frame(width: 44, height: 32)
          .background(tabs.isShowingLibrary ? frontColor : .clear, in: RoundedRectangle(cornerRadius: Theme.radiusTab, style: .continuous))
      }
      .buttonStyle(.raven)
      .accessibilityLabel("library")
      .accessibilityIdentifier("library-tab")
      .accessibilityAddTraits(tabs.isShowingLibrary ? .isSelected : [])

      ScrollViewReader { proxy in
        ScrollView(.horizontal, showsIndicators: false) {
          HStack(spacing: 4) {
            ForEach(tabs.open, id: \.self) { id in tab(id).id(id) }
          }
        }
        .onChange(of: tabs.active) { _, active in
          guard let active else { return }
          withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(active) }
        }
      }
    }
    .padding(.horizontal, 8).padding(.top, 4)
    .frame(height: 40, alignment: .bottom)
    .background(Theme.canvas)
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("tab-strip")
  }

  private func tab(_ id: String) -> some View {
    let isActive = tabs.active == id
    let name = title(id)
    return HStack(spacing: 2) {
      Button { tabs.activate(id) } label: {
        Text(name)
          .font(Type.tab)
          .foregroundStyle(isActive ? Theme.text : Theme.muted)
          .lineLimit(1).truncationMode(.tail)
          .frame(minWidth: 72, maxWidth: 180, minHeight: 32, alignment: .leading)
          .padding(.leading, 12)
      }
      .buttonStyle(.raven)
      .accessibilityLabel(name)
      .accessibilityValue(isActive ? "active" : "")
      .accessibilityAddTraits(isActive ? .isSelected : [])
      .accessibilityIdentifier("notebook-tab")
      Button { withAnimation(.easeOut(duration: 0.15)) { tabs.close(id) } } label: {
        LucideIcon(name: "x", size: 13)
          .foregroundStyle(Theme.muted)
          .frame(width: 28, height: 32)
      }
      .buttonStyle(.raven)
      .accessibilityLabel("close \(name)")
      .accessibilityIdentifier("close-tab")
    }
    .padding(.trailing, 2)
    .background(isActive ? frontColor : Theme.bg.opacity(0.55), in: UnevenRoundedRectangle(topLeadingRadius: Theme.radiusTab, topTrailingRadius: Theme.radiusTab, style: .continuous))
  }
}
