//! The list page (v2 §1.2) and the page stack (§1): every key of the list in vim's normal mode,
//! counts, `/` (⌥Space opens nothing any more), the command row, `?`, the trash, the mouse, and the
//! back stack (list → editor → back, list → graph → q, list → graph → note → back → back).

use crossterm::event::{KeyCode, KeyEvent, KeyModifiers, MouseEventKind};
use raven_tui::screens::list::ListMode;
use raven_tui::screens::{COMMAND_ROW, GRAPH, LIST, NOTE};
use raven_tui::shell::{self, Page, Popup};
use raven_tui::{Command, Event};

use crate::support::Harness;

/// `note 01` … `note 30`, `note 30` the newest.
fn thirty() -> Harness {
    let titles: Vec<String> = (1..=30).map(|n| format!("note {n:02}")).collect();
    let notes: Vec<(&str, &str)> = titles.iter().map(|title| (title.as_str(), "")).collect();
    Harness::with_notes(80, 24, &notes)
}

fn shift(harness: &mut Harness, c: char) {
    harness.chord(KeyCode::Char(c), KeyModifiers::SHIFT);
}

fn keys(harness: &mut Harness, keys: &str) {
    for c in keys.chars() {
        if c.is_ascii_uppercase() {
            shift(harness, c);
        } else {
            harness.key(KeyCode::Char(c));
        }
    }
}

fn selected_title(harness: &Harness) -> Option<String> {
    harness.app.listed(harness.app.list.selected).map(|note| note.title.clone())
}

#[test]
fn the_list_is_the_first_page_with_its_header_and_two_rows() {
    let mut harness = Harness::with_notes(120, 40, &[("budget", "#money"), ("reading list", "")]);
    assert_eq!(harness.pages(), ["list"]);
    assert_eq!(harness.app.focus, LIST);
    let screen = harness.screen();
    let lines: Vec<&str> = screen.lines().collect();
    assert!(lines[0].starts_with(" raven   [notes]  hnotes"), "{screen}");
    assert!(lines[0].trim_end().ends_with("2 notes"), "{screen}");
    assert!(lines[1].chars().all(|c| c == '─'), "{screen}");
    // Under the desktop's date groups (owner 2026-11-16): both were written today.
    assert!(lines[2].starts_with(" \u{f0d7} today  2 notes"), "the group's header, open: {screen}");
    assert!(lines[3].starts_with("▌ reading list"), "the newest first, selected: {screen}");
    assert!(lines[4].starts_with("  budget") && lines[4].contains("#money"), "tags at 120 columns: {screen}");
    assert!(lines[38].starts_with(" NORMAL  1/2"), "{screen}");
    assert!(lines[38].contains("⏎ open") && lines[38].contains("? help"), "{screen}");
    // At 80 columns the tags give their room to the title.
    harness.resize(80, 24);
    assert!(!harness.screen().contains("#money"));
}

#[test]
fn vim_motions_walk_the_list_with_counts() {
    let mut harness = thirty();
    assert_eq!(selected_title(&harness).as_deref(), Some("note 30"));
    keys(&mut harness, "j");
    assert_eq!(selected_title(&harness).as_deref(), Some("note 29"));
    keys(&mut harness, "5j");
    assert_eq!(harness.app.list.selected, 6);
    keys(&mut harness, "2k");
    assert_eq!(harness.app.list.selected, 4);
    harness.key(KeyCode::Down);
    harness.key(KeyCode::Up);
    assert_eq!(harness.app.list.selected, 4);
    keys(&mut harness, "G");
    assert_eq!(selected_title(&harness).as_deref(), Some("note 01"));
    keys(&mut harness, "gg");
    assert_eq!(harness.app.list.selected, 0);
    keys(&mut harness, "12G");
    assert_eq!(harness.app.list.selected, 11, "{{n}}G is row n");
    keys(&mut harness, "3gg");
    assert_eq!(harness.app.list.selected, 2);
    keys(&mut harness, "99j");
    assert_eq!(harness.app.list.selected, 29, "a count stops at the end");
    // A count shows in the status row while it is typed, as vim's showcmd.
    keys(&mut harness, "4");
    assert!(harness.screen().contains("NORMAL  30/30  4"), "{}", harness.screen());
    harness.key(KeyCode::Esc);
    keys(&mut harness, "j");
    assert_eq!(harness.app.list.selected, 29, "Esc dropped the count");
    // `0` alone is no count.
    keys(&mut harness, "gg0j");
    assert_eq!(harness.app.list.selected, 1);
    // Half pages and pages: 19 rows are shown at 80×24.
    keys(&mut harness, "gg");
    harness.ctrl('d');
    assert_eq!(harness.app.list.selected, 9);
    harness.ctrl('u');
    assert_eq!(harness.app.list.selected, 0);
    harness.ctrl('f');
    assert_eq!(harness.app.list.selected, 19);
    harness.ctrl('b');
    assert_eq!(harness.app.list.selected, 0);
    harness.key(KeyCode::End);
    assert_eq!(harness.app.list.selected, 29);
    harness.key(KeyCode::Home);
    assert_eq!(harness.app.list.selected, 0);
    // zt / zz / zb move the view, not the selection (row 15 is on line 16, under "today").
    keys(&mut harness, "15G");
    harness.draw();
    keys(&mut harness, "zt");
    assert_eq!(harness.app.list.offset, 15);
    keys(&mut harness, "zz");
    assert_eq!(harness.app.list.offset, 6);
    keys(&mut harness, "zb");
    assert_eq!(harness.app.list.offset, 0);
    assert_eq!(harness.app.list.selected, 14);
    // A broken sequence does nothing.
    keys(&mut harness, "gx");
    assert_eq!(harness.app.list.selected, 14);
}

#[test]
fn enter_l_and_right_open_the_note_and_q_comes_back() {
    let mut harness = Harness::with_notes(120, 40, &[("c", "third"), ("b", "second"), ("a", "first")]);
    keys(&mut harness, "j");
    harness.key(KeyCode::Enter);
    assert_eq!(harness.pages(), ["list", "b"]);
    assert_eq!(harness.app.focus, NOTE);
    assert_eq!(harness.text(), "second");
    // The editor page: `‹ notes` and the title above the note, NORMAL in the status row (the
    // vim editor opens in Normal mode, v2 §1.2); Esc there never leaves the page, `Q` does.
    let screen = harness.screen();
    assert!(screen.lines().next().is_some_and(|line| line.starts_with(" ‹ notes  \u{f023} b")), "{screen}");
    assert!(screen.contains("NORMAL  ln 1, col 1"), "{screen}");
    harness.key(KeyCode::Esc);
    assert_eq!(harness.pages(), ["list", "b"]);
    harness.vim("Q");
    assert_eq!(harness.pages(), ["list"]);
    assert_eq!(harness.app.focus, LIST);
    assert!(harness.app.note.is_none(), "leaving the editor closes the note");
    assert_eq!(selected_title(&harness).as_deref(), Some("b"), "the row is kept");
    // The rows are a, b, c (newest first): `j` from b, then `l`.
    keys(&mut harness, "jl");
    assert_eq!(harness.text(), "third");
    harness.ex("q");
    keys(&mut harness, "gg");
    harness.key(KeyCode::Right);
    assert_eq!(harness.text(), "first");
    // A click on `‹ notes` goes back too.
    let (x, y) = harness.cell_of("‹ notes");
    harness.click(x + 1, y);
    assert_eq!(harness.pages(), ["list"]);
    // Esc on the list never quits.
    harness.key(KeyCode::Esc);
    assert!(!harness.quit);
}

#[test]
fn a_new_note_opens_in_the_editor_and_tops_the_list() {
    let mut harness = Harness::new(120, 40);
    assert!(harness.screen().contains(raven_tui::screens::list::EMPTY));
    shift(&mut harness, 'A');
    assert_eq!(harness.pages(), ["list", "new note (1)"]);
    assert_eq!(harness.app.focus, NOTE);
    harness.new_note();
    harness.new_note();
    assert_eq!(harness.titles(), ["new note (3)", "new note (2)", "new note (1)"]);
    harness.vim("<Esc>Q");
    assert_eq!(selected_title(&harness).as_deref(), Some("new note (3)"));
}

#[test]
fn tab_toggles_notes_and_hnotes_and_each_keeps_its_row() {
    let mut harness = Harness::with_notes(120, 40, &[("a", ""), ("b", ""), ("c", "")]);
    keys(&mut harness, "jj");
    harness.key(KeyCode::Tab);
    assert_eq!(harness.app.list.mode, ListMode::Hnotes);
    let screen = harness.screen();
    assert!(
        screen.lines().next().is_some_and(|line| line.starts_with(" raven   notes  [hnotes]")),
        "{screen}"
    );
    assert!(screen.contains("loading handwritten notes") || screen.contains("handwritten"), "{screen}");
    harness.key(KeyCode::Tab);
    assert_eq!(harness.app.list.mode, ListMode::Notes);
    assert_eq!(selected_title(&harness).as_deref(), Some("a"));
}

#[test]
fn slash_searches_the_notes_as_you_type_and_n_walks_the_hits() {
    let mut harness = Harness::with_notes(
        120,
        40,
        &[("groceries", "oat milk"), ("budget", "#money"), ("milk run", "#errand"), ("journal", "")],
    );
    keys(&mut harness, "/");
    assert_eq!(harness.app.focus, COMMAND_ROW);
    assert!(harness.screen().lines().nth(39).is_some_and(|line| line.starts_with(" /")));
    keys(&mut harness, "milk");
    assert_eq!(harness.titles(), ["milk run", "groceries"], "full text, newest first");
    assert!(harness.screen().contains("2 of 4 notes"));
    harness.key(KeyCode::Enter);
    assert_eq!(harness.app.focus, LIST);
    assert_eq!(harness.titles(), ["milk run", "groceries"], "Enter keeps the filter");
    assert!(harness.screen().contains("NORMAL  1/2  /milk"), "{}", harness.screen());
    keys(&mut harness, "n");
    assert_eq!(selected_title(&harness).as_deref(), Some("groceries"));
    keys(&mut harness, "n");
    assert_eq!(selected_title(&harness).as_deref(), Some("milk run"), "around the end");
    shift(&mut harness, 'N');
    assert_eq!(selected_title(&harness).as_deref(), Some("groceries"));
    harness.key(KeyCode::Esc);
    assert_eq!(harness.titles().len(), 4, "Esc clears the search");
    // The ported `searchNotes` filters: `tag:`.
    keys(&mut harness, "/tag:money");
    assert_eq!(harness.titles(), ["budget"]);
    // Esc on the row drops it; Backspace on an empty row closes it.
    harness.key(KeyCode::Esc);
    assert_eq!(harness.titles().len(), 4);
    keys(&mut harness, "/x");
    harness.key(KeyCode::Backspace);
    harness.key(KeyCode::Backspace);
    assert_eq!(harness.app.focus, LIST);
    // No match says so.
    keys(&mut harness, "/zzz");
    assert!(harness.screen().contains("no matches for “zzz”"));
}

#[test]
fn dd_trashes_u_restores_and_the_trash_is_a_command() {
    let mut harness = Harness::with_notes(120, 40, &[("keep", ""), ("bin me", ""), ("top", "")]);
    keys(&mut harness, "j");
    keys(&mut harness, "dd");
    assert_eq!(harness.titles(), ["top", "keep"]);
    assert_eq!(harness.row_flags("bin me"), Some((false, true)));
    assert!(harness.screen().contains("moved to trash · u to undo"));
    keys(&mut harness, "u");
    // Back from the trash it is the last modified.
    assert_eq!(harness.titles(), ["bin me", "top", "keep"]);
    assert_eq!(selected_title(&harness).as_deref(), Some("bin me"));
    // `:trash` lists it; Enter restores.
    keys(&mut harness, "dd");
    harness.ex("trash");
    assert_eq!(harness.app.list.mode, ListMode::Trash);
    assert!(harness.screen().lines().next().is_some_and(|line| line.contains("[trash]")));
    assert_eq!(harness.titles(), ["bin me"]);
    harness.key(KeyCode::Enter);
    assert!(harness.titles().is_empty());
    assert!(harness.screen().contains("nothing in trash."));
    // `dd` in the trash deletes forever after a y; anything else keeps it.
    keys(&mut harness, "q");
    assert_eq!(harness.app.list.mode, ListMode::Notes);
    assert!(!harness.quit, "q in the trash goes back to the notes");
    keys(&mut harness, "gg");
    keys(&mut harness, "dd");
    harness.ex("trash");
    keys(&mut harness, "dd");
    assert!(harness.screen().contains("delete “bin me” forever? y/n"), "{}", harness.screen());
    keys(&mut harness, "n");
    assert_eq!(harness.titles(), ["bin me"]);
    keys(&mut harness, "dd");
    keys(&mut harness, "y");
    assert!(harness.titles().is_empty());
    assert_eq!(harness.row_flags("bin me"), None, "gone from this device");
    harness.key(KeyCode::Esc);
    assert_eq!(harness.app.list.mode, ListMode::Trash, "Esc only clears a search");
    harness.ex("q");
    assert_eq!(harness.app.list.mode, ListMode::Notes);
}

#[test]
fn yy_copies_a_wiki_link_to_the_selected_note() {
    let mut harness = Harness::with_notes(120, 40, &[("budget", "")]);
    keys(&mut harness, "yy");
    assert_eq!(harness.copied, ["[[budget]]"]);
    assert!(harness.screen().contains("copied [[budget]]"));
}

#[test]
fn m_opens_the_graph_and_the_back_stack_unwinds() {
    let mut harness = Harness::with_notes(120, 40, &[("Hub", "[[Spoke]]"), ("Spoke", "[[Hub]]")]);
    shift(&mut harness, 'M');
    assert_eq!(harness.pages(), ["list", "graph"]);
    assert_eq!(harness.app.focus, GRAPH);
    keys(&mut harness, "q");
    assert_eq!(harness.pages(), ["list"]);
    // list → graph → note → back → back.
    shift(&mut harness, 'M');
    harness.key(KeyCode::Tab);
    harness.key(KeyCode::Enter);
    assert_eq!(harness.pages().len(), 3);
    assert_eq!(harness.pages()[..2], ["list", "graph"]);
    harness.vim("-");
    assert_eq!(harness.pages(), ["list", "graph"]);
    harness.key(KeyCode::Esc);
    harness.key(KeyCode::Esc);
    assert_eq!(harness.pages(), ["list"]);
}

#[test]
fn q_zz_and_colon_q_quit_from_the_list_and_go_back_elsewhere() {
    let mut harness = Harness::with_notes(120, 40, &[("a", "")]);
    keys(&mut harness, "q");
    assert!(harness.quit);
    let mut harness = Harness::with_notes(120, 40, &[("a", "")]);
    keys(&mut harness, "ZZ");
    assert!(harness.quit);
    let mut harness = Harness::with_notes(120, 40, &[("a", "")]);
    harness.key(KeyCode::Enter);
    harness.ex("q");
    assert_eq!(harness.pages(), ["list"], ":q in the editor goes back");
    assert!(!harness.quit);
    harness.ex("q");
    assert!(harness.quit);
    let mut harness = Harness::with_notes(120, 40, &[("a", "")]);
    shift(&mut harness, 'M');
    harness.ex("qa");
    assert!(harness.quit, ":qa quits from any page");
}

/// ⌥Space search went (owner 2026-11-16: "/ will suffice"): neither encoding opens anything
/// on any page, and in the editor's Insert mode U+00A0 is just typed.
#[test]
fn option_space_is_no_search_any_more() {
    let mut harness = Harness::with_notes(120, 40, &[("Alpha", "a"), ("Beta", "b")]);
    let meta = Event::Key(KeyEvent::new(KeyCode::Char(' '), KeyModifiers::ALT));
    let nbsp = Event::Key(KeyEvent::new(KeyCode::Char('\u{a0}'), KeyModifiers::NONE));
    for key in [meta.clone(), nbsp.clone()] {
        harness.event(key);
        assert!(harness.app.shell.popup.is_none());
        assert_eq!(harness.app.focus, LIST);
    }
    assert_eq!(harness.pages(), ["list"]);
    // `/` is the search: it filters the list as you type.
    keys(&mut harness, "/");
    harness.type_text("bet");
    harness.key(KeyCode::Enter);
    assert_eq!(harness.titles(), ["Beta"]);
    harness.key(KeyCode::Esc);
    // The editor: Normal mode ignores it, Insert mode types it.
    harness.open("Alpha");
    harness.event(meta);
    assert!(harness.app.shell.popup.is_none());
    assert_eq!(harness.pages(), ["list", "Alpha"]);
    harness.vim("A");
    harness.event(nbsp);
    assert_eq!(harness.text(), "a\u{a0}");
}

#[test]
fn question_mark_lists_the_keys_of_the_page_from_the_key_table() {
    let mut harness = Harness::with_notes(120, 40, &[("a", "")]);
    keys(&mut harness, "?");
    assert!(matches!(harness.app.shell.popup, Some(Popup::Help { .. })));
    let screen = harness.screen();
    assert!(screen.contains("keys · list") && screen.contains("gg") && screen.contains("ctrl-d"), "{screen}");
    // The whole list, read from the key table and the `:` commands.
    let lines: Vec<String> = raven_tui::shell::help::lines(LIST)
        .into_iter()
        .filter_map(|line| match line {
            raven_tui::shell::help::Line::Keys { keys, does } => Some(format!("{keys} {does}")),
            _ => None,
        })
        .collect();
    for row in ["dd ", "yy ", "zz ", "tab notes ↔ hnotes", ":trash ", ":settings ", "/ search this list"] {
        assert!(lines.iter().any(|line| line.contains(row)), "{row}: {lines:?}");
    }
    assert!(!lines.iter().any(|line| line.contains("alt-space")), "⌥Space search went: {lines:?}");
    // j / k scroll it.
    keys(&mut harness, "jjj");
    assert!(matches!(harness.app.shell.popup, Some(Popup::Help { scroll: 3, .. })));
    keys(&mut harness, "?");
    assert!(harness.app.shell.popup.is_none());
    // The graph lists its own.
    shift(&mut harness, 'M');
    keys(&mut harness, "?");
    assert!(harness.screen().contains("keys · graph"));
    harness.key(KeyCode::Esc);
    assert_eq!(harness.app.focus, GRAPH);
}

#[test]
fn the_command_row_runs_completes_remembers_and_says_what_it_does_not_know() {
    let mut harness = thirty();
    keys(&mut harness, ":");
    assert_eq!(harness.app.focus, COMMAND_ROW);
    keys(&mut harness, "sett");
    harness.key(KeyCode::Tab);
    assert!(harness.screen().contains(":settings"));
    harness.key(KeyCode::Enter);
    assert_eq!(harness.edits, 1, ":settings opens settings.toml in the editor");
    // An unknown command is said on the command row.
    harness.ex("frobnicate");
    assert!(harness.screen().contains("not a command: frobnicate"));
    // `:{n}` goes to row n; ↑ brings back the last line.
    harness.ex("7");
    assert_eq!(harness.app.list.selected, 6);
    keys(&mut harness, ":");
    harness.key(KeyCode::Up);
    assert!(harness.screen().contains(":7"));
    harness.key(KeyCode::Up);
    assert!(harness.screen().contains(":frobnicate"));
    harness.key(KeyCode::Up);
    assert!(harness.screen().contains(":settings"));
    harness.key(KeyCode::Esc);
    assert_eq!(harness.app.focus, LIST);
    // `:sync` with sync off sends nothing; `:settings check` says what is in use.
    let sent = harness.sync_sent.len();
    harness.ex("sync");
    assert_eq!(harness.sync_sent.len(), sent, "sync is off in this run");
    harness.ex("settings check");
    assert!(harness.flat().contains("settings.toml ok"), "{}", harness.flat());
    // A message goes with the next key.
    keys(&mut harness, "j");
    assert!(!harness.flat().contains("settings.toml ok"));
    // The editor's `:` is the vim engine's line, drawn on the same row.
    harness.key(KeyCode::Enter);
    keys(&mut harness, ":");
    assert_eq!(harness.mode(), "COMMAND");
    harness.type_text("set");
    assert!(harness.screen().lines().last().is_some_and(|line| line.starts_with(" :set")));
    harness.key(KeyCode::Esc);
    assert_eq!(harness.app.focus, NOTE);
    assert_eq!(harness.mode(), "NORMAL");
}

#[test]
fn the_mouse_selects_opens_toggles_and_scrolls() {
    let mut harness = thirty();
    let row = |harness: &mut Harness, title: &str| harness.cell_of(title);
    let (x, y) = row(&mut harness, "note 28");
    harness.click(x, y);
    assert_eq!(selected_title(&harness).as_deref(), Some("note 28"));
    assert_eq!(harness.pages(), ["list"], "a click selects");
    harness.advance(1000);
    harness.click(x, y);
    assert_eq!(harness.pages(), ["list", "note 28"], "a click on the selected row opens");
    harness.vim("Q");
    // A double click opens a row that was not selected.
    let (x, y) = row(&mut harness, "note 25");
    harness.click(x, y);
    harness.click(x, y);
    assert_eq!(harness.pages(), ["list", "note 25"]);
    harness.vim("Q");
    // The header's `hnotes` toggles, and `notes` back.
    let (x, y) = harness.cell_of("hnotes");
    harness.click(x + 1, y);
    assert_eq!(harness.app.list.mode, ListMode::Hnotes);
    let (x, y) = harness.cell_of("notes");
    harness.click(x + 1, y);
    assert_eq!(harness.app.list.mode, ListMode::Notes);
    // The wheel scrolls without moving the selection; a key brings it back into view.
    for _ in 0..3 {
        harness.mouse(MouseEventKind::ScrollDown, 10, 10);
    }
    assert_eq!(harness.app.list.offset, 9);
    keys(&mut harness, "j");
    harness.draw();
    assert!(harness.app.list.offset <= harness.app.list.line_of(harness.app.list.selected));
}

#[test]
fn quitting_saves_the_open_note_first() {
    let mut harness = Harness::with_notes(120, 40, &[("a", "")]);
    harness.key(KeyCode::Enter);
    harness.vim("iunsaved<Esc>");
    harness.ex("qa");
    assert!(harness.quit);
    assert_eq!(harness.stored("a").as_deref(), Some("unsaved"));
    let _ = (shell::top(&harness.app) == &Page::List, Command::Quit);
}

/// Share marks are the editor header's only (owner 2026-11-16: "dont show the icons on the list
/// of notes, it should only show in the note editor page"): every visible note row, selected or
/// not, scrolled or not, at both widths and with either icon set, starts with its title in
/// column 2 and carries no lock or globe.
fn assert_no_row_marked(harness: &mut Harness) {
    let screen = harness.screen();
    let marks = ['\u{f023}', '\u{f0ac}'];
    assert!(!screen.contains(marks), "no share mark on the list: {screen}");
    let mut rows = 0;
    for line in screen.lines().skip(2) {
        let chars: Vec<char> = line.chars().collect();
        // A note row is `▌ ` or two blanks, then the title (`row NN`).
        let text: String = chars.iter().skip(2).collect();
        if !text.starts_with("row ") {
            continue;
        }
        assert!(matches!(chars.first(), Some('▌' | ' ')) && chars.get(1) == Some(&' '), "{screen}");
        rows += 1;
    }
    assert!(rows >= 10, "only {rows} note rows on screen: {screen}");
}

/// The editor's header: `‹ notes  <mark> <title>`.
fn assert_header_marked(harness: &mut Harness, title: &str, mark: char) {
    harness.open(title);
    let header = harness.screen().lines().next().unwrap_or("").to_owned();
    assert!(header.contains(&format!("‹ notes  {mark} {title}")), "{header}");
    harness.vim("Q");
    assert_eq!(harness.pages(), ["list"]);
}

#[test]
fn share_marks_are_in_the_editor_header_and_never_on_list_rows() {
    let titles: Vec<String> = (1..=40).map(|n| format!("row {n:02}")).collect();
    let notes: Vec<(&str, &str)> = titles.iter().map(|title| (title.as_str(), "#tag text")).collect();
    let mut harness = Harness::with_notes(120, 40, &notes);
    // Every fifth note is public, the way the owner's data comes from the server.
    let public: Vec<String> = titles.iter().step_by(5).cloned().collect();
    for note in harness.store.list_notes().expect("the notes") {
        if public.contains(&note.title) {
            let write = raven_store::NoteWrite { is_public: Some(true), ..Default::default() };
            harness.store.update_note(&note.id, &write).expect("published");
        }
    }
    harness.reload();
    assert_no_row_marked(&mut harness);
    // Selected further down, scrolled by the wheel, to the end and back.
    keys(&mut harness, "7j");
    assert_no_row_marked(&mut harness);
    harness.mouse(MouseEventKind::ScrollDown, 10, 10);
    harness.mouse(MouseEventKind::ScrollDown, 10, 10);
    assert_no_row_marked(&mut harness);
    keys(&mut harness, "G");
    assert_no_row_marked(&mut harness);
    // In the editor: the lock on a private note, the globe on a public one; back on the list,
    // none again.
    assert_header_marked(&mut harness, "row 02", '\u{f023}');
    assert_header_marked(&mut harness, "row 06", '\u{f0ac}');
    assert_no_row_marked(&mut harness);
    // At 80 columns (no tags) too.
    harness.resize(80, 24);
    keys(&mut harness, "gg");
    assert_no_row_marked(&mut harness);
    // `icons = "ascii"`: ASCII marks in the header, still nothing on the rows.
    raven_core::icons::set(raven_core::icons::Set::Ascii);
    harness.resize(120, 40);
    assert_no_row_marked(&mut harness);
    assert_header_marked(&mut harness, "row 02", '-');
    assert_header_marked(&mut harness, "row 11", '@');
    raven_core::icons::set(raven_core::icons::Set::Nerd);
}

/// Option+Delete (Alt+Backspace) and Ctrl-W on the list's `/` row: the word before the cursor.
#[test]
fn option_delete_erases_a_word_on_the_search_row() {
    let mut harness = Harness::with_notes(100, 30, &[("garden plan", ""), ("garden notes", "")]);
    harness.key(KeyCode::Char('/'));
    for c in "garden plan".chars() {
        harness.key(KeyCode::Char(c));
    }
    assert_eq!(harness.app.list.filter, "garden plan");
    harness.chord(KeyCode::Backspace, KeyModifiers::ALT);
    assert_eq!(harness.app.list.filter, "garden ");
    harness.ctrl('w');
    assert_eq!(harness.app.list.filter, "");
}
