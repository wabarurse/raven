//! The budgets of plan §2, measured. Ignored in the normal run — the figures only mean something
//! in a release build on a quiet machine: `npm run test:tui:perf`.
//!
//! Each test prints what it measured and fails at five times the target (plan §5), so a slow
//! CI machine does not fail it but a regression of the order the budget cares about does.

#[path = "../support/mod.rs"]
mod support;

mod attachments;
mod blocks;
mod budgets;
mod graph;
mod knowledge;
mod pages;
mod workspace;

use std::time::{Duration, Instant};

use crossterm::event::{KeyCode, KeyModifiers};
use raven_store::{NoteWrite, Store};
use raven_testkit::TempData;
use raven_testkit::pty::Session;
use support::Harness;

const HEADROOM: f64 = 5.0;
const BIN: &str = env!("CARGO_BIN_EXE_raven-tui");

fn release_only() {
    if cfg!(debug_assertions) {
        panic!("the budgets are for a release build: npm run test:tui:perf");
    }
}

struct Timings(Vec<f64>);

impl Timings {
    fn of(mut samples: Vec<f64>) -> Self {
        samples.sort_by(f64::total_cmp);
        Self(samples)
    }
    fn average(&self) -> f64 {
        self.0.iter().sum::<f64>() / self.0.len() as f64
    }
    fn percentile(&self, p: f64) -> f64 {
        let at = ((self.0.len() as f64 * p).ceil() as usize).clamp(1, self.0.len()) - 1;
        self.0[at]
    }
    fn median(&self) -> f64 {
        self.percentile(0.5)
    }
    fn worst(&self) -> f64 {
        self.0[self.0.len() - 1]
    }
}

fn ms(duration: Duration) -> f64 {
    duration.as_secs_f64() * 1000.0
}

/// A note of `lines` lines shaped like real notes: headings, prose that wraps, lists, code.
fn long_note(lines: usize) -> String {
    let mut text = String::new();
    for n in 0..lines {
        let line = match n % 12 {
            0 => format!("## section {n}"),
            1 | 7 => String::new(),
            2..=4 => format!(
                "Line {n} is prose with a [[wiki link]] and **bold** words, long enough to wrap at most \
                 widths because that is what the wrap cache has to cope with — 日本語 too."
            ),
            5 | 6 => format!("- [ ] item {n} with `code`"),
            8 => "```rust".to_owned(),
            9 => format!("let x{n} = {n};"),
            10 => "```".to_owned(),
            _ => format!("short line {n}"),
        };
        text.push_str(&line);
        text.push('\n');
    }
    text
}

#[test]
#[ignore = "perf: npm run test:tui:perf"]
fn keystroke_to_frame_in_a_10_000_line_note() {
    release_only();
    let text = long_note(10_000);
    let mut harness = Harness::with_notes(200, 60, &[("long", &text)]);
    harness.open("long");
    // Work in the middle of the note, where an edit has the most on both sides of it.
    for _ in 0..90 {
        harness.key(KeyCode::PageDown);
    }
    // Typing is Insert mode (v2 V5's vim editor).
    harness.vim("i");
    harness.draw();

    let mut samples = Vec::new();
    let keys = "the quick brown fox jumps over the lazy dog ";
    for (n, c) in keys.chars().cycle().take(3000).enumerate() {
        harness.now += 40;
        let began = Instant::now();
        match n % 97 {
            // Now and then a line break, a deletion and a move, as in real typing.
            96 => harness.key(KeyCode::Enter),
            95 => harness.key(KeyCode::Backspace),
            94 => harness.chord(KeyCode::Left, KeyModifiers::CONTROL),
            _ => harness.key(KeyCode::Char(c)),
        }
        harness.draw();
        samples.push(ms(began.elapsed()));
    }
    assert_ne!(harness.text(), text, "the keys were typed into the note");
    let timings = Timings::of(samples);
    println!(
        "keystroke to frame, 10 000 lines, 200x60: average {:.3} ms, p99 {:.3} ms, worst {:.3} ms (budget 4 ms p99)",
        timings.average(),
        timings.percentile(0.99),
        timings.worst()
    );
    assert!(timings.percentile(0.99) <= 4.0 * HEADROOM);
}

#[test]
#[ignore = "perf: npm run test:tui:perf"]
fn a_full_frame_at_200x60() {
    release_only();
    let titles: Vec<String> = (0..1000).map(|n| format!("note number {n:04}")).collect();
    let text = long_note(2000);
    let mut notes: Vec<(&str, &str)> = titles.iter().map(|title| (title.as_str(), "body")).collect();
    notes.push(("long", &text));
    let mut harness = Harness::with_notes(200, 60, &notes);
    harness.open("long");
    harness.draw();

    let mut samples = Vec::new();
    for n in 0..2000 {
        // Scroll a page each time so every cell of the note changes and nothing is a no-op diff.
        harness.key(if n % 40 < 20 { KeyCode::PageDown } else { KeyCode::PageUp });
        let began = Instant::now();
        harness.draw();
        samples.push(ms(began.elapsed()));
    }
    let timings = Timings::of(samples);
    println!(
        "full frame, 200x60, 1 001 notes listed: average {:.3} ms, p99 {:.3} ms, worst {:.3} ms (budget 2 ms average)",
        timings.average(),
        timings.percentile(0.99),
        timings.worst()
    );
    assert!(timings.average() <= 2.0 * HEADROOM);
}

#[test]
#[ignore = "perf: npm run test:tui:perf"]
fn launch_to_first_frame_with_1_000_notes() {
    release_only();
    let data = TempData::new();
    {
        let mut store = Store::open(&data.db_path()).expect("the database opens");
        let body = long_note(40);
        for n in 0..1000 {
            let write =
                NoteWrite { title: Some(format!("note number {n:04}")), ..NoteWrite::content(&*body) };
            store.create_note(&write).expect("a note is created");
        }
    }
    let stats_path = data.path().join("stats.json");
    let stats_file = stats_path.to_string_lossy().into_owned();

    let (mut first, mut listed, mut seen) = (Vec::new(), Vec::new(), Vec::new());
    for _ in 0..15 {
        let spawned = Instant::now();
        let mut session = Session::spawn(BIN, &[], &data, 200, 60, &[("RAVEN_TUI_STATS_FILE", &stats_file)]);
        // From outside: the process is started until the list can be read off the terminal.
        while !session.screen().contains("note number 0999") {
            assert!(spawned.elapsed() < Duration::from_secs(10), "the list never appeared");
            std::thread::sleep(Duration::from_micros(200));
        }
        seen.push(ms(spawned.elapsed()));
        crate::quit(&mut session);
        assert_eq!(session.wait_exit(), 0);
        let stats: serde_json::Value =
            serde_json::from_str(&std::fs::read_to_string(&stats_path).expect("the stats were written"))
                .expect("the stats parse");
        first.push(stats["firstFrameMs"].as_f64().expect("a first frame"));
        listed.push(stats["firstListedFrameMs"].as_f64().expect("a frame with the list"));
    }
    let (first, listed, seen) = (Timings::of(first), Timings::of(listed), Timings::of(seen));
    println!(
        "launch, 1 000 notes, 200x60, 15 runs (budget 50 ms):\n  \
         main() to first frame:            median {:.2} ms, worst {:.2} ms\n  \
         main() to the frame with the list: median {:.2} ms, worst {:.2} ms\n  \
         spawn to list read off the pty:    median {:.2} ms, worst {:.2} ms",
        first.median(),
        first.worst(),
        listed.median(),
        listed.worst(),
        seen.median(),
        seen.worst()
    );
    assert!(listed.median() <= 50.0 * HEADROOM);
    assert!(seen.median() <= 50.0 * HEADROOM);
}

/// The same budget as the in-process frame test, but on the real binary writing to a real
/// pseudo-terminal: the time the app itself measures around each draw, escape bytes included.
#[test]
#[ignore = "perf: npm run test:tui:perf"]
fn frames_of_the_real_binary_typing_in_a_10_000_line_note() {
    release_only();
    let data = TempData::new();
    {
        let mut store = Store::open(&data.db_path()).expect("the database opens");
        let write = NoteWrite { title: Some("long".to_owned()), ..NoteWrite::content(&*long_note(10_000)) };
        store.create_note(&write).expect("a note is created");
    }
    let stats_path = data.path().join("stats.json");
    let stats_file = stats_path.to_string_lossy().into_owned();
    let mut session = Session::spawn(BIN, &[], &data, 200, 60, &[("RAVEN_TUI_STATS_FILE", &stats_file)]);
    session.wait_for_text("long");
    session.send("\r");
    session.wait_for_text("## section 0");
    // Insert mode: the keys below are typed text.
    session.send("i");
    session.wait_for_text("INSERT");
    for n in 0..400 {
        // One key at a time, spaced out, so each gets a frame of its own; a page now and then so
        // whole screens are redrawn too.
        session.send(if n % 20 == 19 { "\x1b[6~" } else { "x" });
        std::thread::sleep(Duration::from_millis(3));
    }
    crate::quit(&mut session);
    assert_eq!(session.wait_exit(), 0);
    let stats: serde_json::Value =
        serde_json::from_str(&std::fs::read_to_string(&stats_path).expect("the stats were written"))
            .expect("the stats parse");
    let frames = stats["frames"].as_f64().expect("a frame count");
    let average = stats["drawTotalMs"].as_f64().expect("a total") / frames;
    println!(
        "real binary in a pty, 10 000 lines, 200x60: {frames} frames, average {average:.3} ms, worst {:.3} ms (budget 2 ms average)",
        stats["drawMaxMs"].as_f64().expect("a worst frame")
    );
    assert!(frames >= 200.0, "the keys were drawn one frame at a time, not in a few batches");
    assert!(average <= 2.0 * HEADROOM);
}

#[test]
#[ignore = "perf: npm run test:tui:perf"]
fn the_release_binary_is_small() {
    release_only();
    let bytes = std::fs::metadata(BIN).expect("the binary exists").len();
    println!("release binary: {:.2} MB (budget 15 MB)", bytes as f64 / (1024.0 * 1024.0));
    assert!(bytes <= 15 * 1024 * 1024);
}

/// Times `step` (a key, then the frame it causes) `count` times.
fn keystrokes(harness: &mut Harness, count: usize, mut step: impl FnMut(&mut Harness, usize)) -> Timings {
    let mut samples = Vec::with_capacity(count);
    for n in 0..count {
        harness.now += 40;
        let began = Instant::now();
        step(harness, n);
        harness.draw();
        samples.push(ms(began.elapsed()));
    }
    Timings::of(samples)
}

fn report(what: &str, timings: &Timings) {
    println!(
        "  {what:<58} average {:.3} ms, p99 {:.3} ms, worst {:.3} ms",
        timings.average(),
        timings.percentile(0.99),
        timings.worst()
    );
}

/// What live preview adds to a keystroke (plan §6 P4: the keystroke budget on a 10 000-line
/// note, with live preview on): the line the caret leaves and the one it enters are laid out
/// again, a code block is re-highlighted from the edited line, a mode switch lays out the
/// screen afresh. None of it may depend on the length of the note.
#[test]
#[ignore = "perf: npm run test:tui:perf"]
fn live_preview_keystrokes_in_a_10_000_line_note() {
    release_only();
    let text = long_note(10_000);
    let mut harness = Harness::with_notes(200, 60, &[("long", &text)]);
    harness.open("long");
    for _ in 0..90 {
        harness.key(KeyCode::PageDown);
    }
    harness.draw();
    println!("live preview, 10 000 lines, 200x60, keystroke to frame (budget 4 ms p99):");

    // Up and down through rendered lines: each step shows one line's source and renders another.
    let moving = keystrokes(&mut harness, 3000, |harness, n| {
        harness.key(if n % 60 < 30 { KeyCode::Down } else { KeyCode::Up });
    });
    report("moving the caret a line (reveal one, render one)", &moving);

    // Typing into a wrapped paragraph full of markup (`A`: Insert mode at the line's end).
    let line_of = |harness: &Harness| {
        let editor = &harness.app.note.as_ref().expect("open").editor;
        editor.rope().char_to_line(editor.selection().head)
    };
    while line_of(&harness) % 12 != 3 {
        harness.key(KeyCode::Down);
    }
    harness.vim("A");
    let prose = keystrokes(&mut harness, 3000, |harness, n| {
        let keys = b"some **bold** and `code` words ";
        harness.key(KeyCode::Char(keys[n % keys.len()] as char));
    });
    report("typing in a wrapped paragraph with markup", &prose);
    harness.vim("<Esc>");

    // Typing inside a code block: the highlighter runs on every key.
    while line_of(&harness) % 12 != 9 {
        harness.key(KeyCode::Down);
    }
    harness.vim("A");
    let code = keystrokes(&mut harness, 3000, |harness, n| {
        let keys = b" let y = foo(1, \"two\"); // note\n";
        match keys[n % keys.len()] {
            b'\n' => harness.key(KeyCode::Enter),
            key => harness.key(KeyCode::Char(key as char)),
        }
    });
    report("typing in a code block (highlighted on every key)", &code);
    harness.vim("<Esc>");

    // `:set raw` / `:set noraw` in turn: every row on screen is laid out in another form (the
    // whole command line, about ten keys, is one sample).
    let modes = keystrokes(&mut harness, 600, |harness, n| {
        harness.ex(if n.is_multiple_of(2) { "set raw" } else { "set noraw" })
    });
    assert_eq!(harness.app.note.as_ref().expect("open").editor.mode(), raven_core::editor::Mode::Live);
    report("switching the mode (the whole screen laid out afresh)", &modes);

    // Edits that change what the rest of the note is: a comment or a fence opened in the
    // middle runs to the end of the note, so the scanner has 5 000 lines to look at again.
    harness.key(KeyCode::Down);
    while line_of(&harness) % 12 != 3 {
        harness.key(KeyCode::Down);
    }
    harness.chord(KeyCode::Home, KeyModifiers::NONE);
    let rescanned = |harness: &Harness| harness.app.note.as_ref().expect("open").editor.last_rescan();
    harness.paste("%%");
    assert!(rescanned(&harness) > 4000, "the comment runs to the end of the note");
    harness.ctrl('z');
    let structural = keystrokes(&mut harness, 400, |harness, n| match n % 4 {
        0 => harness.paste("%%"),
        2 => harness.paste("```\n"),
        _ => harness.ctrl('z'),
    });
    report("opening a comment or a fence above 5 000 lines, and undo", &structural);

    // Search (vim's `/`): `n` finds the next match through the whole note.
    harness.vim("/prose<CR>");
    let next = keystrokes(&mut harness, 300, |harness, _| harness.key(KeyCode::Char('n')));
    report("search next (n)", &next);

    // Select all (`ggVG`): every line holds part of the selection, so every line on screen is
    // source; Esc, a caret again.
    let select_all = keystrokes(&mut harness, 300, |harness, n| {
        if n % 2 == 0 { harness.vim("ggVG") } else { harness.key(KeyCode::Esc) }
    });
    report("select all, then a caret again", &select_all);

    for (what, timings) in [("moving", &moving), ("prose", &prose), ("code", &code), ("modes", &modes)] {
        assert!(timings.percentile(0.99) <= 4.0 * HEADROOM, "{what}");
    }
}

/// The frame budget with live preview on, in each mode, scrolling a page at a time so every
/// row is one that was not on screen before.
#[test]
#[ignore = "perf: npm run test:tui:perf"]
fn a_full_frame_in_each_mode() {
    release_only();
    let text = long_note(10_000);
    println!("full frame while paging through 10 000 lines, 200x60 (budget 2 ms average):");
    for (name, raw) in [("live preview", false), ("source mode", true)] {
        let mut harness = Harness::with_notes(200, 60, &[("long", &text)]);
        harness.open("long");
        if raw {
            harness.ex("set raw");
        }
        harness.draw();
        let mut samples = Vec::new();
        for n in 0..1500 {
            // Mostly new rows (laid out for the first time), then back over cached ones.
            harness.key(if n % 300 < 160 { KeyCode::PageDown } else { KeyCode::PageUp });
            let began = Instant::now();
            harness.draw();
            samples.push(ms(began.elapsed()));
        }
        let timings = Timings::of(samples);
        report(name, &timings);
        assert!(timings.average() <= 2.0 * HEADROOM, "{name}");
    }
}

/// Esc on its own (a lone ESC in one read is Esc, v2 §1.6): out of Insert mode, then `Q`:
/// back a page from the editor.
pub fn back(session: &mut raven_testkit::pty::Session) {
    session.send("\x1b");
    std::thread::sleep(std::time::Duration::from_millis(80));
    session.send("Q");
    std::thread::sleep(std::time::Duration::from_millis(80));
}

/// `:qa` from Normal mode: quits from any page (Ctrl-Q went with the desktop key map).
pub fn quit(session: &mut raven_testkit::pty::Session) {
    for _ in 0..2 {
        session.send("\x1b");
        std::thread::sleep(std::time::Duration::from_millis(80));
    }
    session.send(":qa\r");
}
