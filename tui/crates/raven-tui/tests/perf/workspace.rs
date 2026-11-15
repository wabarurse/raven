//! The page shell at 5 000 notes (phase 5, v2 V3): what the list page costs on the UI thread.
//! The list is ordered when a new snapshot arrives (not while drawing); the `/` search runs on
//! the index thread and ⌥Space search filters titles only.

use std::sync::Arc;
use std::time::Instant;

use crossterm::event::{KeyCode, KeyEvent, KeyModifiers};
use ratatui::Terminal;
use ratatui::backend::TestBackend;
use raven_core::Note;
use raven_core::time::iso_from_millis;
use raven_tui::index_worker::{self, Worker};
use raven_tui::shell::Popup;
use raven_tui::theme::Theme;
use raven_tui::{App, Command, Event, StoreEvent};

use crate::{HEADROOM, Timings, ms, release_only};

const NOTES: usize = 5000;
const SIZE: (u16, u16) = (200, 60);
/// The app clock's zero: 2026-11-13T00:00:00Z.
const NOW: i64 = 1_794_528_000_000;
const DAY: i64 = 86_400_000;

/// 5 000 notes edited over the last three years (some forty date groups), one in fifty bookmarked.
fn notes() -> Arc<Vec<Note>> {
    let words = ["river", "garden", "library", "mountain", "harbour", "meadow", "orchard", "station"];
    Arc::new(
        (0..NOTES)
            .map(|n| {
                let updated = NOW - (n as i64 * 1_095 * DAY) / NOTES as i64 - (n as i64 % 7) * 3_600_000;
                Note {
                    id: format!("note-{n:05}"),
                    title: format!("{} {} {n:04}", words[n % words.len()], words[(n / 8) % words.len()]),
                    content: format!("# {n}\n\nSome text about the {}.\n", words[n % words.len()]),
                    is_bookmarked: n % 50 == 0,
                    is_public: false,
                    created_at: iso_from_millis(updated - (n as i64 % 400) * DAY),
                    updated_at: iso_from_millis(updated),
                }
            })
            .collect(),
    )
}

struct Bench {
    app: App,
    worker: Worker,
    terminal: Terminal<TestBackend>,
}

impl Bench {
    fn new() -> Self {
        let mut app = App::new(Theme::truecolor(), SIZE);
        app.shell.clock.wall_base = NOW;
        let terminal = Terminal::new(TestBackend::new(SIZE.0, SIZE.1)).expect("a test terminal");
        let mut bench = Self { app, worker: Worker::new(), terminal };
        bench.event(Event::Store(StoreEvent::Notes(notes())));
        bench.draw();
        bench
    }

    /// One event, with the index thread's answers fed straight back (so a figure that includes
    /// the quick switcher includes the ranking, which the app itself never waits for).
    fn event(&mut self, event: Event) {
        let mut queue: std::collections::VecDeque<Command> = self.app.update(event, 0).into();
        while let Some(command) = queue.pop_front() {
            if let Command::Index(request) = command {
                let answer = index_worker::answer(&mut self.worker, request);
                queue.extend(self.app.update(answer, 0));
            }
        }
    }

    fn key(&mut self, code: KeyCode, modifiers: KeyModifiers) {
        self.event(Event::Key(KeyEvent::new(code, modifiers)));
    }

    fn draw(&mut self) {
        let app = &mut self.app;
        self.terminal.draw(|frame| app.view(frame)).expect("a frame is drawn");
    }

    /// Times `step` followed by the frame it asks for.
    fn timed(&mut self, mut step: impl FnMut(&mut Self)) -> f64 {
        let began = Instant::now();
        step(self);
        self.draw();
        ms(began.elapsed())
    }
}

fn line(what: &str, timings: &Timings, budget: &str) {
    println!(
        "  {what:<58} median {:>6.3} ms, p99 {:>6.3} ms, worst {:>6.3} ms   (budget {budget})",
        timings.median(),
        timings.percentile(0.99),
        timings.worst()
    );
}

#[test]
#[ignore = "perf: npm run test:tui:perf"]
fn the_list_page_with_5_000_notes() {
    release_only();
    let list = notes();
    println!("list page, {NOTES} notes, {}x{} (UI thread: event, then the frame):", SIZE.0, SIZE.1);

    // A new snapshot of the list: newest first (v2: no sort menu, no date groups).
    let mut app = App::new(Theme::truecolor(), SIZE);
    app.shell.clock.wall_base = NOW;
    let samples = (0..40)
        .map(|_| {
            let began = Instant::now();
            std::hint::black_box(app.update(Event::Store(StoreEvent::Notes(list.clone())), 0));
            ms(began.elapsed())
        })
        .collect();
    let timings = Timings::of(samples);
    line(&format!("a new note list, newest first ({} rows)", app.list_len()), &timings, "4 ms");
    let worst = timings.median();

    let mut bench = Bench::new();
    assert_eq!(bench.app.list_len(), NOTES, "every note is a row");
    let frames = Timings::of((0..300).map(|_| bench.timed(|_| {})).collect());
    line("a full frame", &frames, "2 ms average");
    let walk = Timings::of(
        (0..2000)
            .map(|n| {
                let (code, modifiers) = match n % 500 {
                    0..400 => (KeyCode::Char('j'), KeyModifiers::NONE),
                    _ => (KeyCode::Char('d'), KeyModifiers::CONTROL),
                };
                bench.timed(|bench| bench.key(code, modifiers))
            })
            .collect(),
    );
    line("j and ctrl-d down the list", &walk, "4 ms p99");
    // `/` search as you type, the index thread's answer included.
    let mut samples = Vec::new();
    for _ in 0..20 {
        samples.push(bench.timed(|bench| bench.key(KeyCode::Char('/'), KeyModifiers::NONE)));
        for c in "garden".chars() {
            samples.push(bench.timed(|bench| bench.key(KeyCode::Char(c), KeyModifiers::NONE)));
        }
        bench.key(KeyCode::Esc, KeyModifiers::NONE);
    }
    let filter = Timings::of(samples);
    line("/ search, typing \"garden\" (with the search)", &filter, "30 ms");
    // notes ↔ hnotes.
    let toggle = Timings::of(
        (0..90).map(|_| bench.timed(|bench| bench.key(KeyCode::Tab, KeyModifiers::NONE))).collect(),
    );
    line("tab: notes ↔ hnotes", &toggle, "4 ms p99");

    assert!(worst <= 4.0 * HEADROOM, "a new list takes {worst:.3} ms");
    assert!(frames.average() <= 2.0 * HEADROOM);
    assert!(filter.median() <= 30.0 * HEADROOM);
    for timings in [&walk, &toggle] {
        assert!(timings.percentile(0.99) <= 4.0 * HEADROOM);
    }
}
#[test]
#[ignore = "perf: npm run test:tui:perf"]
fn the_search_popup_with_5_000_notes() {
    release_only();
    let mut bench = Bench::new();
    println!("popups, {NOTES} notes, {}x{} (key, the answer, then the frame):", SIZE.0, SIZE.1);

    let mut samples = Vec::new();
    for _ in 0..30 {
        samples.push(bench.timed(|bench| bench.key(KeyCode::Char(' '), KeyModifiers::ALT)));
        assert!(matches!(bench.app.shell.popup, Some(Popup::Spotlight(_))));
        for c in "mountain 12".chars() {
            samples.push(bench.timed(|bench| bench.key(KeyCode::Char(c), KeyModifiers::NONE)));
        }
        bench.key(KeyCode::Esc, KeyModifiers::NONE);
    }
    let spotlight = Timings::of(samples);
    line("⌥space search: open, type \"mountain 12\" (5 000 titles)", &spotlight, "4 ms p99");

    assert!(spotlight.percentile(0.99) <= 4.0 * HEADROOM);
}
