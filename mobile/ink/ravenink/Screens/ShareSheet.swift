import SwiftUI
import UIKit

/// The system share sheet with files (an exported PDF or pictures), as a sheet over whatever is showing.
struct ShareSheetView: UIViewControllerRepresentable {
  let urls: [URL]

  func makeUIViewController(context: Context) -> UIActivityViewController {
    UIActivityViewController(activityItems: urls, applicationActivities: nil)
  }

  func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

extension View {
  /// Shows the share sheet while `items` is set; clears it when the sheet goes.
  func shareSheet(items: Binding<ShareItems?>) -> some View {
    sheet(item: items) { ShareSheetView(urls: $0.urls).presentationDetents([.medium, .large]) }
  }
}
