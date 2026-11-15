//! Undo and redo on the vim editor page (v2 §1.3, phase V5; E16 before it): vim's grouping —
//! one normal command, one insert session, one `.`, one macro run, one paste, one refine, one
//! `:s` is one step — with `u` / Ctrl-R, Ctrl-Z / Ctrl-Y as aliases, and Ctrl-Shift-Z (⌘Z / ⌘⇧Z
//! where the terminal passes ⌘) with the kitty keyboard protocol. A note's history survives
//! leaving it and coming back (the 2026-11-14 regression, #128), a relaunch (the undo file in
//! `~/.raven/undo/`) and a sync pull, which is a step of its own.

use crossterm::event::{KeyCode, KeyModifiers};
use raven_testkit::FakeOpenAi;
use raven_tui::app::AUTOSAVE_MS;
use raven_tui::screens::strip;
use raven_tui::screens::title::TITLE;

use crate::support::Harness;

fn vim(harness: &mut Harness, keys: &str) {
    harness.vim(keys);
}

#[test]
fn typing_survives_autosave_and_undo_redo_walk_it() {
    let mut harness = Harness::with_notes(120, 40, &[("Alpha", "hello")]);
    harness.open("Alpha");
    vim(&mut harness, "A world<Esc>");
    harness.advance(AUTOSAVE_MS * 3);
    assert_eq!(harness.stored("Alpha").as_deref(), Some("hello world"), "autosaved");
    vim(&mut harness, "u");
    assert_eq!(harness.text(), "hello");
    // The undone text is saved too, and the save does not cost the redo.
    harness.advance(AUTOSAVE_MS * 3);
    assert_eq!(harness.stored("Alpha").as_deref(), Some("hello"));
    vim(&mut harness, "<C-r>");
    assert_eq!(harness.text(), "hello world");
    harness.advance(AUTOSAVE_MS * 3);
    // Ctrl-Z is an undo in Normal mode too (desktop habit; it never suspends).
    harness.ctrl('z');
    assert_eq!(harness.text(), "hello");
    // Ctrl-Shift-Z, as a kitty-protocol terminal sends it, redoes.
    harness.chord(KeyCode::Char('Z'), KeyModifiers::CONTROL | KeyModifiers::SHIFT);
    assert_eq!(harness.text(), "hello world");
    // ⌘Z / ⌘⇧Z, where the terminal passes ⌘ (kitty protocol, Super): the same as Ctrl.
    harness.chord(KeyCode::Char('z'), KeyModifiers::SUPER);
    assert_eq!(harness.text(), "hello", "⌘Z undoes instead of typing a z");
    harness.chord(KeyCode::Char('Z'), KeyModifiers::SUPER | KeyModifiers::SHIFT);
    assert_eq!(harness.text(), "hello world");
    // Past either end: a message, nothing changes.
    vim(&mut harness, "uuu");
    assert_eq!(harness.text(), "hello");
    assert!(harness.flat().contains("Already at oldest change"), "{}", harness.flat());
}

#[test]
fn vim_commands_insert_sessions_dot_and_macros_are_one_step_each() {
    let mut harness = Harness::with_notes(120, 40, &[("Lines", "one\ntwo\nthree")]);
    harness.open("Lines");
    // An insert session, however long, with a line break and a Backspace in it.
    vim(&mut harness, "Afoo<CR>bar<BS>z<Esc>");
    assert_eq!(harness.text(), "onefoo\nbaz\ntwo\nthree");
    vim(&mut harness, "u");
    assert_eq!(harness.text(), "one\ntwo\nthree");
    vim(&mut harness, "<C-r>");
    assert_eq!(harness.text(), "onefoo\nbaz\ntwo\nthree");
    vim(&mut harness, "u");
    // `dd`, `p`, `.`: three steps.
    vim(&mut harness, "ggddp.");
    assert_eq!(harness.text(), "two\none\none\nthree");
    vim(&mut harness, "u");
    assert_eq!(harness.text(), "two\none\nthree");
    vim(&mut harness, "u");
    assert_eq!(harness.text(), "two\nthree");
    vim(&mut harness, "u");
    assert_eq!(harness.text(), "one\ntwo\nthree");
    // `.` repeats an insert typed through the editor core.
    vim(&mut harness, "A!<Esc>j.");
    assert_eq!(harness.text(), "one!\ntwo!\nthree");
    vim(&mut harness, "u");
    assert_eq!(harness.text(), "one!\ntwo\nthree");
    vim(&mut harness, "u");
    // A macro run is one step; `@@` another.
    vim(&mut harness, "ggqaA;<Esc>jq@a@@");
    assert_eq!(harness.text(), "one;\ntwo;\nthree;");
    vim(&mut harness, "u");
    assert_eq!(harness.text(), "one;\ntwo;\nthree");
    vim(&mut harness, "u");
    assert_eq!(harness.text(), "one;\ntwo\nthree");
    // `:s` over every line is one step.
    vim(&mut harness, ":%s/o/0/g<CR>");
    assert_eq!(harness.text(), "0ne;\ntw0\nthree");
    vim(&mut harness, "u");
    assert_eq!(harness.text(), "one;\ntwo\nthree");
}

#[test]
fn ctrl_z_and_ctrl_y_in_insert_mode_take_back_and_restore_the_run_so_far() {
    let mut harness = Harness::with_notes(120, 40, &[("Alpha", "a")]);
    harness.open("Alpha");
    vim(&mut harness, "A bc");
    harness.ctrl('z');
    assert_eq!(harness.text(), "a");
    assert_eq!(harness.mode(), "INSERT", "insert mode stays");
    harness.ctrl('y');
    assert_eq!(harness.text(), "a bc");
    // Apple Terminal sends Ctrl-Shift-Z as Ctrl-Z: an undo; the kitty chord is a redo.
    harness.ctrl('z');
    harness.chord(KeyCode::Char('Z'), KeyModifiers::CONTROL | KeyModifiers::SHIFT);
    assert_eq!(harness.text(), "a bc");
    vim(&mut harness, "d<Esc>u");
    assert_eq!(harness.text(), "a bc", "what was typed after the redo is its own step");
}

#[test]
fn paste_formatting_and_list_toggles_are_one_step_each() {
    let mut harness = Harness::new(120, 40);
    harness.new_note();
    harness.type_text("item");
    vim(&mut harness, "<Esc>");
    // A bracketed paste in Normal mode goes after the cursor: its own step.
    harness.paste(" pasted");
    assert_eq!(harness.text(), "item pasted");
    vim(&mut harness, "u");
    assert_eq!(harness.text(), "item");
    vim(&mut harness, "<C-r>");
    assert_eq!(harness.text(), "item pasted");
    // A formatting chord on a Visual selection.
    vim(&mut harness, "$viw");
    harness.ctrl('b');
    assert_eq!(harness.text(), "item **pasted**");
    assert_eq!(harness.mode(), "NORMAL");
    vim(&mut harness, "u");
    assert_eq!(harness.text(), "item pasted");
    vim(&mut harness, "<C-r>");
    assert_eq!(harness.text(), "item **pasted**");
    // The task box (Mod-l, the engine's Ctrl-L), then ticking it with a click.
    harness.ctrl('l');
    assert_eq!(harness.text(), "- [ ] item **pasted**");
    let (x, y) = harness.cell_of("☐");
    harness.click(x, y);
    assert_eq!(harness.text(), "- [x] item **pasted**");
    vim(&mut harness, "u");
    assert_eq!(harness.text(), "- [ ] item **pasted**", "the click is undone first");
    vim(&mut harness, "u");
    assert_eq!(harness.text(), "item **pasted**");
    vim(&mut harness, "<C-r><C-r>");
    assert_eq!(harness.text(), "- [x] item **pasted**");
    // An insert session that continues the list and nests the new item: one step.
    vim(&mut harness, "A<CR>child<Tab><Esc>");
    assert_eq!(harness.text(), "- [x] item **pasted**\n    - [ ] child");
    vim(&mut harness, "u");
    assert_eq!(harness.text(), "- [x] item **pasted**");
    // A chord inside an insert session joins it.
    vim(&mut harness, "o<C-b>bold<Esc>");
    assert!(harness.text().ends_with("**bold**"), "{:?}", harness.text());
    vim(&mut harness, "u");
    assert_eq!(harness.text(), "- [x] item **pasted**");
}

#[test]
fn a_table_edit_and_its_alignment_are_one_step() {
    let table = "| Name | Value |\n| --- | --- |\n| a | b |";
    let mut harness = Harness::with_notes(120, 40, &[("TZ Table", table)]);
    harness.open("TZ Table");
    vim(&mut harness, "G$hic<Esc>");
    let aligned = "| Name | Value |\n| ---- | ----- |\n| a    | bc    |";
    assert_eq!(harness.text(), aligned, "the table is aligned when insert mode ends");
    vim(&mut harness, "u");
    assert_eq!(harness.text(), table);
    vim(&mut harness, "<C-r>");
    assert_eq!(harness.text(), aligned);
}

#[test]
fn a_note_left_and_opened_again_keeps_its_undo() {
    let mut harness = Harness::with_notes(120, 40, &[("Alpha", "a"), ("Beta", "b")]);
    harness.open("Alpha");
    vim(&mut harness, "A more<Esc>");
    harness.advance(AUTOSAVE_MS * 3);
    harness.open("Beta");
    vim(&mut harness, "A beta<Esc>");
    harness.advance(AUTOSAVE_MS * 3);
    harness.open("Alpha");
    assert_eq!(harness.pages(), ["list", "Alpha"]);
    assert_eq!(harness.text(), "a more");
    vim(&mut harness, "u");
    assert_eq!(harness.text(), "a", "Alpha's own history came back with its note");
    vim(&mut harness, "<C-r>");
    assert_eq!(harness.text(), "a more");
    // Beta's history is its own: one undo there takes back Beta's typing, not Alpha's.
    harness.open("Beta");
    vim(&mut harness, "u");
    assert_eq!(harness.text(), "b");
    vim(&mut harness, "u");
    assert_eq!(harness.text(), "b");
    // `:q` back to the list: Beta's history waits for it.
    harness.ex("q");
    assert_eq!(harness.pages(), ["list"]);
    assert!(harness.app.shell.histories.contains_key(&id_of(&harness, "Beta")));
    harness.open("Beta");
    vim(&mut harness, "<C-r>");
    assert_eq!(harness.text(), "b beta", "redo too survives the round trip");
}

#[test]
fn undo_survives_a_relaunch_through_the_undo_file() {
    let mut harness = Harness::with_notes(120, 40, &[("Alpha", "a")]);
    harness.open("Alpha");
    vim(&mut harness, "A one<Esc>");
    vim(&mut harness, "A two<Esc>");
    harness.advance(AUTOSAVE_MS * 3);
    let id = id_of(&harness, "Alpha");
    let file = harness.data_path().join("undo").join(&id);
    assert!(file.exists(), "the undo file is written with autosave");
    #[cfg(unix)]
    assert_eq!(raven_store::fsx::mode(&file), Some(0o600));
    harness.ex("q");
    let mut harness = harness.relaunch();
    harness.open("Alpha");
    assert_eq!(harness.text(), "a one two");
    vim(&mut harness, "u");
    assert_eq!(harness.text(), "a one", "the last change before the quit is undone");
    vim(&mut harness, "u");
    assert_eq!(harness.text(), "a");
    vim(&mut harness, "<C-r><C-r>");
    assert_eq!(harness.text(), "a one two");
    harness.advance(AUTOSAVE_MS * 3);
    harness.ex("q");

    // A file written for other text (the note changed elsewhere since) is not used.
    let mut harness = harness.relaunch();
    harness.store.update_note(&id, &raven_store::NoteWrite::content("changed elsewhere")).expect("written");
    harness.reload();
    harness.open("Alpha");
    vim(&mut harness, "u");
    assert_eq!(harness.text(), "changed elsewhere");

    // Deleted forever, the note takes its undo file with it.
    harness.ex("q");
    assert!(file.exists());
    harness.run(vec![raven_tui::Command::Store(raven_tui::StoreRequest::DeleteForever { id })]);
    assert!(!file.exists(), "the undo file goes with the note");
}

#[test]
fn a_pull_that_changes_an_open_clean_note_is_one_step() {
    let mut harness = Harness::with_notes(120, 40, &[("Alpha", "first line\nsecond line")]);
    harness.open("Alpha");
    vim(&mut harness, "j");
    let id = id_of(&harness, "Alpha");
    // Another device's text arrives (a pull writes the store, then the list is read again).
    let pulled = "first line\nsecond line\nfrom the phone";
    harness.store.update_note(&id, &raven_store::NoteWrite::content(pulled)).expect("written");
    harness.reload();
    assert_eq!(harness.text(), pulled);
    assert_eq!(harness.cursor_line(), 1, "the cursor keeps its line");
    vim(&mut harness, "u");
    assert_eq!(harness.text(), "first line\nsecond line", "u takes the pull back");
    harness.advance(AUTOSAVE_MS * 3);
    assert_eq!(harness.stored("Alpha").as_deref(), Some("first line\nsecond line"), "and that is saved");
}

#[test]
fn the_title_field_has_its_own_undo() {
    let mut harness = Harness::with_notes(120, 40, &[("Alpha", "body")]);
    harness.open("Alpha");
    harness.ex("rename");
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
    harness.ctrl('y');
    assert_eq!(draft(&harness), "Alpha one");
    harness.key(KeyCode::Enter);
    assert_eq!(harness.app.note.as_ref().expect("open").title, "Alpha one");
    assert_eq!(harness.text(), "body", "the text's history is untouched");
    assert_eq!(harness.mode(), "NORMAL");
}

#[test]
fn a_refine_is_one_undoable_edit() {
    let openai = FakeOpenAi::start();
    openai.reply("## Market\n\n- Apples.");
    let mut harness = Harness::with_notes(120, 40, &[("Saturday", "went to the market and bought apples")]);
    harness.set_openai_key("sk-proj-scripted");
    harness.connect_refine(Some(&openai), None);
    harness.open("Saturday");
    vim(&mut harness, "R");
    harness.refine_until("the refine to land", |harness| {
        let open = harness.app.note.as_ref().expect("open");
        strip::bar(&harness.app, open).is_some_and(|bar| bar.text.starts_with(strip::REFINED))
    });
    let refined = harness.text();
    assert_ne!(refined, "went to the market and bought apples");
    harness.advance(AUTOSAVE_MS * 3);
    vim(&mut harness, "u");
    assert_eq!(harness.text(), "went to the market and bought apples", "u is the refine's revert");
    vim(&mut harness, "<C-r>");
    assert_eq!(harness.text(), refined);
}

#[test]
fn q_bang_and_zq_go_back_undoing_this_visit() {
    let mut harness = Harness::with_notes(120, 40, &[("Alpha", "a")]);
    harness.open("Alpha");
    vim(&mut harness, "A b<Esc>");
    harness.ex("q!");
    assert_eq!(harness.pages(), ["list"]);
    assert_eq!(harness.stored("Alpha").as_deref(), Some("a"), "one step: no question");
    harness.open("Alpha");
    vim(&mut harness, "A c<Esc>A d<Esc>ZQ");
    assert!(harness.flat().contains("undo 2 changes and go back? y/n"), "{}", harness.flat());
    vim(&mut harness, "n");
    assert_eq!(harness.text(), "a c d", "anything but y keeps the note as it is");
    vim(&mut harness, "ZQy");
    assert_eq!(harness.pages(), ["list"]);
    assert_eq!(harness.stored("Alpha").as_deref(), Some("a"));
    // ZZ goes back keeping what was typed.
    harness.open("Alpha");
    vim(&mut harness, "A e<Esc>ZZ");
    assert_eq!(harness.pages(), ["list"]);
    assert_eq!(harness.stored("Alpha").as_deref(), Some("a e"));
}

fn id_of(harness: &Harness, title: &str) -> String {
    harness.app.notes.iter().find(|note| note.title == title).expect("listed").id.clone()
}
