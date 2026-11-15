//! Live preview end to end (W6, W8, E1–E4, E10; v2 §2): the cursor line shows its source in
//! every vim mode, `:set raw`, the formatting chords, code fences, and vim's `/` — through the
//! real `App`.

use crossterm::event::{KeyCode, KeyModifiers};
use raven_core::editor::Mode;
use raven_tui::screens::note;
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
    // Walk down: each line shows its source while the cursor is on it — in Normal mode too
    // (v2 §2) — and renders again after.
    harness.vim("jj");
    let rows = harness.editor_rows();
    assert_eq!(rows[0], "Plans");
    assert_eq!(rows[3], "Some **bold** text and a [link](https://x.y).");
    harness.vim("jj");
    let rows = harness.editor_rows();
    assert_eq!(rows[3], "Some bold text and a link.");
    assert_eq!(rows[5], "- first");
    // Insert mode edits the source; leaving the line renders the result.
    harness.vim("A *item*<Esc>");
    assert_eq!(harness.editor_rows()[5], "- first *item*");
    harness.vim("k");
    assert_eq!(harness.editor_rows()[5], "• first item");
    assert!(harness.text().contains("- first *item*\n"));
    // Visual mode reveals every line the selection touches.
    harness.vim("jVj");
    let rows = harness.editor_rows();
    assert_eq!((rows[5].as_str(), rows[6].as_str()), ("- first *item*", "    - second"));
    assert_eq!(rows[7], "☐ todo");
}

#[test]
fn set_raw_shows_the_source_and_the_choice_is_kept_per_note() {
    let mut harness = Harness::with_notes(120, 40, &[("plans", NOTE_TEXT), ("other", "plain")]);
    harness.open("plans");
    harness.ex("set raw");
    assert_eq!(mode(&harness), Mode::Source);
    assert!(harness.screen().contains("source mode"));
    assert_eq!(harness.editor_rows().join("\n"), NOTE_TEXT);
    assert_eq!(
        harness.settings.last(),
        Some(&(
            "twozero.notes.modes",
            json!({ harness.app.note.as_ref().expect("open").id.clone(): "source" })
        ))
    );
    // Another note is still in live preview; coming back, this one is still raw.
    harness.open("other");
    assert_eq!(mode(&harness), Mode::Live);
    harness.open("plans");
    assert_eq!(mode(&harness), Mode::Source);
    // `:set noraw`: live preview again, and the default is not stored.
    harness.ex("set noraw");
    assert_eq!(mode(&harness), Mode::Live);
    assert_eq!(harness.settings.last(), Some(&("twozero.notes.modes", json!({}))));
    // `:set` alone says what is set; a note kept "read" by v1 opens in live preview (reading
    // is gone from the editor page, v2 §6).
    harness.ex("set");
    assert!(harness.flat().contains("noraw nonu wrap"), "{}", harness.flat());
    let id = harness.app.note.as_ref().expect("open").id.clone();
    let modes = note::modes_from_setting(Some(&json!({ id: "read" })));
    let mut harness = harness.relaunch();
    harness.app.modes = modes;
    harness.open("plans");
    assert_eq!(mode(&harness), Mode::Live);
}

#[test]
fn the_formatting_keys_wrap_the_selection_and_unwrap_it_again() {
    let mut harness = Harness::new(120, 40);
    harness.new_note();
    harness.type_text("word");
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
        // Visual mode over the word: the chord wraps it and Normal mode comes back.
        harness.vim("<Esc>0ve");
        harness.chord(KeyCode::Char(key), modifiers);
        assert_eq!(harness.text(), wrapped, "{key}");
        assert_eq!(harness.mode(), "NORMAL");
        harness.vim("u");
        assert_eq!(harness.text(), "word", "{key}: u unwraps");
    }
    // Insert mode, nothing selected: the placeholder goes in, selected, ready to be typed over.
    harness.vim("A ");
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
fn a_typed_fence_is_closed_and_the_code_is_highlighted_once_left() {
    let mut harness = Harness::new(120, 40);
    harness.new_note();
    harness.type_text("before\n```");
    // The closing fence arrives with the third backtick; the cursor stays behind the opening one.
    assert_eq!(harness.text(), "before\n```\n```");
    harness.type_text("rust\nlet x = 1;");
    assert_eq!(harness.text(), "before\n```rust\nlet x = 1;\n```");
    // The language shows at the right of the block's first line.
    let (badge_x, badge_y) = harness.cell_of("rust");
    let (fence_x, fence_y) = harness.cell_of("```rust");
    assert_eq!(badge_y, fence_y);
    assert_eq!(badge_x, fence_x + 3);
    assert_eq!(harness.count("rust"), 2, "the info string and the badge");
    // Esc is Normal mode; `Go` opens a line after the block.
    harness.vim("<Esc>Goafter<Esc>");
    assert_eq!(harness.text(), "before\n```rust\nlet x = 1;\n```\nafter");
    // Out of the block its fences hide; the code keeps its background and colours.
    assert_eq!(harness.editor_rows(), ["before", "", "let x = 1;", "", "after"]);
    let (x, y) = harness.cell_of("let x");
    assert_eq!(harness.style_at(x, y).bg, Some(harness.app.theme.panel));
    assert_ne!(harness.style_at(x, y).fg, harness.style_at(x + 4, y).fg, "`let` and `x` differ in colour");
    // `ZZ` goes back to the list, the text saved.
    harness.vim("ZZ");
    assert_eq!(harness.pages(), ["list"]);
    assert_eq!(harness.stored("new note (1)").as_deref(), Some("before\n```rust\nlet x = 1;\n```\nafter"));
}

#[test]
fn slash_searches_with_smart_case_and_n_walks_the_matches() {
    let text = "Alpha one\n\n**alpha** two\n\n- ALPHA three\nomega";
    let mut harness = Harness::with_notes(120, 40, &[("find", text)]);
    harness.open("find");
    harness.vim("/alpha");
    assert_eq!(harness.mode(), "SEARCH");
    assert!(harness.screen().lines().last().is_some_and(|line| line.starts_with(" /alpha")));
    harness.vim("<CR>");
    assert_eq!(harness.cursor_line(), 2, "the next match, case ignored");
    assert!(harness.editor_rows().contains(&"**alpha** two".to_owned()), "its line shows its source");
    harness.vim("n");
    assert_eq!(harness.cursor_line(), 4);
    harness.vim("n");
    assert_eq!(harness.cursor_line(), 0, "n wraps around");
    harness.vim("N");
    assert_eq!(harness.cursor_line(), 4);
    // A capital makes it exact (smartcase); `*` searches the word under the cursor.
    harness.vim("gg/ALPHA<CR>");
    assert_eq!(harness.cursor_line(), 4);
    harness.vim("gg*");
    assert_eq!(harness.cursor_line(), 2);
    assert_eq!(harness.text(), text, "searching types nothing");
    // Not found: vim's message.
    harness.vim("/nowhere<CR>");
    assert!(harness.flat().contains("E486"), "{}", harness.flat());
    // An operator takes a search as its motion: `d/omega` deletes up to it.
    harness.vim("ggd/omega<CR>");
    assert_eq!(harness.text(), "omega");
}

#[test]
fn enter_and_backspace_work_the_list_markup() {
    let mut harness = Harness::new(120, 40);
    harness.new_note();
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
    harness.vim("Vjjj");
    keep(&mut harness, "live-preview-selection-reveals-lines");
    for _ in 0..7 {
        harness.key(KeyCode::Down);
    }
    keep(&mut harness, "live-preview-caret-in-code-block");
    harness.ex("set raw");
    keep(&mut harness, "source-mode");
    harness.ex("set noraw");
    harness.vim("/tickets<CR>");
    keep(&mut harness, "find");
}
