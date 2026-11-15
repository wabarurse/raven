//! The list page (v2 §1.1, §1.2) in every state at both sizes: notes (with tags from 100
//! columns), hnotes (`screens/hnotes.rs`), a search, empty, offline, the trash, the page's keys,
//! ⌥Space search over it and the command row.

use crossterm::event::{KeyCode, KeyModifiers};
use raven_testkit::FakeApi;
use raven_tui::Event;
use raven_tui::remote_worker::{RemoteError, RemoteEvent};

use crate::snapshot_at_both_sizes;
use crate::support::{Env, Harness};

/// The sketch's notes, edited over the last weeks (the harness clock stands at
/// 2025-11-13T02:13:20Z, UTC).
const NOTES: &[(&str, &str, &str)] = &[
    ("new note (3)", "", "2025-10-03T09:00:00.000Z"),
    ("quotes", "", "2025-10-12T09:00:00.000Z"),
    ("garden plan", "", "2025-10-21T09:00:00.000Z"),
    ("books 2026", "#reading", "2025-10-30T09:00:00.000Z"),
    ("recipes", "", "2025-11-02T09:00:00.000Z"),
    ("physics: waves recap", "#school", "2025-11-08T09:00:00.000Z"),
    ("trip to lisbon", "#travel", "2025-11-09T09:00:00.000Z"),
    ("sam 1:1", "#work", "2025-11-10T09:00:00.000Z"),
    ("raven tui v2 ideas", "#raven", "2025-11-12T18:00:00.000Z"),
    ("reading list", "", "2025-11-12T09:00:00.000Z"),
    ("budget", "#money", "2025-11-13T01:40:00.000Z"),
    ("meeting notes 2026-11-14", "#work #q4", "2025-11-13T02:02:00.000Z"),
];

fn sketch(harness: &mut Harness) {
    for (title, text, _) in NOTES {
        let write = raven_store::NoteWrite {
            title: Some((*title).to_owned()),
            ..raven_store::NoteWrite::content(*text)
        };
        harness.store.create_note(&write).expect("a note");
    }
    for (title, _, updated) in NOTES {
        harness.set_times(title, None, Some(updated));
    }
    harness.key(KeyCode::Char('j'));
}

#[test]
fn notes() {
    snapshot_at_both_sizes("list_notes", &[], sketch);
}

#[test]
fn empty() {
    snapshot_at_both_sizes("list_empty", &[], |_| {});
}

#[test]
fn a_search() {
    snapshot_at_both_sizes("list_search", &[], |harness| {
        sketch(harness);
        for c in "/work".chars() {
            harness.key(KeyCode::Char(c));
        }
    });
}

#[test]
fn a_search_kept() {
    snapshot_at_both_sizes("list_search_kept", &[], |harness| {
        sketch(harness);
        for c in "/re".chars() {
            harness.key(KeyCode::Char(c));
        }
        harness.key(KeyCode::Enter);
        harness.key(KeyCode::Char('n'));
    });
}

/// The server cannot be reached: sync says so in the header, and the hnotes say why they are
/// not there.
#[test]
fn offline() {
    snapshot_at_both_sizes("list_offline", &[], |harness| {
        sketch(harness);
        harness.connect(&Env { api_url: Some("http://127.0.0.1:9".to_owned()), ..Env::default() });
        let error =
            RemoteError { message: "the server could not be reached".to_owned(), token_rejected: false };
        harness.key(KeyCode::Tab);
        harness.event(Event::Remote(RemoteEvent::Hnotes(Err(error))));
    });
}

#[test]
fn synced() {
    snapshot_at_both_sizes("list_synced", &[], |harness| {
        // A server of its own for each size, so the second run pulls nothing of the first's.
        let api = FakeApi::start();
        sketch(harness);
        harness.connect(&Env::pinned(&api));
    });
}

#[test]
fn the_trash() {
    snapshot_at_both_sizes("list_trash", &[], |harness| {
        sketch(harness);
        harness.key(KeyCode::Char('d'));
        harness.key(KeyCode::Char('d'));
        harness.key(KeyCode::Char('d'));
        harness.key(KeyCode::Char('d'));
        harness.ex("trash");
        harness.key(KeyCode::Char('d'));
        harness.key(KeyCode::Char('d'));
    });
}

#[test]
fn the_keys_of_the_page() {
    snapshot_at_both_sizes("list_help", &[], |harness| {
        sketch(harness);
        harness.key(KeyCode::Char('?'));
    });
}

#[test]
fn option_space_search_over_the_list() {
    snapshot_at_both_sizes("list_find", &[], |harness| {
        sketch(harness);
        harness.chord(KeyCode::Char(' '), KeyModifiers::ALT);
        for c in "re".chars() {
            harness.key(KeyCode::Char(c));
        }
    });
}

#[test]
fn the_command_row() {
    snapshot_at_both_sizes("list_command", &[], |harness| {
        sketch(harness);
        harness.key(KeyCode::Char('5'));
        harness.key(KeyCode::Char(':'));
        for c in "settings ch".chars() {
            harness.key(KeyCode::Char(c));
        }
    });
}

#[test]
fn a_count_being_typed() {
    snapshot_at_both_sizes("list_count", &[], |harness| {
        sketch(harness);
        harness.key(KeyCode::Char('1'));
        harness.key(KeyCode::Char('2'));
    });
}
