//! Phase 7's budgets (plan §2): a simulation step at 5 000 nodes, settling 1 000 nodes, a graph
//! frame at 200×60, and no work once the layout has settled.
//!
//! The graphs are shaped like the spike's (appendix A.2): about 1.37 links per node, a few
//! hubs, most notes with one or two links.

use std::sync::Arc;
use std::time::{Duration, Instant};

use crossterm::event::{KeyCode, KeyEvent, KeyModifiers};
use ratatui::Terminal;
use ratatui::backend::TestBackend;
use raven_core::Note;
use raven_store::{NoteWrite, Store};
use raven_testkit::TempData;
use raven_testkit::pty::Session;
use raven_tui::graph::sim::{SETTLE_STEPS, Sim};
use raven_tui::graph::worker::{self as graph_worker, GraphEvent, GraphRequest};
use raven_tui::index_worker;
use raven_tui::theme::Theme;
use raven_tui::{App, Command, Event, StoreEvent};

use crate::{HEADROOM, Timings, ms, release_only};

/// A fixed-seed graph of `nodes` nodes and about 1.37 links per node.
pub fn links(nodes: usize) -> Vec<[u32; 2]> {
    let mut state = 0x2545_f491u32;
    let mut next = move |below: usize| {
        state ^= state << 13;
        state ^= state >> 17;
        state ^= state << 5;
        (state as usize) % below.max(1)
    };
    let mut links = Vec::new();
    for node in 1..nodes {
        // Half the notes link to a hub among the first tenth, the rest to any earlier note.
        let target = if next(2) == 0 { next((node / 10).max(1)) } else { next(node) };
        links.push([node as u32, target as u32]);
    }
    for _ in 0..nodes * 37 / 100 {
        let (a, b) = (next(nodes), next(nodes));
        if a != b {
            links.push([a as u32, b as u32]);
        }
    }
    links
}

fn step_times(nodes: usize) -> (Timings, usize) {
    let links = links(nodes);
    let mut sim = Sim::new(nodes, &links, &[], 240.0);
    // The budget is one thread's; more than 5 000 nodes use several.
    sim.set_threads(1);
    let samples = (0..SETTLE_STEPS)
        .map(|_| {
            let began = Instant::now();
            sim.step();
            ms(began.elapsed())
        })
        .collect();
    assert!(sim.settled());
    assert!(sim.xs.iter().chain(&sim.ys).all(|v| v.is_finite()), "every position is finite");
    (Timings::of(samples), links.len())
}

#[test]
#[ignore = "perf: npm run test:tui:perf"]
fn graph_step_at_5000_nodes() {
    release_only();
    let (times, links) = step_times(5000);
    println!(
        "graph step, 5 000 nodes / {links} links: average {:.3} ms, median {:.3} ms, worst {:.3} ms (budget 2 ms)",
        times.average(),
        times.median(),
        times.worst()
    );
    assert!(times.average() <= 2.0 * HEADROOM, "a step averaged {:.3} ms", times.average());
}

#[test]
#[ignore = "perf: npm run test:tui:perf"]
fn graph_settle_at_1000_nodes() {
    release_only();
    let links = links(1000);
    let samples: Vec<f64> = (0..5)
        .map(|_| {
            let mut sim = Sim::new(1000, &links, &[], 240.0);
            let began = Instant::now();
            assert_eq!(sim.settle(usize::MAX), SETTLE_STEPS);
            ms(began.elapsed())
        })
        .collect();
    let times = Timings::of(samples);
    println!(
        "graph settle ({SETTLE_STEPS} steps), 1 000 nodes / {} links: median {:.1} ms, worst {:.1} ms, {:.3} ms a step (budget 100 ms)",
        links.len(),
        times.median(),
        times.worst(),
        times.median() / SETTLE_STEPS as f64
    );
    assert!(times.median() <= 100.0 * HEADROOM, "settling took {:.1} ms", times.median());
}

#[test]
#[ignore = "perf: npm run test:tui:perf"]
fn graph_settle_at_5000_and_20000_nodes() {
    release_only();
    for nodes in [5000usize, 20_000] {
        let links = links(nodes);
        let mut sim = Sim::new(nodes, &links, &[], 240.0);
        let began = Instant::now();
        assert_eq!(sim.settle(usize::MAX), SETTLE_STEPS);
        let took = ms(began.elapsed());
        println!(
            "graph settle ({SETTLE_STEPS} steps), {nodes} nodes / {} links: {took:.0} ms, {:.3} ms a step",
            links.len(),
            took / SETTLE_STEPS as f64
        );
        assert!(sim.xs.iter().chain(&sim.ys).all(|v| v.is_finite()));
    }
}

// --- the app around the simulation: frames, the UI thread's share, the idle process -------------

const SIZE: (u16, u16) = (200, 60);

/// The text of note `n`: wiki links to the notes [`links`] gives it.
fn texts(nodes: usize) -> Vec<String> {
    let mut texts = vec![String::new(); nodes];
    for [source, target] in links(nodes) {
        texts[source as usize].push_str(&format!("[[note {target:05}]] "));
    }
    texts
}

fn notes(nodes: usize) -> Arc<Vec<Note>> {
    let texts = texts(nodes);
    Arc::new(
        (0..nodes)
            .map(|n| Note {
                id: format!("id-{n:05}"),
                title: format!("note {n:05}"),
                content: texts[n].clone(),
                is_bookmarked: false,
                is_public: false,
                created_at: "2026-11-13T00:00:00.000Z".to_owned(),
                updated_at: "2026-11-13T00:00:00.000Z".to_owned(),
            })
            .collect(),
    )
}

/// The app with the graph page open on `nodes` notes, the index and graph threads run inline.
struct Bench {
    app: App,
    index: index_worker::Worker,
    graph: graph_worker::Worker,
    terminal: Terminal<TestBackend>,
    /// How long the graph thread took over each load (the model) and over settling it.
    build_ms: f64,
    settle_ms: f64,
    last_frame: Option<GraphEvent>,
}

impl Bench {
    fn new(nodes: usize) -> Self {
        let mut bench = Self {
            app: App::new(Theme::truecolor(), SIZE),
            index: index_worker::Worker::new(),
            graph: graph_worker::Worker::new(),
            terminal: Terminal::new(TestBackend::new(SIZE.0, SIZE.1)).expect("a test terminal"),
            build_ms: 0.0,
            settle_ms: 0.0,
            last_frame: None,
        };
        bench.event(Event::Store(StoreEvent::Notes(notes(nodes))));
        // `M` on the list: the graph page.
        bench.event(Event::Key(KeyEvent::new(KeyCode::Char('M'), KeyModifiers::SHIFT)));
        bench.draw();
        bench
    }

    fn event(&mut self, event: Event) {
        let mut queue: std::collections::VecDeque<Command> = self.app.update(event, 0).into();
        while let Some(command) = queue.pop_front() {
            match command {
                Command::Index(request) => {
                    let answer = index_worker::answer(&mut self.index, request);
                    queue.extend(self.app.update(answer, 0));
                }
                Command::Graph(request) => {
                    let load = matches!(request, GraphRequest::Load { .. });
                    let began = Instant::now();
                    let events = graph_worker::answer(&mut self.graph, request);
                    if load {
                        self.build_ms = ms(began.elapsed());
                    }
                    for event in events {
                        queue.extend(self.app.update(event, 0));
                    }
                    let began = Instant::now();
                    if let Some(frame) = self.graph.settle() {
                        self.settle_ms = ms(began.elapsed());
                        self.last_frame = Some(frame.clone());
                        queue.extend(self.app.update(Event::Graph(frame), 0));
                    }
                }
                _ => {}
            }
        }
    }

    fn key(&mut self, code: KeyCode) {
        self.event(Event::Key(KeyEvent::new(code, KeyModifiers::NONE)));
    }

    fn draw(&mut self) {
        let app = &mut self.app;
        self.terminal.draw(|frame| app.view(frame)).expect("a frame is drawn");
    }

    fn frames(&mut self, count: usize, mut before: impl FnMut(&mut Self, usize)) -> Timings {
        Timings::of(
            (0..count)
                .map(|n| {
                    before(self, n);
                    let began = Instant::now();
                    self.draw();
                    ms(began.elapsed())
                })
                .collect(),
        )
    }
}

fn line(what: &str, timings: &Timings, budget: &str) {
    println!(
        "  {what:<52} average {:>6.3} ms, median {:>6.3} ms, worst {:>6.3} ms   (budget {budget})",
        timings.average(),
        timings.median(),
        timings.worst()
    );
}

/// "Any full frame at 200×60 ≤ 2 ms": the whole app with the graph page open — fitted (every
/// node on the canvas), zoomed in, with a node lit, and with the `/` filter dimming what does
/// not match.
#[test]
#[ignore = "perf: npm run test:tui:perf"]
fn graph_frames_at_200x60() {
    release_only();
    for nodes in [1000usize, 5000] {
        let mut bench = Bench::new(nodes);
        let (items, lines) =
            (bench.app.graph.model.graph.nodes.len(), bench.app.graph.model.graph.links.len());
        assert!(items >= nodes * 9 / 10, "{items} of {nodes} notes are linked");
        println!(
            "graph, {nodes} notes ({items} nodes, {lines} links), 200x60: model built in {:.2} ms and settled in {:.0} ms on the graph thread",
            bench.build_ms, bench.settle_ms
        );
        let fitted = bench.frames(300, |_, _| {});
        line("frame, everything in view", &fitted, "2 ms");
        bench.key(KeyCode::Tab);
        let lit = bench.frames(300, |_, _| {});
        line("frame, a node lit and the rest dimmed", &lit, "2 ms");
        bench.key(KeyCode::Esc);
        bench.key(KeyCode::Char('/'));
        bench.key(KeyCode::Char('1'));
        bench.key(KeyCode::Enter);
        let pane = bench.frames(300, |_, _| {});
        line("frame, the / filter dimming", &pane, "2 ms");
        bench.key(KeyCode::Char('/'));
        bench.key(KeyCode::Esc);
        for _ in 0..8 {
            bench.key(KeyCode::Char('+'));
        }
        let close = bench.frames(300, |_, _| {});
        line("frame, zoomed in eight steps", &close, "2 ms");
        // What the UI thread does for one frame of positions from the graph thread: take
        // them, fit the view, draw.
        bench.key(KeyCode::Char('0'));
        let frame = bench.last_frame.clone().expect("a frame of positions");
        let update = Timings::of(
            (0..300)
                .map(|_| {
                    let began = Instant::now();
                    bench.app.update(Event::Graph(frame.clone()), 0);
                    bench.draw();
                    ms(began.elapsed())
                })
                .collect(),
        );
        line("a frame of positions: taken, fitted, drawn", &update, "2 ms");
        let pan = Timings::of(
            (0..300)
                .map(|n| {
                    let began = Instant::now();
                    bench.key(if n % 2 == 0 { KeyCode::Right } else { KeyCode::Left });
                    bench.draw();
                    ms(began.elapsed())
                })
                .collect(),
        );
        line("an arrow key: panned and drawn", &pan, "2 ms");
        for timings in [&fitted, &lit, &pane, &close, &update, &pan] {
            assert!(
                timings.average() <= 2.0 * HEADROOM,
                "a graph frame averaged {:.3} ms",
                timings.average()
            );
        }
    }
}

/// The process's CPU time so far, in seconds (`ps -o cputime`, hundredths).
pub(crate) fn cpu_seconds(pid: u32) -> f64 {
    let out = std::process::Command::new("ps")
        .args(["-o", "cputime=", "-p", &pid.to_string()])
        .output()
        .expect("ps runs");
    let text = String::from_utf8_lossy(&out.stdout);
    // `[[dd-]hh:]mm:ss.cc`
    text.trim().rsplit(':').enumerate().fold(0.0, |total, (at, part)| {
        let part = part.rsplit('-').next().unwrap_or(part);
        total + part.parse::<f64>().unwrap_or(0.0) * 60f64.powi(at as i32)
    })
}

/// The real binary with the graph of 1 000 and of 5 000 notes on screen: how long the layout
/// takes to come to rest as the user sees it, what a frame costs with the terminal's bytes
/// included, and that the process then uses no CPU at all ("idle CPU 0 %").
#[test]
#[ignore = "perf: npm run test:tui:perf"]
fn an_idle_graph_uses_no_cpu() {
    release_only();
    for nodes in [1000usize, 5000] {
        let data = TempData::new();
        {
            let mut store = Store::open(&data.db_path()).expect("the database opens");
            for (n, text) in texts(nodes).iter().enumerate() {
                let write =
                    NoteWrite { title: Some(format!("note {n:05}")), ..NoteWrite::content(text.as_str()) };
                store.create_note(&write).expect("a note is created");
            }
        }
        let stats_path = data.path().join("stats.json");
        let stats_file = stats_path.to_string_lossy().into_owned();
        let mut session =
            Session::spawn(crate::BIN, &[], &data, 200, 60, &[("RAVEN_TUI_STATS_FILE", &stats_file)]);
        session.wait_for("the list", |screen| screen.contains(&format!("{nodes} notes")));
        let before_graph = cpu_seconds(session.pid());
        let opened = Instant::now();
        // `M` on the list: the graph page.
        session.send("M");
        session.wait_for("the graph", |screen| {
            screen.lines().next().is_some_and(|header| header.contains(" links"))
        });
        // At rest: nothing has been written to the terminal for half a second.
        let (mut written, mut last_change) = (session.raw().len(), Instant::now());
        while last_change.elapsed() < Duration::from_millis(500) {
            std::thread::sleep(Duration::from_millis(5));
            let now = session.raw().len();
            if now != written {
                (written, last_change) = (now, Instant::now());
            }
            assert!(opened.elapsed() < Duration::from_secs(60), "the graph never came to rest");
        }
        let settled_after = ms(last_change.duration_since(opened));
        let settling_cpu = cpu_seconds(session.pid()) - before_graph;

        let idle_from = cpu_seconds(session.pid());
        let watch = Duration::from_secs(5);
        std::thread::sleep(watch);
        let idle_cpu = cpu_seconds(session.pid()) - idle_from;
        assert_eq!(session.raw().len(), written, "an idle graph writes nothing");

        crate::quit(&mut session);
        assert_eq!(session.wait_exit(), 0);
        let stats: serde_json::Value =
            serde_json::from_str(&std::fs::read_to_string(&stats_path).expect("the stats were written"))
                .expect("the stats parse");
        let frames = stats["frames"].as_f64().expect("frames");
        let draw = stats["drawTotalMs"].as_f64().expect("draw total") / frames;
        println!(
            "real binary, graph of {nodes} notes, 200x60:\n  \
             M to the layout at rest on screen: {settled_after:.0} ms ({frames:.0} frames in the run, {draw:.3} ms a frame \
             on average with the terminal's bytes, worst {:.3} ms; {settling_cpu:.2} s of CPU, all threads)\n  \
             idle afterwards: {idle_cpu:.2} s of CPU in {} s ({:.1} %), nothing written   (budget 0 %)",
            stats["drawMaxMs"].as_f64().unwrap_or(0.0),
            watch.as_secs(),
            100.0 * idle_cpu / watch.as_secs_f64()
        );
        assert!(idle_cpu <= 0.02, "the idle graph used {idle_cpu:.2} s of CPU in {} s", watch.as_secs());
    }
}
