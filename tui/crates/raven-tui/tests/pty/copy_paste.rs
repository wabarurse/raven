//! Copying the way a Mac user expects, on the real binary (owner 2026-11-16: "i also cant copy
//! the text"). raven takes the mouse (for the wheel), so Ghostty has no selection of its own and
//! hands Cmd+C over as `CSI 99;9u` (captured from Ghostty 1.4 with the owner's config). A drag
//! selects (Visual mode) and Cmd+C copies it; `yy` / Visual `y` copy too; each copy goes out as
//! OSC 52 (this harness pins `RAVEN_TUI_CLIPBOARD=osc52`, so the machine's own clipboard is never
//! touched; a local run also writes the system clipboard) and says "copied". `p` pastes it back;
//! Cmd+V (the terminal's bracketed paste) types the text in Insert mode.

use base64::Engine as _;
use raven_testkit::TempData;
use raven_testkit::pty::Session;

use crate::{Keys, keys, start_and_write};

/// The note's first text row, trimmed.
fn first_row(screen: &str) -> String {
    screen.lines().nth(5).unwrap_or("").trim().to_owned()
}

fn nap() {
    std::thread::sleep(std::time::Duration::from_millis(80));
}

fn osc52(text: &str) -> Vec<u8> {
    format!("\x1b]52;c;{}\x07", base64::engine::general_purpose::STANDARD.encode(text)).into_bytes()
}

fn wait_copied(session: &Session, text: &str) {
    let want = osc52(text);
    let deadline = std::time::Instant::now() + std::time::Duration::from_secs(10);
    while !session.raw().windows(want.len()).any(|window| window == want.as_slice()) {
        assert!(
            std::time::Instant::now() < deadline,
            "{text:?} never went out as OSC 52\n{}",
            session.screen()
        );
        std::thread::sleep(std::time::Duration::from_millis(20));
    }
}

/// An SGR mouse report at a 0-based cell: `press`, `drag` or `release` of the left button.
fn mouse(kind: &str, column: u16, row: u16) -> String {
    let (button, end) = match kind {
        "press" => (0, 'M'),
        "drag" => (32, 'M'),
        _ => (0, 'm'),
    };
    format!("\x1b[<{button};{};{}{end}", column + 1, row + 1)
}

#[cfg(unix)]
#[test]
fn a_drag_and_cmd_c_or_a_yank_copy_and_p_and_cmd_v_paste() {
    let data = TempData::new();
    let mut session = start_and_write(&data, "hello wide world", &[]);
    nap();
    session.send(keys::ESC);
    session.wait_for_text("NORMAL");

    // Cmd+C with nothing selected says how.
    session.send("\x1b[99;9u");
    session.wait_for_text("select text first");

    // `yy`: the line goes to the clipboard, "copied".
    session.send("yy");
    wait_copied(&session, "hello wide world\n");
    session.wait_for_text("copied");

    // A drag over `wide` (the text starts at column 6 of row 5): Visual mode over it.
    let screen = session.screen();
    let row = 5u16;
    let line = screen.lines().nth(usize::from(row)).unwrap_or("");
    let x = line.find("wide").expect("the word is on screen") as u16;
    session.send(&mouse("press", x, row));
    nap();
    // As on the desktop the pointer is between characters: up to the cell after the `e`.
    session.send(&mouse("drag", x + 2, row));
    session.send(&mouse("drag", x + 4, row));
    nap();
    session.send(&mouse("release", x + 4, row));
    session.wait_for_text("VISUAL");
    // Cmd+C as Ghostty sends it: the dragged text is copied, the note unchanged.
    session.send("\x1b[99;9u");
    wait_copied(&session, "wide");
    session.wait_for_text("copied");
    assert_eq!(first_row(&session.screen()), "hello wide world");

    // `p` pastes what was copied last after the cursor.
    session.send("$p");
    session.wait_for("the paste", |screen| first_row(screen) == "hello wide worldwide");

    // Cmd+V: the terminal's bracketed paste types the text in Insert mode, as it is.
    session.send("A ");
    session.wait_for_text("INSERT");
    session.send("\x1b[200~pasted [[text]] here\x1b[201~");
    session.wait_for("the bracketed paste", |screen| {
        first_row(screen) == "hello wide worldwide pasted [[text]] here"
    });
    nap();
    session.send(keys::ESC);
    // Cmd+X on a drag cuts it.
    let screen = session.wait_for_text("NORMAL");
    let line = screen.lines().nth(usize::from(row)).unwrap_or("");
    let x = line.find("pasted").expect("pasted is on screen") as u16;
    session.send(&mouse("press", x, row));
    nap();
    session.send(&mouse("drag", x + 7, row));
    nap();
    session.send(&mouse("release", x + 7, row));
    session.wait_for_text("VISUAL");
    session.send("\x1b[120;9u");
    wait_copied(&session, "pasted ");
    session.wait_for("the cut", |screen| first_row(screen) == "hello wide worldwide [[text]] here");
    session.quit();
    assert_eq!(session.wait_exit(), 0);
}
