//! Live preview end to end (W6, W8, E1–E4, E10, E11): the modes and their switch, the
//! formatting keys and toolbar, code fences, and find — through the real `App`.

use crossterm::event::{KeyCode, KeyModifiers};
use raven_core::editor::Mode;
use raven_tui::screens::{FIND, NOTE, note, toolbar};
use serde_json::json;

use crate::support::Harness;

const NOTE_TEXT: &str = "# Plans\n\nSome **bold** text and a [link](https://x.y).\n\n- first\n    - second\n- [ ] todo\n\n> a quote\n\n```rust\nlet x = 1;\n```\n\nend";

fn mode(harness: &Harness) -> Mode {
    harness.app.note.as_ref().expect("a note is open").editor.mode()
}

#[test]
fn a_note_opens_in_live_preview_and_the_caret_line_shows_its_source() {
    let mut harness = Harness::with_notes(120, 40, &[("plans", NOTE_TEXT)]);
    harness.open("plans");
    assert_eq!(mode(&harness), Mode::Live);
    assert!(harness.screen().contains("live preview"));
    assert_eq!(
        harness.editor_rows(),
        [
            "# Plans",
            "─",
            "",
            "Some bold text and a link.",
            "",
            "• first",
            "    ◦ second",
            "☐ todo",
            "",
            "▎ a quote",
            "",
            "",
            "let x = 1;",
            "",
            "",
            "end",
        ]
    );
    // Walk down: each line shows its source while the caret is on it, and renders again after.
    harness.key(KeyCode::Down);
    harness.key(KeyCode::Down);
    let rows = harness.editor_rows();
    assert_eq!(rows[0], "Plans");
    assert_eq!(rows[3], "Some **bold** text and a [link](https://x.y).");
    harness.key(KeyCode::Down);
    harness.key(KeyCode::Down);
    let rows = harness.editor_rows();
    assert_eq!(rows[3], "Some bold text and a link.");
    assert_eq!(rows[5], "- first");
    // Typing on a revealed line edits the source; leaving it renders the result.
    harness.key(KeyCode::End);
    harness.type_text(" *item*");
    harness.key(KeyCode::Up);
    assert_eq!(harness.editor_rows()[5], "• first item");
    assert!(harness.text().contains("- first *item*\n"));
}

#[test]
fn ctrl_e_toggles_reading_and_the_mode_is_kept_per_note() {
    let mut harness = Harness::with_notes(120, 40, &[("plans", NOTE_TEXT), ("other", "plain")]);
    harness.open("plans");
    harness.ctrl('e');
    assert_eq!(mode(&harness), Mode::Reading);
    assert!(harness.screen().contains("reading"));
    assert_eq!(harness.editor_rows()[0], "Plans");
    assert_eq!(harness.cursor(), None);
    assert_eq!(
        harness.settings.last(),
        Some(&(
            "twozero.notes.modes",
            json!({ harness.app.note.as_ref().expect("open").id.clone(): "read" })
        ))
    );
    // Another note is still in live preview; coming back, this one is still being read.
    harness.open("other");
    assert_eq!(mode(&harness), Mode::Live);
    harness.open("plans");
    assert_eq!(mode(&harness), Mode::Reading);
    // Ctrl-E again edits: back to live preview, and the default is not stored.
    harness.ctrl('e');
    assert_eq!(mode(&harness), Mode::Live);
    assert_eq!(harness.settings.last(), Some(&("twozero.notes.modes", json!({}))));

    // The three-way switch: live → source → reading → live.
    harness.alt('e');
    assert_eq!(mode(&harness), Mode::Source);
    assert!(harness.screen().contains("source mode"));
    assert_eq!(harness.editor_rows().join("\n"), NOTE_TEXT);
    harness.alt('e');
    assert_eq!(mode(&harness), Mode::Reading);
    // Ctrl-E from source goes to reading, from reading to live (never back to source).
    harness.ctrl('e');
    assert_eq!(mode(&harness), Mode::Live);
    harness.alt('e');
    harness.ctrl('e');
    assert_eq!(mode(&harness), Mode::Reading);

    // What the settings file holds is what the next launch starts from.
    let stored = harness.settings.last().expect("a setting").1.clone();
    let modes = note::modes_from_setting(Some(&stored));
    let mut harness = harness.relaunch();
    harness.app.modes = modes;
    harness.open("plans");
    assert_eq!(mode(&harness), Mode::Reading);
    harness.open("other");
    assert_eq!(mode(&harness), Mode::Live);
}

#[test]
fn the_formatting_keys_wrap_the_selection_and_unwrap_it_again() {
    let mut harness = Harness::new(120, 40);
    harness.type_text("+");
    harness.type_text("word");
    harness.chord(KeyCode::Left, KeyModifiers::CONTROL | KeyModifiers::SHIFT);
    for (key, modifiers, wrapped) in [
        ('b', KeyModifiers::CONTROL, "**word**"),
        ('i', KeyModifiers::CONTROL, "*word*"),
        ('k', KeyModifiers::CONTROL, "[word](https://)"),
        ('H', KeyModifiers::CONTROL | KeyModifiers::SHIFT, "==word=="),
        ('/', KeyModifiers::CONTROL, "%%word%%"),
        // What a terminal without the kitty protocol can send instead.
        ('i', KeyModifiers::ALT, "*word*"),
        ('h', KeyModifiers::ALT, "==word=="),
        ('7', KeyModifiers::CONTROL, "%%word%%"),
    ] {
        harness.chord(KeyCode::Char(key), modifiers);
        assert_eq!(harness.text(), wrapped, "{key}");
        assert_eq!(harness.selected().as_deref(), Some("word"));
        harness.chord(KeyCode::Char(key), modifiers);
        assert_eq!(harness.text(), "word", "{key} again unwraps");
    }
    // Nothing selected: the placeholder goes in, selected, ready to be typed over.
    harness.key(KeyCode::End);
    harness.type_text(" ");
    harness.ctrl('b');
    assert_eq!(harness.text(), "word **text**");
    harness.type_text("more");
    assert_eq!(harness.text(), "word **more**");
    // A legacy terminal's Ctrl-I is Tab: it indents, it does not italicise.
    harness.key(KeyCode::Tab);
    assert_eq!(harness.text(), "word **more    **");
    harness.advance(1000);
    assert_eq!(harness.stored("new note (1)").as_deref(), Some("word **more    **"));
}

#[test]
fn the_toolbar_is_off_until_asked_for_and_its_buttons_run_the_commands() {
    let mut harness = Harness::with_notes(120, 40, &[("plans", "one two")]);
    harness.open("plans");
    assert!(!harness.screen().contains("italic"));
    let text_before = harness.text_area();
    harness.alt('t');
    let screen = harness.screen();
    for (label, _, _) in toolbar::TOOLS {
        assert!(screen.contains(label), "{label} is on the toolbar: {screen}");
    }
    // The toolbar takes the pane's first row; the text moves down by it.
    let pane = harness.app.layout().note;
    assert_eq!(harness.text_area().y, text_before.y + 1);
    let press = |harness: &mut Harness, label: &str| {
        let x = pane.x + toolbar::column_of(label).expect("a button");
        harness.click(x, pane.y);
    };
    harness.chord(KeyCode::Right, KeyModifiers::CONTROL | KeyModifiers::SHIFT);
    press(&mut harness, "bold");
    assert_eq!(harness.text(), "**one** two");
    assert_eq!(harness.app.focus, NOTE, "the editor keeps the focus");
    assert_eq!(harness.selected().as_deref(), Some("one"));
    press(&mut harness, "strike");
    assert_eq!(harness.text(), "**~~one~~** two");
    press(&mut harness, "undo");
    press(&mut harness, "undo");
    assert_eq!(harness.text(), "one two");
    press(&mut harness, "redo");
    assert_eq!(harness.text(), "**one** two");
    press(&mut harness, "undo");
    for (label, expected) in [
        ("task", "- [ ] one two"),
        ("h2", "## - [ ] one two"),
        ("quote", "> ## - [ ] one two"),
        ("list", "- > ## - [ ] one two"),
        ("1.", "1. - > ## - [ ] one two"),
    ] {
        press(&mut harness, label);
        assert_eq!(harness.text(), expected, "{label}");
    }
    harness.ctrl('a');
    harness.type_text("x");
    harness.ctrl('a');
    for (label, expected) in [
        ("wiki", "[[x]]"),
        ("mark", "[[==x==]]"),
        ("code", "[[==`x`==]]"),
        ("link", "[[==`[x](https://)`==]]"),
        ("italic", "[[==`[*x*](https://)`==]]"),
    ] {
        press(&mut harness, label);
        assert_eq!(harness.text(), expected, "{label}");
    }
    harness.ctrl('a');
    harness.type_text("y");
    harness.ctrl('a');
    press(&mut harness, "fence");
    assert_eq!(harness.text(), "```\ny\n```");
    harness.ctrl('a');
    harness.type_text("z");
    press(&mut harness, "callout");
    assert_eq!(harness.text(), "z> [!info] Note\n> text");
    press(&mut harness, "find");
    assert_eq!(harness.app.focus, FIND);
    harness.key(KeyCode::Esc);
    // Reading view has no toolbar; leaving it brings the toolbar back.
    harness.ctrl('e');
    assert!(!harness.screen().contains("strike"));
    assert_eq!(harness.text_area().y, text_before.y);
    harness.ctrl('e');
    assert!(harness.screen().contains("strike"));
    harness.alt('t');
    assert!(!harness.screen().contains("strike"));
}

#[test]
fn a_typed_fence_is_closed_and_escape_leaves_the_block() {
    let mut harness = Harness::new(120, 40);
    harness.type_text("+");
    harness.type_text("before\n```");
    // The closing fence arrives with the third backtick; the caret stays behind the opening one.
    assert_eq!(harness.text(), "before\n```\n```");
    harness.type_text("rust\nlet x = 1;");
    assert_eq!(harness.text(), "before\n```rust\nlet x = 1;\n```");
    // The language shows at the right of the block's first line.
    let (badge_x, badge_y) = harness.cell_of("rust");
    let (fence_x, fence_y) = harness.cell_of("```rust");
    assert_eq!(badge_y, fence_y);
    assert_eq!(badge_x, fence_x + 3);
    assert_eq!(harness.count("rust"), 2, "the info string and the badge");
    // Escape leaves the block for a new line after it.
    harness.key(KeyCode::Esc);
    assert_eq!(harness.text(), "before\n```rust\nlet x = 1;\n```\n");
    harness.type_text("after");
    assert_eq!(harness.text(), "before\n```rust\nlet x = 1;\n```\nafter");
    // Out of the block its fences hide; the code keeps its background and colours.
    assert_eq!(harness.editor_rows(), ["before", "", "let x = 1;", "", "after"]);
    let (x, y) = harness.cell_of("let x");
    assert_eq!(harness.style_at(x, y).bg, Some(harness.app.theme.panel));
    assert_ne!(harness.style_at(x, y).fg, harness.style_at(x + 4, y).fg, "`let` and `x` differ in colour");
    // Ctrl-Enter does the same from inside, on a terminal that can send it.
    harness.click(x, y);
    harness.chord(KeyCode::Enter, KeyModifiers::CONTROL);
    harness.type_text("!");
    assert_eq!(harness.text(), "before\n```rust\nlet x = 1;\n```\n!after");
    // Outside a block Escape does nothing.
    harness.key(KeyCode::Esc);
    assert_eq!(harness.text(), "before\n```rust\nlet x = 1;\n```\n!after");
}

#[test]
fn find_in_note_counts_walks_and_closes() {
    let text = "Alpha one\n\n**alpha** two\n\n- ALPHA three\nomega";
    let mut harness = Harness::with_notes(120, 40, &[("find", text)]);
    harness.open("find");
    harness.ctrl('f');
    assert_eq!(harness.app.focus, FIND);
    assert!(harness.screen().contains("find in note…"));
    // The bar is the pane's last row, above the status bar; its field has the cursor.
    let (_, bar_y) = harness.cell_of("find:");
    assert_eq!(bar_y, harness.app.layout().note.bottom() - 1);
    assert_eq!(harness.cursor().map(|position| position.y), Some(bar_y));

    harness.type_text("alpha");
    assert!(harness.screen().contains("1/3"), "{}", harness.screen());
    assert_eq!(harness.text(), text, "typing in the bar does not type in the note");
    // Every match is tinted, on rendered lines too.
    let find = harness.app.theme.find;
    for needle in ["Alpha one", "alpha two", "ALPHA three"] {
        let (x, y) = harness.cell_of(needle);
        assert_eq!(harness.style_at(x, y).bg, Some(find), "{needle}");
        assert_ne!(harness.style_at(x + 6, y).bg, Some(find), "{needle}");
    }
    // Enter: next; the match becomes the selection and its line shows its source.
    harness.key(KeyCode::Enter);
    assert_eq!(harness.selected().as_deref(), Some("Alpha"));
    harness.key(KeyCode::Enter);
    assert_eq!(harness.selected().as_deref(), Some("alpha"));
    assert!(harness.screen().contains("2/3"));
    assert!(harness.editor_rows().contains(&"**alpha** two".to_owned()));
    harness.key(KeyCode::Enter);
    harness.key(KeyCode::Enter);
    assert_eq!(harness.selected().as_deref(), Some("Alpha"), "next wraps around");
    // Shift-Enter (or ↑): previous, wrapping the other way.
    harness.chord(KeyCode::Enter, KeyModifiers::SHIFT);
    assert_eq!(harness.selected().as_deref(), Some("ALPHA"));
    assert!(harness.screen().contains("3/3"));
    harness.key(KeyCode::Up);
    assert_eq!(harness.selected().as_deref(), Some("alpha"));
    harness.key(KeyCode::Down);
    assert_eq!(harness.selected().as_deref(), Some("ALPHA"));

    // Backspace edits the query; no match says so.
    harness.key(KeyCode::Backspace);
    harness.type_text("x");
    assert!(harness.screen().contains("no results"));
    // The buttons at the right of the bar: ‹ › ✕.
    harness.key(KeyCode::Backspace);
    harness.type_text("a");
    let (prev_x, _) = harness.cell_of("‹");
    let (next_x, _) = harness.cell_of("›");
    harness.click(next_x, bar_y);
    let after_next = harness.selected();
    harness.click(prev_x, bar_y);
    harness.click(next_x, bar_y);
    assert_eq!(harness.selected(), after_next);
    // Escape closes the bar and returns to the note with the match selected.
    harness.key(KeyCode::Esc);
    assert_eq!(harness.app.focus, NOTE);
    assert!(!harness.screen().contains("find:"));
    assert_eq!(harness.selected().as_deref(), Some("Alpha"));
    harness.type_text("omega");
    assert!(harness.text().starts_with("omega one"));
    // Reopened, the bar remembers nothing stale: the text area is back to full height in between.
    harness.ctrl('f');
    let (close_x, _) = harness.cell_of("✕");
    harness.click(close_x, bar_y);
    assert_eq!(harness.app.focus, NOTE);
}

#[test]
fn enter_and_backspace_work_the_list_markup() {
    let mut harness = Harness::new(120, 40);
    harness.type_text("+");
    harness.type_text("1. one\ntwo\nthree");
    assert_eq!(harness.text(), "1. one\n2. two\n3. three");
    // Enter on an empty item ends the list.
    harness.key(KeyCode::Enter);
    harness.key(KeyCode::Enter);
    assert_eq!(harness.text(), "1. one\n2. two\n3. three\n");
    harness.type_text("- [ ] task\n");
    assert_eq!(harness.text(), "1. one\n2. two\n3. three\n- [ ] task\n- [ ] ");
    // Backspace right behind the markup turns it into blanks, so the text would stay aligned
    // with the list; once more and the blanks go too.
    harness.key(KeyCode::Backspace);
    assert_eq!(harness.text(), "1. one\n2. two\n3. three\n- [ ] task\n      ");
    harness.key(KeyCode::Backspace);
    assert_eq!(harness.text(), "1. one\n2. two\n3. three\n- [ ] task\n");
    harness.type_text("> quote\nmore");
    assert!(harness.text().ends_with("> quote\n> more"), "{}", harness.text());
}

/// Not a check: writes the screens of a short session as HTML pages (colours included) into
/// `RAVEN_TUI_EVIDENCE_DIR`, for a person to look at.
#[test]
#[ignore = "evidence: RAVEN_TUI_EVIDENCE_DIR=<dir> cargo test --test flows -- --ignored screens_for_a_person"]
fn screens_for_a_person_to_look_at() {
    let Some(dir) = std::env::var_os("RAVEN_TUI_EVIDENCE_DIR").map(std::path::PathBuf::from) else { return };
    std::fs::create_dir_all(&dir).expect("the evidence dir can be made");
    let text = "# Trip plan\n## Before leaving\n\nPack **light** and *early*; the ~~old~~ list is in [[Packing|the packing note]], the tickets are at [the rail site](https://example.com/tickets) — ==do not forget== them, and `inline code` looks like this.\n\n- book the hotel\n    - ask for a quiet room on the side of the building that faces away from the street, however long that sentence gets\n        - third level\n1. numbered\n- [ ] buy tickets\n- [x] renew passport\n\n> Travel light, arrive early.\n\n---\n\n```rust\nfn days() -> u32 {\n    let week = 7; // one week\n    week\n}\n```\n\nlast line\n";
    let mut harness = Harness::with_notes(110, 34, &[("trip", text)]);
    harness.open("trip");
    let mut step = 0;
    let mut keep = |harness: &mut Harness, name: &str| {
        step += 1;
        std::fs::write(dir.join(format!("{step:02}-{name}.html")), harness.html())
            .expect("a page is written");
    };
    keep(&mut harness, "live-preview-caret-on-title");
    for _ in 0..3 {
        harness.key(KeyCode::Down);
    }
    keep(&mut harness, "live-preview-caret-on-paragraph");
    for _ in 0..8 {
        harness.key(KeyCode::Down);
    }
    keep(&mut harness, "live-preview-caret-on-task");
    harness.chord(KeyCode::Down, KeyModifiers::SHIFT);
    harness.chord(KeyCode::Down, KeyModifiers::SHIFT);
    harness.chord(KeyCode::Down, KeyModifiers::SHIFT);
    keep(&mut harness, "live-preview-selection-reveals-lines");
    for _ in 0..7 {
        harness.key(KeyCode::Down);
    }
    keep(&mut harness, "live-preview-caret-in-code-block");
    harness.ctrl('e');
    keep(&mut harness, "reading");
    harness.ctrl('e');
    harness.alt('e');
    keep(&mut harness, "source-mode");
    harness.alt('e');
    harness.alt('e');
    harness.alt('t');
    harness.ctrl('f');
    harness.type_text("tickets");
    harness.key(KeyCode::Enter);
    keep(&mut harness, "toolbar-and-find");
}
