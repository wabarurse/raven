//! `desktop/e2e/app-link-paste.spec.ts` (WAB-231, K6): a Notion, Slack, Linear or GitHub
//! address pasted into a note is written as `[label](url)`; off the caret's line it reads as
//! the label behind the app's tag, and what is stored is plain markdown. The Linear title
//! lookup is answered 404 (no account) by the fake API on loopback.
//!
//! The desktop marks the app with its logo on a tinted badge; a terminal has no logos, so the
//! tag is two letters in the app's colour (`NO`, `SL`, `LI`, `GH`).

use crossterm::event::KeyCode;
use raven_testkit::FakeApi;
use raven_testkit::fake_api::Reply;

use crate::support::{Env, Harness};

/// One address per app: the app, its tag, the address, the label.
const APPS: [(&str, &str, &str, &str); 4] = [
    ("notion", "NO", "https://app.notion.com/p/Roadmap-1a2b3c4d5e6f7a8b9c0d1e2f3a4b5c6d", "Roadmap"),
    ("slack", "SL", "https://acme.slack.com/archives/C024BE91L/p1700000000000123", "#C024BE91L"),
    ("linear", "LI", "https://linear.app/wabarurse/issue/WAB-231/app-links", "WAB-231"),
    ("github", "GH", "https://github.com/wabarurse/twozero2/pull/41", "wabarurse/twozero2#41"),
];
const CLAUDE: &str = "https://claude.ai/chat/1a2b3c4d-5e6f-7a8b-9c0d-1e2f3a4b5c6d";
const COMMIT: &str = "https://github.com/wabarurse/twozero2/commit/6869b45f1c2d3e4a5b6c7d8e9f0a1b2c3d4e5f6a";

#[test]
fn pasting_one_url_per_app_writes_a_labelled_link_and_renders_the_apps_tag() {
    let api = FakeApi::start();
    api.script(|call| {
        call.path()
            .starts_with("/api/connections/linear/issues/")
            .then(|| Reply::error(404, "NOT_FOUND", "nope"))
    });
    let mut harness = Harness::new(120, 40);
    harness.connect(&Env::pinned(&api));
    harness.ctrl('n');
    harness.type_text("wab231");
    harness.key(KeyCode::Enter);

    // One line per app: "<app> <pasted link>", Enter after each.
    for (app, _, url, _) in APPS {
        harness.type_text(&format!("{app} "));
        harness.paste(url);
        harness.key(KeyCode::Enter);
    }
    // An address of no app is pasted untouched, and so is one of an app no longer tagged.
    harness.type_text("other ");
    harness.paste("https://example.com/x");
    harness.key(KeyCode::Enter);
    harness.type_text("dropped ");
    harness.paste(CLAUDE);
    harness.key(KeyCode::Enter);

    // Every app line shows its tag and label (the caret is on the last, empty line).
    let mut expected = vec!["wab231".to_owned()];
    expected.extend(APPS.iter().map(|(app, tag, _, label)| format!("{app} {tag} {label}")));
    expected.extend(["other https://example.com/x".to_owned(), format!("dropped {CLAUDE}"), String::new()]);
    assert_eq!(harness.editor_rows(), expected);
    // The tag is drawn in the app's colour, and a click on the label opens the address.
    for (app, tag, url, label) in APPS {
        let needle = format!("{app} {tag} {label}");
        let (x, y) = harness.find(&needle).unwrap_or_else(|| panic!("{needle} is on screen"));
        let tag_at = x + app.len() as u16 + 1;
        let label_at = tag_at + 3;
        assert_ne!(
            harness.style_at(tag_at, y).fg,
            harness.style_at(x, y).fg,
            "{app}: the tag has its colour"
        );
        harness.click(label_at + 1, y);
        assert_eq!(harness.opened.last().map(String::as_str), Some(url), "{app}");
    }
    // The example.com address is a plain link: it opens, and has no tag.
    let (x, y) = harness.find("https://example.com/x").expect("the address is on screen");
    harness.click(x + 9, y);
    assert_eq!(harness.opened.last().map(String::as_str), Some("https://example.com/x"));
    assert_eq!(harness.opened.len(), APPS.len() + 1);
    // Only the Linear address was asked about, with its workspace.
    let lookups: Vec<String> = api
        .api_calls()
        .into_iter()
        .filter(|call| call.path().contains("/linear/"))
        .map(|call| call.url)
        .collect();
    assert_eq!(lookups, ["/api/connections/linear/issues/WAB-231?workspace=wabarurse"]);

    // An explicit [text](url) keeps its text and gets the tag too; a bare address typed (or
    // synced from the phone) reads as its label.
    harness.type_text(&format!("explicit [the PR]({}) and bare {COMMIT} done", APPS[3].2));
    harness.key(KeyCode::Enter);
    let rows = harness.editor_rows();
    assert_eq!(
        rows[rows.len() - 2..],
        ["explicit GH the PR and bare GH wabarurse/twozero2@6869b45 done", ""]
    );
    assert_eq!(harness.count("GH "), 3);

    // Back on a tagged line the raw markdown is shown for editing.
    let (x, y) = harness.find("github GH").expect("the GitHub line is on screen");
    harness.click(x + 1, y);
    assert_eq!(harness.editor_rows()[4], format!("github [wabarurse/twozero2#41]({})", APPS[3].2));

    // What is stored is plain markdown.
    let mut markdown = vec!["wab231".to_owned()];
    markdown.extend(APPS.iter().map(|(app, _, url, label)| format!("{app} [{label}]({url})")));
    markdown.extend([
        "other https://example.com/x".to_owned(),
        format!("dropped {CLAUDE}"),
        format!("explicit [the PR]({}) and bare {COMMIT} done", APPS[3].2),
        String::new(),
    ]);
    harness.advance(raven_tui::app::AUTOSAVE_MS);
    assert_eq!(harness.stored("new note (1)"), Some(markdown.join("\n")));
    assert_eq!(harness.blocked(), [] as [&str; 0], "nothing left this machine");
}

#[test]
fn an_address_pasted_into_code_or_a_link_being_written_stays_an_address() {
    let mut harness = Harness::new(120, 40);
    harness.ctrl('n');
    let url = APPS[3].2;
    harness.type_text("[the PR](");
    harness.paste(url);
    harness.key(KeyCode::End);
    harness.key(KeyCode::Enter);
    harness.type_text("```");
    harness.key(KeyCode::Enter);
    harness.paste(url);
    let text = harness.text();
    assert!(text.starts_with(&format!("[the PR]({url})\n```\n{url}")), "{text}");
    // No sync is connected and nothing was asked of it.
    assert!(
        harness
            .sync_sent
            .iter()
            .all(|request| !matches!(request, raven_tui::SyncRequest::LinearTitle { .. }))
    );
}
