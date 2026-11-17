//! The inline title (E13) and what a rename does to the links (K4): the steps of
//! `desktop/e2e/wiki-link.spec.ts` that fill the title field, and the rename cases of
//! `shared/notesEngine/src/knowledge.test.ts` seen from the app — the title is edited in the
//! row above the text, leaving the field renames, and every note that linked to the old title
//! is rewritten by the store in the same write.

use crossterm::event::KeyCode;
use raven_tui::StoreRequest;
use raven_tui::screens::title::TITLE;

use crate::support::Harness;

fn renames(harness: &Harness) -> Vec<(&str, &str)> {
    harness
        .sent
        .iter()
        .filter_map(|request| match request {
            StoreRequest::Rename { id, title } => Some((id.as_str(), title.as_str())),
            _ => None,
        })
        .collect()
}

fn sorted_titles(harness: &Harness) -> Vec<String> {
    let mut titles = harness.titles();
    titles.sort();
    titles
}

#[test]
fn the_title_is_edited_above_the_text_and_enter_renames_the_note() {
    let mut harness = Harness::new(100, 30);
    harness.new_note();
    harness.type_text("body");
    // `:rename` alone selects the whole title: typing replaces it.
    harness.ex("rename");
    assert_eq!(harness.app.focus, TITLE);
    harness.type_text("Source note");
    assert!(harness.screen().contains("Source note"));
    assert!(renames(&harness).is_empty(), "nothing is renamed while the field has the focus");
    harness.key(KeyCode::Enter);
    assert_eq!(harness.titles(), ["Source note"]);
    assert_eq!(harness.stored("Source note").as_deref(), Some("body"), "the text was saved first");
    // Enter went back to the text, in Normal mode.
    assert_eq!(harness.mode(), "NORMAL");
    harness.vim("A!<Esc>");
    assert_eq!(harness.text(), "body!");
    // Leaving the field without a change renames nothing.
    harness.ex("rename");
    harness.key(KeyCode::Enter);
    assert_eq!(renames(&harness).len(), 1);
}

#[test]
fn rename_and_a_click_reach_the_title_and_escape_keeps_the_old_one() {
    let mut harness = Harness::with_notes(100, 30, &[("Alpha", "one\ntwo")]);
    harness.open("Alpha");
    // `k` on the first line is vim's (it beeps); the title is `:rename` or a click.
    harness.vim("jkk");
    assert_ne!(harness.app.focus, TITLE);
    harness.ex("rename");
    assert_eq!(harness.app.focus, TITLE);
    harness.type_text("Beta");
    harness.key(KeyCode::Esc);
    assert_eq!(harness.titles(), ["Alpha"]);
    assert!(renames(&harness).is_empty());

    // A click puts the caret under the pointer; the text typed goes in there.
    let (x, y) = harness.cell_in_note("Alpha");
    harness.click(x + 2, y);
    assert_eq!(harness.app.focus, TITLE);
    harness.type_text("-");
    harness.key(KeyCode::Home);
    harness.key(KeyCode::Delete);
    harness.key(KeyCode::End);
    harness.key(KeyCode::Backspace);
    harness.type_text("A");
    // ↓ leaves the field as Enter does.
    harness.key(KeyCode::Down);
    assert_eq!(harness.titles(), ["l-phA"]);
}

#[test]
fn a_click_into_the_text_or_another_note_renames_as_blur_does() {
    let mut harness = Harness::with_notes(100, 30, &[("Alpha", "one"), ("Other", "two")]);
    harness.open("Alpha");
    harness.ex("rename");
    harness.type_text("First");
    let (x, y) = harness.cell_of("one");
    harness.click(x, y);
    assert_eq!(sorted_titles(&harness), ["First", "Other"]);

    // Opening another note while the field has the focus renames the note that was open.
    harness.ex("rename");
    harness.type_text("Second");
    harness.open("Other");
    assert_eq!(sorted_titles(&harness), ["Other", "Second"]);
    assert_eq!(harness.app.note.as_ref().expect("open").title, "Other");
}

#[test]
fn an_empty_title_gets_the_next_default_one() {
    let mut harness = Harness::with_notes(100, 30, &[("Alpha", "one")]);
    harness.open("Alpha");
    harness.ex("rename");
    harness.key(KeyCode::Backspace);
    assert!(harness.screen().contains("note title"), "the field shows the desktop's placeholder");
    harness.key(KeyCode::Enter);
    assert_eq!(harness.titles(), ["new note (1)"]);
}

#[test]
fn a_rename_rewrites_the_links_to_the_note_and_nothing_else() {
    let linker = "see [[Plan]] and [[plan|the plan]] and [[Plan#Goals]] and ![[Plan]]\n\
                  not [[Planning]] nor [[Plan B]] nor `[[Plan]]`";
    let mut harness = Harness::with_notes(
        110,
        30,
        &[
            ("Plan", "# Goals\n\nself [[Plan#Goals]] and [[#Goals]]"),
            ("Linker", linker),
            ("Planning", "[[Plan B]]"),
            ("Plan B", "nothing"),
        ],
    );
    harness.open("Plan");
    // Text typed just before the rename is saved first and its link is rewritten too.
    harness.append();
    harness.type_text(" [[Plan]]");
    harness.ex("rename");
    harness.type_text("Roadmap");
    harness.key(KeyCode::Enter);

    assert_eq!(sorted_titles(&harness), ["Linker", "Plan B", "Planning", "Roadmap"]);
    assert_eq!(
        harness.stored("Linker").as_deref(),
        Some(
            "see [[Roadmap]] and [[Roadmap|the plan]] and [[Roadmap#Goals]] and ![[Roadmap]]\n\
             not [[Planning]] nor [[Plan B]] nor `[[Plan]]`"
        )
    );
    assert_eq!(
        harness.stored("Roadmap").as_deref(),
        Some("# Goals\n\nself [[Roadmap#Goals]] and [[#Goals]] [[Roadmap]]")
    );
    assert_eq!(harness.stored("Planning").as_deref(), Some("[[Plan B]]"));
    assert_eq!(harness.stored("Plan B").as_deref(), Some("nothing"));
    // The open note shows its new title and its rewritten text; the caret can keep typing.
    assert_eq!(harness.app.note.as_ref().expect("open").title, "Roadmap");
    assert_eq!(harness.text(), "# Goals\n\nself [[Roadmap#Goals]] and [[#Goals]] [[Roadmap]]");
    // One rename request; the other notes were written by the store, not by the app.
    assert_eq!(renames(&harness).len(), 1);
}
