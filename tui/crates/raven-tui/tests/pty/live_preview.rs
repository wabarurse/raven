//! Phase 4 on the real binary: a note with headings, emphasis, lists, task boxes, code, a quote
//! and links, driven in a pseudo-terminal with the bytes a terminal sends — move through it,
//! edit it, toggle the modes — and what was written is what the store holds afterwards.
//!
//! With `RAVEN_TUI_EVIDENCE_DIR` set, every screen the test looks at is also written there
//! (plus the raw output of the session), as evidence of the run.

use std::path::PathBuf;

use raven_store::{NoteWrite, Store};
use raven_testkit::TempData;
use raven_testkit::pty::Session;

use crate::Keys as _;
use crate::{keys, start};

const NOTE: &str = "# Trip plan\n\
## Before leaving\n\
\n\
Pack **light** and *early*; the ~~old~~ list is in [[Packing|the packing note]] and the\n\
tickets are at [the rail site](https://example.com/tickets) — ==do not forget== them.\n\
\n\
- book the hotel\n\
\x20   - ask for a quiet room\n\
- [ ] buy tickets\n\
- [x] renew passport\n\
\n\
> Travel light, arrive early.\n\
\n\
```rust\n\
fn days() -> u32 { 7 }\n\
```\n\
\n\
last line\n";

const DOWN: &str = "\x1b[B";
const CTRL_B: &str = "\x02";
const CTRL_L: &str = "\x0c";
const ESC: &str = "\x1b";

struct Evidence {
    dir: Option<PathBuf>,
    step: usize,
}

impl Evidence {
    fn new() -> Self {
        let dir = std::env::var_os("RAVEN_TUI_EVIDENCE_DIR").map(PathBuf::from);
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
            std::fs::write(path, format!("{what}\n{}\n{screen}\n", "=".repeat(100)))
                .expect("evidence is written");
        }
    }

    fn keep_raw(&self, session: &Session) {
        if let Some(dir) = &self.dir {
            std::fs::write(dir.join("session.ansi"), session.raw()).expect("the raw output is written");
        }
    }
}

fn row_with<'a>(screen: &'a str, needle: &str) -> &'a str {
    screen
        .lines()
        .find(|line| line.contains(needle))
        .unwrap_or_else(|| panic!("{needle:?} is not on screen:\n{screen}"))
}

/// The 0-based cell of `needle` on screen.
fn cell_of(screen: &str, needle: &str) -> (u16, u16) {
    for (y, line) in screen.lines().enumerate() {
        if let Some(byte) = line.find(needle) {
            // Everything left of the note pane is ASCII or one-cell glyphs.
            return (line[..byte].chars().count() as u16, y as u16);
        }
    }
    panic!("{needle:?} is not on screen:\n{screen}");
}

#[test]
fn a_note_is_read_moved_through_edited_and_switched_between_modes() {
    let data = TempData::new();
    {
        let mut store = Store::open(&data.db_path()).expect("the database opens");
        let write = NoteWrite { title: Some("trip".to_owned()), ..NoteWrite::content(NOTE) };
        store.create_note(&write).expect("a note is created");
    }
    let mut evidence = Evidence::new();
    let mut session = start(&data, 110, 34);
    session.wait_for_text("trip");
    session.send(keys::ENTER);

    // 1. Live preview: everything is rendered but the line the caret is on (the first).
    let screen = session.wait_for_text("live preview");
    let screen = if screen.contains("last line") { screen } else { session.wait_for_text("last line") };
    evidence.keep("live-preview", "opened: live preview, caret on the first line (shown as source)", &screen);
    assert!(screen.contains("# Trip plan"), "the caret's line shows its source:\n{screen}");
    assert!(screen.contains("Before leaving") && !screen.contains("## Before"), "{screen}");
    assert!(
        row_with(&screen, "Pack")
            .contains("Pack light and early; the old list is in the packing note and the"),
        "{screen}"
    );
    assert!(
        row_with(&screen, "tickets are").contains("tickets are at the rail site — do not forget them."),
        "{screen}"
    );
    assert!(screen.contains("• book the hotel"), "{screen}");
    assert!(screen.contains("    ◦ ask for a quiet room"), "{screen}");
    assert!(screen.contains("☐ buy tickets") && screen.contains("☑ renew passport"), "{screen}");
    assert!(screen.contains("▎ Travel light, arrive early."), "{screen}");
    assert!(screen.contains("fn days() -> u32 { 7 }") && !screen.contains("```"), "{screen}");
    assert!(row_with(&screen, "rust").trim_end().ends_with("rust"), "the language badge:\n{screen}");
    for raw in ["**", "~~", "==", "[[", "](", "- [", "> Travel"] {
        assert!(!screen.contains(raw), "{raw:?} is hidden on rendered lines:\n{screen}");
    }
    // The styles really go out: bold, italic, crossed-out and underline are in the byte stream.
    let raw = String::from_utf8_lossy(&session.raw()).into_owned();
    for (name, sgr) in
        [("bold", "\x1b[1m"), ("italic", "\x1b[3m"), ("underline", "\x1b[4m"), ("crossed out", "\x1b[9m")]
    {
        assert!(raw.contains(sgr), "{name} is sent to the terminal");
    }

    // 2. Move down: each line shows its source while the caret is on it.
    session.send(DOWN);
    let screen = session.wait_for_text("## Before leaving");
    evidence.keep(
        "caret-on-heading-2",
        "↓: the second heading shows its source, the first is rendered",
        &screen,
    );
    assert!(!screen.contains("# Trip plan") && screen.contains("Trip plan"), "{screen}");
    session.send(DOWN);
    session.send(DOWN);
    let screen =
        session.wait_for_text("Pack **light** and *early*; the ~~old~~ list is in [[Packing|the packing");
    evidence.keep(
        "caret-on-paragraph",
        "↓↓: the paragraph line shows its markers; the next one is still rendered",
        &screen,
    );
    assert!(screen.contains("tickets are at the rail site — do not forget them."), "{screen}");
    assert!(!screen.contains("## Before"), "{screen}");

    // 3. Insert mode on the revealed line (`A`), Esc, leave it, and it renders with the edit.
    session.send("A **now**");
    // The edit makes the line wrap: `**now**` goes onto a row of its own.
    session.wait_for_text("**now**");
    std::thread::sleep(std::time::Duration::from_millis(80));
    session.send(ESC);
    session.wait_for_text("NORMAL");
    // `2k`: a count goes by line (vim), past the blank line onto the heading (a bare `k` steps
    // one screen row through the wrapped paragraph).
    session.send("2k");
    let screen = session.wait_for("the edited line rendered", |screen| {
        screen.contains("the packing note and the now") && screen.contains("## Before leaving")
    });
    evidence.keep(
        "edited-then-rendered",
        "`A **now**` Esc at the end of the line, moved away: it renders bold",
        &screen,
    );

    // 4. A click on a task box ticks it; Ctrl-L on the line unticks it again.
    let (x, y) = cell_of(&screen, "☐ buy tickets");
    session.send(&keys::click(x, y));
    let screen = session.wait_for("both boxes ticked", |screen| screen.contains("☑ buy tickets"));
    evidence.keep(
        "checkbox-clicked",
        "clicked the box of `buy tickets`: it is ticked, the caret did not move",
        &screen,
    );
    assert!(screen.contains("## Before leaving"), "the caret stayed where it was:\n{screen}");
    let (x, y) = cell_of(&screen, "buy tickets");
    session.send(&keys::click(x + 2, y));
    session.wait_for_text("- ☑ buy tickets");
    session.send(CTRL_L);
    let screen = session.wait_for_text("- ☐ buy tickets");
    evidence.keep("task-shortcut", "caret on the task line (source, box kept), Ctrl-L: unticked", &screen);

    // 5. Formatting: `$viw` selects the word in Visual mode, Ctrl-B makes it bold.
    session.send("$viw");
    session.wait_for_text("VISUAL");
    session.send(CTRL_B);
    let screen = session.wait_for_text("- ☐ buy **tickets**");
    evidence.keep("bold", "`$viw` over `tickets`, Ctrl-B: wrapped in **, Normal mode again", &screen);
    assert!(screen.contains("NORMAL"), "{screen}");

    // 6. Into the code block: its fences show while the cursor is inside, and hide once it
    //    has left (`jj`).
    session.send("jjjjjj");
    let screen = session.wait_for_text("```rust");
    evidence.keep("inside-code-block", "cursor inside the code block: both fences are shown", &screen);
    assert_eq!(screen.matches("```").count(), 2, "{screen}");
    session.send("jj");
    let screen = session.wait_for("the block's fences hidden again", |screen| !screen.contains("```"));
    evidence.keep("left-code-block", "`jj`: the cursor is past the block, the fences are hidden", &screen);

    // 7. `:set raw` shows every line as source, `:set noraw` live preview again.
    session.editor_ex("set raw");
    let screen = session.wait_for_text("source mode");
    evidence.keep("source-mode", ":set raw — every line raw, still coloured", &screen);
    for raw in [
        "# Trip plan",
        "## Before leaving",
        "- [ ] buy **tickets**",
        "- [x] renew passport",
        "> Travel light",
        "```rust",
        "[[Packing|the packing",
    ] {
        assert!(screen.contains(raw), "{raw:?} shows in source mode:\n{screen}");
    }
    session.editor_ex("set noraw");
    session.wait_for_text("live preview");

    // 8. Search (vim's `/`): the cursor goes to the next match, wrapping round the note.
    session.send("/tickets");
    session.wait_for_text("SEARCH");
    session.send("\r");
    let screen = session.wait_for_text("NORMAL  ln 5,");
    evidence.keep("search", "`/tickets` Enter: the cursor on the first match after it (wrapped)", &screen);

    evidence.keep_raw(&session);
    session.quit();
    assert_eq!(session.wait_exit(), 0);

    // What the store holds is the note with exactly the edits made above.
    let store = Store::open(&data.db_path()).expect("the database opens");
    let notes = store.list_notes().expect("the notes can be read");
    let expected = NOTE
        .replace("note]] and the\n", "note]] and the **now**\n")
        .replace("- [ ] buy tickets", "- [ ] buy **tickets**");
    assert_eq!(notes[0].content, expected);
    // And the mode of the note was kept for the next launch (live preview: nothing stored).
    let settings = std::fs::read_to_string(data.path().join("state.json")).expect("state.json was written");
    assert!(settings.contains("twozero.notes.modes"), "{settings}");
}
