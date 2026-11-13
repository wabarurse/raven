//! The settings screen's server section (C1–C3): which server this device syncs with. The
//! desktop keeps it in `twozero.server` and reloads; here a saved address applies to the next
//! run. Every server in these runs is a fake API on loopback, and the guard that refuses
//! anything else is on, as it is in every test.

use crossterm::event::{KeyCode, KeyModifiers};
use raven_store::settings::keys;
use raven_testkit::FakeApi;
use raven_tui::screens::settings::Item;
use raven_tui::screens::{EXPLORER, NOTE, SETTINGS};

use crate::support::{Env, Harness};

fn pulls(api: &FakeApi) -> usize {
    api.api_calls().iter().filter(|call| call.path() == "/api/sync/pull").count()
}

fn focus(harness: &mut Harness, item: Item) {
    for _ in 0..8 {
        if harness.app.settings.focus == item {
            return;
        }
        harness.key(KeyCode::Tab);
    }
    panic!("{item:?} never took the focus");
}

#[test]
fn settings_opens_from_the_keyboard_and_the_footer_button_and_escape_goes_back() {
    let api = FakeApi::start();
    let mut harness = Harness::with_notes(100, 30, &[("groceries", "milk")]);
    harness.connect(&Env::server(&api));

    harness.key(KeyCode::F(2));
    assert_eq!(harness.app.focus, SETTINGS);
    assert!(harness.screen().contains("esc back · tab next · enter select"));
    // The note list is behind it: its keys do not reach it.
    harness.key(KeyCode::Char('+'));
    assert_eq!(harness.titles(), ["groceries"]);
    harness.key(KeyCode::Esc);
    assert_eq!(harness.app.focus, EXPLORER);
    assert!(!harness.screen().contains("raven server"));

    // From the note, and back to it.
    harness.open("groceries");
    assert_eq!(harness.app.focus, NOTE);
    // The ribbon's fourth view (phase 5); Alt-, is the legacy "previous tab" since then.
    harness.chord(KeyCode::Char('4'), KeyModifiers::ALT);
    assert_eq!(harness.app.focus, SETTINGS);
    harness.key(KeyCode::Esc);
    assert_eq!(harness.app.focus, NOTE);
    harness.type_text(" and eggs");
    assert!(harness.text().contains("and eggs"));

    // The ⚙ in the explorer's footer.
    let (column, row) = harness.cell_of("⚙");
    harness.click(column, row);
    assert_eq!(harness.app.focus, SETTINGS);
}

#[test]
fn a_saved_server_is_kept_in_settings_and_the_next_run_goes_to_it() {
    let first = FakeApi::start();
    let second = FakeApi::start();
    let mut harness = Harness::new(100, 30);
    harness.connect(&Env::server(&first));
    assert_eq!(pulls(&first), 1);
    assert_eq!(pulls(&second), 0);

    harness.key(KeyCode::F(2));
    assert!(harness.screen().contains(&format!("now using {}", first.url())));
    // The field opens with its text selected: typing replaces it.
    harness.paste(&format!("  {}/some/path  ", second.url()));
    harness.key(KeyCode::Enter);
    assert!(
        harness.flat().contains(&format!("server saved — notes now sync with {}.", second.url())),
        "{}",
        harness.screen()
    );
    assert!(harness.screen().contains(&format!("now using {}", second.url())));
    assert_eq!(harness.saved_settings().get_str(keys::SERVER), Some(second.url().as_str()));
    assert_eq!(pulls(&second), 1, "the run that follows a save goes to the new server");
    assert_eq!(pulls(&first), 1);

    // A restart resolves the saved server ahead of the build's.
    let mut harness = harness.relaunch();
    harness.connect(&Env::server(&first));
    assert_eq!(pulls(&second), 2);
    assert_eq!(pulls(&first), 1);

    // "use default" forgets it.
    harness.key(KeyCode::F(2));
    focus(&mut harness, Item::UseDefault);
    harness.key(KeyCode::Enter);
    assert_eq!(harness.saved_settings().get_str(keys::SERVER), None);
    assert!(harness.screen().contains(&format!("now using {}", first.url())));
    assert_eq!(pulls(&first), 2);
    assert_eq!(harness.blocked(), [] as [&str; 0]);
}

fn remote(id: &str, title: &str) -> serde_json::Value {
    let at = "2026-09-15T04:00:00.000Z";
    serde_json::json!({
        "id": id, "title": title, "content": format!("text of {title}"),
        "isPinned": false, "isDeleted": false, "createdAt": at, "updatedAt": at,
    })
}

/// The review's finding: the cursor counted on the old server made the new one look empty.
#[test]
fn a_server_changed_in_settings_brings_in_the_notes_it_already_holds() {
    // The server in use has seen more revisions than the one the device moves to.
    let first = FakeApi::start();
    for i in 0..12 {
        first.seed(remote(&format!("first-{i}"), &format!("first {i:02}")));
    }
    let second = FakeApi::start();
    second.seed(remote("second-a", "second 01"));
    second.seed(remote("second-b", "second 02"));
    let mut harness = Harness::new(100, 30);
    harness.connect(&Env::server(&first));
    assert_eq!(harness.titles().len(), 12);

    harness.key(KeyCode::F(2));
    harness.paste(&second.url());
    harness.key(KeyCode::Enter);
    assert_eq!(harness.pill(), "synced · just now");
    harness.key(KeyCode::Esc);

    let titles = harness.titles();
    assert_eq!(titles.len(), 14, "{titles:?}");
    for title in ["second 01", "second 02", "first 00", "first 11"] {
        assert!(titles.iter().any(|listed| listed == title), "{title} is not listed: {titles:?}");
        assert!(harness.screen().contains(title), "{}", harness.screen());
    }
    // Nothing was written to either server: the first one's notes stay on this device only.
    for api in [&first, &second] {
        let writes = api.calls().iter().filter(|call| call.method != "GET").count();
        assert_eq!(writes, 0, "{}", api.url());
    }
    assert_eq!(second.notes().len(), 2);

    // The same after a restart on the saved server, and back on the first one.
    let mut harness = harness.relaunch();
    harness.connect(&Env::server(&first));
    assert_eq!(harness.titles().len(), 14);
    second.seed(remote("second-c", "written later on the second server"));
    harness.key(KeyCode::F(5));
    assert_eq!(harness.titles().len(), 15);
    harness.key(KeyCode::F(2));
    focus(&mut harness, Item::UseDefault);
    harness.key(KeyCode::Enter);
    first.seed(remote("first-late", "written later on the first server"));
    harness.key(KeyCode::F(5));
    assert!(harness.titles().iter().any(|title| title == "written later on the first server"));
    assert_eq!(first.calls().iter().filter(|call| call.method != "GET").count(), 0);
}

#[test]
fn an_address_that_is_not_one_is_refused_with_a_sentence_and_nothing_is_saved() {
    let api = FakeApi::start();
    let mut harness = Harness::new(100, 30);
    harness.connect(&Env::server(&api));
    harness.key(KeyCode::F(2));
    for (typed, sentence) in [
        ("not an address", "enter a full address, e.g. https://api.example.com"),
        ("ftp://127.0.0.1", "use an http:// or https:// address."),
    ] {
        focus(&mut harness, Item::Server);
        harness.paste(typed);
        harness.key(KeyCode::Enter);
        assert!(harness.screen().contains(sentence), "{typed}: {}", harness.screen());
        assert_eq!(harness.saved_settings().get_str(keys::SERVER), None);
        assert!(harness.screen().contains(&format!("now using {}", api.url())));
        // What was typed stays for correcting, a character at a time …
        harness.key(KeyCode::Backspace);
        assert_eq!(harness.app.settings.server_field(), &typed[..typed.len() - 1]);
        // … and coming back to the field selects it whole.
        harness.key(KeyCode::BackTab);
        harness.key(KeyCode::Tab);
        harness.key(KeyCode::Backspace);
        assert_eq!(harness.app.settings.server_field(), "");
    }
    assert_eq!(pulls(&api), 1);
}

/// `make tui` opens the dev database: no address typed or saved may send it to production.
/// (Nothing here could reach it anyway: the loopback guard is on and records an attempt.)
#[test]
fn a_dev_run_cannot_be_pointed_at_the_production_server() {
    use raven_net::PROD_API_URL;
    use raven_tui::screens::settings::NOT_IN_DEV;

    // Typed in settings: refused with a sentence, by "save" and by "test connection". (Saved
    // or in RAVEN_API_URL it resolves to the local backend: `server.rs` and the pty suite.)
    let api = FakeApi::start();
    let mut harness = Harness::new(100, 30);
    harness.connect(&Env { api_url: Some(api.url()), is_dev: true, ..Env::default() });
    harness.key(KeyCode::F(2));
    let sent = harness.sync_sent.len();
    for (typed, press) in [
        (PROD_API_URL.to_owned(), Item::SaveServer),
        (format!("{}/api", PROD_API_URL.replace("https://", "http://")), Item::Server),
        (PROD_API_URL.to_owned(), Item::Test),
    ] {
        focus(&mut harness, Item::Server);
        harness.paste(&typed);
        focus(&mut harness, press);
        harness.key(KeyCode::Enter);
        assert!(harness.flat().contains(NOT_IN_DEV), "{typed} {press:?}: {}", harness.screen());
        assert!(harness.screen().contains(&format!("now using {}", api.url())));
    }
    assert_eq!(harness.saved_settings().get_str(keys::SERVER), None);
    assert_eq!(harness.sync_sent.len(), sent, "nothing was asked of the sync worker");
    assert_eq!(harness.blocked(), [] as [&str; 0], "and nothing was tried");

    // Any other server is the dev run's to choose.
    let other = FakeApi::start();
    focus(&mut harness, Item::Server);
    harness.paste(&other.url());
    harness.key(KeyCode::Enter);
    assert_eq!(harness.saved_settings().get_str(keys::SERVER), Some(other.url().as_str()));
    assert_eq!(pulls(&other), 1);
}

#[test]
fn a_run_pinned_to_a_test_server_ignores_the_saved_one_and_cannot_be_pointed_elsewhere() {
    let pinned = FakeApi::start();
    let saved = FakeApi::start();
    let mut harness = Harness::new(100, 30);
    let mut settings = harness.saved_settings();
    settings.set(keys::SERVER, saved.url().into());
    settings.save().expect("settings.json is written");
    harness.connect(&Env::pinned(&pinned));
    assert_eq!(pulls(&pinned), 1);
    assert_eq!(pulls(&saved), 0);

    harness.key(KeyCode::F(2));
    assert!(harness.flat().contains("this run is pinned to it (RAVEN_TEST_API_URL)"), "{}", harness.screen());
    assert!(harness.screen().contains(&format!("now using {}", pinned.url())));
    // The field and its save buttons are skipped; "test connection" still works.
    assert_eq!(harness.app.settings.focus, Item::Test);
    harness.paste("http://127.0.0.1:1");
    for _ in 0..8 {
        harness.key(KeyCode::Tab);
        assert!(!matches!(harness.app.settings.focus, Item::Server | Item::SaveServer | Item::UseDefault));
    }
    assert_eq!(harness.app.settings.server_field(), pinned.url());
    focus(&mut harness, Item::Test);
    harness.key(KeyCode::Enter);
    assert!(
        harness.flat().contains("connected — the server answered without an api token."),
        "{}",
        harness.screen()
    );
    assert_eq!(harness.saved_settings().get_str(keys::SERVER), Some(saved.url().as_str()));
    assert_eq!(pulls(&saved), 0);
}

#[test]
fn under_test_a_server_off_this_machine_is_refused_before_anything_is_sent() {
    let api = FakeApi::start();
    let mut harness = Harness::new(100, 30);
    harness.connect(&Env::server(&api));
    assert_eq!(harness.pill(), "synced · just now");
    harness.key(KeyCode::F(2));
    // A name that resolves nowhere (RFC 6761), so even a broken guard could not reach a server.
    harness.paste("https://notes.example.invalid");
    harness.key(KeyCode::Enter);
    assert_eq!(harness.pill(), "saved locally · retry sync");
    focus(&mut harness, Item::Test);
    harness.key(KeyCode::Enter);
    assert!(harness.screen().contains("could not reach that server."), "{}", harness.screen());
    let blocked = harness.blocked();
    assert!(!blocked.is_empty(), "the guard recorded what it refused");
    assert!(blocked.iter().all(|url| url.starts_with("https://notes.example.invalid/")), "{blocked:?}");
    assert_eq!(pulls(&api), 1, "nothing more reached the old server either");
}

#[test]
fn a_short_terminal_scrolls_the_section_to_the_control_with_the_focus() {
    let api = FakeApi::start();
    // 67 columns: the list is as wide as the ribbon and the explorer since phase 5 (27), and
    // the section keeps the 40 this was written for.
    let mut harness = Harness::with_notes(67, 12, &[("groceries", "milk")]);
    harness.connect(&Env::server(&api));
    harness.open("groceries");
    harness.key(KeyCode::F(2));
    assert!(harness.screen().contains("raven server"));
    assert!(!harness.screen().contains("save token"));
    focus(&mut harness, Item::SaveToken);
    assert!(harness.screen().contains("save token"), "{}", harness.screen());
    focus(&mut harness, Item::Server);
    assert!(harness.screen().contains("raven server"), "{}", harness.screen());
    // Too narrow for the list beside it: the section takes the whole width.
    harness.resize(36, 12);
    assert!(harness.screen().contains("raven server"), "{}", harness.screen());
    assert!(!harness.screen().contains("▎ server"));
    // With no list to go back to, Escape lands in the note pane.
    harness.key(KeyCode::Esc);
    assert_eq!(harness.app.focus, NOTE);
}
