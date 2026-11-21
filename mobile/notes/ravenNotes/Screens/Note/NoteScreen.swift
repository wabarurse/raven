import SwiftUI

/// One note on the phone (NoteScreen.svelte). Phase 1 shows it read-only: the
/// header with back, the title, and the Markdown as stored. The native editor
/// (live-styled Markdown, reading toggle, formatting bar, actions sheet)
/// replaces the body in phase 2 (plan 2026-11-21-raven-notes-swift).
struct NoteScreen: View {
  @EnvironmentObject private var app: AppModel
  @Environment(\.dismiss) private var dismiss
  let id: String

  var body: some View {
    VStack(spacing: 0) {
      ScreenHeader {
        BackButton(label: "notes", accessibilityLabel: "back to notes") { dismiss() }
      } center: {
        Color.clear
      } trailing: {
        Color.clear.frame(width: 44, height: 44)
      }
      if let note = app.note(id) {
        ScrollView {
          VStack(alignment: .leading, spacing: 12) {
            Text(note.title).font(.system(size: 26, weight: .bold)).foregroundStyle(Theme.text)
              .accessibilityIdentifier("note-title")
            Text(note.content).font(.system(size: 16)).foregroundStyle(Theme.text).lineSpacing(4)
              .textSelection(.enabled)
              .accessibilityIdentifier("note-body")
          }
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(.horizontal, 20).padding(.vertical, 20)
        }
      } else {
        VStack(spacing: 16) {
          Text("this note is in trash or is unavailable.").font(Type.empty).foregroundStyle(Theme.muted)
          TextButton(title: "back to notes") { dismiss() }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
      }
    }
    .background(Theme.bg)
  }
}
