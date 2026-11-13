//! `desktop/e2e/note-public-link.spec.ts` (WAB-45, P1): a note is private until published.
//! The note menu's "public link" switch flips the flag and keeps the menu open; "open in
//! browser" hands `/share/note/{id}` to the system browser (recorded here, never opened) and is
//! disabled while the note is private. The graph has its own link, to a page that hides every
//! name. Then what only the terminal has: "copy link", and unpublishing being the same step.

use crossterm::event::KeyCode;
use raven_core::share_links::{LINK_COPIED, NOTE_NOT_PUBLIC};
use raven_testkit::FakeApi;
use raven_tui::StoreRequest;
use raven_tui::shell::Popup;
use raven_tui::shell::toast::ToastKind;

use crate::support::{Env, Harness};

fn enabled(harness: &Harness, label: &str) -> bool {
    match &harness.app.shell.popup {
        Some(Popup::Menu(menu)) => {
            menu.items.iter().find(|item| item.label == label).is_some_and(|item| item.enabled)
        }
        _ => panic!("no menu is open"),
    }
}

fn is_public(harness: &Harness, title: &str) -> i64 {
    harness
        .store
        .connection()
        .query_row("SELECT is_public FROM notes WHERE title = ?1", [title], |row| row.get(0))
        .expect("the note is stored")
}

fn publish_requests(harness: &Harness) -> Vec<bool> {
    harness
        .sent
        .iter()
        .filter_map(|request| match request {
            StoreRequest::SetPublic { on, .. } => Some(*on),
            _ => None,
        })
        .collect()
}

#[test]
fn a_note_is_private_until_published_and_only_then_opens_in_the_browser() {
    let api = FakeApi::start();
    let mut harness = Harness::with_notes(120, 40, &[("Shared subject", "body")]);
    harness.connect(&Env::pinned(&api));
    harness.open("Shared subject");
    let id = harness.app.note.as_ref().expect("open").id.clone();

    // A seeded note is private, so there is no page to open — and no globe on its row.
    assert_eq!(is_public(&harness, "Shared subject"), 0);
    assert!(!harness.explorer_text().contains("◍"));
    harness.alt('m');
    assert!(harness.menu().contains(&"public link".to_owned()));
    assert!(!enabled(&harness, "open in browser"));

    // The switch flips the flag and keeps the menu open, so the row right under it is now live.
    harness.choose("public link");
    assert_eq!(is_public(&harness, "Shared subject"), 1);
    assert!(matches!(harness.app.shell.popup, Some(Popup::Menu(_))), "the menu stays open");
    assert!(harness.menu().contains(&"✓ public link".to_owned()));
    // The list row now wears the faint globe.
    assert!(harness.explorer_text().contains("◍"));
    assert!(enabled(&harness, "open in browser"));
    harness.choose("open in browser");
    assert_eq!(harness.opened, [format!("{}/share/note/{id}", api.url())]);

    // The flag is a local write: the next push takes it to the server, whose page then answers.
    harness.advance(2_000);
    let server = api.note(&id).expect("pushed");
    assert_eq!(server.wire["isPublic"], true);
    assert!(harness.blocked().is_empty());
    assert_eq!(publish_requests(&harness), [true], "published once, by the switch, and by nothing else");
}

#[test]
fn the_graph_header_opens_the_anonymous_graph() {
    let api = FakeApi::start();
    let mut harness = Harness::with_notes(120, 40, &[("Shared subject", "body")]);
    harness.connect(&Env::pinned(&api));
    harness.alt('3');
    // `o` is the graph header's "open in browser". One link for the whole graph — no note id.
    harness.key(KeyCode::Char('o'));
    assert_eq!(harness.opened, [format!("{}/share/graph", api.url())]);
}

#[test]
fn unpublishing_is_the_same_one_step_and_copy_link_follows_the_flag() {
    let api = FakeApi::start();
    let mut harness = Harness::with_notes(120, 40, &[("Shared subject", "body")]);
    harness.connect(&Env::pinned(&api));
    harness.open("Shared subject");
    let id = harness.app.note.as_ref().expect("open").id.clone();

    // Private: "copy link" is disabled in the menu, and its command explains instead of copying.
    harness.alt('m');
    assert!(!enabled(&harness, "copy link"));
    harness.key(KeyCode::Esc);
    harness.run_command("note.copy_link");
    assert!(harness.copied.is_empty());
    harness.run_command("note.open_in_browser");
    assert!(harness.opened.is_empty());
    let toast = harness.app.shell.toasts.last().expect("a toast");
    assert_eq!((toast.kind, toast.text.as_str()), (ToastKind::Error, NOTE_NOT_PUBLIC));

    // Published: the address goes on the clipboard.
    harness.alt('m');
    harness.choose("public link");
    harness.choose("copy link");
    assert_eq!(harness.copied, [format!("{}/share/note/{id}", api.url())]);
    assert_eq!(harness.app.shell.toasts.last().map(|toast| toast.text.as_str()), Some(LINK_COPIED));

    // Unpublishing is the same switch, one step, from the same menu.
    harness.alt('m');
    assert!(harness.menu().contains(&"✓ public link".to_owned()));
    harness.choose("public link");
    assert_eq!(is_public(&harness, "Shared subject"), 0);
    assert!(!enabled(&harness, "open in browser") && !enabled(&harness, "copy link"));
    harness.advance(2_000);
    assert_eq!(api.note(&id).expect("pushed").wire["isPublic"], false);
    assert_eq!(publish_requests(&harness), [true, false]);
}

#[test]
fn nothing_else_publishes_a_note() {
    let api = FakeApi::start();
    let mut harness = Harness::with_notes(120, 40, &[("Shared subject", "body"), ("Other", "x")]);
    harness.connect(&Env::pinned(&api));
    harness.open("Shared subject");
    // Typing, saving, bookmarking, the menu's other items, a sync: none of them sets the flag.
    harness.type_text("more text");
    harness.advance(2_000);
    harness.alt('m');
    harness.choose("source");
    harness.key(KeyCode::Esc);
    harness.select_row("Other");
    harness.key(KeyCode::Char('m'));
    harness.choose("bookmark");
    harness.key(KeyCode::F(5));
    harness.advance(2_000);
    assert!(publish_requests(&harness).is_empty());
    assert_eq!(is_public(&harness, "Shared subject"), 0);
    assert!(api.notes().iter().all(|note| note.wire["isPublic"] == false));
}
