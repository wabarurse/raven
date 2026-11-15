use crate::{NOTES, snapshot_at_both_sizes};

#[test]
fn a_note_in_live_preview_with_wrapped_lines() {
    snapshot_at_both_sizes("note_wrapped", NOTES, |harness| harness.open("reading list"));
}

#[test]
fn the_same_note_in_source_mode() {
    snapshot_at_both_sizes("note_source", NOTES, |harness| {
        harness.open("reading list");
        harness.ex("set raw");
    });
}

#[test]
fn a_selection_across_wide_characters() {
    snapshot_at_both_sizes("note_selection", NOTES, |harness| {
        harness.open("groceries");
        // Visual mode from the end of the note, two lines up.
        harness.vim("G$vkk");
    });
}
#[test]
fn a_new_note() {
    snapshot_at_both_sizes("note_new", NOTES, |harness| harness.new_note());
}
