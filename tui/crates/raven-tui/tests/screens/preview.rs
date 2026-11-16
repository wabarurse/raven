//! Live preview (plan §4): one note holding every kind of markup phase 4 renders, in each of
//! the three modes, with the toolbar and the find bar, and with a selection across rendered lines.

use crossterm::event::{KeyCode, KeyModifiers};

use crate::snapshot_at_both_sizes;

const MARKUP: &[(&str, &str)] = &[(
    "markup",
    "# First heading\n\
     ## Second heading\n\
     ### Third\n\
     \n\
     Plain text with **bold**, *italic*, ~~struck~~, `inline code`, ==highlight==, %%a comment%% and a [web link](https://example.com), plus [[Wiki Link|an alias]] and 日本語 to wrap the line.\n\
     \n\
     - bullet one\n\
     \x20   - nested bullet that is long enough to wrap around the right edge of a narrow pane, to show its hanging indent\n\
     \x20       - third level\n\
     1. numbered\n\
     - [ ] open task\n\
     - [x] done task\n\
     \n\
     > a quote that says something worth quoting\n\
     \n\
     ---\n\
     \n\
     ```rust\n\
     fn main() {\n\
     \x20   println!(\"hi\"); // comment\n\
     }\n\
     ```\n\
     \n\
     last line\n",
)];

#[test]
fn every_markup_in_live_preview_with_the_caret_on_the_paragraph() {
    snapshot_at_both_sizes("preview_live", MARKUP, |harness| {
        harness.open("markup");
        for _ in 0..4 {
            harness.key(KeyCode::Down);
        }
    });
}

#[test]
fn every_markup_in_source_mode() {
    snapshot_at_both_sizes("preview_source", MARKUP, |harness| {
        harness.open("markup");
        harness.ex("set raw");
    });
}

#[test]
fn the_caret_inside_a_code_block_shows_its_fences() {
    snapshot_at_both_sizes("preview_code_block", MARKUP, |harness| {
        harness.open("markup");
        harness.chord(KeyCode::End, KeyModifiers::CONTROL);
        for _ in 0..4 {
            harness.key(KeyCode::Up);
        }
    });
}

#[test]
fn a_selection_across_rendered_lines_shows_their_source() {
    snapshot_at_both_sizes("preview_selection", MARKUP, |harness| {
        harness.open("markup");
        // Seven lines down (`7j`: by line; ↓ alone steps one screen row).
        harness.vim("7j");
        // Visual mode over five more lines: every line it touches shows its source (v2 §2).
        harness.vim("v5j");
    });
}

#[test]
fn the_search_line_of_the_editor() {
    snapshot_at_both_sizes("preview_search", MARKUP, |harness| {
        harness.open("markup");
        harness.vim("/bullet<CR>/item");
    });
}
