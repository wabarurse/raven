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

/// A `pbcopy` / `pbpaste` pair on `PATH` that keep the clipboard in a file of the data dir and
/// log every copy (`<<end>>` after each), as macOS's do with the pasteboard.
fn stub_clipboard(data: &TempData, fail: bool) -> (std::path::PathBuf, String) {
    use std::os::unix::fs::PermissionsExt as _;
    let bin = data.path().join("stub-bin");
    std::fs::create_dir_all(&bin).expect("the stub dir");
    let clip = data.path().join("stub-clip");
    let log = data.path().join("stub-log");
    let copy = if fail {
        "#!/bin/sh\ncat > /dev/null\necho 'pasteboard refused' >&2\nexit 1\n".to_owned()
    } else {
        format!(
            "#!/bin/sh\ncat > '{clip}'\ncat '{clip}' >> '{log}'\necho '<<end>>' >> '{log}'\n",
            clip = clip.display(),
            log = log.display()
        )
    };
    let paste = format!("#!/bin/sh\ncat '{}' 2>/dev/null\n", clip.display());
    for (name, body) in [("pbcopy", copy), ("pbpaste", paste)] {
        let at = bin.join(name);
        std::fs::write(&at, body).expect("a stub");
        std::fs::set_permissions(&at, std::fs::Permissions::from_mode(0o755)).expect("chmod");
    }
    let path = format!("{}:{}", bin.display(), std::env::var("PATH").unwrap_or_default());
    (log, path)
}

fn copies(log: &std::path::Path) -> Vec<String> {
    let text = std::fs::read_to_string(log).unwrap_or_default();
    text.split("<<end>>\n").filter(|part| !part.is_empty()).map(str::to_owned).collect()
}

fn wait_copies(log: &std::path::Path, n: usize) -> Vec<String> {
    let deadline = std::time::Instant::now() + std::time::Duration::from_secs(10);
    loop {
        let found = copies(log);
        if found.len() >= n {
            return found;
        }
        assert!(std::time::Instant::now() < deadline, "{n} copies never reached pbcopy: {found:?}");
        std::thread::sleep(std::time::Duration::from_millis(20));
    }
}

/// On macOS the clipboard is `pbcopy` / `pbpaste` (owner 2026-11-16: arboard's NSPasteboard
/// write failed with "NSPasteboard#writeObjects: returned false"). `yy`, a drag + Cmd+C and
/// Cmd+X, many times in a row from the first moment, each reach `pbcopy` and go out as OSC 52
/// too; `p` pastes what `pbpaste` holds.
#[cfg(target_os = "macos")]
#[test]
fn copies_go_through_pbcopy_every_time_and_p_reads_pbpaste() {
    let data = TempData::new();
    let (log, path) = stub_clipboard(&data, false);
    let env = [("PATH", path.as_str()), ("RAVEN_TUI_CLIPBOARD", "system")];
    let mut session = start_and_write(&data, "alpha beta gamma", &env);
    nap();
    session.send(keys::ESC);
    session.wait_for_text("NORMAL");
    // Right after the note opened, ten `yy` in a row: ten copies, every one whole.
    for _ in 0..10 {
        session.send("yy");
    }
    let found = wait_copies(&log, 10);
    assert!(found.iter().all(|copy| copy == "alpha beta gamma\n"), "{found:?}");
    wait_copied(&session, "alpha beta gamma\n");
    session.wait_for_text("copied");
    // A drag over `beta` and Cmd+C, three times.
    let row = 5u16;
    let line = session.screen().lines().nth(usize::from(row)).unwrap_or("").to_owned();
    let x = line.find("beta").expect("beta is on screen") as u16;
    for n in 0..3 {
        // A press soon after the last one at the same cell is a double click (a word).
        std::thread::sleep(std::time::Duration::from_millis(600));
        session.send(&mouse("press", x, row));
        nap();
        session.send(&mouse("drag", x + 4, row));
        nap();
        session.send(&mouse("release", x + 4, row));
        session.wait_for_text("VISUAL");
        session.send("\x1b[99;9u");
        let found = wait_copies(&log, 11 + n);
        assert_eq!(found.last().map(String::as_str), Some("beta"), "{found:?}");
        session.wait_for_text("NORMAL");
    }
    // `p` pastes what `pbpaste` gives (the last copy, `beta`).
    session.send("$p");
    session.wait_for("the paste", |screen| first_row(screen) == "alpha beta gammabeta");
    // Cmd+X on a drag: cut, through pbcopy as well.
    std::thread::sleep(std::time::Duration::from_millis(600));
    session.send(&mouse("press", x, row));
    nap();
    session.send(&mouse("drag", x + 5, row));
    nap();
    session.send(&mouse("release", x + 5, row));
    session.wait_for_text("VISUAL");
    session.send("\x1b[120;9u");
    let found = wait_copies(&log, 14);
    assert_eq!(found.last().map(String::as_str), Some("beta "), "{found:?}");
    session.wait_for("the cut", |screen| first_row(screen) == "alpha gammabeta");
    let screen = session.screen();
    assert!(!screen.contains("clipboard is not available") && !screen.contains("NSPasteboard"), "{screen}");
    session.quit();
    assert_eq!(session.wait_exit(), 0);
}

/// A clipboard command that fails says "couldn't copy", briefly — never the platform's error,
/// and nothing it wrote to stderr shows.
#[cfg(target_os = "macos")]
#[test]
fn a_failed_copy_says_couldnt_copy_and_nothing_else() {
    let data = TempData::new();
    let (_, path) = stub_clipboard(&data, true);
    let env = [("PATH", path.as_str()), ("RAVEN_TUI_CLIPBOARD", "system")];
    let mut session = start_and_write(&data, "some text", &env);
    nap();
    session.send(keys::ESC);
    session.wait_for_text("NORMAL");
    session.send("yy");
    let screen = session.wait_for_text("couldn't copy");
    assert!(!screen.contains("pasteboard refused") && !screen.contains("not available"), "{screen}");
    session.quit();
    assert_eq!(session.wait_exit(), 0);
}

/// stderr never reaches the screen while the app runs (owner 2026-11-16: AppKit's NSLog wrote
/// over the note): what any thread writes there lands in `logs/raven-tui.log`.
#[cfg(unix)]
#[test]
fn stderr_written_while_the_app_runs_goes_to_the_log_not_the_screen() {
    let data = TempData::new();
    let probe = "2026-11-16 11:40:03.747 raven-tui[1:2] -[NSPasteboard _setData:forType:] returns false";
    let mut session = crate::start_with(&data, 100, 30, &[(raven_tui::runtime::STDERR_PROBE_ENV, probe)]);
    let before = session.wait_for_text("no notes yet");
    let log = data.path().join("logs").join("raven-tui.log");
    let deadline = std::time::Instant::now() + std::time::Duration::from_secs(10);
    while !std::fs::read_to_string(&log).unwrap_or_default().contains(probe) {
        assert!(std::time::Instant::now() < deadline, "the probe never reached the log");
        std::thread::sleep(std::time::Duration::from_millis(20));
    }
    std::thread::sleep(std::time::Duration::from_millis(200));
    let after = session.screen();
    assert!(!after.contains("NSPasteboard"), "{after}");
    // Every row but the header (whose sync status moves on by itself) is as it was.
    let rows = |screen: &str| screen.lines().skip(1).map(str::to_owned).collect::<Vec<_>>();
    assert_eq!(rows(&after), rows(&before), "the screen is unchanged");
    session.quit();
    assert_eq!(session.wait_exit(), 0);
}
