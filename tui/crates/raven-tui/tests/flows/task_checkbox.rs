//! `desktop/e2e/task-checkbox.spec.ts` (WAB-122): Ctrl-L makes a `- [ ]` checkbox, and the box
//! toggles on a click.

use raven_core::editor::Mode;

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
fn the_box_is_drawn_and_clickable_on_rendered_lines_and_while_reading() {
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

    // Reading view: nothing can be typed, but a box can still be ticked (as on the desktop).
    harness.run_command("note.toggle_reading");
    assert_eq!(harness.app.note.as_ref().expect("open").editor.mode(), Mode::Reading);
    harness.type_text("ignored");
    let (x, y) = harness.cell_of("☐ one");
    harness.click(x, y);
    assert_eq!(harness.text(), "- [x] one\n- [ ] two\n    - [x] three\ntail");

    // Source mode has brackets, not boxes.
    harness.run_command("note.toggle_reading");
    harness.alt('e');
    assert_eq!(harness.count("☐") + harness.count("☑"), 0);
    assert!(harness.screen().contains("- [x] one"));
}

#[test]
fn the_shortcut_on_several_lines_adds_boxes_then_checks_them_all() {
    let mut harness = Harness::new(100, 30);
    harness.new_note();
    // (Enter continues the list, so the third line's `- ` is already there.)
    harness.type_text("one\n- two\n[ ] three");
    harness.ctrl('a');
    harness.ctrl('l');
    assert_eq!(harness.text(), "- [ ] one\n- [ ] two\n- [ ] three");
    harness.ctrl('l');
    assert_eq!(harness.text(), "- [x] one\n- [x] two\n- [x] three");
    harness.ctrl('l');
    assert_eq!(harness.text(), "- [ ] one\n- [ ] two\n- [ ] three");
    harness.ctrl('z');
    assert_eq!(harness.text(), "- [x] one\n- [x] two\n- [x] three");
}
