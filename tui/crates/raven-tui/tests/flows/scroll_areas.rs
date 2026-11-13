//! `desktop/e2e/scroll-areas.spec.ts`: the explorer and the note scroll on their own; sorted by
//! a time, the explorer folds notes under collapsible date groups (X5); the tab strip keeps the
//! active tab in view.

use crossterm::event::{KeyCode, KeyModifiers, MouseEventKind};
use raven_tui::screens::tabs;

use crate::support::Harness;

/// The harness clock stands at 2025-11-13T02:13:20Z, in UTC.
const YESTERDAY: &str = "2025-11-12T12:00:00.000Z";
const OLDER: &str = "2025-09-29T12:00:00.000Z";

#[test]
fn the_explorer_and_the_note_scroll_on_their_own() {
    let titles: Vec<String> = (1..=80).map(|n| format!("note {n:02}")).collect();
    let long: String = (1..=200).map(|n| format!("paragraph {n}\n\n")).collect();
    let mut notes: Vec<(&str, &str)> = titles.iter().map(|title| (title.as_str(), "")).collect();
    notes.push(("long", &long));
    let mut harness = Harness::with_notes(120, 30, &notes);
    harness.open("long");
    let layout = harness.app.layout();
    let list = layout.explorer.expect("the explorer is shown");
    let top = |harness: &Harness| harness.app.note.as_ref().expect("open").editor.scroll_line();

    // The wheel over the list moves the list and leaves the note alone.
    for _ in 0..5 {
        harness.mouse(MouseEventKind::ScrollDown, list.x + 5, 10);
    }
    assert_eq!(harness.app.explorer.offset, 15);
    assert_eq!(top(&harness), 0);
    // The wheel over the note moves the note and leaves the list alone.
    for _ in 0..5 {
        harness.mouse(MouseEventKind::ScrollDown, layout.note.x + 20, 10);
    }
    assert_eq!(harness.app.explorer.offset, 15);
    assert!(top(&harness) > 0);
    // Nothing is ever drawn outside the terminal: every row is as wide as the screen.
    let screen = harness.screen();
    assert_eq!(screen.lines().count(), 30);
    // The explorer's footer and the note's status bar stay put.
    assert!(
        screen.lines().last().is_some_and(|line| line.contains("raven ⚙") && line.contains("characters"))
    );
}

fn dated() -> Harness {
    let mut harness = Harness::with_notes(
        120,
        40,
        &[
            ("Fresh", "a"),
            ("Also fresh", "b"),
            ("From yesterday", "c"),
            ("Older", "d"),
            ("Projects/Nested old", "e"),
        ],
    );
    harness.set_times("Fresh", None, Some("2025-11-13T02:13:19.000Z"));
    harness.set_times("Also fresh", Some(OLDER), Some("2025-11-13T02:00:00.000Z"));
    harness.set_times("From yesterday", Some(YESTERDAY), Some(YESTERDAY));
    harness.set_times("Older", Some(OLDER), Some("2025-09-29T12:00:01.000Z"));
    harness.set_times("Projects/Nested old", Some("2025-09-29T11:00:00.000Z"), Some(OLDER));
    harness
}

#[test]
fn sorted_by_time_the_explorer_folds_notes_under_collapsible_date_groups() {
    let mut harness = dated();
    // Modified (new to old) is the default: the groups are there, newest first, lowercase, each
    // with its count.
    assert_eq!(harness.groups(), ["today 2 notes", "yesterday 1 note", "september 2 notes"]);
    assert_eq!(harness.rows_under("today"), ["Fresh", "Also fresh"]);
    assert_eq!(harness.rows_under("yesterday"), ["From yesterday"]);
    // No folders: a title with a slash is a plain row inside its group.
    assert_eq!(harness.rows_under("september"), ["Older", "Projects/Nested old"]);
    let screen = harness.screen();
    assert!(
        screen.contains("▾ today") && screen.contains("2 notes") && screen.contains("1 note"),
        "{screen}"
    );

    // Fold today away: its rows go, the others stay.
    harness.key(KeyCode::Home);
    harness.key(KeyCode::Enter);
    assert_eq!(harness.rows_under("today"), Vec::<String>::new());
    assert_eq!(harness.rows_under("yesterday").len(), 1);
    assert_eq!(harness.groups()[0], "today 2 notes", "the heading keeps its count");
    assert!(harness.screen().contains("▸ today"));
    assert!(harness.app.note.is_none(), "Enter on a heading opens nothing");
    // The pointer unfolds it.
    let (x, y) = harness.cell_of("▸ today");
    harness.click(x + 2, y);
    assert_eq!(harness.rows_under("today").len(), 2);

    // Created time groups by the creation date instead.
    harness.key(KeyCode::Char('s'));
    harness.choose("created time (new to old)");
    assert_eq!(harness.groups(), ["today 1 note", "yesterday 1 note", "september 3 notes"]);
    assert_eq!(harness.rows_under("september"), ["Also fresh", "Older", "Projects/Nested old"]);

    // File name (a to z) is a flat list: no groups at all.
    harness.key(KeyCode::Char('s'));
    harness.choose("file name (a to z)");
    assert_eq!(harness.groups(), Vec::<String>::new());
    assert_eq!(harness.titles(), ["Also fresh", "Fresh", "From yesterday", "Older", "Projects/Nested old"]);
}

#[test]
fn the_bookmarks_and_the_trash_are_flat_whatever_the_sort() {
    let mut harness = dated();
    harness.select_row("Older");
    harness.key(KeyCode::Char('m'));
    harness.choose("bookmark");
    // The bookmark is an edit, so the note is in today's group now — and leads it.
    assert_eq!(harness.rows_under("today"), ["Older", "Fresh", "Also fresh"]);
    assert_eq!(harness.rows_under("september"), ["Projects/Nested old"]);
    harness.key(KeyCode::Tab);
    assert_eq!(harness.groups(), Vec::<String>::new());
    assert_eq!(harness.titles(), ["Older"]);
}

#[test]
fn rows_do_not_move_under_an_open_menu() {
    // X9: the order is held while a menu is open over the list (`hold` of NotesList.svelte).
    let mut harness = Harness::with_notes(120, 40, &[("a", ""), ("b", ""), ("c", "")]);
    assert_eq!(harness.titles(), ["c", "b", "a"]);
    harness.select_row("b");
    harness.key(KeyCode::Char('m'));
    // A sync brings an edit of "a" in: it would sort first.
    harness.set_times("a", None, Some("2099-01-01T00:00:00.000Z"));
    assert_eq!(harness.titles(), ["c", "b", "a"], "the rows stay where they are under the menu");
    assert_eq!(harness.menu(), ["bookmark", "move to trash"]);
    harness.key(KeyCode::Esc);
    assert_eq!(harness.titles(), ["a", "c", "b"], "the list sorts again when the menu closes");
    assert_eq!(harness.app.listed(harness.app.explorer.selected).map(|note| note.title.as_str()), Some("b"));
}

#[test]
fn the_tab_strip_keeps_the_active_tab_in_view() {
    let titles: Vec<String> = (0..14).map(|n| format!("Tab {n:02}")).collect();
    let notes: Vec<(&str, &str)> = titles.iter().map(|title| (title.as_str(), "x")).collect();
    let mut harness = Harness::with_notes(120, 40, &notes);
    harness.key(KeyCode::Char('s'));
    harness.choose("file name (a to z)");
    let shown = |harness: &mut Harness| {
        harness.draw();
        let strip = harness.app.layout().tabs.expect("the tab strip is shown");
        tabs::cells(&harness.app, strip).into_iter().map(|cell| cell.title).collect::<Vec<_>>()
    };

    // A couple of tabs fit: nothing to scroll.
    harness.open("Tab 00");
    harness.open("Tab 01");
    assert_eq!(shown(&mut harness), ["Tab 00", "Tab 01"]);
    for title in &titles[2..] {
        harness.open(title);
    }
    assert_eq!(harness.tabs().len(), 14);
    // Too many to fit: the strip has moved along, and the newest (active) tab is in view.
    let cells = shown(&mut harness);
    assert!(cells.len() < 14, "{cells:?}");
    assert_eq!(cells.last().map(String::as_str), Some("Tab 13"));
    assert!(harness.app.shell.tab_offset > 0);
    // Going round to the first tab brings it into view again.
    harness.chord(KeyCode::Tab, KeyModifiers::CONTROL);
    assert_eq!(harness.active_tab().as_deref(), Some("Tab 00"));
    let cells = shown(&mut harness);
    assert_eq!(cells.first().map(String::as_str), Some("Tab 00"));
    assert_eq!(harness.app.shell.tab_offset, 0);
    // No row is wider than the terminal.
    assert!(harness.screen().lines().all(|line| line.chars().count() <= 120));
}
