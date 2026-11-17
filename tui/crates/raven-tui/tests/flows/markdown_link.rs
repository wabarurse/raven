//! `desktop/e2e/markdown-link.spec.ts` (WAB-193, K5): a `[text](url)` link typed into a note
//! renders as its text once the caret leaves the line, and a click on the text hands the URL to
//! the browser. Nothing is opened here: the harness records the request, as the desktop's does.

use crossterm::event::KeyCode;

use crate::support::Harness;

#[test]
fn a_text_url_link_renders_as_its_text_and_opens_the_url_when_clicked() {
    let mut harness = Harness::new(120, 40);
    harness.new_note();
    let url = "https://app.phoebe-staging.dev/outreaches/wab193-token";
    let raw = format!("see [here]({url}) now");
    harness.type_text(&raw);
    // Brackets may have been paired on the way: the source must still be exact.
    assert_eq!(harness.editor_rows(), [raw.as_str()]);

    // Leave the line: the syntax folds away and only the link's text remains.
    harness.key(KeyCode::Enter);
    harness.type_text("next");
    assert_eq!(harness.editor_rows(), ["see here now", "next"]);

    // A click on the rendered link opens it in the browser (recorded) …
    let caret = harness.caret();
    let (x, y) = harness.find("here").expect("the link's text is on screen");
    harness.click(x + 1, y);
    assert_eq!(harness.opened, [url]);
    // … without editing the note: the source is intact and the caret stayed put.
    assert_eq!(harness.editor_rows(), ["see here now", "next"]);
    assert_eq!(harness.caret(), caret);
    assert_eq!(harness.app.focus, raven_tui::screens::NOTE);

    // A click elsewhere on the link's line shows the raw markdown again.
    let area = harness.text_area();
    harness.click(area.x + 1, area.y);
    assert_eq!(harness.editor_rows()[0], raw);
    assert_eq!(harness.opened.len(), 1);

    // What is stored is the raw markdown, untouched.
    harness.advance(raven_tui::app::AUTOSAVE_MS);
    assert_eq!(harness.stored("new note (1)"), Some(format!("{raw}\nnext")));
}

#[test]
fn enter_or_gx_opens_the_link_under_the_cursor_and_source_mode_never_follows_a_click() {
    let mut harness =
        Harness::with_notes(120, 40, &[("links", "a [site](https://example.com/a) here\nnext")]);
    harness.open("links");
    // The cursor on the link (Normal mode): Enter follows it, and so do `gx` and `gd`.
    harness.vim("4l");
    harness.key(KeyCode::Enter);
    assert_eq!(harness.opened, ["https://example.com/a"]);
    harness.vim("gx");
    harness.vim("gd");
    assert_eq!(harness.opened.len(), 3);
    assert_eq!(harness.text(), "a [site](https://example.com/a) here\nnext", "following types nothing");

    // In source mode the text is plain text: a click places the cursor.
    harness.vim("j");
    harness.ex("set raw");
    let (x, y) = harness.find("site").expect("the link's text is on screen");
    harness.click(x + 1, y);
    assert_eq!(harness.opened.len(), 3);
    assert_eq!(harness.caret(), 4);
}
