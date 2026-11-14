//! Undo and redo in the note editor (E16), the way the owner uses them: Ctrl-Z / Ctrl-Y (Ctrl
//! stands for ⌘; Ctrl-Shift-Z only where the kitty keyboard protocol can send it, ⌘Z where the
//! terminal passes ⌘), across every kind of edit — typing, paste, formatting, list and checkbox
//! toggles, tables, refine — and kept per note: an autosave, a tab switched away from and back,
//! and the split pane all leave a note's history where it was.

use crossterm::event::{KeyCode, KeyModifiers};
use raven_store::Secret;
use raven_store::token::TokenStore as _;
use raven_testkit::FakeAnthropic;
use raven_tui::app::AUTOSAVE_MS;
use raven_tui::screens::strip;
use raven_tui::screens::title::TITLE;

use super::tables::{click_cell, focused};
use crate::support::Harness;

fn redo(harness: &mut Harness) {
    harness.ctrl('y');
}

#[test]
fn typing_survives_autosave_and_undo_redo_walk_it() {
    let mut harness = Harness::with_notes(120, 40, &[("Alpha", "hello")]);
    harness.open("Alpha");
    harness.key(KeyCode::End);
    harness.type_text(" world");
    harness.advance(AUTOSAVE_MS * 3);
    assert_eq!(harness.stored("Alpha").as_deref(), Some("hello world"), "autosaved");
    harness.ctrl('z');
    assert_eq!(harness.text(), "hello");
    // The undone text is saved too, and the save does not cost the redo.
    harness.advance(AUTOSAVE_MS * 3);
    assert_eq!(harness.stored("Alpha").as_deref(), Some("hello"));
    redo(&mut harness);
    assert_eq!(harness.text(), "hello world");
    harness.advance(AUTOSAVE_MS * 3);
    harness.ctrl('z');
    assert_eq!(harness.text(), "hello");
    // Ctrl-Shift-Z, as a kitty-protocol terminal sends it, redoes too.
    harness.chord(KeyCode::Char('Z'), KeyModifiers::CONTROL | KeyModifiers::SHIFT);
    assert_eq!(harness.text(), "hello world");
    // ⌘Z / ⌘⇧Z, where the terminal passes ⌘ (kitty protocol, Super): the same as Ctrl.
    harness.chord(KeyCode::Char('z'), KeyModifiers::SUPER);
    assert_eq!(harness.text(), "hello", "⌘Z undoes instead of typing a z");
    harness.chord(KeyCode::Char('Z'), KeyModifiers::SUPER | KeyModifiers::SHIFT);
    assert_eq!(harness.text(), "hello world");
}

#[test]
fn paste_formatting_and_list_toggles_are_one_step_each() {
    let mut harness = Harness::new(120, 40);
    harness.ctrl('n');
    harness.type_text("item");
    harness.advance(2000);
    // Bracketed paste.
    harness.paste(" pasted");
    assert_eq!(harness.text(), "item pasted");
    harness.ctrl('z');
    assert_eq!(harness.text(), "item");
    redo(&mut harness);
    assert_eq!(harness.text(), "item pasted");
    // A formatting command on a selection.
    harness.chord(KeyCode::Left, KeyModifiers::CONTROL | KeyModifiers::SHIFT);
    harness.ctrl('b');
    assert_eq!(harness.text(), "item **pasted**");
    harness.ctrl('z');
    assert_eq!(harness.text(), "item pasted");
    redo(&mut harness);
    assert_eq!(harness.text(), "item **pasted**");
    // The task checkbox (Mod-l), then ticking it with a click.
    harness.ctrl('l');
    assert_eq!(harness.text(), "- [ ] item **pasted**");
    let (x, y) = harness.cell_of("☐");
    harness.click(x, y);
    assert_eq!(harness.text(), "- [x] item **pasted**");
    harness.ctrl('z');
    assert_eq!(harness.text(), "- [ ] item **pasted**", "the click is undone first");
    harness.ctrl('z');
    assert_eq!(harness.text(), "item **pasted**");
    redo(&mut harness);
    redo(&mut harness);
    assert_eq!(harness.text(), "- [x] item **pasted**");
    // List nesting.
    harness.key(KeyCode::End);
    harness.key(KeyCode::Enter);
    harness.type_text("child");
    harness.advance(2000);
    harness.key(KeyCode::Tab);
    assert_eq!(harness.text(), "- [x] item **pasted**\n    - [ ] child");
    harness.ctrl('z');
    assert_eq!(harness.text(), "- [x] item **pasted**\n- [ ] child");
    redo(&mut harness);
    assert_eq!(harness.text(), "- [x] item **pasted**\n    - [ ] child");
}

#[test]
fn table_cell_edits_undo_from_inside_the_table() {
    let table = "| Name | Value |\n| --- | --- |\n| a | b |";
    let mut harness = Harness::with_notes(120, 40, &[("TZ Table", table)]);
    harness.open("TZ Table");
    click_cell(&mut harness, 1, 1);
    assert_eq!(focused(&mut harness), Some((1, 1)));
    harness.key(KeyCode::End);
    harness.type_text("c");
    assert_eq!(harness.text(), "| Name | Value |\n| --- | --- |\n| a | bc |");
    // Tab on the last cell adds a row: its own step.
    harness.key(KeyCode::Tab);
    assert_eq!(harness.text(), "| Name | Value |\n| --- | --- |\n| a | bc |\n|  |  |");
    harness.ctrl('z');
    assert_eq!(harness.text(), "| Name | Value |\n| --- | --- |\n| a | bc |");
    harness.ctrl('z');
    assert_eq!(harness.text(), table);
    redo(&mut harness);
    assert_eq!(harness.text(), "| Name | Value |\n| --- | --- |\n| a | bc |");
}

#[test]
fn a_tab_switched_away_from_and_back_keeps_its_undo() {
    let mut harness = Harness::with_notes(120, 40, &[("Alpha", "a"), ("Beta", "b")]);
    harness.open("Alpha");
    harness.chord(KeyCode::End, KeyModifiers::CONTROL);
    harness.type_text(" more");
    harness.advance(AUTOSAVE_MS * 3);
    harness.open("Beta");
    harness.chord(KeyCode::End, KeyModifiers::CONTROL);
    harness.type_text(" beta");
    harness.advance(AUTOSAVE_MS * 3);
    harness.open("Alpha");
    assert_eq!(harness.tabs(), ["Alpha", "Beta"]);
    assert_eq!(harness.text(), "a more");
    harness.ctrl('z');
    assert_eq!(harness.text(), "a", "Alpha's own history came back with its tab");
    redo(&mut harness);
    assert_eq!(harness.text(), "a more");
    // Beta's history is its own: one undo there takes back Beta's typing, not Alpha's.
    harness.open("Beta");
    harness.ctrl('z');
    assert_eq!(harness.text(), "b");
    harness.ctrl('z');
    assert_eq!(harness.text(), "b");
    // A closed tab's history goes with it.
    harness.ctrl('w');
    assert!(!harness.app.shell.histories.contains_key(&id_of(&harness, "Beta")));
}

#[test]
fn the_split_pane_keeps_each_notes_history() {
    let mut harness = Harness::with_notes(140, 40, &[("Alpha", "a"), ("Beta", "b")]);
    harness.open("Alpha");
    harness.open("Beta");
    harness.chord(KeyCode::End, KeyModifiers::CONTROL);
    harness.type_text("2");
    harness.alt('m');
    harness.choose("split right");
    assert_eq!(harness.split_note().as_deref(), Some("Alpha"));
    // The keyboard to the split pane (Alpha), type, and back: each pane undoes its own note.
    harness.key(KeyCode::F(6));
    assert!(harness.app.shell.in_split);
    harness.chord(KeyCode::End, KeyModifiers::CONTROL);
    harness.type_text("1");
    assert_eq!(harness.text(), "a1");
    let main = harness.app.layout().other.expect("the main pane is the other one now");
    harness.click(main.x + 10, main.y + 5);
    assert!(!harness.app.shell.in_split);
    assert_eq!(harness.text(), "b2");
    harness.ctrl('z');
    assert_eq!(harness.text(), "b");
    harness.key(KeyCode::F(6));
    assert!(harness.app.shell.in_split);
    harness.ctrl('z');
    assert_eq!(harness.text(), "a");
}

#[test]
fn the_title_field_has_its_own_undo() {
    let mut harness = Harness::with_notes(120, 40, &[("Alpha", "body")]);
    harness.open("Alpha");
    harness.alt('n');
    assert_eq!(harness.app.focus, TITLE);
    harness.key(KeyCode::End);
    harness.type_text(" one");
    harness.key(KeyCode::Backspace);
    let draft = |harness: &Harness| harness.app.title.draft.as_ref().expect("editing").text.clone();
    assert_eq!(draft(&harness), "Alpha on");
    harness.ctrl('z');
    assert_eq!(draft(&harness), "Alpha one");
    harness.ctrl('z');
    assert_eq!(draft(&harness), "Alpha");
    redo(&mut harness);
    assert_eq!(draft(&harness), "Alpha one");
    harness.key(KeyCode::Enter);
    assert_eq!(harness.app.note.as_ref().expect("open").title, "Alpha one");
    assert_eq!(harness.text(), "body", "the text's history is untouched");
}

#[test]
fn a_refine_is_one_undoable_edit() {
    let anthropic = FakeAnthropic::start();
    anthropic.reply("## Market\n\n- Apples.");
    let mut harness = Harness::with_notes(120, 40, &[("Saturday", "went to the market and bought apples")]);
    harness.refine_key_store().save(&Secret::new("sk-ant-scripted")).expect("the key is stored");
    harness.connect_refine(Some(&anthropic), None);
    harness.open("Saturday");
    harness.alt('r');
    harness.refine_until("the refine to land", |harness| {
        let open = harness.app.note.as_ref().expect("open");
        strip::bar(&harness.app, open).is_some_and(|bar| bar.text.starts_with(strip::REFINED))
    });
    let refined = harness.text();
    assert_ne!(refined, "went to the market and bought apples");
    harness.advance(AUTOSAVE_MS * 3);
    harness.ctrl('z');
    assert_eq!(harness.text(), "went to the market and bought apples");
    redo(&mut harness);
    assert_eq!(harness.text(), refined);
}

fn id_of(harness: &Harness, title: &str) -> String {
    harness.app.notes.iter().find(|note| note.title == title).expect("listed").id.clone()
}
