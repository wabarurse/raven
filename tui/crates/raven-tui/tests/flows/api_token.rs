//! `desktop/e2e/api-token.spec.ts`: the shared api token rides on every request to the server as
//! `Authorization: Bearer …`, a device without one keeps working against an open server, and a
//! 401 reads as "api token rejected" — recovering without a restart once the right token is
//! saved in settings. The spec's three handwritten-preview cases are at the end (phase 9).
//!
//! What a terminal adds: the token is drawn as bullets, never as text; it is kept in a file
//! only its owner can read; and `RAVEN_API_TOKEN` supplies it for a run without being stored.

use crossterm::event::KeyCode;
use raven_store::Secret;
use raven_store::token::TokenStore as _;
use raven_testkit::FakeApi;
use raven_testkit::fake_api::Call;

use crate::support::{Env, Harness};

const TOKEN: &str = "flows-terminal-token";

fn api_calls(api: &FakeApi) -> Vec<Call> {
    api.api_calls()
}

fn pulled(api: &FakeApi) -> bool {
    api_calls(api).iter().any(|call| call.path() == "/api/sync/pull")
}

fn bearer() -> Option<String> {
    Some(format!("Bearer {TOKEN}"))
}

/// Settings opens on the server section; Tab walks server, its buttons, then the token field.
fn open_settings(harness: &mut Harness) {
    harness.key(KeyCode::F(2));
    assert!(harness.screen().contains("raven server"), "{}", harness.screen());
}

fn focus_token_field(harness: &mut Harness) {
    use raven_tui::screens::settings::Item;
    for _ in 0..8 {
        if harness.app.settings.focus == Item::Token {
            return;
        }
        harness.key(KeyCode::Tab);
    }
    panic!("the token field never took the focus");
}

fn focus(harness: &mut Harness, item: raven_tui::screens::settings::Item) {
    for _ in 0..8 {
        if harness.app.settings.focus == item {
            return;
        }
        harness.key(KeyCode::Tab);
    }
    panic!("{item:?} never took the focus");
}

#[test]
fn a_stored_api_token_is_sent_with_every_api_request() {
    let api = FakeApi::start();
    api.require_token(Some(TOKEN));
    let mut harness = Harness::new(100, 30);
    harness.token_store().save(&Secret::new(TOKEN)).expect("the token is stored");
    harness.connect(&Env::server(&api));
    assert!(pulled(&api), "the startup pull went out");
    assert_eq!(harness.pill(), "synced · just now");

    open_settings(&mut harness);
    assert!(harness.screen().contains("a token is stored on this device"));
    // The field holds the token and shows one bullet per character — never the text.
    assert_eq!(harness.app.settings.token_chars(), TOKEN.len());
    assert!(harness.screen().contains(&"•".repeat(TOKEN.len())));
    assert!(!harness.screen().contains(TOKEN));

    // "test connection" is one more API call, and carries it too.
    focus(&mut harness, raven_tui::screens::settings::Item::Test);
    harness.key(KeyCode::Enter);
    assert!(harness.screen().contains("connected — the server accepted the api token."));

    let calls = api_calls(&api);
    assert!(calls.len() >= 2, "{calls:?}");
    for call in &calls {
        assert_eq!(call.authorization, bearer(), "{} {}", call.method, call.url);
    }
    assert_eq!(harness.blocked(), [] as [&str; 0]);
}

#[test]
fn without_a_token_nothing_is_sent_and_an_open_server_syncs_as_before() {
    let api = FakeApi::start();
    let mut harness = Harness::new(100, 30);
    harness.connect(&Env::server(&api));
    assert!(pulled(&api));
    assert!(api_calls(&api).iter().all(|call| call.authorization.is_none()));
    assert!(harness.pill().starts_with("synced"), "{}", harness.pill());

    open_settings(&mut harness);
    assert!(harness.screen().contains("no token stored on this device"));
    assert_eq!(harness.app.settings.token_chars(), 0);
    assert!(harness.screen().contains("no token"));
    assert!(!harness.token_store().path().exists(), "no token file is made for an empty token");
}

#[test]
fn a_401_reads_as_api_token_rejected_and_saving_the_right_token_in_settings_recovers_the_sync() {
    // The real server's answer when RAVEN_API_TOKEN is set and ours is missing or wrong.
    let api = FakeApi::start();
    api.require_token(Some(TOKEN));
    let mut harness = Harness::new(100, 30);
    harness.connect(&Env::server(&api));
    assert_eq!(harness.pill(), "api token rejected · check settings");

    open_settings(&mut harness);
    // The pill stays in view next to the settings.
    assert_eq!(harness.pill(), "api token rejected · check settings");
    focus_token_field(&mut harness);
    harness.type_text(TOKEN);
    assert!(!harness.screen().contains(TOKEN), "a typed token is drawn as bullets");
    assert!(harness.screen().contains(&"•".repeat(TOKEN.len())));
    harness.key(KeyCode::Enter);
    assert!(
        harness.flat().contains("api token saved — it is sent with every sync from now on."),
        "{}",
        harness.screen()
    );
    assert!(harness.screen().contains("a token is stored on this device"));
    assert_eq!(harness.stored_token().expose(), TOKEN);
    // Saving it is enough: the run that follows carries it.
    assert_eq!(harness.pill(), "synced · just now");

    // "test connection" proves the typed token against the sync API, without a restart.
    focus(&mut harness, raven_tui::screens::settings::Item::Test);
    harness.key(KeyCode::Enter);
    assert!(harness.screen().contains("connected — the server accepted the api token."));

    let before = api_calls(&api).len();
    harness.key(KeyCode::Esc);
    harness.key(KeyCode::F(5));
    assert!(harness.pill().starts_with("synced"), "{}", harness.pill());
    let after = api_calls(&api)[before..].to_vec();
    assert!(!after.is_empty(), "sync now sent a request");
    assert!(after.iter().all(|call| call.authorization == bearer()), "{after:?}");

    // The token is per device: it survives a restart and the first pull already carries it.
    let before = api_calls(&api).len();
    let mut harness = harness.relaunch();
    harness.connect(&Env::server(&api));
    assert!(harness.pill().starts_with("synced"), "{}", harness.pill());
    let after = api_calls(&api)[before..].to_vec();
    assert!(!after.is_empty() && after.iter().all(|call| call.authorization == bearer()), "{after:?}");
    assert!(!harness.screen().contains(TOKEN));
}

#[test]
fn a_wrong_token_is_told_apart_from_a_missing_one_by_test_connection() {
    let api = FakeApi::start();
    api.require_token(Some(TOKEN));
    let mut harness = Harness::new(100, 30);
    harness.connect(&Env::server(&api));
    open_settings(&mut harness);
    focus(&mut harness, raven_tui::screens::settings::Item::Test);
    harness.key(KeyCode::Enter);
    assert!(harness.screen().contains("this server requires an api token."), "{}", harness.screen());

    focus_token_field(&mut harness);
    harness.type_text("not-the-token");
    focus(&mut harness, raven_tui::screens::settings::Item::Test);
    harness.key(KeyCode::Enter);
    assert!(harness.screen().contains("the server rejected this api token."), "{}", harness.screen());
    // Testing stores nothing.
    assert!(harness.stored_token().is_empty());
}

/// The desktop sends the typed token to whatever address is in the field. Here it goes only to
/// the server in use: a mistyped or look-alike address is asked without it.
#[test]
fn test_connection_keeps_the_token_from_an_address_that_is_only_typed() {
    use raven_tui::screens::settings::{Item, TOKEN_NOT_SENT};

    let in_use = FakeApi::start();
    in_use.require_token(Some(TOKEN));
    let typed = FakeApi::start();
    let mut harness = Harness::new(100, 30);
    harness.token_store().save(&Secret::new(TOKEN)).expect("the token is stored");
    harness.connect(&Env::server(&in_use));
    assert_eq!(harness.pill(), "synced · just now");

    // An open server at the typed address: it answers, and never sees the token.
    open_settings(&mut harness);
    focus(&mut harness, Item::Server);
    harness.paste(&typed.url());
    focus(&mut harness, Item::Test);
    harness.key(KeyCode::Enter);
    let answer = format!("connected — the server answered without an api token. {TOKEN_NOT_SENT}");
    assert!(harness.flat().contains(&answer), "{}", harness.screen());
    // One that wants a token says so; ours is still not what it is sent.
    typed.require_token(Some(TOKEN));
    harness.key(KeyCode::Enter);
    let answer = format!("this server requires an api token. {TOKEN_NOT_SENT}");
    assert!(harness.flat().contains(&answer), "{}", harness.screen());
    let asked: Vec<String> = typed.calls().iter().map(|call| call.path().to_owned()).collect();
    assert_eq!(asked, ["/health", "/api/sync/pull", "/health", "/api/sync/pull"]);
    assert!(typed.calls().iter().all(|call| call.authorization.is_none()), "{:?}", typed.calls());
    assert!(!harness.screen().contains(TOKEN));

    // Saving the address is the confirmation: the sync and the next test carry the token.
    focus(&mut harness, Item::SaveServer);
    harness.key(KeyCode::Enter);
    assert_eq!(harness.pill(), "synced · just now");
    focus(&mut harness, Item::Test);
    harness.key(KeyCode::Enter);
    assert!(harness.screen().contains("connected — the server accepted the api token."));
    assert!(!harness.flat().contains(TOKEN_NOT_SENT), "{}", harness.screen());
    assert!(api_calls(&typed)[1..].iter().skip(1).all(|call| call.authorization == bearer()));
    assert_eq!(harness.blocked(), [] as [&str; 0]);
}

#[cfg(unix)]
#[test]
fn the_token_file_is_readable_by_its_owner_only_and_clearing_removes_the_token() {
    use std::os::unix::fs::PermissionsExt as _;

    let api = FakeApi::start();
    let mut harness = Harness::new(100, 30);
    harness.connect(&Env::server(&api));
    open_settings(&mut harness);
    focus_token_field(&mut harness);
    harness.paste(TOKEN);
    harness.key(KeyCode::Enter);
    let path = harness.token_store().path().to_owned();
    let mode = std::fs::metadata(&path).expect("the token file exists").permissions().mode() & 0o777;
    assert_eq!(mode, 0o600);
    assert_eq!(harness.stored_token().expose(), TOKEN);
    // It is in no other file of the data dir: not the settings, not the database.
    let settings = std::fs::read_to_string(harness.data.path().join("settings.json")).unwrap_or_default();
    assert!(!settings.contains(TOKEN));

    focus(&mut harness, raven_tui::screens::settings::Item::Clear);
    harness.key(KeyCode::Enter);
    assert!(harness.flat().contains("api token cleared"), "{}", harness.screen());
    assert!(harness.screen().contains("no token stored on this device"));
    assert!(harness.stored_token().is_empty());
    let before = api_calls(&api).len();
    harness.key(KeyCode::F(5));
    assert!(api_calls(&api)[before..].iter().all(|call| call.authorization.is_none()));
}

#[test]
fn the_environment_token_wins_is_never_written_and_cannot_be_changed_in_settings() {
    let api = FakeApi::start();
    api.require_token(Some(TOKEN));
    let mut harness = Harness::new(100, 30);
    // A different token is stored; the environment's is the one sent.
    harness.token_store().save(&Secret::new("stored-and-wrong")).expect("the token is stored");
    let env = Env { api_token: Some(TOKEN.to_owned()), ..Env::server(&api) };
    harness.connect(&env);
    assert_eq!(harness.pill(), "synced · just now");
    assert!(api_calls(&api).iter().all(|call| call.authorization == bearer()));

    open_settings(&mut harness);
    assert!(harness.flat().contains("using the token in RAVEN_API_TOKEN for this run; it is not stored"));
    assert_eq!(harness.app.settings.token_chars(), 0, "the environment's token is not put in the field");
    assert!(!harness.screen().contains(TOKEN));
    // The token controls are skipped by Tab and typing changes nothing.
    for _ in 0..8 {
        harness.key(KeyCode::Tab);
        harness.type_text("x");
        harness.key(KeyCode::Enter);
    }
    assert_eq!(harness.stored_token().expose(), "stored-and-wrong");
}

// --- phase 9: the handwritten page preview on the API ---------------------------------------
//
// The server hands the handwritten pane its page previews as URLs on our API
// (`/api/hnotes/{id}/pages/{pid}/blobs/preview?v=…`), which the token guard covers. The remote
// thread fetches them with the token; a device without one fetches plainly.

mod previews {
    use raven_testkit::FakeApi;
    use raven_testkit::fake_api::{Call, Reply};
    use serde_json::json;

    use super::{TOKEN, bearer};
    use crate::hnotes::{PAPER, click_row, page_png};
    use crate::support::{Env, Harness};

    const PREVIEW_PATH: &str = "/api/hnotes/hn-a/pages/p1/blobs/preview?v=2026-09-03";

    #[derive(Clone, Copy, PartialEq, Eq)]
    enum Guard {
        All,
        Preview,
        None,
    }

    fn launch(token: Option<&str>, guard: Guard) -> (FakeApi, Harness) {
        let api = FakeApi::start();
        api.remote(|remote| {
            remote.set_hnotes(vec![json!({ "id": "hn-a", "title": "Whiteboard", "previewUrl": null, "isPinned": false,
                "layout": "pages", "createdAt": "2026-09-01T00:00:00Z", "updatedAt": "2026-09-03T00:00:00Z" })]);
            remote.set_pages("hn-a", vec![crate::hnotes::page("p1", 0, Some(&format!("{{origin}}{PREVIEW_PATH}")))]);
            remote.set_blob(PREVIEW_PATH.split('?').next().unwrap_or_default(), "image/png", page_png());
        });
        api.script(move |call| {
            let guarded =
                guard == Guard::All || (guard == Guard::Preview && call.url.starts_with(PREVIEW_PATH));
            (guarded && call.authorization != bearer())
                .then(|| Reply::error(401, "UNAUTHORIZED", "missing or invalid api token"))
        });
        let mut harness = Harness::with_notes(120, 40, &[]);
        harness.connect(&Env { api_token: token.map(str::to_owned), ..Env::pinned(&api) });
        harness.alt('2');
        click_row(&mut harness, "Whiteboard");
        (api, harness)
    }

    fn preview_calls(api: &FakeApi) -> Vec<Call> {
        api.calls().into_iter().filter(|call| call.url.starts_with(PREVIEW_PATH)).collect()
    }

    /// The picture is decoded (612 pixels wide) and its paper is on screen.
    fn rendered(harness: &mut Harness) -> bool {
        let painted = !harness.coloured(PAPER).is_empty();
        let decoded = harness.app.attach.info.iter().any(|(src, info)| {
            src.starts_with(raven_tui::hnotes::PREVIEW_SOURCE)
                && matches!(info, Ok(raven_tui::attach::worker::Info::Image { width: 612, .. }))
        });
        decoded && painted
    }

    #[test]
    fn a_handwritten_page_preview_on_the_api_is_fetched_with_the_stored_token_and_renders() {
        let (api, mut harness) = launch(Some(TOKEN), Guard::All);
        assert!(rendered(&mut harness), "{}", harness.screen());
        let calls = preview_calls(&api);
        assert_eq!(calls.len(), 1);
        assert_eq!(calls[0].authorization, bearer());
        // The retry after a failure is a fresh, still-authenticated request.
        harness.key(crossterm::event::KeyCode::Char('r'));
        assert!(rendered(&mut harness));
        let calls = preview_calls(&api);
        assert_eq!(calls.len(), 2);
        assert!(calls[1].url.contains("retry=1"), "{}", calls[1].url);
        assert_eq!(calls[1].authorization, bearer());
        assert!(harness.blocked().is_empty());
    }

    #[test]
    fn without_a_token_the_preview_is_fetched_plainly_and_still_renders_against_an_open_server() {
        let (api, mut harness) = launch(None, Guard::None);
        assert!(rendered(&mut harness));
        let calls = preview_calls(&api);
        assert_eq!(calls.len(), 1);
        assert_eq!(calls[0].authorization, None);
    }

    #[test]
    fn a_preview_the_server_rejects_shows_the_retry_placeholder_not_a_broken_image() {
        let (api, mut harness) = launch(None, Guard::Preview);
        let screen = harness.screen();
        assert!(screen.contains("page 1 — preview could not load"), "{screen}");
        assert!(screen.contains("[ retry page 1 ]"));
        assert!(harness.coloured(PAPER).is_empty());
        assert_eq!(preview_calls(&api).len(), 1);
    }
}
