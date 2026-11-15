//! `desktop/e2e/linear-link-paste.spec.ts` (WAB-217, K6) as the terminal app keeps it after v2
//! V1: a Linear issue address pasted into a note is written as a markdown link
//! `[WAB-217](url)` and renders as an issue tag. The title lookup (K7) went through the server's
//! Linear connection and was removed with the connections: nothing is asked of the server.

use crossterm::event::KeyCode;
use raven_testkit::FakeApi;

use crate::support::{Env, Harness};

const TOKEN: &str = "flows-linear-token";
const URL: &str = "https://linear.app/wabarurse/issue/WAB-217/linear";
const UNKNOWN: &str = "https://linear.app/wabarurse/issue/ZZ-1";

fn lookups(api: &FakeApi) -> Vec<String> {
    api.api_calls().into_iter().filter(|call| call.path().contains("/linear/")).map(|call| call.url).collect()
}

fn connected(api: &FakeApi) -> Harness {
    let mut harness = Harness::new(120, 40);
    harness.connect(&Env { api_token: Some(TOKEN.to_owned()), ..Env::pinned(api) });
    harness
}

#[test]
fn a_pasted_linear_issue_url_becomes_a_link_and_renders_as_an_issue_tag_without_asking_the_server() {
    let api = FakeApi::start();
    let mut harness = connected(&api);
    harness.new_note();
    harness.type_text("wab217 ticket ");
    harness.paste(URL);

    let linked = format!("wab217 ticket [WAB-217]({URL})");
    assert_eq!(harness.text(), linked);

    // Typing continues after the link, and once the caret leaves the line only the tag and
    // the label are shown.
    harness.type_text(" done");
    harness.key(KeyCode::Enter);
    harness.type_text("next");
    assert_eq!(harness.editor_rows(), ["wab217 ticket LI WAB-217 done", "next"]);
    let (x, y) = harness.find("WAB-217").expect("the label is on screen");
    harness.click(x + 2, y);
    assert_eq!(harness.opened, [URL]);

    harness.paste(UNKNOWN);
    harness.key(KeyCode::Enter);
    harness.type_text("bare https://linear.app/wabarurse/issue/WAB-5/slug here");
    harness.key(KeyCode::Enter);
    assert_eq!(
        harness.editor_rows(),
        ["wab217 ticket LI WAB-217 done", "nextLI ZZ-1", "bare LI WAB-5 here", ""]
    );

    // Plain text and other addresses are pasted untouched.
    harness.paste("see https://example.com/x");
    assert_eq!(harness.editor_rows()[3], "see https://example.com/x");

    // What is stored is plain markdown.
    harness.advance(raven_tui::app::AUTOSAVE_MS);
    assert_eq!(
        harness.stored("new note (1)"),
        Some(format!(
            "{linked} done\nnext[ZZ-1]({UNKNOWN})\nbare https://linear.app/wabarurse/issue/WAB-5/slug here\nsee https://example.com/x"
        ))
    );
    assert!(lookups(&api).is_empty(), "no title is asked for: the connections are gone");
    assert_eq!(harness.blocked(), [] as [&str; 0], "nothing left this machine");
}
