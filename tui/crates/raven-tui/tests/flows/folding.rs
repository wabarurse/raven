//! Folding (E12) with vim's keys (v2 §1.3, V5): `zc` / `zo` / `za` at the cursor, `zM` / `zR`
//! everywhere, `j` / `k` step over a closed fold; the gutter's `▸` / `▾` and the `…` after a
//! folded line answer the mouse as before (`foldGutter` and the placeholder of
//! `@codemirror/language`).

use crate::support::Harness;

const NOTE_TEXT: &str =
    "# Plan\n\nfirst point\n\n## Detail\n\n- item\n    - nested\n- other\n\n# Later\n\nthe end";

fn harness() -> Harness {
    let mut harness = Harness::with_notes(120, 40, &[("Folds", NOTE_TEXT)]);
    harness.open("Folds");
    harness
}

fn folds(harness: &Harness) -> usize {
    harness.app.note.as_ref().expect("a note is open").editor.folds().len()
}

#[test]
fn the_fold_keys_fold_and_unfold_at_the_cursor_and_everywhere() {
    let mut harness = harness();
    // `zc` on "# Plan": its section is hidden, `…` follows it, `▸` marks it.
    harness.vim("zc");
    assert_eq!(folds(&harness), 1);
    let screen = harness.screen();
    assert!(screen.contains("▸ # Plan …"), "{screen}");
    assert!(!screen.contains("first point") && !screen.contains("Detail"), "{screen}");
    assert!(screen.contains("Later"), "{screen}");
    // `zo` opens it again; `za` toggles.
    harness.vim("zo");
    assert_eq!(folds(&harness), 0);
    assert!(harness.screen().contains("first point"));
    harness.vim("za");
    assert_eq!(folds(&harness), 1);
    harness.vim("za");
    assert_eq!(folds(&harness), 0);

    // `zM` folds both top-level sections; `zR` opens everything.
    harness.vim("zM");
    assert_eq!(folds(&harness), 2);
    let screen = harness.screen();
    assert!(screen.contains("Later …") && !screen.contains("the end"), "{screen}");
    harness.vim("zR");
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
fn j_steps_over_a_closed_fold_and_a_search_into_it_opens_it() {
    let mut harness = harness();
    harness.vim("zc");
    harness.vim("j");
    // `j` from "# Plan" lands on the blank line before "# Later", past the hidden lines.
    assert_eq!(harness.cursor_line(), 9);
    assert_eq!(folds(&harness), 1);
    harness.vim("k");
    assert_eq!(harness.cursor_line(), 0);
    assert_eq!(folds(&harness), 1, "k comes back onto the folded line, still folded");
    // A search goes into the fold: it opens.
    harness.vim("/nested<CR>");
    assert_eq!(folds(&harness), 0);
    assert_eq!(harness.cursor_line(), 7);
}
