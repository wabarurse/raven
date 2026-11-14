//! `desktop/e2e/linear-link-paste.spec.ts` (WAB-217, K7): a Linear issue address pasted into a
//! note is written as a markdown link and becomes `[WAB-217: <title>](url)` once the server's
//! connected Linear account has told the title. The lookup goes to the fake API on loopback
//! through the app's own client, with the bearer token.

use crossterm::event::KeyCode;
use raven_testkit::FakeApi;
use raven_testkit::fake_api::Reply;
use serde_json::json;

use crate::support::{Env, Harness};

const TOKEN: &str = "flows-linear-token";
const URL: &str = "https://linear.app/wabarurse/issue/WAB-217/linear";
const UNKNOWN: &str = "https://linear.app/wabarurse/issue/ZZ-1";

/// The server knows WAB-217 and nothing else.
fn linear_api() -> FakeApi {
    let api = FakeApi::start();
    api.require_token(Some(TOKEN));
    api.script(|call| {
        let identifier = call.path().strip_prefix("/api/connections/linear/issues/")?;
        if call.authorization.as_deref() != Some(&format!("Bearer {TOKEN}")) {
            return Some(Reply::error(401, "UNAUTHORIZED", "missing or invalid api token"));
        }
        if identifier != "WAB-217" {
            return Some(Reply::error(404, "NOT_FOUND", "nope"));
        }
        Some(Reply::data(json!({
            "identifier": identifier, "title": "Support Linear links", "url": URL,
            "state": "In Progress", "workspace": "wabarurse",
        })))
    });
    api
}

fn lookups(api: &FakeApi) -> Vec<String> {
    api.api_calls().into_iter().filter(|call| call.path().contains("/linear/")).map(|call| call.url).collect()
}

fn connected(api: &FakeApi) -> Harness {
    let mut harness = Harness::new(120, 40);
    harness.connect(&Env { api_token: Some(TOKEN.to_owned()), ..Env::pinned(api) });
    harness
}

#[test]
fn a_pasted_linear_issue_url_becomes_a_titled_link_and_renders_as_an_issue_tag() {
    let api = linear_api();
    let mut harness = connected(&api);
    harness.ctrl('n');
    harness.type_text("wab217 ticket ");
    harness.paste(URL);

    // Detected on paste: the source is a markdown link, and the title has arrived.
    let titled = format!("wab217 ticket [WAB-217: Support Linear links]({URL})");
    // (The raw line is wider than the text column; it wraps, so the rows are read together.)
    assert_eq!(harness.editor_rows().concat(), titled);
    assert_eq!(harness.text(), titled);
    assert_eq!(lookups(&api), ["/api/connections/linear/issues/WAB-217?workspace=wabarurse"]);
    let asked =
        api.api_calls().into_iter().find(|call| call.path().contains("/linear/")).expect("one lookup");
    assert_eq!(asked.authorization, Some(format!("Bearer {TOKEN}")));
    assert_eq!(asked.method, "GET");

    // Typing continues after the link, and once the caret leaves the line only the tag and
    // the label are shown.
    harness.type_text(" done");
    harness.key(KeyCode::Enter);
    harness.type_text("next");
    assert_eq!(harness.editor_rows(), ["wab217 ticket LI WAB-217: Support Linear links done", "next"]);
    let (x, y) = harness.find("WAB-217: Support").expect("the label is on screen");
    harness.click(x + 2, y);
    assert_eq!(harness.opened, [URL]);

    // An issue no account can see keeps the identifier-only link; a bare address (typed, or
    // synced from the phone) reads as its identifier.
    harness.paste(UNKNOWN);
    assert_eq!(
        harness.editor_rows(),
        ["wab217 ticket LI WAB-217: Support Linear links done".to_owned(), format!("next[ZZ-1]({UNKNOWN})")]
    );
    assert_eq!(lookups(&api).len(), 2);
    harness.key(KeyCode::Enter);
    harness.type_text("bare https://linear.app/wabarurse/issue/WAB-5/slug here");
    harness.key(KeyCode::Enter);
    assert_eq!(
        harness.editor_rows(),
        ["wab217 ticket LI WAB-217: Support Linear links done", "nextLI ZZ-1", "bare LI WAB-5 here", ""]
    );
    assert_eq!(harness.count("LI "), 3);

    // Plain text and other addresses are pasted untouched.
    harness.paste("see https://example.com/x");
    assert_eq!(harness.editor_rows()[3], "see https://example.com/x");
    assert_eq!(lookups(&api).len(), 2, "typing a bare address asks nothing");

    // What is stored is plain markdown.
    harness.advance(raven_tui::app::AUTOSAVE_MS);
    assert_eq!(
        harness.stored("new note (1)"),
        Some(format!(
            "{titled} done\nnext[ZZ-1]({UNKNOWN})\nbare https://linear.app/wabarurse/issue/WAB-5/slug here\nsee https://example.com/x"
        ))
    );
    assert_eq!(harness.blocked(), [] as [&str; 0], "nothing left this machine");
}

#[test]
fn the_title_finds_the_link_where_it_is_now_and_is_dropped_when_the_note_has_moved_on() {
    let api = linear_api();
    let mut harness = connected(&api);
    harness.ctrl('n');
    harness.type_text("ticket ");
    // The answer is held back: the person keeps typing before it arrives.
    let before = harness.sync_sent.len();
    let commands = harness.app.update(raven_tui::Event::Paste(URL.to_owned()), harness.now);
    let (lookup, rest): (Vec<_>, Vec<_>) = commands.into_iter().partition(|command| {
        matches!(command, raven_tui::Command::Sync(raven_tui::SyncRequest::LinearTitle { .. }))
    });
    assert_eq!(lookup.len(), 1, "one lookup was asked for");
    harness.run(rest);
    assert_eq!(harness.sync_sent.len(), before);
    harness.key(KeyCode::Home);
    harness.type_text("my ");
    harness.key(KeyCode::End);
    harness.type_text(" is open");
    let caret = harness.caret();
    harness.run(lookup);
    let titled = format!("my ticket [WAB-217: Support Linear links]({URL}) is open");
    assert_eq!(harness.text(), titled);
    assert_eq!(
        harness.caret(),
        caret + ": Support Linear links".len(),
        "the caret stays after what was typed"
    );
    // The title is one undo step of its own.
    harness.ctrl('z');
    assert_eq!(harness.text(), format!("my ticket [WAB-217]({URL}) is open"));
    harness.advance(raven_tui::app::AUTOSAVE_MS);

    // A title that arrives after another note was opened changes neither note.
    harness.ctrl('n');
    let commands = harness.app.update(raven_tui::Event::Paste(URL.to_owned()), harness.now);
    let (lookup, rest): (Vec<_>, Vec<_>) = commands.into_iter().partition(|command| {
        matches!(command, raven_tui::Command::Sync(raven_tui::SyncRequest::LinearTitle { .. }))
    });
    harness.run(rest);
    harness.advance(raven_tui::app::AUTOSAVE_MS);
    harness.open("new note (1)");
    harness.run(lookup);
    assert_eq!(harness.text(), format!("my ticket [WAB-217]({URL}) is open"));
    assert_eq!(harness.stored("new note (2)"), Some(format!("[WAB-217]({URL})")));
}

#[test]
fn without_a_server_the_link_stays_as_pasted() {
    let api = linear_api();
    api.set_down(true);
    let mut harness = connected(&api);
    harness.ctrl('n');
    harness.paste(URL);
    assert_eq!(harness.text(), format!("[WAB-217]({URL})"));
    assert_eq!(harness.app.notice, None, "a lookup that fails says nothing");
}
