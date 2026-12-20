import Foundation
import ImageIO
import SwiftUI

/// The save queue of one open note: port of the former Svelte UI's `noteDraft.svelte.ts`.
/// Typing debounces a save (AUTOSAVE_MS); leaving the screen, the app or the
/// keyboard flushes it. A failed save keeps the text pending and shows a
/// retry message instead of dropping the edit.
@MainActor
final class NoteDraft {
  static let autosave: Duration = .milliseconds(800)

  private var committed: String
  private var pending: String?
  private var timer: Task<Void, Never>?
  private let save: (String) -> Bool
  private(set) var error: String?
  var onError: (String?) -> Void = { _ in }

  init(content: String, save: @escaping (String) -> Bool) {
    committed = content
    self.save = save
  }

  var hasPending: Bool { pending != nil }

  func change(_ text: String) {
    pending = text
    timer?.cancel()
    timer = Task { [weak self] in
      try? await Task.sleep(for: Self.autosave)
      if !Task.isCancelled { self?.flush() }
    }
  }

  func flush() {
    timer?.cancel()
    timer = nil
    guard let next = pending else { return }
    if next == committed || save(next) {
      committed = next
      pending = nil
      setError(nil)
    } else {
      setError("your changes could not be saved. retry before leaving.")
    }
  }

  /// A newer stored copy (sync, a rename that rewrote links) replaces the text
  /// only when nothing local is unsaved. Returns the text to show, or nil.
  func receive(_ stored: String) -> String? {
    guard pending == nil, stored != committed else { return nil }
    committed = stored
    return stored
  }

  private func setError(_ next: String?) {
    guard next != error else { return }
    error = next
    onError(next)
  }
}

/// What one open note's screen holds: the editor, its save queue, the mode
/// (reading or editing, remembered per note like the other apps do under
/// `twozero.notes.modes`) and where the reader was.
@MainActor
final class NoteScreenModel: ObservableObject {
  let id: String
  let editor = NoteEditorController()
  private let app: AppModel
  private var draft: NoteDraft?

  @Published private(set) var mode = EditorMode.live
  @Published private(set) var editing = false
  /// The body (not the title) has the keyboard: the format pill is for it.
  @Published private(set) var bodyEditing = false
  /// Which formats the caret is in.
  @Published private(set) var formatState = EditorCommands.FormatState()
  /// Typing: the pill steps aside until the hand rests (or something is selected).
  @Published private(set) var typing = false
  @Published private(set) var titleHidden = false
  @Published var error: String?
  /// A fade over the swap between reading and editing, so it is not a cut.
  @Published private(set) var swapping = false

  /// A wiki link or a link to another note was followed.
  var onNavigate: (_ noteId: String, _ offset: Int?) -> Void = { _, _ in }
  var onAttach: () -> Void = {}
  /// An embed or a `[[file:…]]` link was tapped.
  var onOpenFile: (_ fileId: String) -> Void = { _ in }
  /// Files are being imported (the attach rows wait for it).
  @Published private(set) var attaching = false

  /// One picked file: its name, type and bytes (NoteScreen.svelte `importFiles`).
  struct Picked {
    let name: String
    let mimeType: String
    let bytes: Data
  }

  /// Import the picked files and embed them at the caret, one per paragraph.
  /// What could not be imported is named in the error line; the rest still lands.
  func importFiles(_ files: [Picked], failed alreadyFailed: [String] = []) {
    guard !files.isEmpty || !alreadyFailed.isEmpty else { return }
    attaching = true
    var imported: [String] = [], failed = alreadyFailed
    for file in files {
      let mime = Attachments.inferredMime(file.name, file.mimeType)
      if let asset = app.importFile(name: file.name, mimeType: mime, bytes: file.bytes) {
        imported.append(Attachments.markdown(name: asset.name, url: app.fileUrl(asset.id), mimeType: asset.mimeType))
      } else {
        failed.append(file.name)
      }
    }
    if !imported.isEmpty {
      if mode != .live { setMode(.live) }
      editor.insert("\n" + imported.joined(separator: "\n\n") + "\n")
      refreshEmbeds()
    }
    if !failed.isEmpty { error = "could not import: " + failed.joined(separator: ", ") + ". select these files again." }
    attaching = false
  }

  static let modesKey = "twozero.notes.modes"
  static let positionsKey = "raven.notes.positions"

  init(id: String, app: AppModel, initialMode: EditorMode?, focusBody: Bool, offset: Int?) {
    self.id = id
    self.app = app
    let stored = (UserDefaults.standard.dictionary(forKey: Self.modesKey) as? [String: String])?[id].flatMap(EditorMode.init)
    // Editor first: a note opens live-styled and ready to take a tap, with no keyboard until the text is touched.
    mode = stored ?? initialMode ?? .live

    guard let note = app.note(id) else { return }
    draft = NoteDraft(content: note.content) { [weak app] text in app?.saveContent(id, text) ?? false }
    draft?.onError = { [weak self] message in self?.error = message }
    // The link resolver goes in before the text: setting it restyles the
    // whole note, and a long note should be styled once on opening, not twice.
    refreshLinks()
    editor.load(title: note.title, text: note.content)
    editor.setMode(mode)
    refreshEmbeds()

    editor.onChange = { [weak self] text in
      self?.draft?.change(text)
      self?.noteTyping()
    }
    editor.onFormatState = { [weak self] state in self?.formatState = state }
    refreshMeta()
    editor.onEditingChange = { [weak self] editing in
      guard let self else { return }
      self.editing = editing
      self.bodyEditing = self.editor.textView.isFirstResponder
      // Giving up the keyboard is a good moment to save.
      if !editing { self.draft?.flush() }
    }
    editor.onRename = { [weak self] title in self?.rename(title) }
    editor.onTitleHidden = { [weak self] hidden in self?.titleHidden = hidden }
    editor.onRequestEdit = { [weak self] in self?.setMode(.live) }
    editor.onOpenWiki = { [weak self] target in self?.follow(target) }
    editor.onOpenLink = { [weak self] url in self?.open(url) }
    editor.onAttach = { [weak self] in self?.onAttach() }

    if let offset {
      DispatchQueue.main.async { [editor] in editor.jump(to: offset) }
    } else if focusBody {
      // A new note opens ready to type.
      DispatchQueue.main.async { [editor] in editor.focus() }
    } else if let saved = Self.position(for: id) {
      DispatchQueue.main.async { [editor] in editor.position = (NSRange(location: saved.selection, length: 0), saved.scroll) }
    }
  }

  // MARK: The pill, the line under the title

  var pillVisible: Bool { bodyEditing && mode == .live && (!typing || editor.hasSelection) }

  private var typingTask: Task<Void, Never>?

  private func noteTyping() {
    typing = true
    typingTask?.cancel()
    typingTask = Task { [weak self] in
      try? await Task.sleep(for: .milliseconds(900))
      if !Task.isCancelled { self?.typing = false }
    }
  }

  /// "Dec 19, 14:02 · public · pinned · 12 words" (`updateMeta` in the prototype).
  func refreshMeta() {
    guard let note = app.note(id) else { return }
    editor.setMeta(Self.meta(note: note, text: editor.text))
  }

  static func meta(note: Note, text: String) -> String {
    var parts: [String] = []
    if let date = Timestamps.date(note.updatedAt) { parts.append(date.formatted(.dateTime.month(.abbreviated).day().hour(.twoDigits(amPM: .omitted)).minute())) }
    if note.isPublic { parts.append("public") }
    if note.isBookmarked { parts.append("pinned") }
    let words = text.replacingOccurrences(of: "[#*>`\\[\\]!()-]", with: " ", options: .regularExpression).split(whereSeparator: \.isWhitespace).count
    parts.append("\(words) word\(words == 1 ? "" : "s")")
    return parts.joined(separator: " · ")
  }

  // MARK: Mode

  func setMode(_ next: EditorMode) {
    guard next != mode else { return }
    if next == .read { editor.dismissKeyboard() }
    mode = next
    editor.setMode(next)
    var modes = UserDefaults.standard.dictionary(forKey: Self.modesKey) as? [String: String] ?? [:]
    modes[id] = next.rawValue
    UserDefaults.standard.set(modes, forKey: Self.modesKey)
    swapping = true
    Task { [weak self] in
      try? await Task.sleep(for: .milliseconds(120))
      self?.swapping = false
    }
  }

  func toggleMode() {
    UIImpactFeedbackGenerator(style: .light).impactOccurred()
    editor.dismissKeyboard()
    setMode(mode == .read ? .live : .read)
  }

  // MARK: Saving

  /// Save what is pending now (leaving the screen or the app, before a rename).
  func flush() { draft?.flush() }

  /// The stored note changed under the screen (a sync, a rename elsewhere).
  func noteChanged(_ note: Note?) {
    guard let note else { return }
    defer { refreshMeta() }
    if let text = draft?.receive(note.content) {
      editor.receive(text: text)
      refreshEmbeds()
    }
    editor.receive(title: note.title)
  }

  /// Other notes came or went: links to them are drawn as found or missing.
  func refreshLinks() {
    var names = Set<String>()
    var ids = Set<String>()
    for note in app.notes {
      names.insert(Knowledge.normalize(note.title))
      ids.insert(note.id)
    }
    let sourceId = id
    editor.setLinkResolver { [weak app] target in
      // Titles and typed ids are decided here, cheaply; anything else (a
      // frontmatter alias, a file) asks the index.
      let name = target.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? target
      if name.isEmpty { return true }
      if name.hasPrefix("note:") { return ids.contains(String(name.dropFirst(5))) }
      if name.hasPrefix("file:") { return true }
      if names.contains(Knowledge.normalize(name.hasSuffix(".md") ? String(name.dropLast(3)) : name)) { return true }
      return app?.resolveLink(target, from: sourceId).note != nil
    }
  }

  private func rename(_ title: String) {
    flush()
    if !app.rename(id, title) { editor.receive(title: app.note(id)?.title ?? title) }
  }

  // MARK: Links

  private func follow(_ target: String) {
    flush()
    if target.hasPrefix("file:") {
      if let file = Attachments.id(of: target) { onOpenFile(file) }
      return
    }
    let found = app.resolveLink(target, from: id)
    if let note = found.note {
      if note.id == id { if let offset = found.offset { editor.jump(to: offset) }; return }
      onNavigate(note.id, found.offset)
      return
    }
    if found.ambiguous { error = "more than one note is called that."; return }
    // A link to a note that does not exist yet creates it (NoteEditor.svelte `onCreate`).
    let name = target.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init) ?? target
    if let created = app.createNote(title: name) { onNavigate(created.id, nil) }
  }

  private func open(_ link: String) {
    // An embed or a link to one of our files opens the attachment screen.
    if let file = Attachments.id(of: link) {
      flush()
      onOpenFile(file)
      return
    }
    guard let url = URL(string: link), let scheme = url.scheme?.lowercased(), ["http", "https", "mailto", "tel"].contains(scheme) else { return }
    UIApplication.shared.open(url)
  }

  // MARK: Export

  /// "export pdf": the note as it reads now (typing not yet saved included),
  /// handed to the share sheet as "<title>.pdf".
  func exportPdf() {
    flush()
    guard let note = app.note(id) else { return }
    do {
      ShareSheet.present([try NotePDF.write(title: note.title, markdown: editor.text, images: embedImages)])
    } catch {
      self.error = "could not export the pdf."
    }
  }

  // MARK: Embedded pictures

  private var embedImages: [String: UIImage] = [:]
  private var embedTask: Task<Void, Never>?

  /// Load the pictures of the note's image embeds (the copy cached on this
  /// phone, fetched when a pull has not brought it yet) and show them in the text.
  func refreshEmbeds() {
    let wanted = Set(editor.embedUrls).filter { embedImages[$0] == nil }
    guard !wanted.isEmpty else { return }
    embedTask?.cancel()
    embedTask = Task { [weak self] in
      var loaded: [String: UIImage] = [:]
      for url in wanted {
        guard let self, let id = Attachments.id(of: url), let file = self.app.file(id),
              Attachments.kind(mime: file.mimeType, name: file.name) == .image,
              let local = await self.app.localFile(file), let image = Self.picture(local) else { continue }
        loaded[url] = image
      }
      guard let self, !Task.isCancelled, !loaded.isEmpty else { return }
      self.embedImages.merge(loaded) { _, new in new }
      self.editor.setEmbedImages(self.embedImages)
    }
  }

  /// A screen-sized copy, one point per pixel like the other apps draw it: a
  /// 12-megapixel photo is not decoded whole to be shown a few hundred points wide.
  private static func picture(_ url: URL) -> UIImage? {
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
    let options: [CFString: Any] = [
      kCGImageSourceCreateThumbnailFromImageAlways: true,
      kCGImageSourceCreateThumbnailWithTransform: true,
      kCGImageSourceThumbnailMaxPixelSize: 1600,
    ]
    guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
    return UIImage(cgImage: image, scale: 1, orientation: .up)
  }

  // MARK: Position

  private static func position(for id: String) -> (selection: Int, scroll: CGFloat)? {
    guard let saved = (UserDefaults.standard.dictionary(forKey: positionsKey) as? [String: [String: Double]])?[id] else { return nil }
    return (Int(saved["anchor"] ?? 0), CGFloat(saved["scrollTop"] ?? 0))
  }

  /// Remember where the reader was, for the next time this note opens.
  func savePosition() {
    var all = UserDefaults.standard.dictionary(forKey: Self.positionsKey) as? [String: [String: Double]] ?? [:]
    let position = editor.position
    all[id] = ["anchor": Double(position.selection.location), "scrollTop": Double(position.scroll)]
    UserDefaults.standard.set(all, forKey: Self.positionsKey)
  }
}

// MARK: - What the shell asks of the open note

extension NoteScreenModel: NoteActions {
  var noteId: String { id }

  func beginRename() {
    setMode(.live)
    editor.beginRename()
  }

  func findInNote() { editor.find() }
  func attach() { editor.dismissKeyboard(); onAttach() }
  func undo() { editor.run(.undo) }
  func redo() { editor.run(.redo) }
  func dismissKeyboard() { editor.dismissKeyboard() }
  func jump(to offset: Int) { editor.jump(to: offset) }
}
