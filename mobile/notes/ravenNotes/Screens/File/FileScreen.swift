import AVKit
import PDFKit
import SwiftUI

struct FileRoute: Hashable {
  let id: String
  /// Open with the name being edited (the list's "rename").
  var rename = false
}

/// The system share sheet over whatever is on screen (save original, export pdf).
enum ShareSheet {
  @MainActor
  static func present(_ items: [Any]) {
    let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first { $0.activationState == .foregroundActive }
    guard var top = scene?.keyWindow?.rootViewController else { return }
    while let next = top.presentedViewController { top = next }
    let sheet = UIActivityViewController(activityItems: items, applicationActivities: nil)
    // An iPad shows it as a popover and needs somewhere to point.
    sheet.popoverPresentationController?.sourceView = top.view
    sheet.popoverPresentationController?.sourceRect = CGRect(x: top.view.bounds.midX, y: top.view.bounds.maxY - 80, width: 1, height: 1)
    top.present(sheet, animated: true)
  }
}

/// One attachment on the phone (FileScreen.svelte): back, its name, rename,
/// and the file itself: an image to pinch, a PDF to page through, a video to
/// play. The bytes are the copy cached on this phone; a file a pull has not
/// brought yet is fetched first.
struct FileScreen: View {
  @EnvironmentObject private var app: AppModel
  @Environment(\.dismiss) private var dismiss
  let route: FileRoute

  @State private var local: URL?
  @State private var failed = false
  @State private var attempt = 0
  @State private var renaming = false
  @State private var name = ""
  @State private var renameError: String?
  @FocusState private var nameFocused: Bool

  private var file: FileAsset? { app.file(route.id) }

  var body: some View {
    VStack(spacing: 0) {
      header
      if renaming { renameRow }
      if failed {
        Button {
          failed = false
          attempt += 1
        } label: {
          Text("could not open this attachment. tap to retry.").font(Type.error).foregroundStyle(Theme.errorText)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 16).padding(.vertical, 10)
        }
        .buttonStyle(.raven)
        .accessibilityIdentifier("file-error")
      }
      content.frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    .background(Theme.bg)
    .task(id: attempt) { await load() }
    .onAppear {
      guard route.rename, !renaming, let file else { return }
      name = file.name
      renaming = true
      nameFocused = true
    }
  }

  private func load() async {
    guard let file, local == nil else { return }
    // The player goes by the file's extension; the cache does not keep one for pulled files.
    let video = Attachments.kind(mime: file.mimeType, name: file.name) == .video
    if let url = video ? await app.namedFile(file) : await app.localFile(file) { local = url } else { failed = true }
  }

  // MARK: Header (`.mobile-header`)

  private var header: some View {
    HStack(spacing: 0) {
      Button { dismiss() } label: {
        HStack(spacing: 2) {
          LucideIcon(name: "chevron-left", size: 20)
          Text("back")
        }
        .font(Type.textButton).foregroundStyle(Theme.accent)
        .padding(.horizontal, 12).frame(minHeight: 44)
      }
      .buttonStyle(.raven)
      .accessibilityLabel("back")
      .accessibilityIdentifier("file-back-button")

      Text(file?.name ?? "attachment")
        .font(Type.headerTitle).foregroundStyle(Theme.text).lineLimit(1).truncationMode(.middle)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 4)
        .accessibilityIdentifier("file-name")

      if file != nil {
        Button {
          name = file?.name ?? ""
          renameError = nil
          renaming = true
          nameFocused = true
        } label: {
          Text("rename").font(Type.textButton).foregroundStyle(Theme.accent).padding(.horizontal, 12).frame(minHeight: 44)
        }
        .buttonStyle(.raven)
        .accessibilityLabel("rename attachment")
        .accessibilityIdentifier("rename-file-button")
      }
    }
    .frame(minHeight: 48)
    .padding(.horizontal, 4)
    .background(Theme.bg)
    .overlay(alignment: .bottom) { Rectangle().fill(Theme.border).frame(height: 1) }
  }

  private var renameRow: some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack(spacing: 8) {
        TextField("", text: $name)
          .font(Type.row).foregroundStyle(Theme.text).tint(Theme.accent)
          .textInputAutocapitalization(.never).autocorrectionDisabled()
          .submitLabel(.done)
          .focused($nameFocused)
          .onSubmit { rename() }
          .padding(.horizontal, 10).padding(.vertical, 9)
          .overlay { RoundedRectangle(cornerRadius: 6).stroke(Theme.border, lineWidth: 1) }
          .accessibilityLabel("attachment name")
          .accessibilityIdentifier("file-name-field")
        TextButton(title: "save") { rename() }
        TextButton(title: "cancel") { renaming = false }
      }
      if let renameError { Text(renameError).font(Type.error).foregroundStyle(Theme.errorText) }
    }
    .padding(.horizontal, 16).padding(.vertical, 10)
    .background(Theme.panel)
  }

  private func rename() {
    guard let file else { return }
    if let problem = app.renameFile(file.id, name) {
      renameError = problem
    } else {
      renaming = false
    }
  }

  // MARK: The file

  @ViewBuilder
  private var content: some View {
    if let file {
      if let local {
        switch Attachments.kind(mime: file.mimeType, name: file.name) {
        case .image:
          if let image = UIImage(contentsOfFile: local.path) {
            ZoomableImage(image: image).accessibilityIdentifier("file-image").accessibilityLabel(file.name)
          } else {
            note("this image could not be shown.")
          }
        case .pdf: PDFPages(url: local).accessibilityIdentifier("file-pdf")
        case .video: VideoPane(url: local)
        case nil: note("this kind of file cannot be shown here.")
        }
      } else if !failed {
        note("opening attachment…")
      }
    } else {
      note("this attachment is unavailable. sync and retry.")
    }
  }

  private func note(_ text: String) -> some View {
    Text(text).font(Type.empty).foregroundStyle(Theme.muted).padding(24).accessibilityIdentifier("file-note")
  }
}

/// An image that fits the screen and pinches up to 6x; a double tap zooms in and back.
private struct ZoomableImage: UIViewRepresentable {
  let image: UIImage

  func makeCoordinator() -> Coordinator { Coordinator() }

  func makeUIView(context: Context) -> UIScrollView {
    let scroll = UIScrollView()
    scroll.backgroundColor = Theme.UIKit.bg
    scroll.minimumZoomScale = 1
    scroll.maximumZoomScale = 6
    scroll.showsVerticalScrollIndicator = false
    scroll.showsHorizontalScrollIndicator = false
    scroll.delegate = context.coordinator
    let view = UIImageView(image: image)
    view.contentMode = .scaleAspectFit
    view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
    view.frame = scroll.bounds
    scroll.addSubview(view)
    context.coordinator.imageView = view
    let double = UITapGestureRecognizer(target: context.coordinator, action: #selector(Coordinator.doubleTapped(_:)))
    double.numberOfTapsRequired = 2
    scroll.addGestureRecognizer(double)
    return scroll
  }

  func updateUIView(_ scroll: UIScrollView, context: Context) {}

  final class Coordinator: NSObject, UIScrollViewDelegate {
    weak var imageView: UIImageView?

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { imageView }

    @objc func doubleTapped(_ recognizer: UITapGestureRecognizer) {
      guard let scroll = recognizer.view as? UIScrollView else { return }
      scroll.setZoomScale(scroll.zoomScale > 1 ? 1 : 2.5, animated: true)
    }
  }
}

/// The system player, once the file is known to be playable; a file it
/// cannot play says so in words instead of a struck-out play button.
private struct VideoPane: View {
  let url: URL
  @State private var player: AVPlayer?
  @State private var unplayable = false

  var body: some View {
    Group {
      if unplayable {
        Text("this video could not be played on this phone.").font(Type.empty).foregroundStyle(Theme.muted).padding(24)
          .accessibilityIdentifier("file-note")
      } else if let player {
        VideoPlayer(player: player).accessibilityIdentifier("file-video")
      } else {
        Color.clear
      }
    }
    .task {
      let asset = AVURLAsset(url: url)
      if (try? await asset.load(.isPlayable)) == true {
        player = AVPlayer(playerItem: AVPlayerItem(asset: asset))
      } else {
        unplayable = true
      }
    }
  }
}

/// PDFKit's own reader: continuous pages, fitted to the width.
private struct PDFPages: UIViewRepresentable {
  let url: URL

  func makeUIView(context: Context) -> PDFView {
    let view = PDFView()
    view.backgroundColor = Theme.UIKit.bg
    view.autoScales = true
    view.displayMode = .singlePageContinuous
    view.displayDirection = .vertical
    view.document = PDFDocument(url: url)
    return view
  }

  func updateUIView(_ view: PDFView, context: Context) {}
}
