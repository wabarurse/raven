//! `desktop/e2e/note-public-link.spec.ts` (WAB-45, P1) on the v2 pages: a note is private until
//! published. The desktop note menu's "share" section is the share popup (owner 2026-11-16): `S`
//! on the editor and on a note row, or `:share` — "make public" / "make private", "open in
//! browser" (only while public), "export as pdf…"; `:unshare` and `:link` ("copy link", a
//! terminal addition) stay commands. "open in browser" hands `/share/note/{id}` to the system
//! browser (recorded here, never opened). A lock marks a private note and a globe a public one,
//! on its list row and in the editor's header. The flag goes up with the next push, with the
//! api token, to the loopback fake API.

use crossterm::event::{KeyCode, KeyModifiers};
use raven_core::share_links::{LINK_COPIED, NOTE_NOT_PUBLIC};
use raven_testkit::FakeApi;
use raven_tui::StoreRequest;
use raven_tui::shell::Popup;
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

    // `:share` opens the share settings; `p` makes it public; the editor stays under them.
    harness.ex("share");
    assert!(matches!(harness.app.shell.popup, Some(Popup::Share(_))));
    harness.key(KeyCode::Char('p'));
    assert_eq!(is_public(&harness, "Shared subject"), 1);
    assert_eq!(harness.pages(), ["list", "Shared subject"]);
    assert!(harness.screen().contains("the note is public"));
    harness.key(KeyCode::Esc);
    harness.run_command("note.open_in_browser");
    assert_eq!(harness.opened, [format!("{}/share/note/{id}", api.url())]);

    // The flag is a local write: the next push takes it to the server, whose page then answers.
    harness.advance(2_000);
    let server = api.note(&id).expect("pushed");
    assert_eq!(server.wire["isPublic"], true);
    assert!(harness.blocked().is_empty());
    assert_eq!(publish_requests(&harness), [true], "published once, by the popup, and by nothing else");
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

    // Published (the popup's switch): the address goes on the clipboard.
    harness.ex("share");
    harness.key(KeyCode::Char('p'));
    harness.key(KeyCode::Esc);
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

fn share_popup(harness: &Harness) -> Option<(String, usize)> {
    match &harness.app.shell.popup {
        Some(Popup::Share(menu)) => Some((menu.id.clone(), menu.selected)),
        _ => None,
    }
}

/// Owner 2026-11-16: `S` on the editor and on the list, a lock or a globe beside the note, "open
/// in browser" only while public, "export as pdf…", and the flag reaching the server with the
/// api token on the push.
#[test]
fn shift_s_shares_from_the_editor_and_the_list_and_the_marks_follow() {
    let api = FakeApi::start();
    api.require_token(Some("share-token"));
    let mut harness = Harness::with_notes(120, 40, &[("Shared subject", "body"), ("Other", "x")]);
    let mut env = Env::pinned(&api);
    env.api_token = Some("share-token".to_owned());
    harness.connect(&env);
    // The list: no share mark on any row (owner 2026-11-16: the editor's header only).
    let screen = harness.screen();
    let row =
        |screen: &str, title: &str| screen.lines().find(|line| line.contains(title)).unwrap_or("").to_owned();
    let title_at = |line: String| line.chars().skip(2).collect::<String>();
    assert!(title_at(row(&screen, "Shared subject")).starts_with("Shared subject"), "{screen}");
    assert!(title_at(row(&screen, "Other")).starts_with("Other"), "{screen}");
    assert!(!screen.contains('\u{f023}') && !screen.contains('\u{f0ac}'), "{screen}");

    // `S` on a note row: its share settings — private, so no "open in browser".
    harness.select_row("Shared subject");
    harness.chord(KeyCode::Char('S'), KeyModifiers::SHIFT);
    let id = harness.app.notes.iter().find(|n| n.title == "Shared subject").expect("listed").id.clone();
    assert_eq!(share_popup(&harness), Some((id.clone(), 0)));
    let screen = harness.screen();
    assert!(
        screen.contains("share · Shared subject") && screen.contains("private · only your devices"),
        "{screen}"
    );
    assert!(screen.contains("p  make public") && screen.contains("e  export as pdf"), "{screen}");
    assert!(!screen.contains("open in browser"), "only a public note opens: {screen}");
    // Enter on the first item: public. The popup stays and now offers "open in browser".
    harness.key(KeyCode::Enter);
    assert_eq!(is_public(&harness, "Shared subject"), 1);
    let screen = harness.screen();
    assert!(
        screen.contains("public · anyone with the link") && screen.contains("p  make private"),
        "{screen}"
    );
    assert!(screen.contains("o  open in browser"), "{screen}");
    // `j` to "open in browser", Enter: the page on the server in use, the popup gone.
    harness.key(KeyCode::Char('j'));
    harness.key(KeyCode::Enter);
    assert!(harness.app.shell.popup.is_none());
    assert_eq!(harness.opened, [format!("{}/share/note/{id}", api.url())]);
    // Public now, and still no mark on the list.
    let screen = harness.screen();
    assert!(row(&screen, "Shared subject").contains(" Shared subject"), "{screen}");
    assert!(!screen.contains('\u{f023}') && !screen.contains('\u{f0ac}'), "{screen}");

    // The flag is a local write: the next push takes it up, with the token.
    harness.advance(2_000);
    assert_eq!(api.note(&id).expect("pushed").wire["isPublic"], true);
    let pushes: Vec<_> = api.calls().into_iter().filter(|call| call.path() == "/api/sync/push").collect();
    assert!(!pushes.is_empty(), "pushed");
    assert!(pushes.iter().all(|call| call.authorization.as_deref() == Some("Bearer share-token")));

    // The editor: the globe in its header; `S` there, `p`: private again, the lock back.
    harness.open("Shared subject");
    let header = harness.screen().lines().next().unwrap_or("").to_owned();
    assert!(header.contains("‹ notes  \u{f0ac} Shared subject"), "{header}");
    harness.vim("S");
    assert_eq!(share_popup(&harness).map(|(open, _)| open), Some(id.clone()));
    assert_eq!(harness.text(), "body", "vim's S did not change the line");
    harness.key(KeyCode::Char('p'));
    assert_eq!(is_public(&harness, "Shared subject"), 0);
    harness.key(KeyCode::Esc);
    let header = harness.screen().lines().next().unwrap_or("").to_owned();
    assert!(header.contains("‹ notes  \u{f023} Shared subject"), "{header}");
    // "export as pdf…" from the popup: the export's path prompt, as `:export` opens it.
    harness.vim("S");
    harness.key(KeyCode::Char('e'));
    assert!(harness.app.shell.popup.is_none());
    let prompt = harness.app.export.prompt.as_ref().expect("the export prompt");
    assert_eq!(prompt.note_id, id);
    assert!(prompt.path.ends_with("Shared subject.pdf"), "{}", prompt.path);
    harness.key(KeyCode::Esc);
    // `cc` is still vim's change-line (what `S` was).
    harness.vim("ccnew<Esc>");
    assert_eq!(harness.text(), "new");
    harness.advance(10_000);
    assert_eq!(api.note(&id).expect("pushed").wire["isPublic"], false);
    assert_eq!(publish_requests(&harness), [true, false]);
    assert!(harness.blocked().is_empty(), "nothing left loopback");
}
