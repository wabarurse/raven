//! ✦ refine and "export pdf…" (phase 10): the bar on the note pane's last row in each of its
//! states, the shimmer over the text being refined, the settings screen's refine section, and
//! the path prompt. Anthropic is the fake on loopback; the clock stands still, so the shimmer's
//! band is where 700 ms puts it.

use crossterm::event::KeyCode;
use raven_store::Secret;
use raven_store::token::TokenStore as _;
use raven_testkit::FakeAnthropic;
use raven_tui::screens::settings::Item;
use raven_tui::screens::strip;

use crate::support::{Env, Harness};
use crate::{NOTES, SIZES};

const REPLY: &str = "## Standup\n\n- Yesterday: the key map.\n- Today: the store thread.\n";

fn snapshot(name: &str, anthropic: &FakeAnthropic, key: bool, arrange: impl Fn(&mut Harness)) {
    for (width, height) in SIZES {
        let mut harness = Harness::with_notes(width, height, NOTES);
        if key {
            harness.refine_key_store().save(&Secret::new("sk-ant-scripted")).expect("the key is stored");
        }
        harness.connect_refine(Some(anthropic), None);
        // A fixed loopback address nothing listens on, as in the settings snapshots.
        harness.connect(&Env { api_url: Some("http://127.0.0.1:9".to_owned()), ..Env::default() });
        arrange(&mut harness);
        insta::assert_snapshot!(format!("{name}@{width}x{height}"), harness.snapshot());
    }
}

fn bar_text(harness: &Harness) -> String {
    let open = harness.app.note.as_ref().expect("a note is open");
    strip::bar(&harness.app, open).map(|bar| bar.text).unwrap_or_default()
}

fn focus(harness: &mut Harness, item: Item) {
    for _ in 0..12 {
        if harness.app.settings.focus == item {
            return;
        }
        harness.key(KeyCode::Tab);
    }
    panic!("{item:?} never took the focus");
}

#[test]
fn a_refine_at_work_shimmers_over_the_note() {
    let anthropic = FakeAnthropic::start();
    anthropic.hold();
    snapshot("refine_working", &anthropic, true, |harness| {
        harness.open("standup");
        harness.alt('r');
        harness.refine_until("the key check", |harness| bar_text(harness) == "checking your api key…");
        harness.advance(700);
    });
}

#[test]
fn a_refine_of_the_highlighted_lines_shimmers_over_them_only() {
    let anthropic = FakeAnthropic::start();
    anthropic.hold();
    snapshot("refine_selection", &anthropic, true, |harness| {
        harness.open("reading list");
        // The long paragraph: the caret's line, grown to the whole line.
        for _ in 0..2 {
            harness.key(KeyCode::Down);
        }
        harness.chord(KeyCode::Right, crossterm::event::KeyModifiers::SHIFT);
        harness.alt('r');
        harness.refine_until("the key check", |harness| bar_text(harness) == "checking your api key…");
        harness.advance(700);
    });
}

#[test]
fn a_refine_that_landed_shows_the_refined_bar() {
    let anthropic = FakeAnthropic::start();
    for _ in SIZES {
        anthropic.reply(REPLY);
    }
    snapshot("refine_applied", &anthropic, true, |harness| {
        harness.open("standup");
        harness.alt('r');
        harness.refine_until("the refine to land", |harness| bar_text(harness).starts_with(strip::REFINED));
    });
}

#[test]
fn a_refine_without_a_key_shows_the_error_bar() {
    let anthropic = FakeAnthropic::start();
    snapshot("refine_error", &anthropic, false, |harness| {
        harness.open("standup");
        harness.alt('r');
        harness.refine_until("the refusal", |harness| bar_text(harness).starts_with("add your anthropic"));
    });
}

#[test]
fn the_refine_section_with_a_key_being_typed() {
    let anthropic = FakeAnthropic::start();
    snapshot("settings_refine_typing", &anthropic, false, |harness| {
        harness.key(KeyCode::F(2));
        focus(harness, Item::RefineKey);
        harness.type_text("sk-ant-a-key-of-some-length");
    });
}

#[test]
fn the_refine_section_once_a_key_works() {
    let anthropic = FakeAnthropic::start();
    snapshot("settings_refine_ready", &anthropic, true, |harness| {
        harness.key(KeyCode::F(2));
        focus(harness, Item::RemoveKey);
    });
}

#[test]
fn the_export_path_prompt() {
    let anthropic = FakeAnthropic::start();
    snapshot("export_prompt", &anthropic, false, |harness| {
        harness.open("reading list");
        harness.alt('p');
    });
}
