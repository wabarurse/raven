import SwiftUI

/// The library as a layer over the editor: an edge strip that pulls it out with the finger, the dim over the editor, and
/// the drawer itself, which follows the finger and settles open or shut (or is dragged shut). While it is closed it is
/// not in the view tree at all, so none of its rows can be reached by accessibility or a test.
struct LibraryOverlay: View {
  @EnvironmentObject private var shell: ShellModel
  @ObservedObject var list: NotesListModel
  @Environment(\.horizontalSizeClass) private var sizeClass

  /// How far the edge drag has pulled the drawer out (0…width), while it is closed.
  @State private var pulled: CGFloat = 0
  /// How far a drag has pushed the open drawer back (≤ 0).
  @State private var pushed: CGFloat = 0
  @State private var dragging = false

  private func width(_ screen: CGFloat) -> CGFloat { sizeClass == .regular ? 400 : min(322, screen - 56) }

  var body: some View {
    GeometryReader { geo in
      let w = width(geo.size.width)
      // 0 = shut, 1 = fully out.
      let shown = shell.libraryOpen ? max(0, 1 + pushed / w) : min(1, pulled / w)
      ZStack(alignment: .leading) {
        if !shell.libraryOpen {
          Color.clear.frame(width: 18).contentShape(Rectangle())
            .padding(.top, 56)
            .gesture(edgeDrag(w))
            .accessibilityHidden(true)
        }
        if shell.libraryOpen || pulled > 0 {
          Color.black.opacity(0.62 * shown)
            .ignoresSafeArea()
            .contentShape(Rectangle())
            .onTapGesture { close() }
            .gesture(closeDrag(w))
            .accessibilityHidden(true)
          LibraryView(list: list)
            .frame(width: w)
            .frame(maxHeight: .infinity)
            .background(Theme.panel.ignoresSafeArea())
            .overlay(alignment: .trailing) { Rectangle().fill(Theme.border).frame(width: 1).ignoresSafeArea() }
            .shadow(color: Theme.shadow.opacity(shown), radius: 20, x: 12)
            .offset(x: -w * (1 - shown))
            .simultaneousGesture(closeDrag(w))
            .transition(.move(edge: .leading))
            .zIndex(1)
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
      .animation(dragging ? nil : .timingCurve(0.22, 1, 0.36, 1, duration: 0.26), value: shell.libraryOpen)
    }
  }

  private func close() {
    withAnimation(.timingCurve(0.22, 1, 0.36, 1, duration: 0.26)) { shell.libraryOpen = false }
    pushed = 0
  }

  /// Pull out from the left edge.
  private func edgeDrag(_ w: CGFloat) -> some Gesture {
    DragGesture(minimumDistance: 6)
      .onChanged { drag in
        dragging = true
        pulled = max(0, min(w, drag.translation.width))
      }
      .onEnded { drag in
        dragging = false
        let open = drag.translation.width > w * 0.3 || drag.predictedEndTranslation.width > w * 0.6
        if open { shell.openLibrary() }
        withAnimation(.timingCurve(0.22, 1, 0.36, 1, duration: 0.26)) { pulled = 0 }
      }
  }

  /// Push the open drawer back to the left (a mostly horizontal drag, so the list still scrolls).
  private func closeDrag(_ w: CGFloat) -> some Gesture {
    DragGesture(minimumDistance: 14)
      .onChanged { drag in
        guard shell.libraryOpen, abs(drag.translation.width) > abs(drag.translation.height) || dragging else { return }
        dragging = true
        pushed = min(0, max(-w, drag.translation.width))
      }
      .onEnded { drag in
        guard dragging else { return }
        dragging = false
        if drag.translation.width < -w * 0.3 || drag.predictedEndTranslation.width < -w * 0.6 { close() } else { withAnimation(.timingCurve(0.22, 1, 0.36, 1, duration: 0.26)) { pushed = 0 } }
      }
  }
}
