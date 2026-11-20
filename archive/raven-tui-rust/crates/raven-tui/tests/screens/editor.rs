//! The vim editor page (v2 §1.1, §1.3, phase V5) in each mode, at both sizes: Normal, Insert
//! with the `[[` completion open, Visual, and the `:` line (the refine bar is in `refine.rs`).

use crate::{NOTES, snapshot_at_both_sizes};

const LINKED: &[(&str, &str)] = &[
    ("budget", "| item | q3 | q4 |\n| --- | --- | --- |\n| hosting | 40 | 55 |\n\ntotal: "),
    ("hosting costs", "rent the box"),
    ("hosting (old)", "the old box"),
];

#[test]
fn normal_mode() {
    snapshot_at_both_sizes("editor_normal", NOTES, |harness| {
        harness.open("groceries");
        harness.vim("jw");
    });
}

#[test]
fn insert_mode_with_the_link_completion() {
    snapshot_at_both_sizes("editor_insert_completion", LINKED, |harness| {
        harness.open("budget");
        harness.vim("GA[[hos");
    });
}

#[test]
fn visual_mode() {
    snapshot_at_both_sizes("editor_visual", NOTES, |harness| {
        harness.open("reading list");
        harness.vim("jjwvee");
    });
}

#[test]
fn the_command_line() {
    snapshot_at_both_sizes("editor_command", NOTES, |harness| {
        harness.open("reading list");
        harness.vim(":export ~/Desktop/meeting.pdf");
    });
}
