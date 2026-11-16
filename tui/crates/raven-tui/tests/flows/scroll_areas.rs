//! `desktop/e2e/scroll-areas.spec.ts` on the v2 pages: the list and the note each scroll on
//! their own page; the list is newest first, flat (no date groups, no sort menu, v2 §1.2), with
//! the time on the right; the row the editor came back from stays put (v1 X9) until the list is
//! opened fresh.

use crossterm::event::{KeyCode, MouseEventKind};

use crate::support::Harness;

/// The harness clock stands at 2025-11-13T02:13:20Z, in UTC.
const YESTERDAY: &str = "2025-11-12T12:00:00.000Z";
const OLDER: &str = "2025-09-29T12:00:00.000Z";

#[test]
fn the_list_and_the_note_scroll_on_their_own() {
    let titles: Vec<String> = (1..=80).map(|n| format!("note {n:02}")).collect();
    let long: String = (1..=200).map(|n| format!("paragraph {n}\n\n")).collect();
    let mut notes: Vec<(&str, &str)> = titles.iter().map(|title| (title.as_str(), "")).collect();
    notes.push(("long", &long));
    let mut harness = Harness::with_notes(120, 30, &notes);
    let page = harness.app.layout().page;
    // The wheel over the list moves the list, not the selection.
    for _ in 0..5 {
        harness.mouse(MouseEventKind::ScrollDown, page.x + 5, 10);
    }
    assert_eq!(harness.app.list.offset, 15);
    assert_eq!(harness.app.list.selected, 0);
    // The note scrolls on its own page.
    harness.open("long");
    let top = |harness: &Harness| harness.app.note.as_ref().expect("open").editor.scroll_line();
    let note = harness.app.layout().note;
    for _ in 0..5 {
        harness.mouse(MouseEventKind::ScrollDown, note.x + 20, note.y + 10);
    }
    assert!(top(&harness) > 0);
    // Nothing is ever drawn outside the terminal, and the two rows stay put at the bottom.
    let screen = harness.screen();
    assert_eq!(screen.lines().count(), 30);
    assert!(
        screen.lines().nth(28).is_some_and(|line| line.contains("NORMAL") && line.contains("words")),
        "{screen}"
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
fn the_list_is_last_modified_first_under_date_groups_with_times_on_the_right() {
    let mut harness = dated();
    assert_eq!(harness.titles(), ["Fresh", "Also fresh", "From yesterday", "Older", "Projects/Nested old"]);
    let screen = harness.screen();
    for (title, time) in [
        ("Fresh", "02:13"),
        ("Also fresh", "02:00"),
        ("From yesterday", "yesterday"),
        ("Older", "sep 29"),
        ("Projects/Nested old", "sep 29"),
    ] {
        let line = screen.lines().find(|line| line.contains(&format!(" {title} "))).expect("a row");
        assert!(line.trim_end().ends_with(time), "{title}: {line:?}");
    }
    // The desktop's date groups (owner 2026-11-16), each header above its rows, newest first.
    let lines: Vec<&str> = screen.lines().map(str::trim_end).collect();
    let at = |needle: &str| lines.iter().position(|line| line.contains(needle)).expect(needle);
    assert_eq!(lines[at("today")].trim(), "\u{f0d7} today  2 notes", "{screen}");
    assert_eq!(lines[at("yesterday  ")].trim(), "\u{f0d7} yesterday  1 note", "{screen}");
    assert_eq!(lines[at("september")].trim(), "\u{f0d7} september  2 notes", "{screen}");
    assert!(at("today") < at(" Fresh ") && at(" Also fresh ") < at("yesterday  "), "{screen}");
    assert!(
        at("yesterday  ") < at(" From yesterday ") && at(" From yesterday ") < at("september"),
        "{screen}"
    );
    assert!(at("september") < at(" Older "), "{screen}");
    // The keys step over the headers: `j` from the last of today is the first of yesterday.
    for c in ['g', 'g', 'j', 'j'] {
        harness.key(KeyCode::Char(c));
    }
    assert_eq!(
        harness.app.listed(harness.app.list.selected).map(|n| n.title.as_str()),
        Some("From yesterday")
    );
    harness.key(KeyCode::Char('k'));
    assert_eq!(harness.app.listed(harness.app.list.selected).map(|n| n.title.as_str()), Some("Also fresh"));
    // No sort menu: `s` does nothing.
    harness.key(KeyCode::Char('s'));
    assert!(harness.app.shell.popup.is_none());
}

#[test]
fn the_row_the_editor_came_back_from_stays_put_until_the_list_is_opened_fresh() {
    let mut harness = Harness::with_notes(120, 40, &[("a", ""), ("b", ""), ("c", "")]);
    assert_eq!(harness.titles(), ["c", "b", "a"]);
    harness.open("b");
    harness.vim("iedited<Esc>Q");
    // Saved, so "b" is the newest now — but it stays on its row, selected.
    assert_eq!(harness.stored("b").as_deref(), Some("edited"));
    assert_eq!(harness.titles(), ["c", "b", "a"], "the row stays where it was");
    assert_eq!(harness.app.listed(harness.app.list.selected).map(|note| note.title.as_str()), Some("b"));
    // A sync bringing an edit of "a" in does not move the rows either.
    harness.set_times("a", None, Some("2099-01-01T00:00:00.000Z"));
    assert_eq!(harness.titles(), ["c", "b", "a"]);
    // Opened fresh (Tab and back), the list sorts again.
    harness.key(KeyCode::Tab);
    harness.key(KeyCode::Tab);
    assert_eq!(harness.titles(), ["a", "b", "c"]);
    assert_eq!(harness.app.listed(harness.app.list.selected).map(|note| note.title.as_str()), Some("b"));
}
