import Foundation

/// What an attachment is shown as (attachmentTypes.ts `AttachmentKind`).
enum AttachmentKind: String {
  case image, video, pdf
}

/// How a note refers to its attachments: ports of the former TypeScript notes engine
/// `attachmentTypes.ts`, `fileUrls.ts` and the id / Markdown helpers of
/// `attachments.ts`. Pure: the same text in gives the same text out as the
/// TypeScript, so a note written here embeds its files the way the other apps do.
enum Attachments {
  private static let types: [String: String] = [
    "pdf": "application/pdf", "png": "image/png", "jpg": "image/jpeg", "jpeg": "image/jpeg",
    "gif": "image/gif", "webp": "image/webp", "svg": "image/svg+xml", "avif": "image/avif",
    "mp4": "video/mp4", "m4v": "video/mp4", "mov": "video/quicktime", "webm": "video/webm", "ogv": "video/ogg",
  ]

  /// `inferredMime`: the given type, unless it says nothing; then the file name's extension.
  static func inferredMime(_ name: String, _ mime: String? = nil) -> String {
    if let mime, !mime.isEmpty, mime.lowercased() != "application/octet-stream" { return mime.lowercased() }
    let path = name.split(omittingEmptySubsequences: false) { $0 == "?" || $0 == "#" }.first.map(String.init) ?? ""
    let ext = path.split(separator: ".", omittingEmptySubsequences: false).last.map { $0.lowercased() } ?? ""
    return types[ext] ?? "application/octet-stream"
  }

  /// `attachmentKind`: nil for a file the apps cannot show.
  static func kind(mime: String, name: String = "") -> AttachmentKind? {
    let type = inferredMime(name, mime)
    if type.hasPrefix("video/") { return .video }
    if type.hasPrefix("image/") { return .image }
    return type == "application/pdf" ? .pdf : nil
  }

  private static let fileIdRe = JSRegex.make("^(?:file:)([\\w-]+)(?:#|$)")
  private static let urlIdRe = JSRegex.make("\\/(?:api\\/)?files\\/([\\w-]+)\\/(?:content|original\\.[a-z0-9]+)(?:[?#]|$)", "i")

  /// `attachmentId`: the file a URL (`file:{id}`, the API's content URL, a storage URL) points at.
  static func id(of url: String) -> String? {
    let text = url as NSString
    return fileIdRe.first(text)?.group(1) ?? urlIdRe.first(text)?.group(1)
  }

  /// `stableFileUrl`: what a note stores for a file.
  static func stableUrl(base: String, id: String) -> String { "\(base)/api/files/\(id)/content" }

  private static let labelRe = JSRegex.make("[\\[\\]|\\r\\n]", "g")
  private static let spaceRe = JSRegex.make("\\s", "g")
  private static let pdfNameRe = JSRegex.make("\\.pdf$", "i")

  private static func replacing(_ re: NSRegularExpression, in text: String, with replacement: (String) -> String) -> String {
    let source = text as NSString
    var result = "", at = 0
    for match in re.matches(source) {
      result += source.substring(with: NSRange(location: at, length: match.range.location - at))
      result += replacement(source.substring(with: match.range))
      at = NSMaxRange(match.range)
    }
    return result + source.substring(from: at)
  }

  /// `attachmentMarkdown`: the embed inserted into a note for an imported file.
  static func markdown(name: String, url: String, mimeType: String) -> String {
    let label = JSString.trim(replacing(labelRe, in: name) { _ in " " } as NSString) as String
    let target = replacing(spaceRe, in: url) { SyncEngine.encodeURIComponent($0) }
    if kind(mime: mimeType, name: name) == .video { return "![\(label)](\(target) \"video\")" }
    return mimeType == "application/pdf" || pdfNameRe.first(name as NSString) != nil
      ? "![📄 \(label)](\(target) \"open:\(target)\")" : "![\(label)](\(target))"
  }
}
