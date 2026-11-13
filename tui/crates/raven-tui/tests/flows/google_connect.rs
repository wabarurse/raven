//! `desktop/e2e/google-connect.spec.ts` (WAB-179, C4, C5): after "connect" settings flips to
//! connected on its own, by polling `/api/connections` until the Google row exists, and stops
//! polling then. The consent address comes from the fake API's start route; the browser is
//! the harness's recorder — nothing is opened and nothing reaches Google.
//!
//! The spec's second test is the `twozero://connected/google` deep link, which belongs to the
//! desktop's URL scheme (plan S14). Its terminal form is here instead: coming back to settings
//! asks for the list again and shows the account.

use raven_testkit::FakeApi;
use raven_testkit::fake_api::Reply;
use raven_testkit::fake_remote::GOOGLE_CONSENT_URL;
use raven_tui::screens::SETTINGS;
use raven_tui::shell::toast::ToastKind;
use serde_json::{Value, json};

use crate::support::{Env, Harness};

const TOKEN: &str = "p9-google-token";

fn google_row() -> Value {
    json!({
        "id": "11111111-1111-4111-8111-111111111111",
        "application": "google",
        "scopes": ["https://www.googleapis.com/auth/calendar", "https://www.googleapis.com/auth/tasks"],
        "displayName": "wab179@example.com",
        "tokenExpiresAt": null,
        "workspace": null,
        "createdAt": "2026-09-05T00:00:00Z",
        "updatedAt": "2026-09-05T00:00:00Z",
    })
}

fn connection_requests(api: &FakeApi) -> usize {
    api.api_calls().iter().filter(|call| call.method == "GET" && call.url == "/api/connections").count()
}

fn launch(api: &FakeApi) -> Harness {
    let mut harness = Harness::with_notes(120, 40, &[("a note", "")]);
    harness.connect(&Env { api_token: Some(TOKEN.to_owned()), ..Env::pinned(api) });
    harness
}

fn open_settings(harness: &mut Harness) {
    harness.key(crossterm::event::KeyCode::F(2));
    assert_eq!(harness.app.full_screen, Some(SETTINGS));
    let screen = harness.screen();
    assert!(screen.contains("connections"), "{screen}");
}

/// Where the button labelled `label` is: the label alone between blanks (or the line's end),
/// so "connect" is not "test connection" or "connected as".
fn button(harness: &mut Harness, label: &str) -> Option<(u16, u16)> {
    let screen = harness.screen();
    screen.lines().enumerate().find_map(|(row, line)| {
        let padded = format!("{line} ");
        let at = padded.match_indices(&format!(" {label} ")).next()?.0;
        let column = padded[..at + 1].chars().count() as u16;
        Some((column, row as u16))
    })
}

fn has_button(harness: &mut Harness, label: &str) -> bool {
    button(harness, label).is_some()
}

fn press(harness: &mut Harness, label: &str) {
    let (x, y) =
        button(harness, label).unwrap_or_else(|| panic!("no {label:?} button:\n{}", harness.screen()));
    harness.click(x, y);
}

#[test]
fn settings_flips_to_connected_by_polling_after_connect_is_pressed() {
    let api = FakeApi::start();
    api.require_token(Some(TOKEN));
    let mut harness = launch(&api);
    open_settings(&mut harness);
    assert!(has_button(&mut harness, "connect"));
    assert!(!harness.screen().contains("connected as"));
    assert!(connection_requests(&api) >= 1, "the list is asked for when settings opens");
    let before = connection_requests(&api);

    press(&mut harness, "connect");
    // Connect fetches the consent address (with the api token) and opens it in the browser.
    assert_eq!(harness.opened, [GOOGLE_CONSENT_URL]);
    let start = api.api_calls().into_iter().find(|call| call.path() == "/api/connections/google/start");
    let start = start.expect("asked for the consent address");
    assert_eq!(start.authorization.as_deref(), Some("Bearer p9-google-token"));
    assert_eq!(start.accept.as_deref(), Some("application/json"));
    assert!(harness.screen().contains("waiting for you to finish signing in with google in your browser…"));

    // Every 2 s the list is asked for again.
    harness.advance(2_000);
    harness.advance(2_000);
    assert!(connection_requests(&api) >= before + 2, "{}", connection_requests(&api));
    // The OAuth callback runs on the server.
    api.remote(|remote| remote.connect(google_row()));
    harness.advance(2_000);
    let screen = harness.screen();
    assert!(screen.contains("connected as wab179@example.com"), "{screen}");
    // "scopes: a, b", wrapped at the word boundary the pane allows.
    let joined = screen.split_whitespace().collect::<Vec<_>>().join(" ");
    assert!(
        joined.contains(
            "scopes: https://www.googleapis.com/auth/calendar, https://www.googleapis.com/auth/tasks"
        ),
        "{screen}"
    );
    assert!(has_button(&mut harness, "disconnect"));
    assert!(!has_button(&mut harness, "connect"));
    assert!(!screen.contains("waiting for you to finish signing in"));

    // Polling stops once connected.
    let connected = connection_requests(&api);
    harness.advance(6_500);
    assert!(connection_requests(&api) - connected <= 1);
    // The browser was opened once, by the press, and nothing left the machine.
    assert_eq!(harness.opened.len(), 1);
    assert!(harness.blocked().is_empty());
    assert!(
        api.api_calls().iter().all(|call| call.authorization.as_deref() == Some("Bearer p9-google-token"))
    );
}

#[test]
fn coming_back_to_settings_shows_the_account_connected_meanwhile() {
    let api = FakeApi::start();
    let mut harness = launch(&api);
    open_settings(&mut harness);
    assert!(has_button(&mut harness, "connect"));
    harness.key(crossterm::event::KeyCode::Esc);
    assert_eq!(harness.app.full_screen, None);
    let before = connection_requests(&api);

    api.remote(|remote| remote.connect(google_row()));
    open_settings(&mut harness);
    assert!(harness.screen().contains("connected as wab179@example.com"));
    assert!(connection_requests(&api) > before, "asked again, not just drawn again");
}

#[test]
fn closing_settings_stops_the_polling_and_disconnect_does_not_start_it() {
    let api = FakeApi::start();
    let mut harness = launch(&api);
    open_settings(&mut harness);
    press(&mut harness, "connect");
    harness.advance(2_000);
    harness.key(crossterm::event::KeyCode::Esc);
    let closed = connection_requests(&api);
    harness.advance(30_000);
    assert_eq!(connection_requests(&api), closed, "no polling while settings is closed");
    assert!(harness.app.connections.wait.is_none());

    api.remote(|remote| remote.connect(google_row()));
    open_settings(&mut harness);
    press(&mut harness, "disconnect");
    assert!(api.api_calls().iter().any(|call| call.method == "DELETE"
        && call.path() == "/api/connections/11111111-1111-4111-8111-111111111111"));
    assert!(has_button(&mut harness, "connect"));
    let after = connection_requests(&api);
    harness.advance(10_000);
    assert_eq!(connection_requests(&api), after, "a disconnect starts no polling");
    assert_eq!(harness.opened, [GOOGLE_CONSENT_URL], "only the press opened the browser");
}

#[test]
fn a_rejected_token_or_a_failed_start_says_so_and_waits_for_nothing() {
    let api = FakeApi::start();
    let mut harness = launch(&api);
    open_settings(&mut harness);
    api.script(|call| {
        (call.path() == "/api/connections/google/start").then(|| Reply::error(401, "UNAUTHORIZED", "no"))
    });
    press(&mut harness, "connect");
    let toast = harness.app.shell.toasts.last().expect("a toast");
    assert_eq!(
        (toast.kind, toast.text.as_str()),
        (ToastKind::Error, "api token rejected · check the api token below")
    );
    assert!(harness.opened.is_empty());
    assert!(harness.app.connections.wait.is_none());
    assert!(!harness.screen().contains("waiting for you"));

    api.script(|call| {
        (call.path() == "/api/connections/google/start")
            .then(|| Reply::error(500, "INTERNAL", "google is not configured"))
    });
    press(&mut harness, "connect");
    let toast = harness.app.shell.toasts.last().expect("a toast");
    assert_eq!(toast.text, "could not start google sign-in: google is not configured");
    assert!(harness.opened.is_empty());

    // A list that cannot be loaded shows why, with "try again".
    api.script(|call| {
        (call.url == "/api/connections").then(|| Reply::error(500, "INTERNAL", "database down"))
    });
    harness.key(crossterm::event::KeyCode::Esc);
    open_settings(&mut harness);
    assert!(harness.screen().contains("database down"));
    api.clear_script();
    press(&mut harness, "try again");
    assert!(!harness.screen().contains("database down"));
}
