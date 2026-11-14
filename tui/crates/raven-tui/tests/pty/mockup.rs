//! mockup-pick (throwaway): the design gallery behind `--mockup-pick` starts on its sample data,
//! every variant of every section draws, the keys drive the real app, and leaving restores the
//! terminal and removes the gallery's temp data dir. With `RAVEN_TUI_EVIDENCE_DIR` set, every
//! screen is kept as text + HTML (`tui/scripts/mockup-shots.mjs` turns them into PNGs).

use std::path::PathBuf;

use raven_testkit::TempData;
use raven_testkit::pty::Session;

use crate::{BIN, keys};

const CTRL_G: &str = "\x07";

struct Shots {
    dir: Option<PathBuf>,
}

impl Shots {
    fn new() -> Self {
        let dir = std::env::var_os("RAVEN_TUI_EVIDENCE_DIR").map(|dir| PathBuf::from(dir).join("mockups"));
        if let Some(dir) = &dir {
            std::fs::create_dir_all(dir).expect("the evidence dir can be made");
        }
        Self { dir }
    }

    fn keep(&self, name: &str, session: &Session) {
        if let Some(dir) = &self.dir {
            std::fs::write(dir.join(format!("{name}.txt")), session.screen()).expect("evidence is written");
            std::fs::write(dir.join(format!("{name}.html")), session.html()).expect("evidence is written");
        }
    }
}

fn gallery(data: &TempData, start: &str, cols: u16, rows: u16) -> Session {
    let session = Session::spawn(BIN, &["--mockup-pick"], data, cols, rows, &[("RAVEN_TUI_MOCKUP", start)]);
    session.wait_for_text("MOCKUP");
    // The sample notes are open (section 3 draws over them).
    session.wait_for_text(if start.starts_with('3') { "lecture 7" } else { "welcome to the mockups" });
    session
}

/// Esc on its own: a byte right after it would make it Alt-something, as in any terminal.
fn esc(session: &mut Session) {
    session.send(keys::ESC);
    std::thread::sleep(std::time::Duration::from_millis(150));
}

fn quit(mut session: Session) {
    session.send(keys::CTRL_Q);
    assert_eq!(session.wait_exit(), 0);
}

#[test]
fn every_variant_of_every_section_draws() {
    let data = TempData::new();
    let shots = Shots::new();
    let mut session = gallery(&data, "1A", 160, 48);
    for (section, letters, name) in
        [('1', "ABCDEFG", "vim"), ('2', "ABCDEFGH", "full"), ('3', "ABCDEFG", "hnote")]
    {
        for letter in letters.chars() {
            session.send(CTRL_G);
            session.wait_for_text("MOCKUP · gallery bar");
            session.send(&section.to_string());
            session.send(&letter.to_string());
            session.send(keys::ENTER);
            let screen = session.wait_for(&format!("{section}{letter}"), |screen| {
                !screen.contains("MOCKUP · gallery bar")
                    && screen.contains(&format!(" {letter} · "))
                    && !screen.contains("drawing the page")
            });
            assert!(screen.contains("keys:"), "{screen}");
            shots.keep(&format!("{name}-{letter}"), &session);
        }
    }
    quit(session);
}

const CTRL_T: &str = "\x14";
const CTRL_W: &str = "\x17";
const CTRL_BACKSLASH: &str = "\x1c";

#[test]
fn vim_a_is_a_modal_editor_on_the_real_note() {
    let data = TempData::new();
    let shots = Shots::new();
    let mut session = gallery(&data, "1A", 160, 48);
    session.wait_for_text("NORMAL");
    // Letters are commands in normal mode: nothing is typed.
    session.send("gg");
    session.send("i");
    session.wait_for_text("INSERT");
    session.send("hello mockup ");
    session.wait_for_text("hello mockup");
    shots.keep("vim-A-insert", &session);
    esc(&mut session);
    session.wait_for_text("NORMAL");
    // dd cuts the line, p puts it back below.
    session.send("dd");
    session.wait_for("the line to go", |screen| !screen.contains("hello mockup"));
    session.send("p");
    session.wait_for_text("hello mockup");
    session.send("vww");
    session.wait_for_text("VISUAL");
    shots.keep("vim-A-visual", &session);
    esc(&mut session);
    session.send(":gra");
    session.wait_for_text(":gra█");
    shots.keep("vim-A-command", &session);
    session.send("ph");
    session.send(keys::ENTER);
    session.wait_for_text("graph");
    quit(session);
}

#[test]
fn vim_c_has_a_space_leader_with_a_which_key_popup() {
    let data = TempData::new();
    let shots = Shots::new();
    let mut session = gallery(&data, "1C", 160, 48);
    session.wait_for_text("NORMAL");
    session.send(" ");
    session.wait_for_text("find note");
    shots.keep("vim-C-leader", &session);
    session.send("w");
    session.wait_for_text("split right");
    shots.keep("vim-C-leader-window", &session);
    esc(&mut session);
    quit(session);
}

#[test]
fn vim_d_moves_between_panes_with_ctrl_w() {
    let data = TempData::new();
    let shots = Shots::new();
    let mut session = gallery(&data, "1D", 160, 48);
    session.wait_for_text("EDIT");
    session.send(CTRL_W);
    session.wait_for_text("pane left");
    shots.keep("vim-D-ctrl-w", &session);
    session.send("h");
    session.wait_for_text("NAV · explorer");
    session.send("jj");
    session.send("l");
    session.wait_for_text("EDIT");
    quit(session);
}

#[test]
fn vim_e_switches_between_desktop_and_vim_keys() {
    let data = TempData::new();
    let mut session = gallery(&data, "1E", 160, 48);
    session.wait_for_text("DESKTOP KEYS");
    session.send(CTRL_T);
    session.wait_for_text("NORMAL");
    quit(session);
}

#[test]
fn vim_f_labels_what_can_be_jumped_to() {
    let data = TempData::new();
    let shots = Shots::new();
    let mut session = gallery(&data, "1F", 160, 48);
    session.wait_for_text("EDIT");
    esc(&mut session);
    session.wait_for_text("NAV · explorer");
    session.send("f");
    session.wait_for_text("HINT");
    shots.keep("vim-F-hints", &session);
    esc(&mut session);
    quit(session);
}

#[test]
fn full_screen_variants_change_the_real_layout() {
    let data = TempData::new();
    let shots = Shots::new();
    // B: zen hides the explorer; ctrl-t brings it back.
    let mut session = gallery(&data, "2B", 160, 48);
    session.wait_for("zen", |screen| !screen.contains("bookmarks"));
    session.send(CTRL_T);
    session.wait_for_text("bookmarks");
    quit(session);

    // D: the explorer is a drawer over the note.
    let data = TempData::new();
    let mut session = gallery(&data, "2D", 160, 48);
    session.wait_for("no explorer", |screen| !screen.contains("bookmarks"));
    session.send(CTRL_BACKSLASH);
    session.wait_for_text("bookmarks");
    shots.keep("full-D-drawer", &session);
    esc(&mut session);
    session.wait_for("the drawer to close", |screen| !screen.contains("bookmarks"));
    quit(session);

    // E: one key folds the chrome a layer at a time.
    let data = TempData::new();
    let mut session = gallery(&data, "2E", 160, 48);
    session.send(CTRL_T);
    session.send(CTRL_T);
    session.wait_for_text("no ribbon, no explorer");
    shots.keep("full-E-level-2", &session);
    quit(session);

    // G: the status line on demand.
    let data = TempData::new();
    let mut session = gallery(&data, "2G", 160, 48);
    session.wait_for("no status", |screen| !screen.contains("words"));
    session.send(CTRL_T);
    session.wait_for_text("words");
    quit(session);
}

#[test]
fn handwritten_previews_zoom_flip_and_record_opens() {
    let data = TempData::new();
    let shots = Shots::new();
    let picture = |screen: &str| !screen.contains("drawing the page");
    let mut session = gallery(&data, "3B", 160, 48);
    session.wait_for("the page", picture);
    session.send("++");
    session.wait_for_text("400%");
    session.send("kkkkkhhh");
    session.wait_for_text("at 31% 19%");
    session.wait_for("the zoomed page", picture);
    shots.keep("hnote-B-zoom-400", &session);
    session.send("0l");
    session.wait_for_text("page 2/3");
    quit(session);

    let data = TempData::new();
    let mut session = gallery(&data, "3G", 160, 48);
    session.send("++");
    session.send("kkkkkhhh");
    session.wait_for_text("400%");
    shots.keep("hnote-G-zoom-400", &session);
    quit(session);

    let data = TempData::new();
    let mut session = gallery(&data, "3F", 160, 48);
    session.send(" ");
    session.wait_for_text("quick look");
    session.wait_for("the page", picture);
    shots.keep("hnote-F-quick-look", &session);
    quit(session);

    let data = TempData::new();
    let mut session = gallery(&data, "3E", 160, 48);
    session.send("jo");
    let screen = session.wait_for_text("$ open ");
    assert!(screen.contains("page-2.png"), "{screen}");
    shots.keep("hnote-E-recorded", &session);
    quit(session);

    let data = TempData::new();
    let mut session = gallery(&data, "3C", 160, 48);
    session.send("j");
    session.wait_for_text("page 1/1");
    quit(session);
}

#[test]
fn leaving_gives_the_terminal_back_and_removes_the_sample_data() {
    let data = TempData::new();
    let session = gallery(&data, "1A", 100, 30);
    let pid = session.pid();
    let dir = std::env::temp_dir().join(format!("raven-tui-mockup-{pid}"));
    quit(session);
    assert!(!dir.exists(), "{} is left behind", dir.display());
}
