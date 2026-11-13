//! The settings screen (server address, api token) and the sync pill's states in the
//! explorer's footer. The server shown is a fixed loopback address nothing listens on, so the
//! text does not change from run to run; the pill's good states come from the fake API, whose
//! address is not on the explorer.

use crossterm::event::KeyCode;
use raven_testkit::FakeApi;

use crate::support::{Env, Harness};
use crate::{NOTES, SIZES};

/// Loopback, port 9 (discard): refused at once.
const NOWHERE: &str = "http://127.0.0.1:9";

fn nowhere() -> Env {
    Env { api_url: Some(NOWHERE.to_owned()), ..Env::default() }
}

fn snapshot(name: &str, arrange: impl Fn(&mut Harness)) {
    for (width, height) in SIZES {
        let mut harness = Harness::with_notes(width, height, NOTES);
        arrange(&mut harness);
        insta::assert_snapshot!(format!("{name}@{width}x{height}"), harness.snapshot());
    }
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
fn the_server_section_as_it_opens() {
    snapshot("settings_server", |harness| {
        harness.connect(&nowhere());
        harness.key(KeyCode::F(2));
    });
}

#[test]
fn a_token_being_typed_is_bullets() {
    snapshot("settings_token_typed", |harness| {
        harness.connect(&nowhere());
        harness.key(KeyCode::F(2));
        focus(harness, raven_tui::screens::settings::Item::Token);
        harness.type_text("a-secret-token");
    });
}

#[test]
fn a_failed_connection_test_says_so_under_the_buttons() {
    snapshot("settings_test_failed", |harness| {
        harness.connect(&nowhere());
        harness.key(KeyCode::F(2));
        focus(harness, raven_tui::screens::settings::Item::Test);
        harness.key(KeyCode::Enter);
    });
}

#[test]
fn a_pinned_run_and_an_environment_token_cannot_be_changed() {
    snapshot("settings_pinned", |harness| {
        let env = Env {
            test_api_url: Some(NOWHERE.to_owned()),
            api_token: Some("from-the-environment".to_owned()),
            ..Env::default()
        };
        harness.connect(&env);
        harness.key(KeyCode::F(2));
    });
}

#[test]
fn the_pill_after_a_sync() {
    let api = FakeApi::start();
    snapshot("pill_synced", |harness| harness.connect(&Env::pinned(&api)));
}

#[test]
fn the_pill_with_changes_waiting() {
    let api = FakeApi::start();
    snapshot("pill_waiting", |harness| {
        harness.connect(&Env::pinned(&api));
        harness.key(KeyCode::Char('+'));
        harness.type_text("x");
        // Saved (800 ms), then waiting long enough for the transient state to show.
        harness.advance(800 + 600);
    });
}

#[test]
fn the_pill_when_the_server_cannot_be_reached() {
    snapshot("pill_offline", |harness| harness.connect(&nowhere()));
}

#[test]
fn the_pill_when_the_token_is_rejected() {
    let api = FakeApi::start();
    api.require_token(Some("the-right-one"));
    snapshot("pill_token_rejected", |harness| harness.connect(&Env::pinned(&api)));
}
