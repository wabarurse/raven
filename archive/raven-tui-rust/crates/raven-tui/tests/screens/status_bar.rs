use raven_tui::{Event, StoreEvent};

use crate::snapshot_at_both_sizes;

#[test]
fn counts_follow_the_text() {
    snapshot_at_both_sizes("status_counts", &[], |harness| {
        harness.new_note();
        harness.type_text("three short words\nand 四 more");
    });
}

#[test]
fn a_failed_save_is_said_on_the_left() {
    snapshot_at_both_sizes("status_save_failed", &[], |harness| {
        harness.new_note();
        harness.type_text("kept");
        let id = harness.app.note.as_ref().expect("a note is open").id.clone();
        harness.event(Event::Store(StoreEvent::SaveFailed { id, seq: 0, error: "disk full".to_owned() }));
    });
}
