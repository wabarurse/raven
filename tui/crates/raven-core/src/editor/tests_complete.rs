//! `[[` completion (K2), after `shared/ui/src/lib/editor/wikiLinkExtension.test.ts` with the
//! targets `surface.ts` builds from the note index.

use super::tests_links::{index, note};
use super::*;

/// An editor on `text` as note `a` among `others`, the caret at the end.
fn typing(text: &str, others: &[(&str, &str, &str)]) -> Editor {
    let mut notes = vec![note("a", "Home", "# Top\n\n## Local section\n")];
    notes.extend(others.iter().map(|(id, title, content)| note(id, title, content)));
    let mut editor = Editor::new(text);
    editor.set_viewport(60, 12);
    editor.set_index(index(notes), "a");
    editor.set_selection(Selection::caret(text.chars().count()));
    editor
}

const PROJECT: (&str, &str, &str) =
    ("p", "Project notes", "---\naliases: [Project alias]\n---\n# Intro\n\n### Details\n\nA line. ^anchor\n");

fn labels(editor: &Editor) -> Vec<String> {
    editor
        .completions()
        .map(|found| found.options.into_iter().map(|option| option.label).collect())
        .unwrap_or_default()
}

#[test]
fn offers_case_insensitive_matches_only_inside_double_brackets() {
    for text in ["see [[pRoJ", "[[project N", "[[ALIAS"] {
        let found = labels(&typing(text, &[PROJECT]));
        assert_eq!(found[0], "Project notes", "{text}");
        assert_eq!(found.len(), 2, "{text}: the note and the entry that creates one");
    }
    // An empty query lists every note, the open one too, and then "create new note".
    assert_eq!(labels(&typing("[[", &[PROJECT])), ["Home", "Project notes", "create new note"]);
    assert_eq!(labels(&typing("[[missing", &[PROJECT])), ["create new note: missing"]);
    // Not a link being typed, escaped, or inside code or a comment.
    for text in ["[", "Project", "\\[[Project", "```\n[[Project", "[[Project]]", "[[a|b"] {
        assert_eq!(typing(text, &[PROJECT]).completions(), None, "{text}");
    }
    for text in ["`[[Project`", "%%[[Project%%"] {
        let mut editor = typing(text, &[PROJECT]);
        editor.set_selection(Selection::caret(text.find("ct").expect("ct") + 2));
        assert_eq!(editor.completions(), None, "{text}");
    }
    // An even number of backslashes escapes nothing.
    assert_eq!(labels(&typing("\\\\[[Proj", &[PROJECT]))[0], "Project notes");
    // The match starts at the last `[[`.
    let found = typing("[[x]] and [[[Proj", &[PROJECT]).completions().expect("a query");
    assert_eq!((found.from, found.query.as_str()), (11, "Proj"));
    // Reading view edits nothing; a selection completes nothing.
    let mut editor = typing("[[Proj", &[PROJECT]);
    editor.set_selection(Selection { anchor: 0, head: 6 });
    assert_eq!(editor.completions(), None);
    editor.set_selection(Selection::caret(6));
    editor.set_mode(Mode::Reading);
    assert_eq!(editor.completions(), None);
}

#[test]
fn after_a_hash_the_parts_of_that_note_are_offered() {
    for query in ["Project notes#", "Project notes#det", "project alias#DET", "Project notes#^"] {
        let editor = typing(&format!("[[{query}"), &[PROJECT, ("o", "Other", "### Details\n")]);
        let found = editor.completions().expect("a query").options;
        let wanted: &[(&str, &str, &str)] = match query {
            "Project notes#" => &[
                ("Project notes#Intro", "heading 1", "Project notes#Intro"),
                ("Project notes#Details", "heading 3", "Project notes#Details"),
                ("Project notes#^anchor", "block", "Project notes#^anchor"),
            ],
            "Project notes#^" => &[("Project notes#^anchor", "block", "Project notes#^anchor")],
            _ => &[("Project notes#Details", "heading 3", "Project notes#Details")],
        };
        let got: Vec<(&str, &str, &str)> = found
            .iter()
            .map(|option| {
                let Choice::Link(target) = &option.choice else { panic!("a part is never created") };
                (option.label.as_str(), option.detail.as_deref().unwrap_or(""), target.as_str())
            })
            .collect();
        assert_eq!(got, wanted, "{query}");
    }
    // `[[#` lists the open note's own headings; nothing is created after a `#`.
    assert_eq!(labels(&typing("[[#", &[PROJECT])), ["#Top", "#Local section"]);
    assert_eq!(labels(&typing("[[#loc", &[PROJECT])), ["#Local section"]);
    assert_eq!(labels(&typing("[[Project notes#Absent", &[PROJECT])), Vec::<String>::new());
    assert_eq!(labels(&typing("[[Proj#", &[PROJECT])), Vec::<String>::new(), "the name must be whole");
}

#[test]
fn a_title_two_notes_share_is_linked_by_id() {
    let twins = [("t1", "Twin", "# One\n"), ("t2", "twin", "")];
    let found = typing("[[twi", &twins).completions().expect("a query").options;
    let targets: Vec<&Choice> = found.iter().map(|option| &option.choice).collect();
    assert_eq!(
        targets,
        [&Choice::Link("note:t1".into()), &Choice::Link("note:t2".into()), &Choice::Create("twi".into())]
    );
    // The id form names the note before a `#` as well.
    let found = typing("[[note:t1#", &twins).completions().expect("a query").options;
    assert_eq!(found.len(), 1);
    assert_eq!(found[0].label, "Twin#One");
    assert_eq!(found[0].choice, Choice::Link("note:t1#One".into()));
}

#[test]
fn completing_replaces_the_query_and_the_closers_once() {
    let mut editor = typing("before [[Pro]] after", &[PROJECT]);
    editor.set_selection(Selection::caret(12));
    let found = editor.completions().expect("a query");
    assert_eq!((found.from, found.query.as_str()), (7, "Pro"));
    editor.complete(found.from, "Project notes", 0);
    assert_eq!(editor.text(), "before [[Project notes]] after");
    assert_eq!(editor.selection(), Selection::caret("before [[Project notes]]".len()));
    // One closer, or none, is taken the same way.
    for (text, caret, wanted) in
        [("[[Pro] x", 5, "[[Project notes]] x"), ("[[Pro x", 5, "[[Project notes]] x")]
    {
        let mut editor = typing(text, &[PROJECT]);
        editor.set_selection(Selection::caret(caret));
        let from = editor.completions().expect("a query").from;
        editor.complete(from, "Project notes", 0);
        assert_eq!(editor.text(), wanted);
    }
    // It is one undo step.
    let mut editor = typing("", &[PROJECT]);
    for c in "[[Pro".chars() {
        editor.apply(Action::Insert(c), 0);
    }
    assert_eq!(editor.text(), "[[Pro]]", "the brackets close themselves");
    let from = editor.completions().expect("a query").from;
    editor.complete(from, "Project notes", 0);
    assert_eq!(editor.text(), "[[Project notes]]");
    editor.apply(Action::Undo, 0);
    assert_eq!(editor.text(), "[[Pro]]");
}

#[test]
fn creation_is_offered_last_with_the_typed_name() {
    let found = typing("[[  New Project ", &[PROJECT]).completions().expect("a query").options;
    assert_eq!(found.len(), 1);
    assert_eq!(found[0].label, "create new note: New Project");
    assert_eq!(found[0].choice, Choice::Create("New Project".into()));
    let found = typing("[[", &[]).completions().expect("a query").options;
    assert_eq!(found.last().map(|option| &option.choice), Some(&Choice::Create(String::new())));
}
