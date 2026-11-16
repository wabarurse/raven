//! The owner's 2026-11-16 report: "mouse-wheel scrolling breaks on pages with images; vim keys
//! scroll fine". On the real binary, as kitty (Unicode placeholders), iTerm2 and a sixel
//! terminal: the wheel scrolls a note past a picture, and the attachment viewer down a PDF page
//! taller than the screen, and what the terminal would show after every notch — its text and its
//! pixels, replayed by `raven_testkit::term::Screen` from the bytes the app wrote, graphics
//! escapes included — is exactly what the keys show: one notch is `3 Ctrl-E` in the note and
//! three rows (`j` is two) in the viewer. Nothing of a picture is left on rows it left, nothing
//! is drawn over the status rows, and no sixel runs past the last row (which would scroll a real
//! screen).
//!
//! With `RAVEN_TUI_EVIDENCE_DIR` set, each terminal's screens are written there as text and PNG
//! (`wheel/<terminal>-<page>-<step>.{txt,png}`).

use std::io::Cursor;
use std::path::PathBuf;
use std::time::{Duration, Instant};

use image::{Rgba, RgbaImage};
use raven_store::{BlobDir, NoteWrite, Store};
use raven_testkit::TempData;
use raven_testkit::graphics::mean_difference;
use raven_testkit::pty::Session;
use raven_testkit::term::Screen;

use crate::{keys, start_with};

const COLS: u16 = 80;
const ROWS: u16 = 30;
const CELL: (u16, u16) = (10, 20);
const CELL_ANSWER: &str = "\x1b[6;20;10t";
/// Lines of text above the picture: it starts below the fold.
const ABOVE: usize = 20;
const WHEEL_DOWN: &str = "\x1b[<65;20;10M";
const WHEEL_UP: &str = "\x1b[<64;20;10M";

struct Terminal {
    name: &'static str,
    env: &'static [(&'static str, &'static str)],
    answer: String,
}

fn terminals() -> Vec<Terminal> {
    vec![
        Terminal {
            name: "kitty",
            env: &[("TERM", "xterm-kitty"), ("KITTY_WINDOW_ID", "1")],
            answer: format!("\x1b_Gi=31;OK\x1b\\{CELL_ANSWER}\x1b[?62;c"),
        },
        Terminal {
            name: "iterm2",
            env: &[("TERM_PROGRAM", "iTerm.app"), ("LC_TERMINAL", "iTerm2")],
            answer: format!("{CELL_ANSWER}\x1b[?62;4c"),
        },
        Terminal { name: "sixel", env: &[("TERM", "foot")], answer: format!("{CELL_ANSWER}\x1b[?62;4;22c") },
    ]
}

/// 240×120: red, green / blue, yellow quarters.
fn quarters() -> RgbaImage {
    RgbaImage::from_fn(240, 120, |x, y| match (x < 120, y < 60) {
        (true, true) => Rgba([220, 40, 40, 255]),
        (false, true) => Rgba([40, 180, 80, 255]),
        (true, false) => Rgba([40, 80, 220, 255]),
        (false, false) => Rgba([230, 200, 40, 255]),
    })
}

/// A note: `ABOVE` lines, the picture, 80 lines, a 3-page PDF (out of the note test's reach).
/// Returns the PDF's line.
fn setup() -> (TempData, usize) {
    let data = TempData::new();
    let mut store = Store::open(&data.db_path()).expect("the store opens");
    let blobs = BlobDir::new(data.path().join("blobs"));
    let mut png = Vec::new();
    quarters().write_to(&mut Cursor::new(&mut png), image::ImageFormat::Png).expect("png");
    let picture = store.create_file_from_bytes(&blobs, "quarters.png", "image/png", &png).expect("cached");
    let pdf = store
        .create_file_from_bytes(&blobs, "pages.pdf", "application/pdf", &raven_pages::fixture::pdf(3))
        .expect("cached");
    let mut text: String = (1..=ABOVE).map(|n| format!("above {n}\n")).collect();
    text.push_str(&format!("![quarters.png](/api/files/{picture}/content)\n"));
    text.extend((1..=80).map(|n| format!("below {n}\n")));
    let pdf_line = ABOVE + 81;
    text.push_str(&format!(
        "![\u{1f4c4} pages.pdf](/api/files/{pdf}/content \"open:/api/files/{pdf}/content\")\n"
    ));
    store
        .create_note(&NoteWrite { title: Some("pictures".to_owned()), ..NoteWrite::content(text) })
        .expect("a note");
    (data, pdf_line)
}

/// The screen's text with file ids masked (the two runs' files have their own).
fn masked(screen: &Screen) -> String {
    let text = screen.text();
    let mut out = String::with_capacity(text.len());
    let mut rest = text.as_str();
    while let Some(at) = rest.find("/api/files/") {
        let (head, tail) = rest.split_at(at + "/api/files/".len());
        out.push_str(head);
        out.push_str("<id>");
        rest = tail.trim_start_matches(|c: char| c.is_ascii_hexdigit() || c == '-');
    }
    out.push_str(rest);
    out
}

/// Waits until the app has written nothing for a while: the frame of the last input is out.
fn settle(session: &Session) {
    let deadline = Instant::now() + Duration::from_secs(20);
    let mut len = session.raw().len();
    let mut quiet_since = Instant::now();
    while quiet_since.elapsed() < Duration::from_millis(150) {
        assert!(Instant::now() < deadline, "the app never went quiet");
        std::thread::sleep(Duration::from_millis(20));
        let now = session.raw().len();
        if now != len {
            len = now;
            quiet_since = Instant::now();
        }
    }
}

fn screen(session: &Session) -> Screen {
    Screen::replay(COLS, ROWS, CELL, &session.raw())
}

/// The app in `terminal`, its graphics question answered, the note open at the top.
fn open(terminal: &Terminal, data: &TempData) -> Session {
    let mut env: Vec<(&str, &str)> = terminal.env.to_vec();
    env.push(("RAVEN_TUI_IMAGES", "auto"));
    let mut session = start_with(data, COLS, ROWS, &env);
    session.wait_for_text("pictures");
    let deadline = Instant::now() + Duration::from_secs(20);
    while !session.raw().windows(3).any(|w| w == b"\x1b[c") {
        assert!(Instant::now() < deadline, "{}: never asked about graphics", terminal.name);
        std::thread::sleep(Duration::from_millis(10));
    }
    session.send(&terminal.answer);
    settle(&session);
    // Enter opens the note; under a loaded machine the first one can land while the answers are
    // still being read (and be dropped with them), so it is sent again until the note is open.
    let deadline = Instant::now() + Duration::from_secs(20);
    while !session.screen().contains("above 1") {
        assert!(Instant::now() < deadline, "{}: the note never opened:\n{}", terminal.name, session.screen());
        if session.screen().contains("▌ \u{f023} pictures") {
            session.send(keys::ENTER);
        }
        // Long enough for an Enter that was taken to have opened the note.
        let sent = Instant::now();
        while sent.elapsed() < Duration::from_millis(2000) && !session.screen().contains("above 1") {
            std::thread::sleep(Duration::from_millis(50));
        }
    }
    settle(&session);
    settle(&session);
    session
}

fn evidence(terminal: &str, page: &str, step: usize, screen: &Screen) {
    if let Some(dir) = std::env::var_os("RAVEN_TUI_EVIDENCE_DIR").map(|dir| PathBuf::from(dir).join("wheel"))
    {
        std::fs::create_dir_all(&dir).expect("the evidence dir can be made");
        let stem = format!("{terminal}-{page}-{step:02}");
        std::fs::write(dir.join(format!("{stem}.txt")), screen.text()).expect("written");
        let mut shown = screen.pixels();
        for px in shown.pixels_mut() {
            if px[3] == 0 {
                *px = Rgba([24, 24, 24, 255]);
            }
        }
        shown.save(dir.join(format!("{stem}.png"))).expect("written");
    }
}

/// The text row of `needle` on the replayed screen.
fn row_of(screen: &Screen, needle: &str) -> Option<u32> {
    (0..u32::from(ROWS)).find(|row| screen.row_text(*row).contains(needle))
}

/// Every row with picture pixels is a row of the picture: one run, right under the line of
/// its embed (`![quarters…` is the line above when the caret is elsewhere: the card `▣`).
fn assert_picture_in_place(name: &str, step: usize, screen: &Screen) {
    let rows = screen.picture_rows();
    assert!(!screen.overflowed, "{name} step {step}: a sixel ran past the last row");
    let Some((&first, &last)) = rows.first().zip(rows.last()) else { return };
    assert_eq!(rows.len() as u32, last - first + 1, "{name} step {step}: the picture is one run: {rows:?}");
    // Never on the header (rows 0–1) or the status and command rows.
    assert!(
        first >= 2 && last < u32::from(ROWS) - 3,
        "{name} step {step}: picture rows {rows:?}:\n{}",
        screen.text()
    );
    // What shows is the top of the picture at the text's width (it leaves by whole lines, so
    // it is only ever cut at the bottom of the page), exactly as the source scaled.
    let got = screen.picture_in_rows(first, last + 1).expect("pixels");
    let full = image::imageops::resize(
        &quarters(),
        got.width(),
        got.width() / 2,
        image::imageops::FilterType::Triangle,
    );
    let want =
        image::imageops::crop_imm(&full, 0, 0, got.width(), got.height().min(full.height())).to_image();
    let off = mean_difference(&got, &want);
    assert!(off < 6.0, "{name} step {step}: the picture is {off:.1} off its source");
}

/// Notches of the wheel against `3 Ctrl-E` / `3 Ctrl-Y` in a second run: the same screens.
fn note(terminal: &Terminal) {
    let name = terminal.name;
    let (data_wheel, _) = setup();
    let (data_keys, _) = setup();
    let mut wheel = open(terminal, &data_wheel);
    let mut keys_run = open(terminal, &data_keys);
    let steps: Vec<(&str, &str)> = std::iter::repeat_n((WHEEL_DOWN, "3\x05"), 12)
        .chain(std::iter::repeat_n((WHEEL_UP, "3\x19"), 12))
        .collect();
    let mut saw_whole = false;
    let mut saw_cut = false;
    let mut saw_gone_after = false;
    for (step, (notch, keys)) in steps.iter().enumerate() {
        wheel.send(notch);
        keys_run.send(keys);
        settle(&wheel);
        settle(&keys_run);
        let (by_wheel, by_keys) = (screen(&wheel), screen(&keys_run));
        evidence(name, "note", step, &by_wheel);
        assert_eq!(
            masked(&by_wheel),
            masked(&by_keys),
            "{name} step {step}: the wheel's screen is the keys'"
        );
        assert!(
            by_wheel.pixels() == by_keys.pixels(),
            "{name} step {step}: the wheel's pixels are the keys' (rows {:?} vs {:?})",
            by_wheel.picture_rows(),
            by_keys.picture_rows()
        );
        assert_picture_in_place(name, step, &by_wheel);
        let rows = by_wheel.picture_rows().len();
        saw_whole |= rows >= 10;
        saw_cut |= (1..10).contains(&rows) && row_of(&by_wheel, "below 1").is_none();
        saw_gone_after |= rows == 0 && row_of(&by_wheel, "above").is_none();
    }
    assert!(saw_cut, "{name}: the picture came in cut at the bottom of the page");
    assert!(saw_whole, "{name}: the picture was on screen whole");
    assert!(saw_gone_after, "{name}: the wheel scrolled past the picture");
    // Back at the top, as it opened.
    assert!(
        row_of(&screen(&wheel), "above 1").is_some(),
        "{name}: back at the top:\n{}",
        screen(&wheel).text()
    );
    wheel.send(":qa\r");
    keys_run.send(":qa\r");
    assert_eq!(wheel.wait_exit(), 0);
    assert_eq!(keys_run.wait_exit(), 0);
}

/// The viewer on the PDF (taller than the screen at fit width): two notches against `jjj`
/// (six rows either way), four times down the first page (not to its end: there the wheel and
/// `j` turn the page after different numbers of rows) and back to its top.
fn viewer(terminal: &Terminal) -> Vec<RgbaImage> {
    let name = terminal.name;
    let (data_wheel, pdf_line) = setup();
    let (data_keys, _) = setup();
    let mut wheel = open(terminal, &data_wheel);
    let mut keys_run = open(terminal, &data_keys);
    for session in [&mut wheel, &mut keys_run] {
        session.send(&format!("{}G", pdf_line + 1));
        settle(session);
        session.send("\x1bo");
        session.wait_for_text("page 1 / 3");
        settle(session);
    }
    let mut shots = Vec::new();
    for step in 0..8 {
        let (notch, keys) = if step < 4 { (WHEEL_DOWN, "jjj") } else { (WHEEL_UP, "kkk") };
        wheel.send(notch);
        settle(&wheel);
        wheel.send(notch);
        keys_run.send(keys);
        settle(&wheel);
        settle(&keys_run);
        let (by_wheel, by_keys) = (screen(&wheel), screen(&keys_run));
        evidence(name, "viewer", step, &by_wheel);
        assert_eq!(
            by_wheel.text(),
            by_keys.text(),
            "{name} viewer step {step}: the wheel's screen is the keys'"
        );
        if by_wheel.pixels() != by_keys.pixels() {
            evidence(name, "viewer-keys", step, &by_keys);
            panic!(
                "{name} viewer step {step}: the wheel's pixels are the keys' ({:?} vs {:?})",
                by_wheel.picture_rows(),
                by_keys.picture_rows()
            );
        }
        let rows = by_wheel.picture_rows();
        assert!(!by_wheel.overflowed, "{name} viewer step {step}: a sixel ran past the last row");
        // The page fills the body (rows 2 to 26) and nothing else: not the header, the rule
        // under the body or the status and command rows.
        assert_eq!(rows.first(), Some(&2), "{name} viewer step {step}: {rows:?}");
        assert!(
            rows.last().is_some_and(|last| *last <= u32::from(ROWS) - 4),
            "{name} viewer step {step}: the page reaches the status rows: {rows:?}\n{}",
            by_wheel.text()
        );
        shots.push(by_wheel.picture_in_rows(2, u32::from(ROWS) - 3).expect("the page's pixels"));
    }
    wheel.send("\x1b");
    keys_run.send("\x1b");
    settle(&wheel);
    settle(&keys_run);
    wheel.send(":qa\r");
    keys_run.send(":qa\r");
    assert_eq!(wheel.wait_exit(), 0);
    assert_eq!(keys_run.wait_exit(), 0);
    shots
}

#[cfg(unix)]
#[test]
fn the_wheel_scrolls_past_a_picture_as_ctrl_e_does_in_kitty_iterm2_and_sixel() {
    for terminal in terminals() {
        note(&terminal);
    }
}

#[cfg(unix)]
#[test]
fn the_wheel_scrolls_a_tall_pdf_page_in_the_viewer_as_j_does_and_every_protocol_shows_the_same() {
    let mut shots = Vec::new();
    for terminal in terminals() {
        shots.push((terminal.name, viewer(&terminal)));
    }
    // Kitty crops by placeholders, iTerm2 by rows, sixel by bands: the same page rows either
    // way (sixel's palette and its six-pixel bands aside).
    let (_, kitty) = &shots[0];
    for (name, other) in &shots[1..] {
        for (step, (a, b)) in kitty.iter().zip(other).enumerate() {
            let off = mean_difference(b, a);
            let limit = if *name == "sixel" { 12.0 } else { 0.5 };
            assert!(off < limit, "{name} viewer step {step}: {off:.1} off what kitty shows");
        }
    }
}
