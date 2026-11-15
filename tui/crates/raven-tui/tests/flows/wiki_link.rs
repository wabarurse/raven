//! `desktop/e2e/wiki-link.spec.ts` (WAB-200, K1–K3): `[[wiki links]]` are saved as readable
//! text, are completed from a list of the notes that opens while typing, are followed with a
//! click, and "create new note" in the list makes the note and links to it.
//!
//! The spec's `back` button belongs to the workspace shell (P5); where the spec goes back, these
//! open the note again from the explorer.

use crossterm::event::{KeyCode, KeyModifiers};
use raven_tui::StoreRequest;

use crate::support::Harness;

fn popup(harness: &Harness) -> Vec<String> {
    let open = harness.app.note.as_ref().expect("a note is open");
    open.completion
        .as_ref()
        .map(|popup| popup.labels().into_iter().map(str::to_owned).collect())
        .unwrap_or_default()
}

fn open_title(harness: &Harness) -> String {
    harness.app.note.as_ref().expect("a note is open").title.clone()
}

/// Clicks the option of the open list whose label is `label`.
fn pick(harness: &mut Harness, label: &str) {
    assert!(
        popup(harness).iter().any(|option| option == label),
        "{label:?} is not offered: {:?}",
        popup(harness)
    );
    let screen = harness.screen();
    // The list is drawn under the caret, one option a row: the option is the last row that
    // has the label and nothing after it (the text typed so far may read the same).
    let (row, line) = screen
        .lines()
        .enumerate()
        .filter(|(_, line)| {
            line.trim_end().ends_with(label)
                && (label.starts_with("create") || !line.contains("create new note"))
        })
        .last()
        .unwrap_or_else(|| panic!("{label:?} is not on screen:\n{screen}"));
    let column = line[..line.rfind(label).expect("found above")].chars().count();
    harness.click(column as u16 + 1, row as u16);
}

fn rename(harness: &mut Harness, title: &str) {
    harness.alt('n');
    harness.type_text(title);
    harness.key(KeyCode::Enter);
}

#[test]
fn double_brackets_save_readable_local_references_and_navigate() {
    let token = "wiki-1763000000000";
    let mut harness = Harness::new(120, 40);
    harness.new_note();
    harness.type_text(token);
    rename(&mut harness, token);
    harness.new_note();
    rename(&mut harness, "Source note");

    harness.type_text("Source [[");
    assert!(!popup(&harness).is_empty(), "the list opens on `[[`");
    harness.type_text(token);
    assert_eq!(popup(&harness)[0], token);
    assert!(harness.screen().contains(token));
    pick(&mut harness, token);
    assert!(popup(&harness).is_empty(), "choosing closes the list");
    assert_eq!(harness.text(), format!("Source [[{token}]]"));
    harness.key(KeyCode::Enter);
    harness.type_text("next");

    // The link reads as the note's title once the caret has left its line …
    assert_eq!(harness.editor_rows(), [format!("Source {token}").as_str(), "next"]);
    // … and what is stored is the readable text, with nothing sent anywhere else.
    harness.advance(raven_tui::app::AUTOSAVE_MS);
    assert_eq!(harness.stored("Source note"), Some(format!("Source [[{token}]]\nnext")));

    // A click on the reference opens the note it names.
    let (x, y) = harness.cell_of(&format!("Source {token}"));
    harness.click(x + 9, y);
    assert_eq!(open_title(&harness), token);
    assert_eq!(harness.text(), token);

    // And a link back, chosen from the list by a prefix of its title.
    harness.chord(KeyCode::End, KeyModifiers::CONTROL);
    harness.key(KeyCode::Enter);
    harness.type_text("[[Source");
    assert_eq!(popup(&harness)[0], "Source note");
    pick(&mut harness, "Source note");
    harness.key(KeyCode::Enter);
    harness.type_text("return");
    assert_eq!(harness.text(), format!("{token}\n[[Source note]]\nreturn"));
    let (x, y) = harness.cell_of("Source note");
    harness.click(x + 2, y);
    assert_eq!(open_title(&harness), "Source note");
    assert_eq!(harness.text(), format!("Source [[{token}]]\nnext"));
    // The note left behind was saved on the way out.
    assert_eq!(harness.stored(token), Some(format!("{token}\n[[Source note]]\nreturn")));
}

#[test]
fn the_list_is_driven_from_the_keyboard_and_escape_closes_it() {
    let mut harness = Harness::with_notes(
        100,
        30,
        &[("Alpha", ""), ("Alpine", ""), ("Beta", "# Intro\n\ntext"), ("Source", "")],
    );
    harness.open("Source");
    harness.type_text("[[Al");
    // The notes come in the order the app lists them (newest first), "create" last.
    assert_eq!(popup(&harness), ["Alpine", "Alpha", "create new note: Al"]);
    // ↓ moves in the list, not in the text; Enter takes the option, it does not break the line.
    harness.key(KeyCode::Down);
    harness.key(KeyCode::Enter);
    assert_eq!(harness.text(), "[[Alpha]]");
    assert!(popup(&harness).is_empty());

    // Esc closes the list and leaves what was typed; the next Esc is the editor's again.
    harness.key(KeyCode::Enter);
    harness.type_text("[[Be");
    assert!(!popup(&harness).is_empty());
    harness.key(KeyCode::Esc);
    assert!(popup(&harness).is_empty());
    assert_eq!(harness.text(), "[[Alpha]]\n[[Be]]");
    assert_eq!(harness.app.focus, raven_tui::screens::NOTE);
    // Typing on opens it again; `#` offers the headings of the note named so far.
    harness.type_text("ta#");
    assert_eq!(popup(&harness), ["Beta#Intro"]);
    harness.key(KeyCode::Enter);
    assert_eq!(harness.text(), "[[Alpha]]\n[[Beta#Intro]]");

    // Moving the caret out of the link closes the list.
    harness.key(KeyCode::Enter);
    harness.type_text("[[");
    assert!(!popup(&harness).is_empty());
    harness.key(KeyCode::Up);
    harness.key(KeyCode::Up);
    assert!(!popup(&harness).is_empty(), "↑ went round the list");
    harness.key(KeyCode::Home);
    assert!(popup(&harness).is_empty());
}

#[test]
fn creates_a_local_note_from_the_list_and_inserts_a_navigable_link() {
    let title = "New project 1763000000000";
    let mut harness = Harness::new(120, 40);
    harness.new_note();
    harness.type_text("Source [[");
    // The note being written is a note like any other: the desktop lists it too.
    assert_eq!(popup(&harness), ["new note (1)", "create new note"]);
    assert!(harness.screen().contains("create new note"));
    harness.type_text(title);
    let option = format!("create new note: {title}");
    assert_eq!(popup(&harness), [option.as_str()]);
    pick(&mut harness, &option);

    // The note exists, empty, under the title typed …
    assert_eq!(harness.stored(title).as_deref(), Some(""));
    let created = harness.sent.iter().filter(|request| matches!(request, StoreRequest::CreateForLink { .. }));
    assert_eq!(created.count(), 1);
    // … and the link to it is in the text, the caret after it.
    assert_eq!(harness.text(), format!("Source [[{title}]]"));
    harness.key(KeyCode::Enter);
    harness.type_text("next");
    harness.advance(raven_tui::app::AUTOSAVE_MS);
    let body = format!("Source [[{title}]]\nnext");
    assert_eq!(harness.stored("new note (1)").as_deref(), Some(body.as_str()));

    // The link opens the new note: empty, with its title above.
    let (x, y) = harness.cell_of(&format!("Source {title}"));
    harness.click(x + 9, y);
    assert_eq!(open_title(&harness), title);
    assert_eq!(harness.text(), "");
    assert!(harness.screen().contains(title));
    harness.open("new note (1)");
    assert_eq!(harness.text(), body);
}

#[test]
fn a_note_created_from_the_list_is_not_linked_when_the_text_moved_on() {
    let mut harness = Harness::new(100, 30);
    harness.new_note();
    harness.type_text("see [[Plan");
    let before = harness.text();
    // The store answers late: by then more was typed.
    let commands = raven_tui::screens::complete::accept(&mut harness.app);
    harness.type_text("!");
    harness.run(commands);
    assert_eq!(harness.stored("Plan").as_deref(), Some(""), "the note was still made");
    assert_ne!(harness.text(), before);
    assert!(!harness.text().contains("[[Plan]]!"), "{}", harness.text());
    assert!(harness.text().contains("Plan!"), "what was typed stays as typed: {}", harness.text());
}
