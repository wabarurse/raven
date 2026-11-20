//! Paste of an app URL (K6, K7), after `shared/notesEngine/src/appLinks.test.ts` ("paste").

use super::*;

const PR: &str = "https://github.com/wabarurse/twozero2/pull/41";
const ISSUE: &str = "https://linear.app/wabarurse/issue/WAB-217/linear";

/// The text after pasting `url` at the end of `before`, and what the paste reported.
fn pasted(before: &str, url: &str) -> (String, Option<PastedLink>) {
    let mut editor = Editor::new(before);
    editor.set_viewport(80, 12);
    editor.set_selection(Selection::caret(before.chars().count()));
    let outcome = editor.apply(Action::Paste(url.to_owned()), 0);
    (editor.text(), outcome.pasted)
}

#[test]
fn one_app_url_is_pasted_as_a_link_and_the_caret_ends_after_it() {
    let mut editor = Editor::new("see  now");
    editor.set_viewport(80, 12);
    editor.set_selection(Selection::caret(4));
    let outcome = editor.apply(Action::Paste(PR.to_owned()), 0);
    let link = format!("[wabarurse/twozero2#41]({PR})");
    assert_eq!(editor.text(), format!("see {link} now"));
    assert_eq!(editor.selection(), Selection::caret(4 + link.chars().count()));
    assert_eq!(outcome.pasted, Some(PastedLink { link, linear: None }));
    assert!(outcome.changed);
    // One undo takes the whole link away.
    editor.apply(Action::Undo, 0);
    assert_eq!(editor.text(), "see  now");

    // A selection is replaced by the link.
    editor.set_selection(Selection { anchor: 0, head: 3 });
    editor.apply(Action::Paste(format!("  {PR}\n")), 0);
    assert_eq!(editor.text(), format!("[wabarurse/twozero2#41]({PR})  now"));
}

#[test]
fn a_linear_issue_says_what_to_look_up() {
    let (text, pasted) = pasted("ticket ", ISSUE);
    assert_eq!(text, format!("ticket [WAB-217]({ISSUE})"));
    let pasted = pasted.expect("a link was written");
    assert_eq!(pasted.link, format!("[WAB-217]({ISSUE})"));
    let issue = pasted.linear.expect("a Linear issue");
    assert_eq!(
        (issue.workspace.as_str(), issue.identifier.as_str(), issue.url.as_str()),
        ("wabarurse", "WAB-217", ISSUE)
    );
}

#[test]
fn anything_else_is_pasted_as_it_is() {
    for text in [
        "https://example.com/x",
        "see https://github.com/wabarurse/twozero2/pull/41",
        "https://claude.ai/chat/1a2b3c4d-5e6f-7a8b-9c0d-1e2f3a4b5c6d",
        "plain words",
    ] {
        assert_eq!(pasted("a ", text), (format!("a {text}"), None), "{text}");
    }
}

#[test]
fn an_address_stays_raw_in_code_and_in_a_link_being_written() {
    for before in [
        "[the PR](",
        "![shot](",
        "```\n",
        "```sh\ncurl ",
        "[a](https://example.com/x)",
        "<https://example.com/x",
        "see https://example.com/x",
    ] {
        assert_eq!(pasted(before, PR), (format!("{before}{PR}"), None), "{before}");
    }
    // Inside inline code that is closed.
    let mut editor = Editor::new("`code `");
    editor.set_selection(Selection::caret(6));
    assert_eq!(editor.apply(Action::Paste(PR.to_owned()), 0).pasted, None);
    assert_eq!(editor.text(), format!("`code {PR}`"));
    // After code that is closed or was never closed, or a link that has ended, it is a link.
    for before in ["`code` ", "`code ", "[a](https://example.com/x) ", "```\nx\n```\n"] {
        assert!(pasted(before, PR).1.is_some(), "{before}");
    }
}

#[test]
fn the_title_replaces_the_link_where_it_is_now() {
    let link = format!("[WAB-217]({ISSUE})");
    let titled = format!("[WAB-217: Support Linear links]({ISSUE})");
    let text = format!("ticket {link} done");
    let mut editor = Editor::new(&text);
    editor.set_viewport(80, 12);
    let end = text.chars().count();
    editor.set_selection(Selection::caret(end));
    assert!(editor.replace_link(&link, &titled, 0));
    assert_eq!(editor.text(), format!("ticket {titled} done"));
    // The caret stays after " done", and a caret before the link stays where it was.
    assert_eq!(editor.selection(), Selection::caret(end + titled.chars().count() - link.chars().count()));
    editor.apply(Action::Undo, 0);
    assert_eq!(editor.text(), text);
    editor.set_selection(Selection::caret(3));
    assert!(editor.replace_link(&link, &titled, 0));
    assert_eq!(editor.selection(), Selection::caret(3));

    // The link is gone, or the title adds nothing: nothing changes.
    let mut editor = Editor::new("the link was deleted");
    assert!(!editor.replace_link(&link, &titled, 0));
    assert!(!editor.replace_link("link", "link", 0));
    assert_eq!(editor.text(), "the link was deleted");
}
