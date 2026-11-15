//! The sync pill's states in the explorer's footer. The pill's good states come from the fake
//! API, whose address is not on the explorer; the offline one from a loopback address nothing
//! listens on.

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
