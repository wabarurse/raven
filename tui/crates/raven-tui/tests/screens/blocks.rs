//! Phase 6's blocks on screen: links, a table, a note embed and a folded section (K1, K8, E12,
//! E14), at both sizes.

use crossterm::event::{KeyCode, KeyModifiers};
use raven_tui::screens::NOTE;

use crate::snapshot_at_both_sizes;

const BLOCKS: &[(&str, &str)] = &[
    ("Plan", "plan text with a [[Trip|link back]]\n\n- one\n- two"),
    (
        "Trip",
        "# Trip\n\nsee [[Plan]], [[Nowhere]] and [the docs](https://example.com/docs)\n\n\
         | item | count |\n| --- | ---: |\n| socks | 2 |\n| a longer item | 10 |\n\n![[Plan]]\n\n\
         ## Packing\n\n- bag\n    - straps\n- shoes\n\n## Later\n\nlater text\n",
    ),
];

fn open_trip(harness: &mut crate::support::Harness) {
    harness.open("Trip");
    harness.app.set_focus(NOTE);
    // The caret leaves the first line so that every line is rendered.
    harness.chord(KeyCode::End, KeyModifiers::CONTROL);
}

#[test]
fn links_a_table_and_a_note_embed() {
    snapshot_at_both_sizes("blocks_rendered", BLOCKS, open_trip);
}

#[test]
fn a_folded_section_and_a_cell_being_edited() {
    snapshot_at_both_sizes("blocks_folded", BLOCKS, |harness| {
        harness.open("Trip");
        harness.app.set_focus(NOTE);
        // Fold "## Packing" from the gutter, then put the caret in the cell `socks`. At 80×24
        // the page's header and two rows leave too little room: the wheel brings it up.
        if harness.find("Packing").is_none() {
            let area = harness.text_area();
            harness.mouse(crossterm::event::MouseEventKind::ScrollDown, area.x + 2, area.y + 2);
        }
        let (_, y) = harness.cell_of("Packing");
        let gutter = harness.text_area().x - 2;
        harness.click(gutter, y);
        let (x, y) = harness.cell_of("socks");
        harness.click(x + 2, y);
    });
}

/// P11: what P4 and P6 left as plain text (Appendix C, E3) — a callout's header, footnotes and
/// `#tags` — rendered, with the caret on the last line.
#[test]
fn callouts_footnotes_and_tags() {
    const NOTE_TEXT: &[(&str, &str)] = &[(
        "Marks",
        "intro for #project and #raven/tui\n\n> [!info]\n> the body of a callout\n\n\
         > [!warning]- mind the gap\n> folded on the desktop\n\na claim[^1] and more[^src].\n\n\
         [^1]: the first source\n[^src]: the second\n\nend",
    )];
    snapshot_at_both_sizes("blocks_callouts_footnotes_tags", NOTE_TEXT, |harness| {
        harness.open("Marks");
        harness.app.set_focus(NOTE);
        harness.chord(KeyCode::End, KeyModifiers::CONTROL);
    });
}
