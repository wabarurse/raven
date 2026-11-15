//! The list page on the real binary (v2 V3's real-pty check): the bytes Apple Terminal sends
//! (⌥Space as `ESC SP` with "Use Option as Meta key" on, as `C2 A0` with it off; Esc as a lone
//! `1B`) and the kitty keyboard protocol's (`CSI 32;3u`, `CSI 27u`) open ⌥Space search, and
//! `Tab`, `j`, `Enter`, `i`, Esc, `Q`, `q` make the round trip list → hnotes → notes → editor
//! (Insert, Normal) → list → quit.
//!
//! With `RAVEN_TUI_EVIDENCE_DIR` set, each screen the test looks at is written there.

use raven_store::{NoteWrite, Store};
use raven_testkit::TempData;
use raven_testkit::pty::Session;

use crate::{keys, start_with};

fn seed(data: &TempData) {
    let mut store = Store::open(&data.db_path()).expect("the store opens");
    for (title, text) in [("alpha", "first"), ("beta", "second"), ("gamma", "third")] {
        let write = NoteWrite { title: Some(title.to_owned()), ..NoteWrite::content(text) };
        store.create_note(&write).expect("a note");
    }
}

fn keep(name: &str, screen: &str) {
    if let Some(dir) = std::env::var_os("RAVEN_TUI_EVIDENCE_DIR") {
        let dir = std::path::PathBuf::from(dir).join("list-page");
        std::fs::create_dir_all(&dir).expect("the evidence dir");
        std::fs::write(dir.join(format!("{name}.txt")), screen).expect("evidence is written");
    }
}

fn nap() {
    // A lone ESC must arrive in a read of its own to be Esc (v2 §1.6).
    std::thread::sleep(std::time::Duration::from_millis(80));
}

fn header(screen: &str) -> &str {
    screen.lines().next().unwrap_or_default()
}

/// The round trip both kinds of terminal share once search is open and closed.
fn round_trip(session: &mut Session, esc: &str, name: &str) {
    // Tab: the hnotes (none: no server in this run), Tab again: the notes.
    session.send("\t");
    let screen = session.wait_for("the hnotes", |screen| header(screen).contains("notes  [hnotes]"));
    keep(&format!("{name}-hnotes"), &screen);
    session.send("\t");
    session.wait_for("the notes", |screen| header(screen).contains("[notes]  hnotes"));
    // `j`, Enter: the second row (beta) in the editor page, in Normal mode; `i` is Insert
    // mode, Esc Normal again (it never leaves the page, v2 §1.3); `Q`: back.
    session.send("j");
    session.wait_for_text("NORMAL  2/3");
    session.send(keys::ENTER);
    let screen = session.wait_for("the editor", |screen| header(screen).contains("‹ notes  beta"));
    assert!(screen.contains("second") && screen.contains("NORMAL  ln 1, col 1"), "{screen}");
    keep(&format!("{name}-editor"), &screen);
    session.send("i");
    session.wait_for_text("INSERT  ln 1, col 1");
    nap();
    session.send(esc);
    let screen = session.wait_for_text("NORMAL  ln 1, col 1");
    assert!(header(&screen).contains("‹ notes  beta"), "{screen}");
    session.send(keys::BACK);
    let screen = session.wait_for("the list again", |screen| header(screen).contains("[notes]  hnotes"));
    assert!(screen.contains("NORMAL  2/3"), "the row is kept: {screen}");
    keep(&format!("{name}-back"), &screen);
    // `q` on the list quits.
    session.send("q");
    assert_eq!(session.wait_exit(), 0);
}

#[cfg(unix)]
#[test]
fn apple_terminal_bytes_open_search_and_make_the_round_trip() {
    let data = TempData::new();
    seed(&data);
    let mut session = start_with(&data, 120, 40, &[]);
    let screen = session.wait_for_text("3 notes");
    assert!(header(&screen).starts_with(" raven   [notes]  hnotes"), "{screen}");
    assert!(screen.contains("▌ gamma"), "newest first, selected: {screen}");
    keep("apple-list", &screen);

    // ⌥Space with Option as Meta: ESC SP.
    session.send(keys::OPT_SPACE_META);
    let screen =
        session.wait_for("the search popup", |screen| screen.contains("┌ search") && screen.contains("FIND"));
    keep("apple-search-esc-sp", &screen);
    nap();
    session.send(keys::ESC);
    session
        .wait_for("the popup to close", |screen| !screen.contains("┌ search") && screen.contains("NORMAL"));

    // ⌥Space with Option as Meta off: U+00A0, the bytes C2 A0.
    assert_eq!(keys::OPT_SPACE_NBSP.as_bytes(), [0xc2, 0xa0]);
    session.send(keys::OPT_SPACE_NBSP);
    session
        .wait_for("the search popup again", |screen| screen.contains("┌ search") && screen.contains("FIND"));
    session.send("alp");
    let screen = session.wait_for_text("› alp");
    keep("apple-search-c2-a0", &screen);
    // Enter opens the note over the list; `Q` goes back.
    session.send(keys::ENTER);
    session.wait_for("alpha in the editor", |screen| header(screen).contains("‹ notes  alpha"));
    session.send(keys::BACK);
    session.wait_for("the list", |screen| header(screen).contains("[notes]  hnotes"));
    // Back on the first row, so the round trip starts where the other test's does.
    session.send("gg");
    session.wait_for_text("NORMAL  1/3");

    round_trip(&mut session, keys::ESC, "apple");
}

#[cfg(unix)]
#[test]
fn kitty_protocol_bytes_open_search_and_make_the_round_trip() {
    let data = TempData::new();
    seed(&data);
    let mut session = start_with(&data, 120, 40, &[("KITTY_WINDOW_ID", "1")]);
    session.wait_for_text("3 notes");
    assert!(session.raw().windows(5).any(|bytes| bytes == b"\x1b[>1u"), "the protocol is asked for");
    // Alt-Space and Esc as the protocol reports them.
    session.send("\x1b[32;3u");
    let screen =
        session.wait_for("the search popup", |screen| screen.contains("┌ search") && screen.contains("FIND"));
    keep("kitty-search", &screen);
    session.send("\x1b[27u");
    session
        .wait_for("the popup to close", |screen| !screen.contains("┌ search") && screen.contains("NORMAL"));
    round_trip(&mut session, "\x1b[27u", "kitty");
}
