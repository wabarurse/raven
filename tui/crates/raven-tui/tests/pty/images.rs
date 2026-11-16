//! Phase 8 on the real binary: pictures as the bytes a terminal receives (plan §5, M5). The
//! test is the terminal: it answers the questions the app asks about graphics the way kitty,
//! iTerm2 and a sixel terminal do, and reads what the app then writes for a note with an
//! image — the kitty graphics protocol, iTerm2's inline images, sixel. A terminal that
//! answers nothing gets half-blocks, and is asked only after the first frame.
//!
//! This checks bytes, not pixels: no real terminal draws anything here.
//!
//! With `RAVEN_TUI_EVIDENCE_DIR` set, the raw output of each run is written there.

use std::io::Cursor;
use std::path::PathBuf;
use std::time::{Duration, Instant};

use raven_store::{BlobDir, NoteWrite, State, Store};
use raven_testkit::TempData;
use raven_testkit::pty::Session;

use crate::Keys as _;
use crate::{keys, start_with};

const TITLE: &str = "pictures";
/// The cell size the test's terminal reports: 10×20 px.
const CELL_ANSWER: &str = "\x1b[6;20;10t";
/// What the app asks every terminal: the cell size, then the device attributes.
const ASKED: &[u8] = b"\x1b[16t\x1b[c";
const KITTY_ASKED: &[u8] = b"\x1b_Gi=31,s=1,v=1,a=q";

/// A data dir with one note that embeds a cached picture: 64×32, red to blue.
fn data_with_picture() -> TempData {
    let data = TempData::new();
    let image = image::RgbImage::from_fn(64, 32, |x, y| {
        image::Rgb([255 - (x * 4) as u8, (y * 8) as u8, (x * 4) as u8])
    });
    let mut png = Vec::new();
    image.write_to(&mut Cursor::new(&mut png), image::ImageFormat::Png).expect("a png is written");
    let mut store = Store::open(&data.db_path()).expect("the store opens");
    let blobs = BlobDir::new(data.path().join("blobs"));
    let id = store.create_file_from_bytes(&blobs, "picture.png", "image/png", &png).expect("a cached file");
    let text = format!("before\n\n![picture.png|320](/api/files/{id}/content)\n\nafter\n");
    store
        .create_note(&NoteWrite { title: Some(TITLE.to_owned()), ..NoteWrite::content(text) })
        .expect("a note is created");
    data
}

fn position(haystack: &[u8], needle: &[u8]) -> Option<usize> {
    haystack.windows(needle.len()).position(|window| window == needle)
}

/// Waits until the app has written `needle`; returns everything written so far.
fn wait_for_bytes(session: &Session, what: &str, needle: &[u8]) -> Vec<u8> {
    let deadline = Instant::now() + Duration::from_secs(20);
    loop {
        let raw = session.raw();
        if position(&raw, needle).is_some() {
            return raw;
        }
        assert!(
            Instant::now() < deadline,
            "timed out waiting for {what}; the screen was:\n{}",
            session.screen()
        );
        std::thread::sleep(Duration::from_millis(10));
    }
}

fn keep(name: &str, raw: &[u8]) {
    if let Some(dir) = std::env::var_os("RAVEN_TUI_EVIDENCE_DIR").map(PathBuf::from) {
        std::fs::create_dir_all(&dir).expect("the evidence dir can be made");
        std::fs::write(dir.join(format!("{name}.raw")), raw).expect("the evidence is written");
    }
}

fn quit(mut session: Session) {
    session.quit();
    assert_eq!(session.wait_exit(), 0);
}

/// What `state.json` kept about the terminal named `id`.
fn kept(data: &TempData, id: &str) -> serde_json::Value {
    let settings = State::load(&data.path().join("state.json")).expect("state.json is read");
    settings.get("twozero.tui.graphics").and_then(|cache| cache.get(id)).cloned().unwrap_or_default()
}

/// Starts the app as a terminal with this environment, answers its questions with `answer`
/// once they are asked, opens the note and returns the session once `picture` has been written.
fn show(data: &TempData, env: &[(&str, &str)], answer: &str, picture: &[u8]) -> (Session, Vec<u8>) {
    let mut env = env.to_vec();
    env.push(("RAVEN_TUI_IMAGES", "auto"));
    let mut session = start_with(data, 100, 30, &env);
    session.wait_for_text(TITLE);
    wait_for_bytes(&session, "the question about graphics", ASKED);
    session.send(answer);
    session.send(keys::ENTER);
    session.wait_for_text("before");
    let raw = wait_for_bytes(&session, "the picture", picture);
    (session, raw)
}

#[test]
fn kitty_gets_the_kitty_graphics_protocol_and_is_not_asked_twice() {
    let data = data_with_picture();
    let env = [("TERM", "xterm-kitty")];
    let answer = format!("\x1b_Gi=31;OK\x1b\\{CELL_ANSWER}\x1b[?62;c");
    // A transmission: an APC `G` command that carries the pixels (`a=T`), placed by Unicode
    // placeholders (U+10EEEE) in the cells of the picture.
    let (session, raw) = show(&data, &env, &answer, "\u{10EEEE}".as_bytes());
    keep("kitty", &raw);
    assert!(position(&raw, KITTY_ASKED).is_some(), "a kitty terminal is asked the kitty question");
    let sent =
        position(&raw, b"\x1b_Gq=2,").or_else(|| position(&raw, b"\x1b_Gi=")).expect("a graphics command");
    let command = String::from_utf8_lossy(&raw[sent..(sent + 80).min(raw.len())]).into_owned();
    assert!(command.contains("a=T") && command.contains("U=1"), "{command:?}");
    assert!(raw.windows(2).filter(|window| window == b"\x1b\\").count() >= 1);
    // Neither of the other protocols is written.
    assert!(position(&raw, b"\x1b]1337;File=").is_none());
    assert!(position(&raw, b"\x1bPq").is_none());
    quit(session);
    assert_eq!(
        kept(&data, "xterm-kitty"),
        serde_json::json!({ "protocol": "kitty", "cell": [10, 20], "textSizing": false })
    );

    // The next launch in the same terminal asks nothing and draws the same way.
    let mut session = start_with(&data, 100, 30, &[("TERM", "xterm-kitty"), ("RAVEN_TUI_IMAGES", "auto")]);
    session.wait_for_text(TITLE);
    session.send(keys::ENTER);
    session.wait_for_text("before");
    let raw = wait_for_bytes(&session, "the picture", "\u{10EEEE}".as_bytes());
    assert!(position(&raw, ASKED).is_none(), "the answer was kept: nothing is asked");
    assert!(position(&raw, KITTY_ASKED).is_none());
    quit(session);
}

#[test]
fn iterm2_gets_inline_images() {
    let data = data_with_picture();
    let env = [("TERM_PROGRAM", "iTerm.app")];
    // iTerm2 says it has sixel too; its own protocol is the one used.
    let answer = format!("{CELL_ANSWER}\x1b[?62;4c");
    let (session, raw) = show(&data, &env, &answer, b"\x1b]1337;File=inline=1");
    keep("iterm2", &raw);
    assert!(position(&raw, KITTY_ASKED).is_none(), "iTerm2 is not asked the kitty question");
    let at = position(&raw, b"\x1b]1337;File=inline=1").expect("an inline image");
    let head = String::from_utf8_lossy(&raw[at..(at + 120).min(raw.len())]).into_owned();
    assert!(head.contains("size=") && head.contains("width=") && head.contains("height="), "{head:?}");
    // The payload is a base64 picture, ended by BEL.
    let colon = position(&raw[at..], b":").expect("the payload starts") + at;
    assert!(position(&raw[colon..], b"\x07").is_some());
    assert!(position(&raw, "\u{10EEEE}".as_bytes()).is_none());
    quit(session);
    assert_eq!(
        kept(&data, "iTerm.app/xterm-256color"),
        serde_json::json!({ "protocol": "iterm2", "cell": [10, 20], "textSizing": false })
    );
}

#[test]
fn a_sixel_terminal_gets_sixel() {
    let data = data_with_picture();
    // The fourth device attribute is sixel.
    let answer = format!("{CELL_ANSWER}\x1b[?62;4;22c");
    let (session, raw) = show(&data, &[], &answer, b"\x1bP");
    // A device control string that starts sixel data (`q`), with raster attributes and a
    // colour register, ended by ST.
    let raw = {
        let _ = raw;
        wait_for_bytes(&session, "the end of the sixel data", b"#0;2;")
    };
    keep("sixel", &raw);
    let at = position(&raw, b"\x1bP").expect("a device control string");
    let head = String::from_utf8_lossy(&raw[at..(at + 40).min(raw.len())]).into_owned();
    assert!(head.contains('q') && head.contains("\"1;1;"), "{head:?}");
    assert!(position(&raw[at..], b"\x1b\\").is_some(), "the sixel data ends");
    assert!(position(&raw, b"\x1b]1337;File=").is_none());
    assert!(position(&raw, "\u{10EEEE}".as_bytes()).is_none());
    quit(session);
    assert_eq!(
        kept(&data, "xterm-256color"),
        serde_json::json!({ "protocol": "sixel", "cell": [10, 20], "textSizing": false })
    );
}

#[test]
fn a_silent_terminal_is_asked_after_the_first_frame_and_gets_half_blocks() {
    let data = data_with_picture();
    let stats = data.path().join("stats.json");
    let stats_path = stats.to_string_lossy().into_owned();
    let mut session =
        start_with(&data, 100, 30, &[("RAVEN_TUI_IMAGES", "auto"), ("RAVEN_TUI_STATS_FILE", &stats_path)]);
    session.wait_for_text(TITLE);
    // Keys typed while the app waits for answers that never come are not lost.
    session.send(keys::ENTER);
    session.wait_for_text("before");
    let raw = wait_for_bytes(&session, "the question about graphics", ASKED);
    // The question comes after the first frame (the app's name is in its footer, before the
    // store has listed a note): the frame did not wait for it. The frames after it — the
    // list, the note — are drawn while the answers are still awaited.
    let frame = position(&raw, b"raven").expect("the first frame");
    let asked = position(&raw, ASKED).expect("the question");
    assert!(frame < asked, "the first frame ({frame}) is written before the question ({asked})");
    assert_eq!(raw.windows(ASKED.len()).filter(|window| *window == ASKED).count(), 1, "asked once");
    assert!(position(&raw, KITTY_ASKED).is_none(), "an unknown terminal is not asked the kitty question");
    // Half-blocks: block characters in 24-bit colours, and no graphics protocol.
    let raw = wait_for_bytes(&session, "the picture", "▄".as_bytes());
    keep("halfblocks", &raw);
    // Half-blocks are cells, so the emulator's screen shows the picture: kept as a page.
    if let Some(dir) = std::env::var_os("RAVEN_TUI_EVIDENCE_DIR").map(PathBuf::from) {
        std::fs::write(dir.join("halfblocks.html"), session.html()).expect("the evidence is written");
    }
    assert!(position(&raw, b"38;2;").is_some() && position(&raw, b"48;2;").is_some());
    for protocol in [&b"\x1b_G"[..], b"\x1b]1337;File=", b"\x1bPq"] {
        assert!(position(&raw, protocol).is_none());
    }
    quit(session);
    // The silence is kept too: this terminal is not waited on again.
    assert_eq!(
        kept(&data, "xterm-256color"),
        serde_json::json!({ "protocol": "halfblocks", "cell": [8, 16], "textSizing": false })
    );
    let timings: serde_json::Value =
        serde_json::from_str(&std::fs::read_to_string(&stats).expect("the stats file")).expect("json");
    let first = timings["firstFrameMs"].as_f64().expect("the first frame was timed");
    println!("first frame with an unanswered probe: {first:.1} ms");
    if let Some(dir) = std::env::var_os("RAVEN_TUI_EVIDENCE_DIR").map(PathBuf::from) {
        std::fs::write(dir.join("first-frame-silent-terminal.json"), timings.to_string()).expect("evidence");
    }
}

#[test]
fn images_can_be_forced_and_switched_off_from_the_environment() {
    let data = data_with_picture();
    // Forced to sixel in a terminal that was never asked.
    let mut session = start_with(&data, 100, 30, &[("RAVEN_TUI_IMAGES", "sixel")]);
    session.wait_for_text(TITLE);
    session.send(keys::ENTER);
    session.wait_for_text("before");
    let raw = wait_for_bytes(&session, "sixel data", b"\x1bP");
    assert!(position(&raw, ASKED).is_none(), "a forced mode asks nothing");
    quit(session);
    // Off: the card with the picture's size, and not one block.
    let mut session = start_with(&data, 100, 30, &[("RAVEN_TUI_IMAGES", "off")]);
    session.wait_for_text(TITLE);
    session.send(keys::ENTER);
    let screen = session.wait_for_text("picture.png · 64×32");
    assert!(!screen.contains('▀') && !screen.contains('▄'), "{screen}");
    quit(session);
}
