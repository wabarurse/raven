//! Screen snapshots: each screen at 120×40 and 80×24, as text plus a dump of every styled run
//! (plan §5). A changed snapshot is a failure until reviewed: `cargo insta review`.
//!
//! One file per screen; a phase that adds a screen adds a file and a `mod` line here.

#[path = "../support/mod.rs"]
mod support;

mod attachments;
mod blocks;
mod explorer;
mod graph;
mod hnotes;
mod note;
mod palette256;
mod preview;
mod refine;
mod shell;
mod status_bar;
mod sync_pill;

use support::Harness;

/// The two sizes every screen is captured at.
pub const SIZES: [(u16, u16); 2] = [(120, 40), (80, 24)];

pub const NOTES: &[(&str, &str)] = &[
    ("groceries", "- [ ] oat milk\n- [x] coffee beans\n- [ ] 柚子 and 生姜\n"),
    (
        "reading list",
        "# reading list\n\nA long line that has to wrap somewhere before the right edge of the pane, \
         because a note is prose and prose does not stop at eighty columns; it goes on, clause \
         after clause, until the sentence is done.\n\n```rust\nfn main() {}\n```\n",
    ),
    ("standup", "yesterday: the key map\ntoday: the store thread\n"),
];

/// Sets the app up at each size and snapshots it as `<name>@<width>x<height>`.
pub fn snapshot_at_both_sizes(name: &str, notes: &[(&str, &str)], arrange: impl Fn(&mut Harness)) {
    for (width, height) in SIZES {
        let mut harness = Harness::with_notes(width, height, notes);
        arrange(&mut harness);
        insta::assert_snapshot!(format!("{name}@{width}x{height}"), harness.snapshot());
    }
}
