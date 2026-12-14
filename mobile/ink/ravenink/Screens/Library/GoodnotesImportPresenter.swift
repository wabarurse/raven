import SwiftUI

/// The Goodnotes import's progress and its result, over whatever is in front: an import handed over by Files ("open in") arrives while a notebook may be open,
/// so this sits on the root view, not on the library.
struct GoodnotesImportPresenter: ViewModifier {
  @ObservedObject var goodnotes: GoodnotesImportModel

  func body(content: Content) -> some View {
    content
      .overlay { if goodnotes.isWorking { importingOverlay } }
      .alert(alertTitle, isPresented: Binding(get: { goodnotes.status != nil && !goodnotes.isWorking }, set: { if !$0 { goodnotes.dismiss() } })) {
        if case .done? = goodnotes.status { Button("Open") { goodnotes.openImported() } }
        Button(isDone ? "Later" : "OK", role: .cancel) { goodnotes.dismiss() }
      } message: { Text(alertMessage) }
  }

  private var importingOverlay: some View {
    VStack(spacing: 14) {
      ProgressView().tint(Mono.fg)
      Text("Importing from Goodnotes…").font(Mono.body(14)).foregroundStyle(Mono.fg)
    }
    .padding(28).background(Mono.p2, in: RoundedRectangle(cornerRadius: 16)).accessibilityIdentifier("goodnotes-importing")
    .frame(maxWidth: .infinity, maxHeight: .infinity).background(Color.black.opacity(0.35))
  }

  private var isDone: Bool { if case .done? = goodnotes.status { return true } else { return false } }

  private var alertTitle: String {
    switch goodnotes.status {
    case .done(let s, _)?: return s.alreadyInLibrary ? "“\(s.title)” is already in your library" : "Imported “\(s.title)”"
    case .failed?: return "Could not import"
    default: return ""
    }
  }

  private var alertMessage: String {
    switch goodnotes.status {
    case .done(let s, _)?: return s.message
    case .failed(let why)?: return why
    default: return ""
    }
  }
}
