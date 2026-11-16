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
        // Visual mode from the end of the note, two lines up (`2k`: a count goes by line; a
        // bare `k` steps one screen row).
        harness.vim("G$v2k");
    });
}
#[test]
fn a_new_note() {
    snapshot_at_both_sizes("note_new", NOTES, |harness| harness.new_note());
}

/// Owner 2026-11-16: `S` on the editor, the share settings over the note (a private note: no
/// "open in browser"), the lock in the header.
#[test]
fn the_share_settings_of_a_private_note() {
    snapshot_at_both_sizes("note_share", NOTES, |harness| {
        harness.open("reading list");
        harness.vim("S");
    });
}

/// Owner 2026-11-16: the three heading levels styled apart where text is not sized (the style
/// rows of the dump: `#` bold, accent, underlined; `##` bold, accent; `###` bold).
#[test]
fn three_heading_levels_without_sized_text() {
    const HEADINGS: &[(&str, &str)] = &[("levels", "# One\n## Two\n### Three\nbody")];
    snapshot_at_both_sizes("note_heading_levels", HEADINGS, |harness| {
        harness.open("levels");
        harness.vim("G");
    });
}
