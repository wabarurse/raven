//! `desktop/e2e/note-select-all.spec.ts` with the vim editor's keys (v2 §6: the desktop's Ctrl-A
//! is `ggVG`): selecting the whole note stays inside the current note, and in live preview the
//! whole selection shows its source.

use crossterm::event::KeyCode;

use crate::support::Harness;

#[test]
fn select_all_stays_inside_the_current_note() {
    let body = "first\nSecond line\nFinal line";
    let mut harness = Harness::with_notes(120, 40, &[("untouched", "other text"), ("current", body)]);
    harness.open("current");
    harness.vim("ggVG");
    assert_eq!(harness.mode(), "V-LINE");
    let editor = &harness.app.note.as_ref().expect("a note is open").editor;
    assert_eq!(editor.selected_text().as_deref(), Some(body));
    harness.vim("y");
    assert_eq!(harness.copied, [format!("{body}\n")], "a linewise yank, on the clipboard");

    // On the list the keys do nothing to the note (and the note is saved and closed).
    harness.vim("Q");
    harness.vim("ggVGx");
    harness.open("current");
    assert_eq!(harness.text(), body);

    // Back in the note, `c` replaces the selection; the other note is untouched.
    harness.vim("ggVGc");
    harness.type_text("replaced");
    harness.key(KeyCode::Esc);
    assert_eq!(harness.text(), "replaced");
    harness.advance(1000);
    assert_eq!(harness.stored("current").as_deref(), Some("replaced"));
    assert_eq!(harness.stored("untouched").as_deref(), Some("other text"));
    harness.vim("u");
    assert_eq!(harness.text(), body);
}

#[test]
fn select_all_in_live_preview_shows_the_whole_note_as_source() {
    let body = "# Title\n\n- [ ] task\n**bold**";
    let mut harness = Harness::with_notes(120, 40, &[("styled", body)]);
    harness.open("styled");
    harness.vim("ggVG");
    assert_eq!(harness.selected().as_deref(), Some(body));
    // Every line holds part of the selection, so every line shows its source (a task keeps its box).
    assert_eq!(harness.editor_rows(), ["# Title", "─", "", "- ☐ task", "**bold**"]);
    harness.vim("cx<Esc>");
    assert_eq!(harness.text(), "x");
}
