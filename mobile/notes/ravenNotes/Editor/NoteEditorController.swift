import UIKit

/// Reading view or editing (the phone has no source mode).
enum EditorMode: String {
  case read, live
}

/// The format pill's commands (FormattingBar.svelte + `editorCommands`).
enum EditorCommand {
  case undo, redo, heading, bold, italic, bullet, task, link
}

/// The text view the editor lives in: TextKit 1 with `MarkdownLayoutManager`,
/// raven's editor column (20pt gutters, at most 700pt of text, centred), and
/// the note's title as a field at the top of the scrolling content
/// (`.notes-inline-title`: part of the page, never part of the Markdown).
final class NoteTextView: UITextView {
  let markdownLayout: MarkdownLayoutManager
  let titleField = UITextField()
  let metaLabel = UILabel()

  static let titleTop: CGFloat = 22
  static let titleHeight: CGFloat = 37
  /// The line under the title: when it was written, public / pinned, how long.
  static let metaHeight: CGFloat = 18
  static let bodyTop: CGFloat = titleTop + titleHeight + 4 + metaHeight + 14

  init() {
    let storage = NSTextStorage()
    let layout = MarkdownLayoutManager()
    let container = NSTextContainer(size: CGSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
    container.widthTracksTextView = true
    container.lineFragmentPadding = 0
    layout.addTextContainer(container)
    storage.addLayoutManager(layout)
    markdownLayout = layout
    super.init(frame: .zero, textContainer: container)

    backgroundColor = Theme.UIKit.bg
    tintColor = Theme.UIKit.accent
    alwaysBounceVertical = true
    keyboardDismissMode = .interactive
    // UI tests type exact text: no autocorrection rewriting it under them.
    autocorrectionType = AppConfig.isUITest ? .no : .default
    autocapitalizationType = .sentences
    smartDashesType = .no
    smartQuotesType = .no
    smartInsertDeleteType = .no
    isFindInteractionEnabled = true
    adjustsFontForContentSizeCategory = false
    accessibilityIdentifier = "note-editor"

    // `.knowledge-note-title`: 700 26px/1.4, letter-spacing -.5px.
    titleField.font = .systemFont(ofSize: 26, weight: .bold)
    titleField.textColor = Theme.UIKit.text
    titleField.tintColor = Theme.UIKit.accent
    titleField.attributedPlaceholder = NSAttributedString(string: "note title", attributes: [.foregroundColor: Theme.UIKit.muted.withAlphaComponent(0.6)])
    titleField.returnKeyType = .done
    titleField.autocapitalizationType = .sentences
    titleField.defaultTextAttributes[.kern] = -0.5
    titleField.accessibilityIdentifier = "note-title"
    titleField.accessibilityLabel = "note title"
    addSubview(titleField)

    metaLabel.font = .systemFont(ofSize: 12)
    metaLabel.textColor = Theme.UIKit.muted
    metaLabel.accessibilityIdentifier = "note-meta"
    addSubview(metaLabel)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

  /// Asked for each of the text view's own taps (place the caret, select a
  /// word): true = this touch is ours (a task box, a link, the double tap
  /// that starts editing) and the text view should not also act on it.
  var claimsTap: (UIGestureRecognizer) -> Bool = { _ in false }

  /// Called for every recognizer attached to this view, the system's text
  /// interaction included. Refusing one of them here leaves the others
  /// untouched: no failure requirements, so placing the caret is never delayed.
  override func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
    // The system's taps (the caret, the text interaction's own, named or not) step aside for a touch that is ours.
    let name = gestureRecognizer.name ?? ""
    if !name.hasPrefix("raven."), gestureRecognizer is UITapGestureRecognizer || name == "UITextInteractionNameSingleTap", claimsTap(gestureRecognizer) { return false }
    return super.gestureRecognizerShouldBegin(gestureRecognizer)
  }

  /// `.cm-content { padding: 14px max(20px, (100% - 700px) / 2) 100px }`.
  private var gutter: CGFloat { max(20, (bounds.width - 700) / 2) }

  override func layoutSubviews() {
    let insets = UIEdgeInsets(top: Self.bodyTop, left: gutter, bottom: 100, right: gutter)
    if textContainerInset != insets { textContainerInset = insets }
    super.layoutSubviews()
    let frame = CGRect(x: gutter, y: Self.titleTop, width: max(0, bounds.width - 2 * gutter), height: Self.titleHeight)
    if titleField.frame != frame { titleField.frame = frame }
    let meta = CGRect(x: frame.minX, y: Self.titleTop + Self.titleHeight + 4, width: frame.width, height: Self.metaHeight)
    if metaLabel.frame != meta { metaLabel.frame = meta }
    if frame.width != column {
      column = frame.width
      onColumnWidth(column)
    }
  }

  /// The width of the text column, reported when it changes (embedded pictures are sized to it).
  var onColumnWidth: (CGFloat) -> Void = { _ in }
  private var column: CGFloat = 0
}

/// One mounted note's editor: the text view, its styling, the commands, taps
/// on boxes and links, and what the screen needs to know (text changed,
/// editing began or ended, the title was renamed). The Markdown is never
/// rewritten for display: styling only sets attributes, and syntax marks are
/// hidden away from the caret's line the way live preview shows them.
@MainActor
final class NoteEditorController: NSObject, UITextViewDelegate, NSTextStorageDelegate, UITextFieldDelegate, UIGestureRecognizerDelegate {
  let textView = NoteTextView()
  private var styler = MarkdownStyler()
  private(set) var mode = EditorMode.read

  /// The note's text changed (typing, a command, a ticked box). Not called for `load` / `receive`.
  var onChange: (String) -> Void = { _ in }
  /// The body or the title took or gave up the keyboard.
  var onEditingChange: (Bool) -> Void = { _ in }
  /// The title field was committed with a different title.
  var onRename: (String) -> Void = { _ in }
  /// A link was tapped in reading view.
  var onOpenLink: (String) -> Void = { _ in }
  /// A wiki link was tapped in reading view.
  var onOpenWiki: (String) -> Void = { _ in }
  /// The title scrolled under the header (or back).
  var onTitleHidden: (Bool) -> Void = { _ in }
  /// Reading view was double-tapped: the screen switches to editing.
  var onRequestEdit: () -> Void = {}
  /// The format pill's picture button.
  var onAttach: () -> Void = {}
  /// Which formats the caret is in (the pill lights them).
  var onFormatState: (EditorCommands.FormatState) -> Void = { _ in }

  /// The lines whose syntax marks are showing (the caret's, while editing).
  private var revealed: [NSRange] = []
  private var styling = false
  private var loading = false
  private var pendingRestyle = false
  private var changeScheduled = false
  private var titleHidden = false
  private var committedTitle = ""
  private var formatState = EditorCommands.FormatState()

  override init() {
    super.init()
    textView.delegate = self
    textView.textStorage.delegate = self
    textView.titleField.delegate = self
    textView.typingAttributes = styler.baseAttributes
    textView.markdownLayout.theme = styler.theme

    let tap = UITapGestureRecognizer(target: self, action: #selector(tapped(_:)))
    tap.delegate = self
    tap.name = "raven.tap"
    textView.addGestureRecognizer(tap)
    let double = UITapGestureRecognizer(target: self, action: #selector(doubleTapped(_:)))
    double.numberOfTapsRequired = 2
    double.delegate = self
    double.name = "raven.double"
    textView.addGestureRecognizer(double)
    textView.claimsTap = { [weak self] tap in self?.claims(tap) ?? false }
    textView.onColumnWidth = { [weak self] width in self?.columnChanged(width) }
    apply(mode: .read)
  }

  // MARK: - Embedded pictures

  private var hasEmbedImages = false

  /// The URLs of the embeds in the text (`![label](url)`), for the screen to load their pictures.
  var embedUrls: [String] {
    let text = textView.textStorage.string as NSString
    guard text.length > 0 else { return [] }
    return MarkdownSyntax.parse(text, range: NSRange(location: 0, length: text.length), fence: nil).lines
      .flatMap(\.spans)
      .compactMap { if case .embed(let url, _) = $0.kind { return url } else { return nil } }
  }

  /// The loaded pictures, by embed URL. An embed on a line of its own shows its picture in the text.
  func setEmbedImages(_ images: [String: UIImage]) {
    hasEmbedImages = !images.isEmpty
    styler.embedImage = { images[$0] }
    restyleAll()
  }

  /// Pictures are sized to the text column: a new width (first layout, rotation) restyles them.
  private func columnChanged(_ width: CGFloat) {
    guard width > 0, width != styler.embedWidth else { return }
    styler.embedWidth = width
    guard hasEmbedImages else { return }
    // Not from inside the layout pass that reported the width.
    DispatchQueue.main.async { [weak self] in self?.restyleAll() }
  }

  // MARK: - Content

  var text: String { textView.textStorage.string }

  /// Show a note: its title and text, styled, without reporting a change.
  func load(title: String, text: String) {
    committedTitle = title
    textView.titleField.text = title
    replaceAll(with: text)
  }

  /// A newer stored copy (a sync, a rename that rewrote links): take it, keeping the caret where it can stay.
  func receive(text: String) {
    guard text != self.text else { return }
    let selection = textView.selectedRange
    replaceAll(with: text)
    let length = (text as NSString).length
    textView.selectedRange = NSRange(location: min(selection.location, length), length: 0)
  }

  /// The line under the title.
  func setMeta(_ text: String) {
    if textView.metaLabel.text != text { textView.metaLabel.text = text }
  }

  func receive(title: String) {
    committedTitle = title
    if !textView.titleField.isFirstResponder { textView.titleField.text = title }
  }

  /// Wiki links to notes that do not exist are drawn dimmed and dashed.
  func setLinkResolver(_ exists: @escaping (String) -> Bool) {
    styler.linkExists = exists
    restyleAll()
  }

  private func replaceAll(with text: String) {
    loading = true
    let storage = textView.textStorage
    storage.beginEditing()
    storage.replaceCharacters(in: NSRange(location: 0, length: storage.length), with: text)
    storage.endEditing()
    loading = false
    textView.undoManager?.removeAllActions()
    restyleAll()
  }

  // MARK: - Mode

  func setMode(_ next: EditorMode) {
    guard next != mode else { return }
    apply(mode: next)
  }

  private func apply(mode next: EditorMode) {
    mode = next
    textView.isEditable = next == .live
    textView.isSelectable = true
    textView.titleField.isUserInteractionEnabled = next == .live
    updateReveal()
  }

  /// Put the caret at `offset` (the end by default) and raise the keyboard.
  func focus(at offset: Int? = nil) {
    setMode(.live)
    let length = textView.textStorage.length
    textView.selectedRange = NSRange(location: min(offset ?? length, length), length: 0)
    textView.becomeFirstResponder()
    textView.scrollRangeToVisible(textView.selectedRange)
  }

  /// "rename": the title field takes the keyboard with its text selected.
  func beginRename() {
    textView.titleField.isUserInteractionEnabled = true
    textView.titleField.becomeFirstResponder()
    textView.titleField.selectAll(nil)
  }

  func dismissKeyboard() {
    textView.titleField.resignFirstResponder()
    textView.resignFirstResponder()
  }

  var isEditing: Bool { textView.isFirstResponder || textView.titleField.isFirstResponder }

  /// "find in note": the system's find bar over the text.
  func find() {
    textView.findInteraction?.presentFindNavigator(showingReplace: false)
  }

  /// Where the reader was: the selection and the scroll offset.
  var position: (selection: NSRange, scroll: CGFloat) {
    get { (textView.selectedRange, textView.contentOffset.y) }
    set {
      let length = textView.textStorage.length
      textView.selectedRange = NSRange(location: min(newValue.selection.location, length), length: 0)
      textView.layoutIfNeeded()
      let limit = max(0, textView.contentSize.height - textView.bounds.height)
      textView.contentOffset.y = min(max(0, newValue.scroll), limit)
    }
  }

  /// Scroll so the text at `offset` (UTF-16) is at the top (a search hit, a heading link).
  func jump(to offset: Int) {
    let length = textView.textStorage.length
    let at = min(max(0, offset), length)
    textView.layoutIfNeeded()
    let glyph = textView.layoutManager.glyphIndexForCharacter(at: min(at, max(0, length - 1)))
    let rect = textView.layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
    let limit = max(0, textView.contentSize.height - textView.bounds.height)
    textView.contentOffset.y = min(limit, max(0, rect.minY + textView.textContainerInset.top - 12))
    if mode == .live { textView.selectedRange = NSRange(location: at, length: 0) }
  }

  // MARK: - Commands

  func run(_ command: EditorCommand) {
    guard mode == .live else { return }
    if !textView.isFirstResponder { textView.becomeFirstResponder() }
    let text = textView.textStorage.string as NSString
    let selection = textView.selectedRange
    switch command {
    case .undo: textView.undoManager?.undo()
    case .redo: textView.undoManager?.redo()
    case .bold: apply(EditorCommands.wrap(text, selection: selection, before: "**"))
    case .italic: apply(EditorCommands.italic(text, selection: selection))
    case .link: apply(EditorCommands.wikiLink(text, selection: selection))
    case .bullet: apply(EditorCommands.bullet(text, selection: selection))
    case .heading: apply(EditorCommands.prefixLines(text, selection: selection, prefix: "## "))
    case .task: if let edit = EditorCommands.toggleTask(text, selection: selection) { apply(edit) }
    }
  }

  /// Put `text` in place of the selection (an imported attachment's embed),
  /// the caret after it. Editing only.
  func insert(_ text: String) {
    guard mode == .live else { return }
    let length = textView.textStorage.length
    let selection = textView.selectedRange.location == NSNotFound ? NSRange(location: length, length: 0) : textView.selectedRange
    let end = selection.location + (text as NSString).length
    apply(TextEdit(replacements: [.init(range: selection, text: text)], selection: NSRange(location: end, length: 0)))
  }

  /// Apply an edit through the text view, so the keyboard's undo covers it as one step.
  private func apply(_ edit: TextEdit) {
    if textView.isEditable {
      textView.undoManager?.beginUndoGrouping()
      for replacement in edit.replacements.reversed() {
        guard let start = textView.position(from: textView.beginningOfDocument, offset: replacement.range.location),
              let end = textView.position(from: start, offset: replacement.range.length),
              let range = textView.textRange(from: start, to: end) else { continue }
        textView.replace(range, withText: replacement.text)
      }
      textView.undoManager?.endUndoGrouping()
    } else {
      // Reading view (a ticked box): the text view takes no input, so write to the storage.
      let storage = textView.textStorage
      storage.beginEditing()
      for replacement in edit.replacements.reversed() { storage.replaceCharacters(in: replacement.range, with: replacement.text) }
      storage.endEditing()
    }
    if edit.selection.location != NSNotFound, textView.isEditable {
      textView.selectedRange = NSRange(location: min(edit.selection.location, textView.textStorage.length), length: min(edit.selection.length, max(0, textView.textStorage.length - edit.selection.location)))
    }
    scheduleChange()
  }

  /// Tell the screen which formats the caret is in, when that changed.
  private func reportFormatState() {
    let next = EditorCommands.state(textView.textStorage.string as NSString, selection: textView.selectedRange)
    guard next != formatState else { return }
    formatState = next
    onFormatState(next)
  }

  /// The selection is a range, not just a caret (the pill stays up while one is held).
  var hasSelection: Bool { textView.selectedRange.length > 0 }

  // MARK: - Styling

  private func restyleAll() {
    let storage = textView.textStorage
    styling = true
    storage.beginEditing()
    styler.style(storage, range: NSRange(location: 0, length: storage.length), reveal: revealed)
    storage.endEditing()
    styling = false
    textView.typingAttributes = styler.baseAttributes
  }

  /// The lines the selection touches, while the body is being edited.
  private func currentReveal() -> [NSRange] {
    guard mode == .live, textView.isFirstResponder else { return [] }
    let text = textView.textStorage.string as NSString
    let selection = textView.selectedRange
    guard selection.location != NSNotFound, selection.location <= text.length else { return [] }
    return [text.lineRange(for: NSRange(location: selection.location, length: min(selection.length, text.length - selection.location)))]
  }

  /// Show the marks on the caret's line and hide them on the line it left.
  private func updateReveal() {
    guard !styling, textView.markedTextRange == nil else { return }
    let next = currentReveal()
    guard next != revealed else { return }
    let storage = textView.textStorage
    let stale = revealed
    revealed = next
    styling = true
    storage.beginEditing()
    for range in stale + next where range.location <= storage.length {
      styler.style(storage, range: NSRange(location: range.location, length: min(range.length, storage.length - range.location)), reveal: next)
    }
    storage.endEditing()
    styling = false
    textView.typingAttributes = styler.baseAttributes
  }

  nonisolated func textStorage(_ textStorage: NSTextStorage, didProcessEditing editedMask: NSTextStorage.EditActions, range editedRange: NSRange, changeInLength delta: Int) {
    MainActor.assumeIsolated {
      // `load` / `receive` style the whole text themselves, once.
      guard editedMask.contains(.editedCharacters), !styling, !loading else { return }
      // While an input method is composing, leave its marked text alone and style once it commits.
      if textView.markedTextRange != nil { pendingRestyle = true; return }
      let text = textStorage.string as NSString
      // The caret is in what was just typed: that line shows its marks.
      if mode == .live, textView.isFirstResponder, !loading {
        let end = min(NSMaxRange(editedRange), text.length)
        revealed = [text.lineRange(for: NSRange(location: end, length: 0))]
      }
      styling = true
      styler.style(textStorage, range: editedRange, reveal: revealed)
      styling = false
      if !loading { scheduleChange() }
    }
  }

  /// One change report per run-loop turn, after the storage has settled.
  private func scheduleChange() {
    guard !changeScheduled else { return }
    changeScheduled = true
    DispatchQueue.main.async { [weak self] in
      guard let self else { return }
      self.changeScheduled = false
      self.reportFormatState()
      self.onChange(self.text)
    }
  }

  // MARK: - UITextViewDelegate

  func textViewDidChange(_ textView: UITextView) {
    if pendingRestyle, textView.markedTextRange == nil {
      pendingRestyle = false
      restyleAll()
      scheduleChange()
    }
  }

  func textViewDidChangeSelection(_ textView: UITextView) {
    updateReveal()
    reportFormatState()
    if textView.markedTextRange == nil { textView.typingAttributes = styler.baseAttributes }
  }

  func textViewDidBeginEditing(_ textView: UITextView) {
    updateReveal()
    onEditingChange(true)
  }

  func textViewDidEndEditing(_ textView: UITextView) {
    updateReveal()
    onEditingChange(isEditing)
  }

  func textView(_ textView: UITextView, shouldChangeTextIn range: NSRange, replacementText text: String) -> Bool {
    guard text == "\n", textView.markedTextRange == nil,
          let edit = EditorCommands.newline(textView.textStorage.string as NSString, selection: range) else { return true }
    apply(edit)
    return false
  }

  func scrollViewDidScroll(_ scrollView: UIScrollView) {
    // The title is under the header once its field has scrolled past it.
    let hidden = scrollView.contentOffset.y > NoteTextView.titleTop + NoteTextView.titleHeight - 8
    if hidden != titleHidden {
      titleHidden = hidden
      onTitleHidden(hidden)
    }
  }

  // MARK: - Title

  func textFieldDidBeginEditing(_ textField: UITextField) { onEditingChange(true) }

  func textFieldDidEndEditing(_ textField: UITextField) {
    onEditingChange(isEditing)
    let title = textField.text ?? ""
    if title != committedTitle { onRename(title) }
  }

  func textFieldShouldReturn(_ textField: UITextField) -> Bool {
    textField.resignFirstResponder()
    return false
  }

  // MARK: - Taps: task boxes, links, double tap to edit

  private enum TapTarget {
    case checkbox(bracket: Int)
    case link(String)
    case wiki(String)
  }

  private func target(at point: CGPoint) -> TapTarget? {
    let layout = textView.markdownLayout
    let storage = textView.textStorage
    guard storage.length > 0 else { return nil }
    let inContainer = CGPoint(x: point.x - textView.textContainerInset.left, y: point.y - textView.textContainerInset.top)
    let glyph = layout.glyphIndex(for: inContainer, in: textView.textContainer)
    let index = layout.characterIndexForGlyph(at: glyph)
    let line = (storage.string as NSString).lineRange(for: NSRange(location: index, length: 0))

    // A box is small: any touch within a comfortable margin of it counts.
    var hit: TapTarget?
    storage.enumerateAttribute(.ravenCheckbox, in: line, options: []) { value, range, stop in
      guard value != nil, let rect = layout.checkboxRect(forCharacterAt: range.location, in: textView.textContainer) else { return }
      if rect.insetBy(dx: -12, dy: -10).contains(inContainer) {
        hit = .checkbox(bracket: range.location)
        stop.pointee = true
      }
    }
    if let hit { return hit }
    // Links and pictures follow in reading view, and in the live view while the keyboard is down;
    // with the keyboard up a tap places the caret.
    guard mode == .read || !textView.isFirstResponder else { return nil }
    // A picture is tapped anywhere on it (its characters take no room).
    storage.enumerateAttribute(.ravenImage, in: line, options: []) { value, range, stop in
      guard let embed = value as? EmbedImage, let rect = layout.imageRect(forCharacterAt: range.location), rect.contains(inContainer) else { return }
      hit = .link(embed.url)
      stop.pointee = true
    }
    if let hit { return hit }
    // A link only counts where its text is drawn, not in the empty space after a line.
    let bounds = layout.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: textView.textContainer)
    guard bounds.insetBy(dx: -4, dy: -4).contains(inContainer) else { return nil }
    if let target = storage.attribute(.ravenWiki, at: index, effectiveRange: nil) as? String { return .wiki(target) }
    if let url = storage.attribute(.ravenLink, at: index, effectiveRange: nil) as? String { return .link(url) }
    return nil
  }

  nonisolated func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
    MainActor.assumeIsolated {
      let point = gestureRecognizer.location(in: textView)
      if gestureRecognizer.name == "raven.double" { return mode == .read && target(at: point) == nil }
      return target(at: point) != nil
    }
  }

  nonisolated func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }

  /// A touch on a box or a link is ours alone (ticking a box must not also
  /// move the caret onto its line), and so is the double tap that starts
  /// editing from reading view (rather than selecting a word).
  private func claims(_ tap: UIGestureRecognizer) -> Bool {
    if target(at: tap.location(in: textView)) != nil { return true }
    return mode == .read && (tap as? UITapGestureRecognizer)?.numberOfTapsRequired == 2
  }

  @objc private func tapped(_ recognizer: UITapGestureRecognizer) {
    guard recognizer.state == .ended, let target = target(at: recognizer.location(in: textView)) else { return }
    switch target {
    case .checkbox(let bracket):
      guard let edit = EditorCommands.flipTask(textView.textStorage.string as NSString, bracket: bracket) else { return }
      UIImpactFeedbackGenerator(style: .light).impactOccurred()
      apply(edit)
    case .link(let url): onOpenLink(url)
    case .wiki(let target): onOpenWiki(target)
    }
  }

  @objc private func doubleTapped(_ recognizer: UITapGestureRecognizer) {
    guard recognizer.state == .ended, mode == .read else { return }
    onRequestEdit()
    // Editing starts where the reader pointed.
    let point = recognizer.location(in: textView)
    if let position = textView.closestPosition(to: point) {
      focus(at: textView.offset(from: textView.beginningOfDocument, to: position))
    }
  }
}
