//! `desktop/e2e/list-tab.spec.ts`: Tab nests a bullet, Shift-Tab un-nests it, focus stays in the
//! editor — in Insert mode (v2 V5).

use crossterm::event::{KeyCode, KeyModifiers};
use raven_tui::screens::NOTE;

use crate::support::Harness;

#[test]
fn tab_nests_a_bullet_and_shift_tab_un_nests_it() {
    let mut harness = Harness::new(120, 40);
    harness.new_note();

    harness.type_text("plain");
    harness.key(KeyCode::Home);
    harness.key(KeyCode::Tab);
    assert_eq!(harness.text(), "    plain");
    assert_eq!(harness.app.focus, NOTE);

    // The whole line goes (`<Esc>0D`), then Insert mode again.
    harness.vim("<Esc>0DA");
    harness.type_text("- item");
    assert_eq!(harness.text(), "- item");
    harness.key(KeyCode::Tab);
    assert_eq!(harness.text(), "    - item");
    assert_eq!(harness.app.focus, NOTE);
    harness.chord(KeyCode::BackTab, KeyModifiers::SHIFT);
    assert_eq!(harness.text(), "- item");
    harness.key(KeyCode::Tab);
    harness.key(KeyCode::Tab);
    assert_eq!(harness.text(), "        - item");
    harness.chord(KeyCode::BackTab, KeyModifiers::SHIFT);
    assert_eq!(harness.text(), "    - item");

    harness.advance(1000);
    assert_eq!(harness.stored("new note (1)").as_deref(), Some("    - item"));
}
