//! `desktop/e2e/explorer.spec.ts`, "a flat list, sorting and the trash" (X2, X4, X7, X8, X10):
//! the sort menu, the three sections, a row's menu, trash → restore and trash → delete forever.
//! Renaming from the title field is the inline title's (E13, phase 6).

use crossterm::event::{KeyCode, MouseButton, MouseEventKind};
use raven_tui::StoreRequest;
use raven_tui::screens::EXPLORER;
use raven_tui::screens::explorer::{Section, Sort};
use raven_tui::shell::Popup;

use crate::support::Harness;

fn seeded() -> Harness {
    Harness::with_notes(120, 40, &[("Zeta", "z"), ("Alpha", "a"), ("Projects/Ideas", "i")])
}

#[test]
fn the_sort_menu_marks_the_order_in_force_and_keeps_the_choice() {
    let mut harness = seeded();
    // Modified time (new to old) is the default: a note edited later moves up.
    harness.set_times("Zeta", None, Some("2099-01-01T00:00:00.000Z"));
    assert_eq!(harness.titles()[0], "Zeta");

    harness.key(KeyCode::Char('s'));
    assert_eq!(
        harness.menu(),
        ["✓ modified time (new to old)", "created time (new to old)", "file name (a to z)"]
    );
    let screen = harness.screen();
    assert!(screen.contains("✓ modified time (new to old)"), "{screen}");
    harness.choose("file name (a to z)");
    assert!(harness.app.shell.popup.is_none());
    assert_eq!(harness.app.focus, EXPLORER);
    // There are no folders: a title with a slash is one row showing the whole title.
    assert_eq!(harness.titles(), ["Alpha", "Projects/Ideas", "Zeta"]);
    assert_eq!(harness.saved_settings().get_str("twozero.notes.sort"), Some("title"));

    // The choice is still there after a relaunch.
    let harness = harness.relaunch();
    assert_eq!(harness.app.sort, Sort::Title);
    assert_eq!(harness.titles(), ["Alpha", "Projects/Ideas", "Zeta"]);
}

#[test]
fn the_sort_button_opens_the_same_menu_and_escape_closes_it() {
    let mut harness = seeded();
    let pane = harness.app.layout().explorer.expect("the explorer is shown");
    let (x, y) = harness.cell_of("⇅");
    assert!(x < pane.right() && y == 0);
    harness.click(x, y);
    assert!(matches!(harness.app.shell.popup, Some(Popup::Menu(_))));
    harness.key(KeyCode::Esc);
    assert!(harness.app.shell.popup.is_none());
    // A press outside an open menu closes it and does nothing else.
    harness.click(x, y);
    harness.click(100, 30);
    assert!(harness.app.shell.popup.is_none());
    assert!(harness.app.note.is_none());
}

#[test]
fn the_strip_holds_only_new_note_and_the_places_are_words() {
    let mut harness = seeded();
    let pane = harness.app.layout().explorer.expect("the explorer is shown");
    let screen = harness.screen();
    let row = |at: usize| -> String {
        screen
            .lines()
            .nth(at)
            .unwrap_or_default()
            .chars()
            .skip(usize::from(pane.x))
            .take(usize::from(pane.width))
            .collect()
    };
    // The strip: the sort menu and "+"; no search button.
    assert_eq!(row(0).split_whitespace().collect::<Vec<_>>(), ["⇅", "+"]);
    assert_eq!(row(1).split_whitespace().collect::<Vec<_>>(), ["notes", "bookmarks", "trash"]);
    assert!(!screen.contains("search"), "{screen}");
}

#[test]
fn a_row_menu_offers_bookmark_and_move_to_trash() {
    let mut harness = seeded();
    harness.select_row("Alpha");
    harness.key(KeyCode::Char('m'));
    assert_eq!(harness.menu(), ["bookmark", "move to trash"]);
    harness.key(KeyCode::Esc);
    assert!(harness.app.shell.popup.is_none());
    assert_eq!(harness.app.focus, EXPLORER);

    // A right click on a row opens the same menu for that row.
    let (x, y) = harness.cell_of("Zeta");
    harness.mouse(MouseEventKind::Down(MouseButton::Right), x, y);
    assert_eq!(harness.menu(), ["bookmark", "move to trash"]);
    assert_eq!(
        harness.app.listed(harness.app.explorer.selected).map(|note| note.title.as_str()),
        Some("Zeta")
    );
    harness.key(KeyCode::Esc);
}

#[test]
fn trash_then_restore_then_trash_and_delete_forever() {
    let mut harness = seeded();
    harness.select_row("Zeta");
    harness.key(KeyCode::Char('m'));
    harness.choose("move to trash");
    assert_eq!(harness.row_flags("Zeta"), Some((false, true)));
    assert_eq!(harness.titles(), ["Projects/Ideas", "Alpha"]);
    // The trash tab shows how many notes it holds.
    assert!(harness.screen().contains("trash 1"));

    // The trash section, from the keyboard: Tab walks notes → bookmarks → trash.
    harness.key(KeyCode::Tab);
    harness.key(KeyCode::Tab);
    assert_eq!(harness.app.explorer.section, Section::Trash);
    assert_eq!(harness.titles(), ["Zeta"]);
    // A trashed note does not open; Enter shows its two actions.
    harness.key(KeyCode::Enter);
    assert!(harness.app.note.is_none());
    assert_eq!(harness.menu(), ["restore", "delete forever"]);
    harness.choose("restore");
    assert_eq!(harness.row_flags("Zeta"), Some((false, false)));
    assert!(harness.explorer_text().contains("nothing in trash."));

    // Back in the notes; trash it again, this time for good, with the row's own buttons.
    harness.key(KeyCode::Tab);
    assert_eq!(harness.app.explorer.section, Section::Notes);
    assert!(harness.titles().contains(&"Zeta".to_owned()));
    harness.select_row("Zeta");
    harness.key(KeyCode::Char('m'));
    harness.choose("move to trash");
    let (x, y) = harness.cell_of("trash 1");
    harness.click(x, y);
    assert_eq!(harness.app.explorer.section, Section::Trash);
    let (x, y) = harness.cell_of("✕");
    harness.click(x, y);
    assert_eq!(harness.row_flags("Zeta"), None);
    assert!(
        harness.sent.contains(&StoreRequest::DeleteForever {
            id: harness
                .sent
                .iter()
                .find_map(|request| match request {
                    StoreRequest::Trash { id } => Some(id.clone()),
                    _ => None,
                })
                .expect("a note was trashed"),
        })
    );
    assert!(harness.explorer_text().contains("nothing in trash."));
    assert!(!harness.screen().contains("trash 1"));
}

#[test]
fn the_restore_button_of_a_trashed_row_brings_it_back() {
    let mut harness = seeded();
    harness.select_row("Alpha");
    harness.key(KeyCode::Char('m'));
    harness.choose("move to trash");
    harness.key(KeyCode::BackTab);
    assert_eq!(harness.app.explorer.section, Section::Trash);
    let (x, y) = harness.cell_of("↺");
    harness.click(x, y);
    assert_eq!(harness.row_flags("Alpha"), Some((false, false)));
    assert_eq!(harness.titles(), Vec::<String>::new());
}

#[test]
fn moving_the_open_note_to_the_trash_closes_it_first() {
    let mut harness = seeded();
    harness.open("Alpha");
    harness.type_text("unsaved ");
    harness.select_row("Alpha");
    harness.key(KeyCode::Char('m'));
    harness.choose("move to trash");
    // Its text was saved before it went, and its tab is gone.
    assert_eq!(harness.saves(), ["unsaved a"]);
    assert!(harness.app.note.is_none());
    assert_eq!(harness.tabs(), Vec::<String>::new());
    assert!(harness.screen().contains("no file is open"));
}

#[test]
fn the_note_menu_has_export_pdf_and_no_theme_switch() {
    let mut harness = seeded();
    harness.open("Alpha");
    harness.alt('m');
    let menu = harness.menu();
    assert!(menu.contains(&"export pdf…".to_owned()), "{menu:?}");
    assert!(!menu.iter().any(|label| label.contains("theme")), "{menu:?}");
    harness.key(KeyCode::Esc);
}

#[test]
fn hiding_the_explorer_keeps_the_ribbon_in_place() {
    let mut harness = seeded();
    harness.open("Alpha");
    let ribbon = harness.app.layout().ribbon;
    harness.ctrl('\\');
    assert!(harness.app.layout().explorer.is_none());
    assert_eq!(harness.app.layout().ribbon, ribbon);
    // ⌘J does the same where the terminal can send it (the kitty keyboard protocol).
    harness.ctrl('j');
    assert!(harness.app.layout().explorer.is_some());
}
