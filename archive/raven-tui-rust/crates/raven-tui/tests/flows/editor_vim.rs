//! The editor page's vim layer (v2 §1.3, phase V5) beyond undo, tables and live preview: the
//! modes in the status row, the raven commands on Shift+key (`R` refine is in `note_refine`,
//! `K` peek, `Q` back), links and the jump list across notes (`gd`, `gr`, `gx`, `Ctrl-O`,
//! `Ctrl-I`, `Ctrl-^`), the `:` commands the page runs (`:e`, `:set nu`, `:w`, `:suspend`),
//! Tab on the `:` line, registers in Insert mode, and the legacy-terminal fallbacks.

use crossterm::event::{KeyCode, KeyModifiers};
use raven_tui::shell::Popup;

use crate::support::Harness;

fn notes() -> Harness {
    Harness::with_notes(
        120,
        40,
        &[
            ("Plan", "plan line one\nplan line two"),
            ("Hub", "see [[Plan]] and https://example.com/x\nsecond"),
            ("Other", "links to [[Hub]] too"),
        ],
    )
}

fn title(harness: &Harness) -> String {
    harness.app.note.as_ref().expect("a note is open").title.clone()
}

#[test]
fn the_status_row_names_the_mode() {
    let mut harness = notes();
    harness.open("Hub");
    let status = |harness: &mut Harness| {
        let screen = harness.screen();
        screen.lines().nth(38).unwrap_or_default().to_owned()
    };
    assert!(status(&mut harness).starts_with(" NORMAL  ln 1, col 1"), "{}", status(&mut harness));
    for (keys, mode) in [
        ("i", "INSERT"),
        ("<Esc>v", "VISUAL"),
        ("<Esc>V", "V-LINE"),
        ("<Esc><C-v>", "V-BLOCK"),
        ("<Esc>gR", "REPLACE"),
        ("<Esc>:", "COMMAND"),
        ("<Esc>/", "SEARCH"),
    ] {
        harness.vim(keys);
        assert!(status(&mut harness).starts_with(&format!(" {mode}")), "{keys}: {}", status(&mut harness));
    }
    harness.vim("<Esc>");
    // A command being typed shows on the right of the mode (vim's 'showcmd'), and recording.
    harness.vim("2d");
    assert!(status(&mut harness).contains("2d"), "{}", status(&mut harness));
    harness.vim("<Esc>qa");
    assert!(status(&mut harness).contains("recording @a"), "{}", status(&mut harness));
    harness.vim("q");
}

#[test]
fn shift_k_peeks_at_the_linked_note_and_q_and_minus_go_back() {
    let mut harness = notes();
    harness.open("Hub");
    harness.vim("fP");
    harness.vim("K");
    assert!(matches!(&harness.app.shell.popup, Some(Popup::Peek { title, .. }) if title == "Plan"));
    let screen = harness.screen();
    assert!(screen.contains("plan line one") && screen.contains("PEEK"), "{screen}");
    harness.key(KeyCode::Esc);
    assert!(harness.app.shell.popup.is_none());
    assert_eq!(title(&harness), "Hub", "a peek opens nothing");
    // `K` where there is no link says so.
    harness.vim("j0K");
    assert!(harness.flat().contains("no link under the cursor"));
    // `Q` back to the list; `-` too.
    harness.vim("Q");
    assert_eq!(harness.pages(), ["list"]);
    harness.open("Hub");
    harness.vim("-");
    assert_eq!(harness.pages(), ["list"]);
}

#[test]
fn links_are_followed_and_ctrl_o_ctrl_i_and_ctrl_caret_walk_back_across_notes() {
    let mut harness = notes();
    harness.open("Hub");
    // `gd` on the link: Plan replaces Hub in the editor page.
    harness.vim("fPgd");
    assert_eq!(title(&harness), "Plan");
    assert_eq!(harness.pages(), ["list", "Plan"], "the editor page is replaced, not stacked");
    harness.vim("j");
    // Ctrl-O: back to Hub, where the cursor was.
    harness.vim("<C-o>");
    assert_eq!(title(&harness), "Hub");
    assert_eq!(harness.caret(), 6, "the cursor where it left");
    // Ctrl-I (Tab): forward to Plan again.
    harness.key(KeyCode::Tab);
    assert_eq!(title(&harness), "Plan");
    // Ctrl-^: the previous note, and back.
    harness.vim("<C-^>");
    assert_eq!(title(&harness), "Hub");
    harness.vim("<C-^>");
    assert_eq!(title(&harness), "Plan");
    // `:e` by title (a prefix is enough) records a jump too.
    harness.ex("e oth");
    assert_eq!(title(&harness), "Other");
    harness.vim("<C-o>");
    assert_eq!(title(&harness), "Plan");
    // `:e` with a title no note has makes it.
    harness.ex("e Brand new");
    assert_eq!(title(&harness), "Brand new");
    assert!(harness.titles().contains(&"Brand new".to_owned()));
}

#[test]
fn gx_opens_the_web_address_and_gr_lists_the_backlinks() {
    let mut harness = notes();
    harness.open("Hub");
    harness.vim("fhgx");
    assert_eq!(harness.opened, ["https://example.com/x"]);
    // `gr`: the list, only the notes linking here; `q` goes back to the note.
    harness.vim("gr");
    assert_eq!(harness.pages(), ["list"]);
    assert_eq!(harness.titles(), ["Other"]);
    assert!(harness.screen().contains("→ Hub"), "{}", harness.screen());
    harness.key(KeyCode::Char('q'));
    assert_eq!(harness.pages(), ["list", "Hub"]);
    assert_eq!(harness.titles().len(), 3, "the whole list again");
    // From the backlinks, Enter opens one of them.
    harness.vim("gr");
    harness.key(KeyCode::Enter);
    assert_eq!(title(&harness), "Other");
    // A note nothing links to says so and stays.
    harness.ex("e Brand");
    harness.vim("gr");
    assert!(harness.flat().contains("no notes link here"), "{}", harness.flat());
}

#[test]
fn colon_commands_set_line_numbers_write_and_suspend() {
    let mut harness = notes();
    harness.open("Plan");
    harness.ex("set nu");
    let row = |harness: &mut Harness, needle: &str| {
        harness.screen().lines().find(|line| line.contains(needle)).unwrap_or_default().to_owned()
    };
    assert!(row(&mut harness, "plan line one").trim_start().starts_with("1   plan line one"));
    assert!(row(&mut harness, "plan line two").trim_start().starts_with("2   plan line two"));
    harness.ex("set rnu");
    harness.vim("j");
    assert!(row(&mut harness, "plan line one").trim_start().starts_with("1   plan line one"), "relative");
    assert!(
        row(&mut harness, "plan line two").trim_start().starts_with("2   plan line two"),
        "the cursor's own"
    );
    harness.ex("set nonu");
    assert!(row(&mut harness, "plan line one").trim_start().starts_with("plan line one"));
    harness.ex("set nowrap");
    assert!(harness.flat().contains("nowrap is not available"));
    // `:w` writes now (autosave would anyway).
    harness.vim("A!<Esc>");
    harness.ex("w");
    assert_eq!(harness.stored("Plan").as_deref(), Some("plan line one\nplan line two!"));
    // `:suspend` asks the runtime for job control.
    harness.ex("sus");
    assert_eq!(harness.suspended, 1);
    // Something unknown says so.
    harness.ex("frobnicate");
    assert!(harness.flat().contains("not a command: frobnicate"), "{}", harness.flat());
}

#[test]
fn tab_on_the_colon_line_completes_names_titles_and_options() {
    let mut harness = notes();
    harness.open("Plan");
    let line = |harness: &Harness| harness.app.vim.engine.cmdline().map(|(_, text)| text.to_owned());
    harness.vim(":ren");
    harness.key(KeyCode::Tab);
    assert_eq!(line(&harness).as_deref(), Some("rename"));
    harness.vim("<Esc>:e Ot");
    harness.key(KeyCode::Tab);
    assert_eq!(line(&harness).as_deref(), Some("e Other"));
    harness.vim("<Esc>:set rel");
    harness.key(KeyCode::Tab);
    assert_eq!(line(&harness).as_deref(), Some("set relativenumber"));
    harness.vim("<Esc>");
    // The engine runs its own `:` commands: a range and `:d`.
    harness.vim(":2d<CR>");
    assert_eq!(harness.text(), "plan line one");
}

#[test]
fn insert_mode_puts_a_register_and_a_fast_escape_j_is_escape_then_j() {
    let mut harness = notes();
    harness.open("Plan");
    harness.vim("yiwo<C-r>\"<Esc>");
    assert_eq!(harness.text(), "plan line one\nplan\nplan line two");
    // A legacy terminal folds a quick Esc + j into Alt-j: Insert mode ends, then `j`.
    harness.vim("i");
    harness.chord(KeyCode::Char('j'), KeyModifiers::ALT);
    assert_eq!(harness.mode(), "NORMAL");
    assert_eq!(harness.cursor_line(), 2);
    // Ctrl-Home / Ctrl-End (⌘↑ / ⌘↓): the first and last line.
    harness.chord(KeyCode::Home, KeyModifiers::CONTROL);
    assert_eq!(harness.cursor_line(), 0);
    harness.chord(KeyCode::End, KeyModifiers::CONTROL);
    assert_eq!(harness.cursor_line(), 2);
}

#[test]
fn question_mark_lists_the_editors_keys() {
    let mut harness = notes();
    harness.open("Plan");
    harness.key(KeyCode::Char('?'));
    assert!(matches!(harness.app.shell.popup, Some(Popup::Help { .. })));
    let lines = raven_tui::shell::help::lines(raven_tui::screens::NOTE);
    let text: Vec<String> = lines
        .iter()
        .filter_map(|line| match line {
            raven_tui::shell::help::Line::Keys { keys, does } => Some(format!("{keys} {does}")),
            _ => None,
        })
        .collect();
    for wanted in ["R refine", "K peek", "Q  - back", "gR vim's replace mode", "u  ctrl-z undo", ":edit"] {
        assert!(text.iter().any(|line| line.starts_with(wanted)), "{wanted} in {text:?}");
    }
}
