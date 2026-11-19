//! `desktop/e2e/legacy-wiki-links.spec.ts` (WAB-201): notes that had "related item" links on
//! the server keep their text exactly, whether they were here already or arrive with a pull,
//! and the `[[` completion list is on the terminal's own background (owner 2026-11-16) with
//! readable text and a selected row that stands out.
//!
//! The related-items endpoint (`/api/links`) is never asked: the fake API refuses nothing and
//! records everything, so the flow asserts no request went there.

use crossterm::event::{KeyCode, KeyModifiers};
use ratatui::style::Color;
use raven_testkit::FakeApi;
use serde_json::json;

use crate::support::{Env, Harness};

const NOTES: [(&str, &str, &str); 3] = [
    ("legacy-a", "Alpha", "Alpha\n\nOriginal body"),
    ("legacy-b", "Beta", "Beta"),
    ("legacy-c", "Gamma", "Gamma"),
];

fn contents(harness: &Harness) -> Vec<(String, String)> {
    let mut notes: Vec<_> = harness
        .store
        .list_notes()
        .expect("the notes can be read")
        .into_iter()
        .map(|note| (note.title, note.content))
        .collect();
    notes.sort();
    notes
}

fn expected() -> Vec<(String, String)> {
    NOTES.iter().map(|(_, title, content)| ((*title).to_owned(), (*content).to_owned())).collect()
}

/// Relative luminance of a colour, as WCAG has it (the spec's `luminance`).
fn luminance(color: Color) -> f64 {
    let Color::Rgb(r, g, b) = color else { panic!("{color:?} is not a truecolor value") };
    let channel = |value: u8| {
        let v = f64::from(value) / 255.0;
        if v <= 0.04045 { v / 12.92 } else { ((v + 0.055) / 1.055).powf(2.4) }
    };
    0.2126 * channel(r) + 0.7152 * channel(g) + 0.0722 * channel(b)
}

fn the_text_is_kept_and_the_list_is_dark(mut harness: Harness, api: &FakeApi) {
    assert_eq!(contents(&harness), expected());
    harness.open("Alpha");
    harness.chord(KeyCode::End, KeyModifiers::CONTROL);
    // Away through the explorer and back: nothing was typed, nothing is written.
    harness.open("Beta");
    assert_eq!(harness.text(), "Beta");
    harness.open("Alpha");
    assert_eq!(harness.text(), "Alpha\n\nOriginal body");

    let mut harness = harness.relaunch();
    harness.connect(&Env::pinned(api));
    assert_eq!(contents(&harness), expected());

    harness.open("Alpha");
    harness.vim("Go");
    harness.type_text("[[");
    let open = harness.app.note.as_ref().expect("a note is open");
    let mut labels = open.completion.as_ref().expect("the list is open").labels();
    assert_eq!(labels.pop(), Some("create new note"), "\"create\" is the last option");
    labels.sort_unstable();
    assert_eq!(labels, ["Alpha", "Beta", "Gamma"]);

    // The list is on screen: the terminal's background, light text (the dark terminals the
    // theme is made for), and a selected row that differs.
    let (x, y) = harness.cell_of("create new note");
    let panel = harness.style_at(x, y);
    let selected = harness.style_at(x, y - 3);
    assert_eq!(harness.style_at(x, y - 1).bg, panel.bg, "only the first row is selected");
    assert_eq!(panel.bg, Some(Color::Reset), "no background of its own");
    let foreground = luminance(panel.fg.expect("a colour"));
    let dark_terminal = luminance(Color::Rgb(0x1e, 0x1e, 0x1e));
    assert!((foreground + 0.05) / (dark_terminal + 0.05) > 4.5);
    assert_ne!(selected.bg, panel.bg);

    harness.key(KeyCode::Esc);
    assert!(harness.app.note.as_ref().expect("still open").completion.is_none());
    assert_eq!(harness.count("create new note"), 0);
    assert!(harness.blocked().is_empty());
    assert!(api.calls().iter().all(|call| !call.path().contains("/api/links")));
}

#[test]
fn preserves_note_text_with_related_items_from_local_and_uses_a_dark_completion_menu() {
    let api = FakeApi::start();
    let notes: Vec<_> = NOTES.iter().map(|(_, title, content)| (*title, *content)).collect();
    let mut harness = Harness::with_notes(120, 40, &notes);
    harness.connect(&Env::pinned(&api));
    the_text_is_kept_and_the_list_is_dark(harness, &api);
}

#[test]
fn preserves_note_text_with_related_items_from_delayed_sync_and_uses_a_dark_completion_menu() {
    let api = FakeApi::start();
    let mut harness = Harness::new(120, 40);
    harness.connect(&Env::pinned(&api));
    assert!(harness.titles().is_empty());
    // The notes arrive later, with a pull.
    for (id, title, content) in NOTES {
        let at = "2026-09-14T09:00:00.000Z";
        api.seed(json!({ "id": id, "title": title, "content": content, "isPinned": false, "isDeleted": false, "createdAt": at, "updatedAt": at }));
    }
    harness.ex("sync");
    the_text_is_kept_and_the_list_is_dark(harness, &api);
}
