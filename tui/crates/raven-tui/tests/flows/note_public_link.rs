//! `desktop/e2e/note-public-link.spec.ts` (WAB-45, P1) on the v2 pages: a note is private until
//! published. The note menu went with the page shell; its switch is `:share` / `:unshare` and
//! "copy link" is `:link` (owner question 3: kept as commands). "open in browser" hands
//! `/share/note/{id}` to the system browser (recorded here, never opened) and explains instead
//! while the note is private. The graph has its own link, to a page that hides every name.

use crossterm::event::KeyCode;
use raven_core::share_links::{LINK_COPIED, NOTE_NOT_PUBLIC};
use raven_testkit::FakeApi;
use raven_tui::StoreRequest;
use raven_tui::shell::toast::ToastKind;

use crate::support::{Env, Harness};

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

    // A seeded note is private, so there is no page to open.
    assert_eq!(is_public(&harness, "Shared subject"), 0);
    harness.run_command("note.open_in_browser");
    assert!(harness.opened.is_empty());
    assert_eq!(harness.app.shell.toasts.last().map(|toast| toast.text.as_str()), Some(NOTE_NOT_PUBLIC));

    // `:share` flips the flag; the editor stays.
    harness.ex("share");
    assert_eq!(is_public(&harness, "Shared subject"), 1);
    assert_eq!(harness.pages(), ["list", "Shared subject"]);
    assert!(harness.screen().contains("the note is public"));
    harness.run_command("note.open_in_browser");
    assert_eq!(harness.opened, [format!("{}/share/note/{id}", api.url())]);

    // The flag is a local write: the next push takes it to the server, whose page then answers.
    harness.advance(2_000);
    let server = api.note(&id).expect("pushed");
    assert_eq!(server.wire["isPublic"], true);
    assert!(harness.blocked().is_empty());
    assert_eq!(publish_requests(&harness), [true], "published once, by :share, and by nothing else");
}

#[test]
fn the_graph_header_opens_the_anonymous_graph() {
    let api = FakeApi::start();
    let mut harness = Harness::with_notes(120, 40, &[("Shared subject", "body")]);
    harness.connect(&Env::pinned(&api));
    harness.show_graph();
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

    // Private: `:link` explains instead of copying.
    harness.ex("link");
    assert!(harness.copied.is_empty());
    let toast = harness.app.shell.toasts.last().expect("a message");
    assert_eq!(toast.kind, ToastKind::Error);
    // `:unshare` on a private note says so and sends nothing.
    harness.ex("unshare");
    assert!(publish_requests(&harness).is_empty());

    // Published: the address goes on the clipboard.
    harness.ex("share");
    harness.ex("link");
    assert_eq!(harness.copied, [format!("{}/share/note/{id}", api.url())]);
    assert_eq!(harness.app.shell.toasts.last().map(|toast| toast.text.as_str()), Some(LINK_COPIED));

    // Unpublishing is one step too.
    harness.ex("unshare");
    assert_eq!(is_public(&harness, "Shared subject"), 0);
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
    // Typing, saving, the view modes, the list's keys, a sync: none of them sets the flag.
    harness.type_text("more text");
    harness.advance(2_000);
    harness.alt('e');
    harness.key(KeyCode::Esc);
    harness.select_row("Other");
    harness.key(KeyCode::Char('y'));
    harness.key(KeyCode::Char('y'));
    harness.ex("sync");
    harness.advance(2_000);
    assert!(publish_requests(&harness).is_empty());
    assert_eq!(is_public(&harness, "Shared subject"), 0);
    assert!(api.notes().iter().all(|note| note.wire["isPublic"] == false));
}
