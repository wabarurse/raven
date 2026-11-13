use crossterm::event::KeyCode;

use crate::{NOTES, snapshot_at_both_sizes};

#[test]
fn an_empty_data_dir() {
    snapshot_at_both_sizes("explorer_empty", &[], |_| {});
}

#[test]
fn the_list_with_nothing_open() {
    snapshot_at_both_sizes("explorer_list", NOTES, |harness| {
        harness.key(KeyCode::Down);
    });
}

#[test]
fn more_notes_than_rows() {
    let titles: Vec<String> = (1..=60).map(|n| format!("note {n:02}")).collect();
    let notes: Vec<(&str, &str)> = titles.iter().map(|title| (title.as_str(), "")).collect();
    snapshot_at_both_sizes("explorer_scrolled", &notes, |harness| {
        harness.key(KeyCode::End);
    });
}
