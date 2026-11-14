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
    session.wait_for_text("vim cheat sheet");
    session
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
