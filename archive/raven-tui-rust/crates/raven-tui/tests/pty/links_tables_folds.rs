//! Phase 6 on the real binary, with the bytes a legacy terminal sends: a note with a link, a
//! table, a note embed and two sections — fold and unfold a section (`zc` / `zo`), edit a
//! table cell with a click and `i`, follow a link with a click — and the store holds the
//! edit afterwards.
//!
//! With `RAVEN_TUI_EVIDENCE_DIR` set, each screen looked at is written to its
//! `links-tables-folds/` directory, with the session's raw output.

use std::path::PathBuf;

use raven_store::{NoteWrite, Store};
use raven_testkit::TempData;

use crate::Keys as _;
use crate::{keys, start};

const TRIP: &str = "# Trip\n\nintro with [[Plan]] link\n\n| item | count |\n| --- | --- |\n| socks | 2 |\n\n![[Plan]]\n\n## Later\n\nlater text\n";
const PLAN: &str = "plan text\n\n- one\n- two";

fn cell_of(screen: &str, needle: &str) -> (u16, u16) {
    for (y, line) in screen.lines().enumerate() {
        if let Some(byte) = line.find(needle) {
            return (line[..byte].chars().count() as u16, y as u16);
        }
    }
    panic!("{needle:?} is not on screen:\n{screen}");
}

struct Evidence(Option<PathBuf>, usize);

impl Evidence {
    fn new() -> Self {
        let dir = std::env::var_os("RAVEN_TUI_EVIDENCE_DIR")
            .map(|dir| PathBuf::from(dir).join("links-tables-folds"));
        if let Some(dir) = &dir {
            std::fs::create_dir_all(dir).expect("the evidence dir can be made");
        }
        Self(dir, 0)
    }

    fn keep(&mut self, name: &str, what: &str, screen: &str) {
        self.1 += 1;
        if let Some(dir) = &self.0 {
            let text = format!("{what}\n{}\n{screen}\n", "=".repeat(100));
            std::fs::write(dir.join(format!("{:02}-{name}.txt", self.1)), text).expect("evidence is written");
        }
    }
}

#[test]
fn a_section_folds_a_cell_is_edited_and_a_link_is_followed() {
    let data = TempData::new();
    {
        let mut store = Store::open(&data.db_path()).expect("the database opens");
        for (title, text) in [("Plan", PLAN), ("Trip", TRIP)] {
            let write = NoteWrite { title: Some(title.to_owned()), ..NoteWrite::content(text) };
            store.create_note(&write).expect("a note is created");
        }
    }
    let mut evidence = Evidence::new();
    let mut session = start(&data, 110, 40);
    session.wait_for_text("Trip");
    // `/` filters the list (⌥Space search went, owner 2026-11-16); Enter keeps the filter and a
    // second Enter opens the note.
    session.send("/Trip");
    session.wait_for_text("/Trip");
    session.send(keys::ENTER);
    std::thread::sleep(std::time::Duration::from_millis(60));
    session.send(keys::ENTER);

    // 1. Rendered: the link reads as its name, the table is a grid, the embed shows the note.
    let screen = session.wait_for_text("│ plan text");
    evidence.keep("rendered", "opened: link, table grid and the embedded note", &screen);
    assert!(screen.contains("intro with Plan link") && !screen.contains("[[Plan]]"), "{screen}");
    assert!(screen.contains("│ socks │") && screen.contains("┌──"), "{screen}");
    assert!(screen.contains("│ Plan") && screen.contains("│ • one"), "{screen}");

    // 2. `zc` on the first heading folds the whole note under it; `zo` opens it again.
    session.send("zc");
    let screen = session
        .wait_for("the section folded", |screen| screen.contains("# Trip …") && !screen.contains("socks"));
    evidence.keep("folded", "`zc` on `# Trip`: its section is hidden, `▸` and `…` mark it", &screen);
    assert!(screen.contains("▸ # Trip …"), "{screen}");
    session.send("zo");
    let screen = session.wait_for_text("socks");
    evidence.keep("unfolded", "`zo`: the section is back", &screen);

    // 3. A click before `socks` puts the cursor in the cell; the table is source while the
    //    cursor is in it (v2 §2), `iwool ` Esc edits it and pads the columns again.
    let (x, y) = cell_of(&screen, "socks");
    session.send(&keys::click(x, y));
    session.send("iwool ");
    let screen = session.wait_for_text("| wool socks |");
    evidence.keep("cell-edited", "clicked into the cell, `iwool `: the table is markdown", &screen);
    std::thread::sleep(std::time::Duration::from_millis(80));
    session.send(keys::ESC);
    session.wait_for_text("NORMAL");

    // 4. A click on the link opens the note it names.
    let (x, y) = cell_of(&screen, "Plan link");
    session.send(&keys::click(x + 1, y));
    let screen = session.wait_for("the linked note open", |screen| {
        screen.contains("plan text") && !screen.contains("intro with")
    });
    evidence.keep("followed", "clicked `Plan`: the linked note is open", &screen);

    if let Some(dir) = &evidence.0 {
        std::fs::write(dir.join("session.ansi"), session.raw()).expect("the raw output is written");
    }
    session.quit();
    assert_eq!(session.wait_exit(), 0);
    let store = Store::open(&data.db_path()).expect("the database opens");
    let notes = store.list_notes().expect("the notes can be read");
    let trip = notes.iter().find(|note| note.title == "Trip").expect("the note is kept");
    let found = raven_core::tables::find_markdown_tables(&TRIP.replace("| socks |", "| wool socks |"))
        .into_iter()
        .next()
        .expect("the table");
    let aligned = raven_core::tables::aligned_table(&found);
    assert!(trip.content.contains(&aligned), "the edit, columns padded:\n{}", trip.content);
}
