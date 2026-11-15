//! `desktop/e2e/task-checkbox.spec.ts` (WAB-122): Ctrl-L makes a `- [ ]` checkbox, and the box
//! toggles on a click.

use crate::support::Harness;

#[test]
fn ctrl_l_creates_a_checkbox_that_toggles_on_click() {
    let mut harness = Harness::new(120, 40);
    harness.new_note();
    harness.type_text("buy milk");
    harness.ctrl('l');

    // One box, unchecked, on the line the caret is on — the box shows there too.
    assert!(harness.screen().contains("buy milk"));
    assert_eq!(harness.count("☐"), 1);
    assert_eq!(harness.count("☑"), 0);
    assert_eq!(harness.editor_rows(), ["- ☐ buy milk"]);
    assert_eq!(harness.text(), "- [ ] buy milk");

    let caret = harness.caret();
    let (x, y) = harness.cell_of("☐");
    harness.click(x, y);
    assert_eq!((harness.count("☑"), harness.count("☐")), (1, 0));
    assert_eq!(harness.caret(), caret, "the click toggles the box and leaves the caret alone");
    // Straight away, on the same cell: a second click is a second toggle, not a double click.
    let (x, y) = harness.cell_of("☑");
    harness.click(x, y);
    assert_eq!((harness.count("☑"), harness.count("☐")), (0, 1));

    harness.advance(1000);
    assert_eq!(harness.stored("new note (1)").as_deref(), Some("- [ ] buy milk"));

    // Back in the text, the shortcut checks the box.
    let (x, y) = harness.cell_of("milk");
    harness.click(x, y);
    harness.ctrl('l');
    assert_eq!(harness.count("☑"), 1);
    harness.advance(1000);
    assert_eq!(harness.stored("new note (1)").as_deref(), Some("- [x] buy milk"));
}

#[test]
fn the_box_is_drawn_and_clickable_and_ctrl_l_ticks_it() {
    let mut harness =
        Harness::with_notes(100, 30, &[("list", "- [ ] one\n- [x] two\n    - [ ] three\ntail")]);
    harness.open("list");
    // The caret is on the first line; the other two are rendered: the box stands for the bullet.
    assert_eq!(harness.editor_rows(), ["- ☐ one", "☑ two", "    ☐ three", "tail"]);
    let (x, y) = harness.cell_of("☑");
    harness.click(x, y);
    assert_eq!(harness.text(), "- [ ] one\n- [ ] two\n    - [ ] three\ntail");
    let (x, y) = harness.cell_of("☐ three");
    harness.click(x, y);
    assert_eq!(harness.text(), "- [ ] one\n- [ ] two\n    - [x] three\ntail");

    // The cursor's own line keeps its box too, and Ctrl-L ticks it from the keyboard.
    harness.vim("gg");
    let (x, y) = harness.cell_of("☐ one");
    harness.click(x, y);
    assert_eq!(harness.text(), "- [x] one\n- [ ] two\n    - [x] three\ntail");
    harness.ctrl('l');
    assert_eq!(harness.text(), "- [ ] one\n- [ ] two\n    - [x] three\ntail");

    // `:set raw` has brackets, not boxes.
    harness.ex("set raw");
    assert_eq!(harness.count("☐") + harness.count("☑"), 0);
    assert!(harness.screen().contains("- [ ] one") && harness.screen().contains("- [x] three"));
}

#[test]
fn the_shortcut_on_several_lines_adds_boxes_then_checks_them_all() {
    let mut harness = Harness::new(100, 30);
    harness.new_note();
    // (Enter continues the list, so the third line's `- ` is already there.)
    harness.type_text("one\n- two\n[ ] three");
    // Ctrl-L on a Visual selection: every line of it.
    harness.vim("<Esc>ggVG<C-l>");
    assert_eq!(harness.text(), "- [ ] one\n- [ ] two\n- [ ] three");
    harness.vim("gv<C-l>");
    assert_eq!(harness.text(), "- [x] one\n- [x] two\n- [x] three");
    harness.vim("gv<C-l>");
    assert_eq!(harness.text(), "- [ ] one\n- [ ] two\n- [ ] three");
    harness.vim("u");
    assert_eq!(harness.text(), "- [x] one\n- [x] two\n- [x] three");
}
