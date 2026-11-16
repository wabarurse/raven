//! Cmd+C / Cmd+X on the Visual area and the "copied" toast (owner 2026-11-16: "i also cant copy
//! the text"); the pty test `copy_paste` drives the same with the bytes Ghostty sends.

use crossterm::event::{KeyCode, KeyModifiers};

use crate::support::Harness;

#[test]
fn cmd_c_copies_the_visual_area_and_says_copied() {
    let mut harness = Harness::with_notes(80, 24, &[("note", "hello wide world")]);
    harness.open("note");
    harness.vim("<Esc>0w");
    harness.chord(KeyCode::Char('c'), KeyModifiers::SUPER);
    assert!(harness.screen().contains("select text first"), "{}", harness.screen());
    harness.vim("ve");
    assert_eq!(harness.mode(), "VISUAL");
    harness.chord(KeyCode::Char('c'), KeyModifiers::SUPER);
    assert_eq!(harness.copied.last().map(String::as_str), Some("wide"), "{:?}", harness.copied);
    assert!(harness.screen().contains("copied"), "{}", harness.screen());
    assert_eq!(harness.text(), "hello wide world");
    // A delete fills the clipboard as well but says nothing.
    harness.vim("x");
    assert!(!harness.screen().contains("copied"));
    harness.vim("yy");
    assert!(harness.screen().contains("copied"));
}
