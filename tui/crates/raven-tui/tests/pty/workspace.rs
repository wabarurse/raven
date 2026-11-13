//! Phase 5 on the real binary, in a legacy terminal: the ribbon, the explorer's sections and
//! menus, tabs, the quick switcher, the spotlight, the note menu, the split pane, the key
//! overlay — and the tabs coming back after a relaunch.
//!
//! With `RAVEN_TUI_EVIDENCE_DIR` set, every screen the test looks at is also written there
//! (plus the raw output of the session), as evidence of the run.

use std::path::PathBuf;

use raven_store::{NoteWrite, Store};
use raven_testkit::TempData;
use raven_testkit::pty::Session;

use crate::{keys, start};

const CTRL_O: &str = "\x0f";
const ALT_SPACE: &str = "\x1b ";
const ALT_M: &str = "\x1bm";
const ALT_DOT: &str = "\x1b.";
const ALT_1: &str = "\x1b1";
const F1: &str = "\x1bOP";
const DOWN: &str = "\x1b[B";
const BACK_TAB: &str = "\x1b[Z";

struct Evidence {
    dir: Option<PathBuf>,
    step: usize,
}

impl Evidence {
    fn new() -> Self {
        let dir = std::env::var_os("RAVEN_TUI_EVIDENCE_DIR").map(|dir| PathBuf::from(dir).join("workspace"));
        if let Some(dir) = &dir {
            std::fs::create_dir_all(dir).expect("the evidence dir can be made");
        }
        Self { dir, step: 0 }
    }

    /// Keeps a screen the test has just asserted on.
    fn keep(&mut self, name: &str, what: &str, screen: &str) {
        self.step += 1;
        if let Some(dir) = &self.dir {
            let path = dir.join(format!("{:02}-{name}.txt", self.step));
            std::fs::write(path, format!("{what}\n{}\n{screen}\n", "=".repeat(110)))
                .expect("evidence is written");
        }
    }

    fn keep_raw(&self, name: &str, session: &Session) {
        if let Some(dir) = &self.dir {
            std::fs::write(dir.join(name), session.raw()).expect("the raw output is written");
        }
    }
}

fn strip(screen: &str) -> &str {
    screen.lines().next().unwrap_or_default()
}

#[test]
fn the_workspace_chrome_works_in_a_real_terminal_and_the_tabs_come_back() {
    let data = TempData::new();
    {
        let mut store = Store::open(&data.db_path()).expect("the database opens");
        for (title, text) in [
            ("groceries", "- [ ] oat milk\n- [x] coffee beans\n"),
            ("reading list", "# reading list\n\nA book, then another.\n"),
            ("standup", "yesterday: the key map\ntoday: the store thread\n"),
        ] {
            let write = NoteWrite { title: Some(title.to_owned()), ..NoteWrite::content(text) };
            store.create_note(&write).expect("a note is created");
        }
    }
    let mut evidence = Evidence::new();
    let mut session = start(&data, 110, 34);

    // 1. The shell: ribbon, section tabs, a date group, the tab strip, nothing open.
    let screen = session.wait_for("the list under its date heading", |screen| {
        screen.contains("standup") && screen.contains("▾ today")
    });
    assert!(screen.contains("notes bookmarks trash"), "{screen}");
    assert!(screen.contains("3 notes") && screen.contains("no file is open"), "{screen}");
    for glyph in ["≡", "✎", "◈", "⚙"] {
        assert!(screen.contains(glyph), "{glyph} is on the ribbon:\n{screen}");
    }
    evidence.keep(
        "launch",
        "launched on three notes: ribbon, sections, date group, empty tab strip",
        &screen,
    );

    // 2. Enter opens the note the list starts on: a tab.
    session.send(keys::ENTER);
    let screen = session.wait_for("the first tab", |screen| strip(screen).contains("standup ×"));
    assert!(screen.contains("live preview"), "{screen}");
    evidence.keep("first-tab", "Enter: the note opens in a tab", &screen);

    // 3. The quick switcher creates a note.
    session.send(CTRL_O);
    session.wait_for_text("find or create a note...");
    session.send("meeting");
    let screen = session.wait_for_text("create “meeting”");
    evidence.keep(
        "quick-switcher",
        "Ctrl-O, `meeting`: nothing matches, the switcher offers to create it",
        &screen,
    );
    session.send(keys::ENTER);
    let screen = session.wait_for("the new note's tab", |screen| strip(screen).contains("meeting ×"));
    assert!(strip(&screen).contains("standup ×"), "{screen}");
    evidence.keep("created", "Enter: the note is made and opened in a second tab", &screen);

    // 4. The spotlight opens a note by its title.
    session.send(ALT_SPACE);
    session.wait_for_text("search notes and handwritten notes...");
    session.send("read");
    let screen = session.wait_for("one result", |screen| {
        !screen.contains("groceries      ") || screen.contains("reading list")
    });
    evidence.keep("spotlight", "Alt-Space, `read`: the spotlight", &screen);
    session.send(keys::ENTER);
    let screen = session.wait_for("the third tab", |screen| strip(screen).contains("reading list ×"));
    evidence.keep("three-tabs", "Enter: reading list opens; three tabs", &screen);

    // 5. The note menu, and "split right" from it.
    session.send(ALT_M);
    let screen = session.wait_for_text("export pdf…");
    for label in
        ["view", "✓ live", "formatting toolbar", "insert", "share", "public link", "quick switcher", "ctrl-o"]
    {
        assert!(screen.contains(label), "{label:?} is in the note menu:\n{screen}");
    }
    evidence.keep("note-menu", "Alt-m: the note options menu", &screen);
    for _ in 0..4 {
        session.send(DOWN);
    }
    session.send(keys::ENTER);
    let screen = session
        .wait_for("the split pane", |screen| screen.contains("⋯  ×") && !screen.contains("export pdf…"));
    assert!(screen.lines().filter(|line| line.contains('│')).count() > 10, "the border is drawn:\n{screen}");
    evidence.keep("split", "split right: the first other note opens beside this one", &screen);

    // 6. Alt-. is Ctrl-Tab on a legacy terminal: round to the first tab.
    session.send(ALT_DOT);
    let screen = session.wait_for("the first tab's note", |screen| screen.contains("yesterday: the key map"));
    evidence.keep("next-tab", "Alt-. (Ctrl-Tab): the next tab, around the end", &screen);

    // 7. The key overlay.
    session.send(F1);
    let screen = session.wait_for_text("esc to close");
    assert!(screen.contains("everywhere") && screen.contains("quick switcher"), "{screen}");
    evidence.keep("keys", "F1: every key, read from the key map", &screen);
    session.send(keys::ESC);
    session.wait_for("the overlay to close", |screen| !screen.contains("esc to close"));

    // 8. The explorer's menus: sort, then a row's.
    session.send(ALT_1);
    session.send("s");
    let screen = session.wait_for_text("file name (a to z)");
    assert!(screen.contains("✓ modified time (new to old)"), "{screen}");
    evidence.keep("sort-menu", "Alt-1, s: the sort menu", &screen);
    session.send(keys::ESC);
    session.wait_for("the sort menu to close", |screen| !screen.contains("file name (a to z)"));
    session.send("m");
    let screen = session.wait_for_text("move to trash");
    evidence.keep("row-menu", "m: the selected row's menu (the newest note, `meeting`)", &screen);
    session.send(DOWN);
    session.send(keys::ENTER);
    let screen = session.wait_for_text("trash 1");
    evidence.keep("trashed", "move to trash: the trash tab counts it", &screen);
    session.send(BACK_TAB);
    let screen = session.wait_for("the trash section", |screen| screen.contains("↺ ✕"));
    evidence.keep(
        "trash",
        "Shift-Tab: the trash section, with restore and delete forever on the row",
        &screen,
    );

    session.send(keys::CTRL_Q);
    assert_eq!(session.wait_exit(), 0);
    evidence.keep_raw("session.ansi", &session);

    // 9. A second run: the tabs are back (without the trashed note's), and the active one is
    // open. The split is not kept, as on the desktop.
    let mut session = start(&data, 110, 34);
    let screen = session.wait_for("the tabs of the last run", |screen| {
        let strip = strip(screen);
        strip.contains("standup ×") && strip.contains("reading list ×")
    });
    assert!(!strip(&screen).contains("meeting"), "{screen}");
    assert!(screen.contains("yesterday: the key map") && !screen.contains("⋯  ×"), "{screen}");
    evidence.keep("relaunch", "started again: the tabs and the active note are back", &screen);
    session.send(keys::CTRL_Q);
    assert_eq!(session.wait_exit(), 0);
}
