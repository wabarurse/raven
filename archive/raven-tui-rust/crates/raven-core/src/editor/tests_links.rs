//! Links (K1, K3, K5, K6): what the inline pass finds, how the index labels them, and what
//! following one asks for.

use std::sync::Arc;

use super::inline::{LinkKind, spans_and_links};
use super::*;
use crate::knowledge::NoteIndex;
use crate::types::Note;

pub(super) fn note(id: &str, title: &str, content: &str) -> Note {
    Note {
        id: id.into(),
        title: title.into(),
        content: content.into(),
        is_bookmarked: false,
        is_public: false,
        created_at: "2026-01-01T00:00:00.000Z".into(),
        updated_at: "2026-01-01T00:00:00.000Z".into(),
    }
}

pub(super) fn index(notes: Vec<Note>) -> Arc<NoteIndex> {
    Arc::new(NoteIndex::build(Arc::new(notes)))
}

/// An editor on the note `a` of `notes`, 60 × 12.
pub(super) fn editor(notes: Vec<Note>) -> Editor {
    let text = notes.iter().find(|note| note.id == "a").expect("a note with id a").content.clone();
    let mut editor = Editor::new(&text);
    editor.set_viewport(60, 12);
    editor.set_index(index(notes), "a");
    editor
}

pub(super) fn rows(editor: &mut Editor) -> Vec<String> {
    editor.view().rows.iter().map(ViewRow::text).collect()
}

fn links(text: &str) -> Vec<(LinkKind, String, bool, String)> {
    let chars: Vec<char> = text.chars().collect();
    spans_and_links(text, LineKind::Paragraph, 0, false)
        .1
        .into_iter()
        .map(|link| {
            let shown: String = chars[link.text.0 as usize..link.text.1 as usize].iter().collect();
            (link.kind, link.target, link.alias, shown)
        })
        .collect()
}

#[test]
fn the_inline_pass_finds_every_kind_of_link() {
    assert_eq!(
        links("see [[Plan]] and [[Plan#Next|what is next]], ![[Plan]]"),
        vec![
            (LinkKind::Wiki, "Plan".into(), false, "Plan".into()),
            (LinkKind::Wiki, "Plan#Next".into(), true, "what is next".into()),
            (LinkKind::Embed, "Plan".into(), false, "Plan".into()),
        ]
    );
    assert_eq!(
        links("[a](My%20Plan.md#Next) [b](#Here) [c](https://example.com/x) <https://example.com>"),
        vec![
            (LinkKind::Internal, "My Plan#Next".into(), false, "a".into()),
            (LinkKind::Internal, "#Here".into(), false, "b".into()),
            (LinkKind::External, "https://example.com/x".into(), false, "c".into()),
            (LinkKind::External, "https://example.com".into(), false, "https://example.com".into()),
        ]
    );
    // Not links: code, an escaped bracket, a comment, a relative file.
    assert_eq!(links("`[[Plan]]` \\[[Plan]] %%[[Plan]]%% [d](notes.txt)"), vec![]);
}

#[test]
fn rendered_links_are_labelled_from_the_index() {
    let mut editor = editor(vec![
        note(
            "a",
            "Home",
            "top\n[[plan]] [[Plan#Next]] [[#Here]] [[Plan|the plan]] [[Nope]] [[Plan#Gone]]\n\n## Here\n",
        ),
        note("b", "Plan", "# Plan\n\n## Next\nsoon\n"),
    ]);
    // The note's own title, `title › section`, the section alone, the alias, and the two that
    // lead nowhere: a name nobody has, and a section the note does not have.
    assert_eq!(rows(&mut editor)[1], "Plan Plan › Next Here the plan Nope Plan › Gone");
    let view = editor.view();
    let missing: Vec<&str> =
        view.rows[1].segs().iter().filter(|seg| seg.face.has(Face::MISSING)).map(|seg| &*seg.text).collect();
    assert_eq!(missing, ["Nope", "Plan › Gone"]);
    // On the caret's line the links are source; the missing ones still read as missing.
    editor.set_selection(Selection::caret(4));
    assert_eq!(rows(&mut editor)[1], "[[plan]] [[Plan#Next]] [[#Here]] [[Plan|the plan]] [[Nope]] ");
    assert_eq!(rows(&mut editor)[2], "[[Plan#Gone]]");
    assert!(editor.view().rows[1].segs().iter().any(|seg| seg.face.has(Face::MISSING)));
    // Source mode shows what is written and asks the index nothing.
    editor.set_mode(Mode::Source);
    assert!(!editor.view().rows[1].segs().iter().any(|seg| seg.face.has(Face::MISSING)));
}

#[test]
fn a_new_index_relabels_the_links() {
    let mut editor = editor(vec![note("a", "Home", "top\n[[Plan]]\n")]);
    assert!(editor.view().rows[1].segs().iter().all(|seg| seg.face.has(Face::MISSING)));
    editor.set_index(index(vec![note("a", "Home", "top\n[[Plan]]\n"), note("b", "plan", "# plan\n")]), "a");
    assert_eq!(rows(&mut editor)[1], "plan");
    assert!(!editor.view().rows[1].segs().iter().any(|seg| seg.face.has(Face::MISSING)));
}

#[test]
fn app_links_carry_a_tag() {
    let mut editor = editor(vec![note(
        "a",
        "Home",
        "top\n[WAB-1](https://linear.app/acme/issue/WAB-1/x) and [site](https://example.com)\n",
    )]);
    assert_eq!(rows(&mut editor)[1], "LI WAB-1 and site");
    let view = editor.view();
    let tag = &view.rows[1].segs()[0];
    assert!(tag.face.has(Face::BADGE) && tag.unit && tag.start == tag.end);
    // The tag holds no source: a click on it lands before the link, which is then followed.
    let outcome = editor.apply(Action::Click { x: 4, y: 1, count: 1, extend: false }, 0);
    assert_eq!(
        outcome.follow,
        Some(Follow::External { url: "https://linear.app/acme/issue/WAB-1/x".into() })
    );
    assert_eq!(editor.selection(), Selection::caret(0), "following a link leaves the caret");
}

#[test]
fn following_a_link_opens_creates_or_explains() {
    let mut editor = editor(vec![
        note(
            "a",
            "Home",
            "top\n[[Plan]] [[Plan#Next]] [[Plan#Gone]] [[New idea#Part]] [[Twin]] [md](Plan.md)\n",
        ),
        note("b", "Plan", "# Plan\n\n## Next\nsoon\n"),
        note("c", "Twin", ""),
        note("d", "twin", ""),
    ]);
    let line = editor.text().lines().nth(1).unwrap().to_owned();
    let mut follow = |needle: &str| {
        let at = 4 + line.find(needle).unwrap() + 2;
        editor.set_selection(Selection::caret(at));
        editor.follow_at_caret()
    };
    assert_eq!(follow("[[Plan]]"), Some(Follow::Note { id: "b".into(), offset: None }));
    assert_eq!(follow("[[Plan#Next]]"), Some(Follow::Note { id: "b".into(), offset: Some(8) }));
    assert_eq!(
        follow("[[Plan#Gone]]"),
        Some(Follow::Error("section “Gone” was not found in “Plan”.".into()))
    );
    assert_eq!(follow("[[New idea#Part]]"), Some(Follow::Create { title: "New idea".into() }));
    assert_eq!(follow("[[Twin]]"), Some(Follow::Nothing));
    assert_eq!(follow("[md]"), Some(Follow::Note { id: "b".into(), offset: None }));
    editor.set_selection(Selection::caret(0));
    assert_eq!(editor.follow_at_caret(), None);
}

#[test]
fn a_click_follows_a_rendered_link_and_edits_the_one_on_the_carets_line() {
    let mut editor = editor(vec![note("a", "Home", "top\nsee [[Plan]] now\n"), note("b", "Plan", "")]);
    let outcome = editor.apply(Action::Click { x: 5, y: 1, count: 1, extend: false }, 0);
    assert_eq!(outcome.follow, Some(Follow::Note { id: "b".into(), offset: None }));
    assert_eq!(editor.selection(), Selection::caret(0));
    // Beside the link the click places the caret, and the line turns to source.
    let outcome = editor.apply(Action::Click { x: 1, y: 1, count: 1, extend: false }, 0);
    assert_eq!(outcome.follow, None);
    assert_eq!(editor.selection(), Selection::caret(5));
    assert_eq!(rows(&mut editor)[1], "see [[Plan]] now");
    let outcome = editor.apply(Action::Click { x: 7, y: 1, count: 1, extend: false }, 0);
    assert_eq!(outcome.follow, None);
    assert_eq!(editor.selection(), Selection::caret(11));
    // Reading mode follows links too.
    editor.set_mode(Mode::Reading);
    let outcome = editor.apply(Action::Click { x: 5, y: 1, count: 1, extend: false }, 0);
    assert_eq!(outcome.follow, Some(Follow::Note { id: "b".into(), offset: None }));
}
