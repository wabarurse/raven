//! Folding (E12). No desktop spec covers it; these follow `foldKeymap`, `foldGutter` and the
//! placeholder of `@codemirror/language` as `surface.ts` installs them: Ctrl-Shift-[ / ] fold
//! and unfold at the caret, Ctrl-Alt-[ / ] fold and unfold everything (Alt-{ / Alt-} and
//! Alt-( / Alt-) on a legacy terminal), a click beside a line folds it, a click on `…` unfolds.

use crossterm::event::{KeyCode, KeyModifiers};
use raven_tui::screens::NOTE;

use crate::support::Harness;

const NOTE_TEXT: &str =
    "# Plan\n\nfirst point\n\n## Detail\n\n- item\n    - nested\n- other\n\n# Later\n\nthe end";

fn harness() -> Harness {
    let mut harness = Harness::with_notes(120, 40, &[("Folds", NOTE_TEXT)]);
    harness.open("Folds");
    harness.app.set_focus(NOTE);
    harness
}

fn folds(harness: &Harness) -> usize {
    harness.app.note.as_ref().expect("a note is open").editor.folds().len()
}

#[test]
fn the_fold_keys_fold_and_unfold_at_the_caret_and_everywhere() {
    let mut harness = harness();
    // Ctrl-Shift-[ on "# Plan": its section is hidden, `…` follows it, `▸` marks it.
    harness.chord(KeyCode::Char('['), KeyModifiers::CONTROL | KeyModifiers::SHIFT);
    assert_eq!(folds(&harness), 1);
    let screen = harness.screen();
    assert!(screen.contains("▸ # Plan …"), "{screen}");
    assert!(!screen.contains("first point") && !screen.contains("Detail"), "{screen}");
    assert!(screen.contains("Later"), "{screen}");
    // Ctrl-Shift-] opens it again.
    harness.chord(KeyCode::Char(']'), KeyModifiers::CONTROL | KeyModifiers::SHIFT);
    assert_eq!(folds(&harness), 0);
    assert!(harness.screen().contains("first point"));

    // Ctrl-Alt-[ folds both top-level sections; Ctrl-Alt-] opens everything.
    harness.chord(KeyCode::Char('['), KeyModifiers::CONTROL | KeyModifiers::ALT);
    assert_eq!(folds(&harness), 2);
    let screen = harness.screen();
    assert!(screen.contains("Later …") && !screen.contains("the end"), "{screen}");
    harness.chord(KeyCode::Char(']'), KeyModifiers::CONTROL | KeyModifiers::ALT);
    assert_eq!(folds(&harness), 0);
}

#[test]
fn a_legacy_terminal_folds_with_alt_and_the_shifted_brackets() {
    let mut harness = harness();
    harness.alt('{');
    assert_eq!(folds(&harness), 1);
    harness.alt('}');
    assert_eq!(folds(&harness), 0);
    harness.alt('(');
    assert_eq!(folds(&harness), 2);
    harness.alt(')');
    assert_eq!(folds(&harness), 0);
    // Alt-- and Alt-= stay the embed's size keys (M6): no fold.
    harness.alt('-');
    harness.alt('=');
    assert_eq!(folds(&harness), 0);
}

#[test]
fn the_gutter_folds_a_list_item_and_the_ellipsis_unfolds_it() {
    let mut harness = harness();
    let text = harness.text_area();
    let (_, y) = harness.cell_of("item");
    harness.click(text.x - 2, y);
    assert_eq!(folds(&harness), 1);
    let screen = harness.screen();
    assert!(!screen.contains("nested"), "{screen}");
    assert!(screen.contains("other"), "{screen}");
    let (x, y) = harness.cell_of("…");
    harness.click(x, y);
    assert_eq!(folds(&harness), 0);
    assert!(harness.screen().contains("nested"));
}

#[test]
fn the_caret_skips_a_fold_and_arriving_inside_unfolds() {
    let mut harness = harness();
    harness.alt('{');
    harness.key(KeyCode::Down);
    // Down from "# Plan" lands on the blank line before "# Later", past the hidden lines.
    let text = harness.text();
    assert_eq!(harness.caret(), text.find("# Later").unwrap() - 1);
    assert_eq!(folds(&harness), 1);
    // Find goes into the fold: it opens.
    harness.ctrl('f');
    harness.type_text("nested");
    harness.key(KeyCode::Enter);
    assert_eq!(folds(&harness), 0);
}
