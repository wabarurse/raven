//! `desktop/e2e/explorer.spec.ts`, "quick switcher creates and opens notes; ⌘N and ⌘W" (W11,
//! W1), and the default titles of `note-titles.spec.ts`.

use crossterm::event::{KeyCode, KeyModifiers};
use raven_tui::screens::{NOTE, POPUP};
use raven_tui::shell::Popup;

use crate::support::Harness;

fn title(harness: &Harness) -> Option<String> {
    harness.app.note.as_ref().map(|open| open.title.clone())
}

fn switcher_open(harness: &Harness) -> bool {
    matches!(harness.app.shell.popup, Some(Popup::Switcher(_)))
}

#[test]
fn the_quick_switcher_creates_and_opens_notes_and_ctrl_n_and_ctrl_w_work_on_tabs() {
    let mut harness = Harness::with_notes(120, 40, &[("Existing quick", "q")]);
    harness.ctrl('o');
    assert!(switcher_open(&harness));
    assert_eq!(harness.app.focus, POPUP);
    let screen = harness.screen();
    assert!(screen.contains("find or create a note..."), "{screen}");
    // With nothing typed every note is offered.
    assert!(screen.contains("Existing quick"), "{screen}");

    harness.type_text("Brand new idea");
    assert!(harness.screen().contains("create “Brand new idea”"));
    harness.key(KeyCode::Enter);
    assert!(harness.app.shell.popup.is_none());
    assert_eq!(title(&harness).as_deref(), Some("Brand new idea"));
    assert_eq!(harness.app.focus, NOTE);
    assert_eq!(harness.stored("Brand new idea").as_deref(), Some(""));

    // The tab strip has no quick-switcher button; the note menu (and Ctrl-O) opens it.
    harness.alt('m');
    assert!(harness.screen().contains("ctrl-o"), "the menu prints the shortcut");
    harness.choose("quick switcher");
    assert!(switcher_open(&harness));
    harness.type_text("existing");
    let Some(Popup::Switcher(palette)) = &harness.app.shell.popup else { panic!("the switcher is open") };
    assert_eq!(palette.results.first().map(|entry| entry.title.as_str()), Some("Existing quick"));
    assert_eq!(palette.active, 0);
    harness.key(KeyCode::Enter);
    assert_eq!(title(&harness).as_deref(), Some("Existing quick"));
    assert_eq!(harness.tabs(), ["Brand new idea", "Existing quick"]);

    // Escape dismisses without opening anything.
    harness.ctrl('o');
    harness.key(KeyCode::Esc);
    assert!(harness.app.shell.popup.is_none());
    assert_eq!(title(&harness).as_deref(), Some("Existing quick"));
    assert_eq!(harness.app.focus, NOTE);

    // Ctrl-N creates and opens a note in a new tab; Ctrl-W closes the active tab.
    harness.ctrl('n');
    assert_eq!(title(&harness).as_deref(), Some("new note (1)"));
    assert_eq!(harness.tabs().len(), 3);
    harness.ctrl('w');
    assert_eq!(harness.tabs(), ["Brand new idea", "Existing quick"]);
    assert_eq!(title(&harness).as_deref(), Some("Existing quick"));
}

#[test]
fn shift_enter_always_creates_and_a_legacy_terminal_has_alt_enter_for_it() {
    let mut harness = Harness::with_notes(120, 40, &[("plan", "p")]);
    harness.ctrl('o');
    harness.type_text("plan");
    harness.chord(KeyCode::Enter, KeyModifiers::SHIFT);
    // A second note with the same title, rather than the match.
    assert_eq!(harness.titles(), ["plan", "plan"]);
    assert_eq!(harness.text(), "");

    harness.ctrl('o');
    harness.type_text("other");
    harness.chord(KeyCode::Enter, KeyModifiers::ALT);
    assert_eq!(title(&harness).as_deref(), Some("other"));
}

#[test]
fn arrows_walk_the_results_backspace_edits_and_an_empty_query_creates_nothing() {
    let mut harness = Harness::with_notes(120, 40, &[("alpha one", ""), ("alpha two", ""), ("beta", "")]);
    harness.ctrl('o');
    harness.type_text("alphax");
    assert!(harness.screen().contains("create “alphax”"));
    harness.key(KeyCode::Backspace);
    let Some(Popup::Switcher(palette)) = &harness.app.shell.popup else { panic!("the switcher is open") };
    let found: Vec<String> = palette.results.iter().map(|entry| entry.title.clone()).collect();
    assert_eq!(found.len(), 2, "{found:?}");
    harness.key(KeyCode::Down);
    harness.key(KeyCode::Down);
    harness.key(KeyCode::Down);
    harness.key(KeyCode::Enter);
    assert_eq!(title(&harness), found.last().cloned());

    // Nothing typed and nothing listed: Enter does nothing.
    let mut empty = Harness::new(120, 40);
    empty.ctrl('o');
    empty.key(KeyCode::Enter);
    assert!(switcher_open(&empty));
    empty.chord(KeyCode::Enter, KeyModifiers::SHIFT);
    assert!(switcher_open(&empty));
    assert_eq!(empty.titles(), Vec::<String>::new());
}

#[test]
fn the_results_wait_for_the_index_thread_and_an_old_answer_is_dropped() {
    let mut harness = Harness::with_notes(120, 40, &[("alpha", ""), ("beta", "")]);
    harness.hold_index();
    harness.ctrl('o');
    harness.type_text("b");
    // The index thread is busy: the popup is open and typing is not held up by it.
    let Some(Popup::Switcher(palette)) = &harness.app.shell.popup else { panic!("the switcher is open") };
    assert_eq!((palette.query.as_str(), palette.results.len()), ("b", 0));
    harness.answer_index();
    let Some(Popup::Switcher(palette)) = &harness.app.shell.popup else { panic!("the switcher is open") };
    assert_eq!(palette.results.iter().map(|entry| entry.title.as_str()).collect::<Vec<_>>(), ["beta"]);
    // The answer asked for a frame.
    assert!(harness.app.needs_draw());
}

#[test]
fn new_notes_take_the_next_default_title_and_a_blank_title_from_the_switcher_is_not_made() {
    let mut harness = Harness::new(120, 40);
    harness.ctrl('n');
    harness.ctrl('n');
    assert_eq!(harness.tabs(), ["new note (1)", "new note (2)"]);
    // Spaces alone are not a title: nothing is created.
    harness.ctrl('o');
    harness.type_text("   ");
    harness.key(KeyCode::Enter);
    assert_eq!(harness.titles().len(), 2);
}
