//! The chrome a terminal builds for itself (S2, S3, S6–S9, S13): the ribbon and its views,
//! toasts, the key overlay, the pane borders, the error view, and the note menu's switches.

use crossterm::event::{KeyCode, KeyModifiers, MouseButton, MouseEventKind};
use raven_core::editor::Mode;
use raven_tui::screens::{EXPLORER, NOTE, POPUP};
use raven_tui::shell::{Popup, View, current_view};
use raven_tui::{Event, StoreEvent};

use crate::support::Harness;

const NOTES: &[(&str, &str)] = &[("one", "first"), ("two", "second")];

#[test]
fn the_ribbon_switches_views_and_marks_the_current_one() {
    let mut harness = Harness::with_notes(120, 40, NOTES);
    let ribbon = harness.app.layout().ribbon.expect("the ribbon is shown");
    assert_eq!((ribbon.x, ribbon.width), (0, 3));
    assert_eq!(current_view(&harness.app), View::Notes);
    let screen = harness.screen();
    for glyph in ["≡", "✎", "◈", "⚙"] {
        assert!(screen.contains(glyph), "{glyph} is on the ribbon: {screen}");
    }
    assert!(screen.contains("▎≡"), "the current view is marked: {screen}");

    // Handwritten (phase 9): its own list, asked of the server (none here, so still loading),
    // and "select a handwritten note" in the main pane.
    harness.alt('2');
    assert_eq!(current_view(&harness.app), View::Hnotes);
    let list = harness.explorer_text();
    assert!(list.contains("loading handwritten notes…") && list.contains("bookmarks"), "{list}");
    assert!(harness.screen().contains("select a handwritten note"));
    harness.alt('1');
    assert!(harness.titles().contains(&"one".to_owned()));
    assert_eq!(harness.app.focus, EXPLORER);

    // Graph: there is no graph sidebar, the rail opens the graph tab.
    harness.alt('3');
    assert_eq!(current_view(&harness.app), View::Graph);
    assert_eq!(harness.tabs(), ["graph"]);
    // Phase 7: the graph itself; two notes without a link between them leave it empty.
    assert!(harness.screen().contains(raven_tui::graph::NO_LINKS));
    // The rail follows the active tab's kind: opening a note is the notes view again.
    harness.open("one");
    assert_eq!(current_view(&harness.app), View::Notes);
    assert_eq!(harness.tabs(), ["graph", "one"]);
    harness.chord(KeyCode::Tab, KeyModifiers::CONTROL);
    assert_eq!(current_view(&harness.app), View::Graph);
    harness.ctrl('w');
    assert_eq!(harness.tabs(), ["one"]);

    // The fourth button opens settings.toml in the editor (there is no settings screen, v2
    // V1); the view stays. The pointer works on the rail too.
    let view = current_view(&harness.app);
    harness.alt('4');
    assert_eq!(harness.edits, 1);
    assert_eq!(harness.app.full_screen, None);
    assert_eq!(current_view(&harness.app), view);
    let (x, y) = harness.cell_of("✎");
    harness.click(x, y);
    assert_eq!(current_view(&harness.app), View::Hnotes);
    let (x, y) = harness.cell_of("≡");
    harness.click(x, y);
    assert_eq!(current_view(&harness.app), View::Notes);
}

#[test]
fn a_store_failure_is_a_toast_that_goes_after_six_seconds() {
    let mut harness = Harness::with_notes(120, 40, NOTES);
    harness.event(Event::Store(StoreEvent::Failed("could not change the bookmark: disk full".to_owned())));
    assert!(harness.app.needs_draw());
    let screen = harness.screen();
    assert!(screen.contains("! could not change the bookmark: disk full"), "{screen}");
    // It asks for a tick when it is due, and not before.
    assert_eq!(harness.app.next_deadline(), Some(6000));
    harness.advance(5999);
    assert!(harness.screen().contains("disk full"));
    harness.settle();
    harness.advance(1);
    assert!(harness.app.needs_draw(), "the toast going is a frame");
    assert!(!harness.screen().contains("disk full"));
    assert_eq!(harness.app.next_deadline(), None);

    // Success and info toasts stay four seconds; the newest is lowest.
    raven_tui::shell::toast::success(&mut harness.app, "saved one.png");
    raven_tui::shell::toast::info(&mut harness.app, "link copied");
    let screen = harness.screen();
    let (_, first) = harness.cell_of("saved one.png");
    let (_, second) = harness.cell_of("link copied");
    assert_eq!(first + 1, second, "{screen}");
    harness.advance(4000);
    assert!(!harness.screen().contains("link copied"));
}

#[test]
fn the_key_overlay_lists_the_keys_from_the_key_map() {
    let mut harness = Harness::with_notes(120, 40, NOTES);
    harness.key(KeyCode::Char('?'));
    assert!(matches!(harness.app.shell.popup, Some(Popup::Help { .. })));
    assert_eq!(harness.app.focus, POPUP);
    let screen = harness.screen();
    for line in
        ["everywhere", "ctrl-q", "quit", "ctrl-o", "quick switcher", "ctrl-w", "close tab", "esc to close"]
    {
        assert!(screen.contains(line), "{line:?} is in the overlay: {screen}");
    }
    // It scrolls, and stops at its last line.
    for _ in 0..200 {
        harness.key(KeyCode::Down);
    }
    let screen = harness.screen();
    assert!(screen.contains("settings"), "{screen}");
    assert!(!screen.contains("everywhere"), "{screen}");
    harness.key(KeyCode::Char('?'));
    assert!(harness.app.shell.popup.is_none());
    assert_eq!(harness.app.focus, EXPLORER);

    // F1 opens it from the editor, where `?` is text.
    harness.open("one");
    harness.key(KeyCode::Char('?'));
    assert_eq!(harness.text(), "?first");
    harness.key(KeyCode::F(1));
    assert!(matches!(harness.app.shell.popup, Some(Popup::Help { .. })));
    harness.key(KeyCode::F(1));
    assert!(harness.app.shell.popup.is_none());
    assert_eq!(harness.app.focus, NOTE);
}

#[test]
fn every_line_of_the_overlay_names_what_its_key_does() {
    use raven_tui::shell::help::{Line, lines};
    let lines = lines();
    assert!(lines.len() > 40);
    for line in &lines {
        if let Line::Keys { keys, does } = line {
            assert!(!keys.is_empty() && !does.is_empty(), "{line:?}");
            assert_eq!(*does, does.to_lowercase(), "chrome is lowercase: {line:?}");
        }
    }
    // A chord with a legacy fallback prints both.
    assert!(lines.iter().any(|line| matches!(line, Line::Keys { keys, does } if does == "next tab" && keys == "ctrl-tab (alt-.)")), "{lines:?}");
    // Redo: Ctrl-Y everywhere; Ctrl-Shift-Z is marked as needing the kitty keyboard protocol,
    // because Apple Terminal sends it as Ctrl-Z (the mark is explained under "terminal keys").
    let keys_for = |what: &str| {
        lines.iter().find_map(|line| match line {
            Line::Keys { keys, does } if does == what => Some(keys.clone()),
            _ => None,
        })
    };
    assert_eq!(keys_for("undo").as_deref(), Some("ctrl-z"));
    assert_eq!(keys_for("redo").as_deref(), Some("ctrl-y, ctrl-shift-z†"));
    assert_eq!(keys_for("only with the kitty keyboard protocol").as_deref(), Some("†"));
    assert!(lines.contains(&Line::Heading("terminal keys")), "{lines:?}");
}

#[test]
fn the_explorer_border_moves_with_the_keyboard_and_the_pointer_and_is_kept() {
    let mut harness = Harness::with_notes(120, 40, NOTES);
    let width = |harness: &Harness| harness.app.layout().explorer.expect("the explorer is shown").width;
    assert_eq!(width(&harness), 27);
    // Ctrl-Shift-→ from the list: two columns wider each time, up to 56.
    let mods = KeyModifiers::CONTROL | KeyModifiers::SHIFT;
    harness.chord(KeyCode::Right, mods);
    assert_eq!(width(&harness), 29);
    assert_eq!(harness.saved_settings().get_str("twozero.notes.filesWidth"), Some("261"));
    for _ in 0..30 {
        harness.chord(KeyCode::Right, mods);
    }
    assert_eq!(width(&harness), 56);
    for _ in 0..30 {
        harness.chord(KeyCode::Left, mods);
    }
    assert_eq!(width(&harness), 24);

    // Dragging the border: the explorer's last column.
    let pane = harness.app.layout().explorer.expect("the explorer is shown");
    harness.drag((pane.right() - 1, 10), (pane.x + 39, 10));
    assert_eq!(width(&harness), 40);
    assert_eq!(harness.saved_settings().get_str("twozero.notes.filesWidth"), Some("360"));
    assert!(harness.app.note.is_none(), "a drag on the border opens nothing");
    // The width is back after a relaunch.
    let harness = harness.relaunch();
    assert_eq!(width(&harness), 40);
}

#[test]
fn the_split_border_moves_between_a_quarter_and_three_quarters() {
    let mut harness = Harness::with_notes(140, 40, NOTES);
    harness.open("one");
    harness.alt('m');
    harness.choose("split right");
    let panes = |harness: &Harness| {
        let layout = harness.app.layout();
        (layout.note.width, layout.other.expect("the split is open").width)
    };
    let (main, split) = panes(&harness);
    assert!(main.abs_diff(split) <= 1, "the split opens in the middle: {main} {split}");

    // Ctrl-Alt-→ moves the border right from the editor (Ctrl-Shift-→ selects a word there).
    let mods = KeyModifiers::CONTROL | KeyModifiers::ALT;
    for _ in 0..20 {
        harness.chord(KeyCode::Right, mods);
    }
    assert_eq!(harness.app.shell.split_percent, Some(25));
    let (main, split) = panes(&harness);
    assert!(main > split * 2, "{main} {split}");
    for _ in 0..20 {
        harness.chord(KeyCode::Left, mods);
    }
    assert_eq!(harness.app.shell.split_percent, Some(75));

    // The pointer drags the border too.
    let divider = harness.app.layout().divider.expect("the border is drawn");
    let area = harness.app.layout().status_bar;
    harness.drag((divider.x, 10), (area.x + area.width / 2, 10));
    let (main, split) = panes(&harness);
    // The share is kept in whole percent, so the middle is within a column or two.
    assert!(main.abs_diff(split) <= 3, "{main} {split}");
    // The editor wraps to its pane.
    assert!(harness.text_area().width < main);
}

#[test]
fn a_list_that_cannot_be_read_is_an_error_view_with_try_again() {
    let mut harness = Harness::with_notes(120, 40, NOTES);
    // As at launch, before the store has answered — and then it fails.
    harness.app.loaded = false;
    harness.app.explorer.rows.clear();
    harness.event(Event::Store(StoreEvent::Failed("database is locked".to_owned())));
    let screen = harness.explorer_text();
    assert!(screen.contains("database is locked") && screen.contains("[ try again ]"), "{screen}");
    // Enter in the list tries again.
    harness.app.set_focus(EXPLORER);
    harness.key(KeyCode::Enter);
    assert!(harness.app.loaded);
    assert!(!harness.flat().contains("database is locked"));
    assert_eq!(harness.titles(), ["two", "one"]);
}

#[test]
fn the_note_menu_sets_the_mode_and_its_switches_keep_it_open() {
    let mut harness = Harness::with_notes(120, 40, NOTES);
    harness.open("one");
    harness.alt('m');
    assert_eq!(
        harness.menu(),
        [
            "✓ live",
            "source",
            "reading",
            "formatting toolbar",
            "split right",
            "attach files…",
            "reuse attachment…",
            "refine note or selection",
            "public link",
            "open in browser",
            "copy link",
            "export pdf…",
            "quick switcher",
            "local graph",
        ]
    );
    let screen = harness.screen();
    for heading in ["view", "insert", "share", "go"] {
        assert!(screen.contains(heading), "{heading}: {screen}");
    }
    // A choice of mode keeps the menu open, as the desktop's segmented control does.
    harness.choose("source");
    assert!(matches!(harness.app.shell.popup, Some(Popup::Menu(_))));
    assert_eq!(harness.app.note.as_ref().map(|open| open.editor.mode()), Some(Mode::Source));
    assert!(harness.menu().contains(&"✓ source".to_owned()));
    harness.choose("formatting toolbar");
    assert!(harness.app.toolbar);
    assert!(harness.menu().contains(&"✓ formatting toolbar".to_owned()));
    harness.key(KeyCode::Esc);
    assert_eq!(harness.app.focus, NOTE);
    assert!(harness.screen().contains("source mode"));

    // The options button on the tab strip opens the same menu.
    let (x, y) = harness.cell_of("⋯");
    harness.click(x, y);
    assert!(harness.menu().contains(&"✓ source".to_owned()));
    // The wheel and a right click elsewhere leave it; a press outside closes it.
    harness.mouse(MouseEventKind::Down(MouseButton::Right), 5, 30);
    assert!(harness.app.shell.popup.is_none());
}

#[test]
fn a_command_while_a_popup_is_open_closes_the_popup() {
    let mut harness = Harness::with_notes(120, 40, NOTES);
    harness.ctrl('o');
    harness.ctrl('n');
    assert!(harness.app.shell.popup.is_none());
    assert_eq!(harness.app.focus, NOTE);
    assert_eq!(harness.app.note.as_ref().map(|open| open.title.as_str()), Some("new note (1)"));
}

/// The main views as HTML pages, colours included, written to `RAVEN_TUI_EVIDENCE_DIR`, for a
/// person to look at.
#[test]
#[ignore = "evidence: RAVEN_TUI_EVIDENCE_DIR=<dir> cargo test --test flows -- --ignored shell_screens_for_a_person"]
fn shell_screens_for_a_person() {
    let Some(dir) = std::env::var_os("RAVEN_TUI_EVIDENCE_DIR").map(std::path::PathBuf::from) else { return };
    std::fs::create_dir_all(&dir).expect("the evidence dir can be made");
    let notes: &[(&str, &str)] = &[
        ("groceries", "- [ ] oat milk\n- [x] coffee beans\n- [ ] 柚子 and 生姜\n"),
        (
            "reading list",
            "# reading list\n\nA long line that has to wrap somewhere before the right edge of the pane, because a note is prose.\n\n```rust\nfn main() {}\n```\n",
        ),
        ("standup", "yesterday: the key map\ntoday: the store thread\n"),
        ("trip to lisbon", "## packing\n\n- passport\n- charger\n"),
    ];
    let mut harness = Harness::with_notes(130, 38, notes);
    harness.set_times("standup", None, Some("2025-11-12T12:00:00.000Z"));
    harness.set_times("trip to lisbon", None, Some("2025-09-29T12:00:00.000Z"));
    let mut step = 0;
    let mut keep = |harness: &mut Harness, name: &str| {
        step += 1;
        std::fs::write(dir.join(format!("{step:02}-{name}.html")), harness.html())
            .expect("evidence is written");
    };
    keep(&mut harness, "explorer-date-groups");
    for title in ["groceries", "standup", "reading list"] {
        harness.open(title);
    }
    keep(&mut harness, "three-tabs");
    harness.alt('m');
    keep(&mut harness, "note-menu");
    harness.choose("split right");
    keep(&mut harness, "split-pane");
    harness.ctrl('o');
    harness.type_text("tr");
    keep(&mut harness, "quick-switcher");
    harness.key(KeyCode::Esc);
    harness.chord(KeyCode::Char(' '), KeyModifiers::ALT);
    harness.type_text("s");
    keep(&mut harness, "spotlight");
    harness.key(KeyCode::Esc);
    harness.key(KeyCode::F(1));
    keep(&mut harness, "key-overlay");
    harness.key(KeyCode::Esc);
    harness.alt('1');
    harness.key(KeyCode::Char('s'));
    keep(&mut harness, "sort-menu");
    harness.key(KeyCode::Esc);
    harness.select_row("trip to lisbon");
    harness.key(KeyCode::Char('m'));
    keep(&mut harness, "row-menu");
    harness.choose("move to trash");
    harness.key(KeyCode::BackTab);
    raven_tui::shell::toast::success(&mut harness.app, "saved diagram.png");
    harness.event(Event::Store(StoreEvent::Failed("could not restore the note: disk full".to_owned())));
    keep(&mut harness, "trash-and-toasts");
}
