//! Phase 5 at 5 000 notes: what the workspace shell costs on the UI thread. The list is sorted
//! and folded into date groups when a new snapshot arrives (not while drawing); the quick
//! switcher's ranking stays on the index thread and the spotlight filters titles only.

use std::sync::Arc;
use std::time::Instant;

use crossterm::event::{KeyCode, KeyEvent, KeyModifiers};
use ratatui::Terminal;
use ratatui::backend::TestBackend;
use raven_core::Note;
use raven_core::time::iso_from_millis;
use raven_tui::index_worker::{self, Worker};
use raven_tui::screens::explorer::Sort;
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
        let mut app = App::new(Theme::truecolor(), Sort::default(), SIZE);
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
fn the_explorer_with_5_000_notes() {
    release_only();
    let list = notes();
    println!("explorer, {NOTES} notes, {}x{} (UI thread: event, then the frame):", SIZE.0, SIZE.1);

    // A new snapshot of the list: sorted, bookmarked first, folded into date groups.
    let mut worst: f64 = 0.0;
    for (sort, name) in [(Sort::Updated, "modified"), (Sort::Created, "created"), (Sort::Title, "file name")]
    {
        let mut app = App::new(Theme::truecolor(), sort, SIZE);
        app.shell.clock.wall_base = NOW;
        let samples = (0..40)
            .map(|_| {
                let began = Instant::now();
                std::hint::black_box(app.update(Event::Store(StoreEvent::Notes(list.clone())), 0));
                ms(began.elapsed())
            })
            .collect();
        let timings = Timings::of(samples);
        let rows = app.list_len();
        line(&format!("a new note list, sorted by {name} ({rows} rows)"), &timings, "4 ms");
        worst = worst.max(timings.median());
    }

    let mut bench = Bench::new();
    assert!(bench.app.list_len() > NOTES, "the notes and their date headings are listed");
    let frames = Timings::of((0..300).map(|_| bench.timed(|_| {})).collect());
    line("a full frame", &frames, "2 ms average");
    let walk = Timings::of(
        (0..2000)
            .map(|n| {
                let code = if n % 500 < 400 { KeyCode::Down } else { KeyCode::PageDown };
                bench.timed(|bench| bench.key(code, KeyModifiers::NONE))
            })
            .collect(),
    );
    line("arrow and page keys down the list", &walk, "4 ms p99");
    // Folding and unfolding the first date group.
    bench.key(KeyCode::Home, KeyModifiers::NONE);
    let fold = Timings::of(
        (0..60).map(|_| bench.timed(|bench| bench.key(KeyCode::Enter, KeyModifiers::NONE))).collect(),
    );
    line("folding a date group", &fold, "4 ms p99");
    // The three sections.
    let sections = Timings::of(
        (0..90).map(|_| bench.timed(|bench| bench.key(KeyCode::Tab, KeyModifiers::NONE))).collect(),
    );
    line("switching section (notes, bookmarks, trash)", &sections, "4 ms p99");

    assert!(worst <= 4.0 * HEADROOM, "a new list takes {worst:.3} ms");
    assert!(frames.average() <= 2.0 * HEADROOM);
    for timings in [&walk, &fold, &sections] {
        assert!(timings.percentile(0.99) <= 4.0 * HEADROOM);
    }
}

#[test]
#[ignore = "perf: npm run test:tui:perf"]
fn the_quick_switcher_and_the_spotlight_with_5_000_notes() {
    release_only();
    let mut bench = Bench::new();
    println!("popups, {NOTES} notes, {}x{} (key, the answer, then the frame):", SIZE.0, SIZE.1);

    // The quick switcher: each key asks the index thread; here its answer is part of the figure.
    let mut samples = Vec::new();
    let mut ui_only = Vec::new();
    for _ in 0..30 {
        samples.push(bench.timed(|bench| bench.key(KeyCode::Char('o'), KeyModifiers::CONTROL)));
        assert!(matches!(bench.app.shell.popup, Some(Popup::Switcher(_))));
        for c in "garden 04".chars() {
            samples.push(bench.timed(|bench| bench.key(KeyCode::Char(c), KeyModifiers::NONE)));
            // What the UI thread alone does for a key while the index thread is busy.
            let began = Instant::now();
            std::hint::black_box(
                bench.app.update(Event::Key(KeyEvent::new(KeyCode::Char('x'), KeyModifiers::NONE)), 0),
            );
            bench.draw();
            ui_only.push(ms(began.elapsed()));
            bench.key(KeyCode::Backspace, KeyModifiers::NONE);
        }
        bench.key(KeyCode::Esc, KeyModifiers::NONE);
    }
    let switcher = Timings::of(samples);
    let typing = Timings::of(ui_only);
    line("quick switcher: open, type \"garden 04\" (with the ranking)", &switcher, "30 ms");
    line("quick switcher: a key on the UI thread alone", &typing, "4 ms p99");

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
    line("spotlight: open, type \"mountain 12\" (5 000 titles)", &spotlight, "4 ms p99");

    assert!(switcher.median() <= 30.0 * HEADROOM);
    assert!(typing.percentile(0.99) <= 4.0 * HEADROOM);
    assert!(spotlight.percentile(0.99) <= 4.0 * HEADROOM);
}
