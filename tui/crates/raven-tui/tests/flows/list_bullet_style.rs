//! `desktop/e2e/list-bullet-style.spec.ts`: bullets alternate solid and hollow with each level
//! of nesting — top level solid, one tab in hollow, two tabs in solid again.

use crossterm::event::{KeyCode, KeyModifiers};

use crate::support::Harness;

/// The glyph drawn in front of the item whose text holds `token`.
fn bullet(harness: &mut Harness, token: &str) -> char {
    let rows = harness.editor_rows();
    let row = rows
        .iter()
        .find(|row| row.contains(token))
        .unwrap_or_else(|| panic!("no row holds {token}: {rows:?}"));
    row.trim_start().chars().next().expect("a marker")
}

#[test]
fn bullets_alternate_solid_and_hollow_with_each_level_of_nesting() {
    let mut harness = Harness::new(120, 40);
    harness.type_text("+");
    // Enter continues the list at the same indentation, so each Tab nests one level deeper.
    for depth in 0..4 {
        if depth > 0 {
            harness.key(KeyCode::Enter);
            harness.key(KeyCode::Tab);
            harness.type_text(&format!("depth{depth}-x"));
        } else {
            harness.type_text("- depth0-x");
        }
    }
    harness.key(KeyCode::Enter);
    harness.type_text("cursor line"); // park the caret here so the four bullets above are drawn
    harness.chord(KeyCode::BackTab, KeyModifiers::SHIFT);
    assert_eq!(
        harness.text(),
        "- depth0-x\n    - depth1-x\n        - depth2-x\n            - depth3-x\n        - cursor line"
    );

    let glyphs: Vec<char> = (0..4).map(|depth| bullet(&mut harness, &format!("depth{depth}-x"))).collect();
    assert_eq!(glyphs, ['•', '◦', '•', '◦']);
    // The same cell either way, so the text after the bullet does not shift.
    let rows = harness.editor_rows();
    assert_eq!(rows[1], "    ◦ depth1-x");
    assert_eq!(rows[2], "        • depth2-x");
    // Both are drawn in the list-marker colour.
    let (solid_x, solid_y) = harness.cell_of("• depth0");
    let (hollow_x, hollow_y) = harness.cell_of("◦ depth1");
    assert_eq!(harness.style_at(solid_x, solid_y).fg, harness.style_at(hollow_x, hollow_y).fg);
    assert_eq!(harness.style_at(solid_x, solid_y).fg, Some(harness.app.theme.muted));

    // Un-nesting a hollow bullet makes it solid.
    let (x, y) = harness.cell_of("depth1-x");
    harness.click(x, y);
    harness.chord(KeyCode::BackTab, KeyModifiers::SHIFT);
    let (x, y) = harness.cell_of("cursor line");
    harness.click(x, y);
    assert_eq!(bullet(&mut harness, "depth1-x"), '•');
}

#[test]
fn depth_counts_lists_not_spaces_and_numbered_lists_count_too() {
    let text = "- a\n  - two spaces in\n    - four\n1. one\n   - under a number\n      1. numbered again\n         - deepest\nend";
    let mut harness = Harness::with_notes(100, 30, &[("lists", text)]);
    harness.open("lists");
    harness.chord(KeyCode::End, KeyModifiers::CONTROL);
    assert_eq!(
        harness.editor_rows(),
        [
            "• a",
            "  ◦ two spaces in",
            "    • four",
            "1. one",
            "   ◦ under a number",
            "      1. numbered again",
            "         ◦ deepest",
            "end",
        ]
    );
}
