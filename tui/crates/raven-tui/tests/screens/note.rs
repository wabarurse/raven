use crossterm::event::{KeyCode, KeyModifiers};

use crate::{NOTES, snapshot_at_both_sizes};

#[test]
fn a_note_in_live_preview_with_wrapped_lines() {
    snapshot_at_both_sizes("note_wrapped", NOTES, |harness| harness.open("reading list"));
}

#[test]
fn the_same_note_in_source_mode() {
    snapshot_at_both_sizes("note_source", NOTES, |harness| {
        harness.open("reading list");
        harness.alt('e');
    });
}

#[test]
fn a_selection_across_wide_characters() {
    snapshot_at_both_sizes("note_selection", NOTES, |harness| {
        harness.open("groceries");
        harness.chord(KeyCode::End, KeyModifiers::CONTROL);
        harness.chord(KeyCode::Up, KeyModifiers::SHIFT);
        harness.chord(KeyCode::Up, KeyModifiers::SHIFT);
    });
}

#[test]
fn the_note_alone_when_the_explorer_is_hidden() {
    snapshot_at_both_sizes("note_explorer_hidden", NOTES, |harness| {
        harness.open("standup");
        harness.ctrl('\\');
    });
}

#[test]
fn a_new_note() {
    snapshot_at_both_sizes("note_new", NOTES, |harness| harness.ctrl('n'));
}
