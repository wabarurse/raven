//! Note embeds (K8): the block a whole-line `![[note]]` shows (`noteEmbeds.ts`).

use super::tests_links::{editor, note};
use super::*;

/// A row as painted: each segment at its cell, the lead text first.
fn painted(row: &ViewRow) -> String {
    let mut cells: Vec<String> = Vec::new();
    let mut put = |x: usize, text: &str| {
        let mut x = x;
        for grapheme in unicode_segmentation::UnicodeSegmentation::graphemes(text, true) {
            if cells.len() <= x {
                cells.resize(x + 1, " ".into());
            }
            cells[x] = grapheme.into();
            x += unicode_width::UnicodeWidthStr::width(grapheme).max(1);
        }
    };
    if row.layout.table.is_some() {
        return row.text();
    }
    if row.lead() > 0 && !row.is_virtual() {
        put(0, &row.layout.lead_text);
    }
    for seg in row.segs() {
        put(usize::from(seg.x), &seg.text);
    }
    cells.concat().trim_end().to_owned()
}

fn screen(editor: &mut Editor) -> Vec<String> {
    editor.view().rows.iter().map(painted).collect()
}

fn notes() -> Vec<crate::types::Note> {
    vec![
        note("a", "Home", "intro\n![[Plan]]\nafter"),
        note("p", "Plan", "# Steps\n\n- one\n- **two**\n\nsee [[Home]]"),
    ]
}

#[test]
fn a_whole_line_embed_shows_the_note_in_reading_view_under_its_title() {
    let mut editor = editor(notes());
    assert_eq!(
        screen(&mut editor),
        [
            "intro",
            "│ Plan",
            "│ Steps",
            "│ ─────────────────────────────────────────────────────────",
            "│",
            "│ • one",
            "│ • two",
            "│",
            "│ see Home",
            "after"
        ]
        .map(String::from)
    );
}

#[test]
fn on_the_caret_line_the_source_stays_and_the_block_follows() {
    let mut editor = editor(notes());
    editor.set_selection(Selection::caret(7));
    let rows = screen(&mut editor);
    assert_eq!(rows[1], "![[Plan]]");
    assert_eq!(rows[2], "│ Plan");
    assert_eq!(rows.last().map(String::as_str), Some("after"));
}

#[test]
fn source_mode_and_inline_embeds_keep_their_text() {
    let mut editor =
        editor(vec![note("a", "Home", "see ![[Plan]] here\n![[Plan]]"), note("p", "Plan", "plan text")]);
    assert_eq!(screen(&mut editor)[0], "see ![[Plan]] here");
    editor.set_mode(Mode::Source);
    assert_eq!(screen(&mut editor), ["see ![[Plan]] here", "![[Plan]]"].map(String::from));
}

#[test]
fn a_missing_note_and_a_circle_say_so() {
    let mut editor =
        editor(vec![note("a", "Home", "![[Nowhere]]\n![[Home]]\n![[Loop]]"), note("l", "Loop", "![[Home]]")]);
    editor.set_mode(Mode::Reading);
    assert_eq!(
        screen(&mut editor),
        [
            "│ note not found or title is ambiguous.",
            "│ circular note embed: Home",
            "│ Loop",
            "│ │ circular note embed: Home",
        ]
        .map(String::from)
    );
}

#[test]
fn embeds_nest_three_deep_and_no_more() {
    let mut editor = editor(vec![
        note("a", "A", "![[B]]"),
        note("b", "B", "![[C]]"),
        note("c", "C", "![[D]]"),
        note("d", "D", "![[E]]"),
        note("e", "E", "end"),
    ]);
    editor.set_mode(Mode::Reading);
    assert_eq!(
        screen(&mut editor),
        ["│ B", "│ │ C", "│ │ │ D", "│ │ │ │ circular note embed: E"].map(String::from)
    );
}

#[test]
fn the_title_opens_the_note_and_the_rest_of_the_block_ignores_clicks() {
    let mut editor = editor(notes());
    let before = editor.selection();
    let outcome = editor.apply(Action::Click { x: 3, y: 1, count: 1, extend: false }, 0);
    assert_eq!(outcome.follow, Some(Follow::Note { id: "p".into(), offset: None }));
    let outcome = editor.apply(Action::Click { x: 3, y: 5, count: 1, extend: false }, 0);
    assert_eq!(outcome.follow, None);
    assert_eq!(editor.selection(), before);
}

#[test]
fn the_caret_steps_onto_the_embed_line_and_over_its_block() {
    let mut editor = editor(notes());
    editor.apply(Action::Move(Motion::Down, false), 0);
    // On the line now: its source shows.
    assert_eq!(editor.selection().head, 6);
    assert_eq!(screen(&mut editor)[1], "![[Plan]]");
    editor.apply(Action::Move(Motion::Down, false), 0);
    assert_eq!(editor.selection().head, 16, "the block's rows are skipped");
    editor.apply(Action::Move(Motion::Up, false), 0);
    assert_eq!(editor.selection().head, 6);
}

#[test]
fn a_long_note_is_cut_at_twenty_rows() {
    let long = (1..=40).map(|n| format!("line {n}")).collect::<Vec<_>>().join("\n\n");
    let mut editor = editor(vec![note("a", "Home", "![[Long]]\nafter"), note("l", "Long", &long)]);
    editor.set_viewport(60, 40);
    let rows = screen(&mut editor);
    // The source line (the caret is on it), the title, twenty rows of the note.
    assert_eq!(rows.len(), 1 + 1 + 20 + 1);
    assert_eq!(rows[20], "│ line 10");
    assert_eq!(rows[22], "after");
}
