//! `desktop/e2e/notes-core.spec.ts`, the part phase 1 covers: write a note and have it kept.

use crossterm::event::{KeyCode, KeyModifiers};
use raven_tui::app::AUTOSAVE_MS;
use raven_tui::{Event, StoreEvent, StoreRequest};

use crate::support::Harness;

#[test]
fn create_type_quit_relaunch_and_the_text_is_there() {
    let mut harness = Harness::new(120, 40);
    assert!(harness.screen().contains("no notes yet"));

    harness.new_note();
    assert_eq!(harness.titles(), ["new note (1)"]);
    harness.type_text("Kept across a relaunch.\nSecond line.");
    harness.ex("qa");
    assert!(harness.quit);
    assert_eq!(harness.saves(), ["Kept across a relaunch.\nSecond line."]);

    let mut harness = harness.relaunch();
    assert_eq!(harness.titles(), ["new note (1)"]);
    harness.key(KeyCode::Enter);
    assert_eq!(harness.text(), "Kept across a relaunch.\nSecond line.");
    let screen = harness.screen();
    assert!(screen.contains("Kept across a relaunch."), "{screen}");
    assert!(screen.contains("live preview  6 words"), "{screen}");
}

#[test]
fn autosave_waits_for_a_pause_in_typing() {
    let mut harness = Harness::new(120, 40);
    harness.new_note();
    harness.type_text("a");
    harness.advance(AUTOSAVE_MS - 1);
    assert_eq!(harness.saves(), [] as [&str; 0], "nothing is written while the pause is shorter");

    // Typing again restarts the wait.
    harness.type_text("b");
    harness.advance(AUTOSAVE_MS - 1);
    assert_eq!(harness.saves(), [] as [&str; 0]);
    harness.advance(1);
    assert_eq!(harness.saves(), ["ab"]);
    assert_eq!(harness.stored("new note (1)").as_deref(), Some("ab"));

    // Nothing changed since: no second write, and no timer left running.
    harness.advance(10 * AUTOSAVE_MS);
    assert_eq!(harness.saves(), ["ab"]);
    assert_eq!(harness.app.next_deadline(), None);
}

#[test]
fn moving_the_cursor_does_not_save() {
    let mut harness = Harness::with_notes(120, 40, &[("a", "one\ntwo")]);
    harness.open("a");
    harness.key(KeyCode::Down);
    harness.chord(KeyCode::End, KeyModifiers::SHIFT);
    harness.advance(10 * AUTOSAVE_MS);
    assert_eq!(harness.saves(), [] as [&str; 0]);
}

#[test]
fn opening_another_note_saves_the_one_being_left() {
    let mut harness = Harness::with_notes(120, 40, &[("first", "1"), ("second", "2")]);
    harness.open("first");
    harness.append();
    harness.type_text(" more");
    harness.open("second");
    assert_eq!(harness.saves(), ["1 more"]);
    assert_eq!(harness.text(), "2");

    // And a new note saves the open one first.
    harness.vim("ix<Esc>");
    harness.new_note();
    assert_eq!(harness.saves(), ["1 more", "x2"]);
    assert_eq!(harness.stored("second").as_deref(), Some("x2"));
}

#[test]
fn a_failed_save_is_shown_and_tried_again_on_quit() {
    let mut harness = Harness::new(120, 40);
    harness.new_note();
    harness.type_text("kept");
    let id = harness.app.note.as_ref().expect("a note is open").id.clone();
    // The app asks for a save; the store answers that it failed.
    let commands = harness.app.update(Event::Tick, AUTOSAVE_MS);
    let [
        raven_tui::Command::Store(StoreRequest::Save { seq, .. }),
        raven_tui::Command::Store(StoreRequest::SaveUndo { .. }),
    ] = commands.as_slice()
    else {
        panic!("expected one save, got {commands:?}");
    };
    harness.event(Event::Store(StoreEvent::SaveFailed { id, seq: *seq, error: "disk full".to_owned() }));
    assert!(harness.screen().contains("could not save: disk full"));
    assert!(harness.app.note.as_ref().is_some_and(|open| open.is_unsaved()));

    harness.ex("qa");
    assert_eq!(harness.saves(), ["kept"], "quitting sends the text again");
    assert_eq!(harness.stored("new note (1)").as_deref(), Some("kept"));
}

#[test]
fn undo_and_redo() {
    let mut harness = Harness::new(120, 40);
    harness.new_note();
    harness.vim("one<Esc>");
    harness.vim("a two<Esc>");
    assert_eq!(harness.text(), "one two");
    harness.vim("u");
    assert_eq!(harness.text(), "one");
    harness.vim("<C-r>");
    assert_eq!(harness.text(), "one two");
    harness.vim("uu");
    assert_eq!(harness.text(), "");
    harness.vim("u");
    assert_eq!(harness.text(), "", "undo past the start does nothing");
}

#[test]
fn yank_delete_and_put_go_through_the_system_clipboard() {
    let mut harness = Harness::new(120, 40);
    harness.new_note();
    harness.vim("alpha beta<Esc>");
    // The unnamed register is the clipboard (`clipboard=unnamedplus`, v2 §1.3).
    harness.vim("yiw");
    assert_eq!(harness.copied, ["beta"]);
    harness.vim("diw");
    assert_eq!(harness.copied, ["beta", "beta"]);
    assert_eq!(harness.text(), "alpha ");

    // Text copied in another app is read when the terminal gets the focus back; `p` puts it.
    harness.clipboard = Some("gamma\r\ndelta".to_owned());
    harness.event(Event::FocusGained);
    harness.vim("$p");
    assert_eq!(harness.text(), "alpha gamma\ndelta");

    // A bracketed paste from the terminal goes in as one edit, and one undo takes it out.
    harness.vim("G$");
    harness.paste(" (pasted [text])");
    assert_eq!(harness.text(), "alpha gamma\ndelta (pasted [text])");
    harness.vim("u");
    assert_eq!(harness.text(), "alpha gamma\ndelta");
}

#[test]
fn text_typed_at_the_list_does_not_reach_the_note() {
    let mut harness = Harness::with_notes(120, 40, &[("a", "body")]);
    harness.open("a");
    harness.vim("Q");
    harness.type_text("xyz");
    harness.paste("pasted");
    harness.key(KeyCode::Enter);
    assert_eq!(harness.text(), "body");
    harness.advance(10 * AUTOSAVE_MS);
    assert_eq!(harness.saves(), [] as [&str; 0]);
}
