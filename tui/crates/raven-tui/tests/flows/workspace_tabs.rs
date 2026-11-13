//! Tabs, history and where a note was left (W1–W3, W10) — the workspace half of
//! `desktop/e2e/notes-core.spec.ts`, on the ported `raven_core::workspace` model.

use crossterm::event::{KeyCode, KeyModifiers};
use raven_tui::screens::{EXPLORER, NOTE};

use crate::support::Harness;

const NOTES: &[(&str, &str)] = &[("one", "first"), ("two", "second"), ("three", "third")];

fn opened() -> Harness {
    let mut harness = Harness::with_notes(120, 40, NOTES);
    for title in ["one", "two", "three"] {
        harness.open(title);
    }
    harness
}

#[test]
fn opening_notes_makes_tabs_and_ctrl_tab_walks_them_around_the_ends() {
    let mut harness = opened();
    assert_eq!(harness.tabs(), ["one", "two", "three"]);
    assert_eq!(harness.active_tab().as_deref(), Some("three"));
    let screen = harness.screen();
    let strip = screen.lines().next().unwrap_or_default();
    assert!(strip.contains("one ×") && strip.contains("two ×") && strip.contains("three ×"), "{strip}");

    harness.chord(KeyCode::Tab, KeyModifiers::CONTROL);
    assert_eq!(harness.active_tab().as_deref(), Some("one"));
    assert_eq!(harness.text(), "first");
    harness.chord(KeyCode::BackTab, KeyModifiers::CONTROL | KeyModifiers::SHIFT);
    assert_eq!(harness.active_tab().as_deref(), Some("three"));
    // A legacy terminal sends Ctrl-Tab as Tab: Alt-. and Alt-, are the keys there.
    harness.alt('.');
    assert_eq!(harness.active_tab().as_deref(), Some("one"));
    harness.alt(',');
    assert_eq!(harness.active_tab().as_deref(), Some("three"));
    // Opening a note that already has a tab goes to it; no second tab.
    harness.open("two");
    assert_eq!(harness.tabs(), ["one", "two", "three"]);
    assert_eq!(harness.active_tab().as_deref(), Some("two"));
}

#[test]
fn back_and_forward_follow_the_history() {
    let mut harness = opened();
    let strip = harness.app.layout().tabs.expect("the tab strip is shown");
    // The back button, then Alt-← from outside the editor (inside it Alt-← moves by a word).
    harness.click(strip.x + 1, strip.y);
    assert_eq!(harness.active_tab().as_deref(), Some("two"));
    harness.app.set_focus(EXPLORER);
    harness.chord(KeyCode::Left, KeyModifiers::ALT);
    assert_eq!(harness.active_tab().as_deref(), Some("one"));
    harness.app.set_focus(EXPLORER);
    harness.chord(KeyCode::Left, KeyModifiers::ALT);
    assert_eq!(harness.active_tab().as_deref(), Some("one"), "there is nothing further back");
    harness.app.set_focus(EXPLORER);
    harness.chord(KeyCode::Right, KeyModifiers::ALT);
    assert_eq!(harness.active_tab().as_deref(), Some("two"));
    harness.click(strip.x + 3, strip.y);
    assert_eq!(harness.active_tab().as_deref(), Some("three"));
    // In the editor the chord is a word motion, as on the desktop.
    assert_eq!(harness.app.focus, NOTE);
    harness.chord(KeyCode::Left, KeyModifiers::ALT);
    assert_eq!(harness.active_tab().as_deref(), Some("three"));
}

#[test]
fn closing_a_tab_saves_it_and_shows_the_last_one() {
    let mut harness = opened();
    harness.type_text("typed ");
    // The × of the active tab.
    let strip = harness.app.layout().tabs.expect("the tab strip is shown");
    let cells = raven_tui::screens::tabs::cells(&harness.app, strip);
    let three = cells.iter().find(|cell| cell.title == "three").expect("the tab");
    harness.click(three.close(), strip.y);
    assert_eq!(harness.saves(), ["typed third"]);
    assert_eq!(harness.tabs(), ["one", "two"]);
    assert_eq!(harness.active_tab().as_deref(), Some("two"));
    assert_eq!(harness.text(), "second");

    harness.ctrl('w');
    harness.ctrl('w');
    assert_eq!(harness.tabs(), Vec::<String>::new());
    assert!(harness.app.note.is_none());
    assert!(harness.screen().contains("no file is open"));
    assert_eq!(harness.app.focus, EXPLORER);
    // With nothing open Ctrl-W does nothing.
    harness.ctrl('w');
    assert!(!harness.quit);
}

#[test]
fn the_tabs_and_the_active_one_come_back_after_a_relaunch() {
    let mut harness = opened();
    harness.open("two");
    let harness = harness.relaunch();
    assert_eq!(harness.tabs(), ["one", "two", "three"]);
    assert_eq!(harness.active_tab().as_deref(), Some("two"));
    assert_eq!(harness.text(), "second");
    // Launch leaves the keyboard in the list.
    assert_eq!(harness.app.focus, EXPLORER);
}

#[test]
fn a_tab_whose_note_is_gone_closes() {
    let mut harness = opened();
    // Another device deleted the note; a sync brought that here.
    harness
        .store
        .connection()
        .execute("UPDATE notes SET is_deleted = 1 WHERE title = 'three'", [])
        .expect("the note is deleted");
    harness.reload();
    assert_eq!(harness.tabs(), ["one", "two"]);
    assert_eq!(harness.active_tab().as_deref(), Some("two"));
    assert_eq!(harness.text(), "second");
}

#[test]
fn a_note_reopens_where_it_was_left() {
    let long: String = (1..=120).map(|n| format!("line {n}\n")).collect();
    let mut harness = Harness::with_notes(120, 40, &[("long", &long), ("short", "s")]);
    harness.open("long");
    for _ in 0..3 {
        harness.key(KeyCode::PageDown);
    }
    harness.key(KeyCode::Right);
    harness.key(KeyCode::Right);
    let caret = harness.caret();
    let top = harness.app.note.as_ref().expect("open").editor.scroll_line();
    assert!(caret > 100 && top > 0, "{caret} {top}");

    // Another tab and back: the caret and the scroll are where they were.
    harness.open("short");
    harness.open("long");
    assert_eq!(harness.caret(), caret);
    assert_eq!(harness.app.note.as_ref().expect("open").editor.scroll_line(), top);

    // And after quitting and starting again (`twozero.notes.positions`).
    harness.ctrl('q');
    assert!(harness.quit);
    let saved = harness.saved_settings();
    let positions = saved.get("twozero.notes.positions").expect("positions are kept");
    assert!(positions.as_object().is_some_and(|entries| entries.len() == 2), "{positions}");
    let harness = harness.relaunch();
    assert_eq!(harness.active_tab().as_deref(), Some("long"));
    assert_eq!(harness.caret(), caret);
    assert_eq!(harness.app.note.as_ref().expect("open").editor.scroll_line(), top);
}

#[test]
fn a_stored_workspace_the_desktop_wrote_is_read() {
    let harness = Harness::with_notes(120, 40, NOTES);
    let ids: Vec<String> = harness.app.notes.iter().map(|note| note.id.clone()).collect();
    let mut settings = harness.saved_settings();
    // The desktop keeps the blob as a string of JSON; either form is read.
    let blob = serde_json::json!({ "tabs": [ids[0], "gone", ids[1]], "active": ids[1], "back": [ids[0]], "forward": [] });
    settings.set("twozero.notes.workspace", blob);
    settings.save().expect("settings.json is written");
    let harness = harness.relaunch();
    // The tab of a note that does not exist is dropped.
    assert_eq!(harness.app.shell.workspace.tabs, [ids[0].clone(), ids[1].clone()]);
    assert_eq!(harness.app.shell.workspace.active.as_deref(), Some(ids[1].as_str()));
    assert_eq!(harness.app.shell.workspace.back, [ids[0].clone()]);
}
