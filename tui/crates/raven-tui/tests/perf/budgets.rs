//! P11: the budgets of plan §2 that no phase kept as a test — memory with 5 000 notes open and
//! the whole app's idle CPU — and the first launch of a binary the system has never run (P1
//! saw it slower and left it unexplained).

use std::time::{Duration, Instant};

use raven_store::{NoteWrite, Store};
use raven_testkit::TempData;
use raven_testkit::pty::Session;

use super::graph::cpu_seconds;
use super::{BIN, HEADROOM, Timings, long_note, ms, release_only};

/// Resident memory of a process, in MB (`ps -o rss`, KiB).
fn resident_mb(pid: u32) -> f64 {
    let out = std::process::Command::new("ps")
        .args(["-o", "rss=", "-p", &pid.to_string()])
        .output()
        .expect("ps runs");
    String::from_utf8_lossy(&out.stdout).trim().parse::<f64>().expect("a resident size") / 1024.0
}

fn seed(data: &TempData, notes: &[(String, String)]) {
    let mut store = Store::open(&data.db_path()).expect("the database opens");
    for (title, text) in notes {
        store
            .create_note(&NoteWrite { title: Some(title.clone()), ..NoteWrite::content(text.as_str()) })
            .expect("a note is created");
    }
}

/// Waits until nothing has been written to the terminal for `quiet`.
fn at_rest(session: &Session, quiet: Duration) -> usize {
    let (mut written, mut since) = (session.raw().len(), Instant::now());
    let started = Instant::now();
    while since.elapsed() < quiet {
        std::thread::sleep(Duration::from_millis(5));
        let now = session.raw().len();
        if now != written {
            (written, since) = (now, Instant::now());
        }
        assert!(started.elapsed() < Duration::from_secs(60), "the app never came to rest");
    }
    written
}

/// One reading of a process's memory, in MB.
struct Memory {
    /// macOS's physical footprint (`vmmap --summary`): the process's own dirty and compressed
    /// pages, what Activity Monitor's "Memory" column shows. Elsewhere: RSS.
    footprint: f64,
    /// Freed memory the allocator still holds dirty: `MALLOC_LARGE (empty)` (freed large blocks
    /// kept for reuse) plus the malloc zones' `FRAG SIZE` (free bytes inside small / tiny
    /// regions). libmalloc hands these back under memory pressure; until then they count in
    /// the footprint. Zero where `vmmap` is missing.
    held_free: f64,
    /// RSS (`ps -o rss`): also counts clean pages shared with every other process.
    rss: f64,
}

impl Memory {
    /// What the app itself holds: the footprint without the allocator's freed pages. This is
    /// the figure the budget is held to (V8): the raw footprint of the same process flips
    /// between ~64 and ~90 MB from one build to the next (code layout decides whether libmalloc
    /// has madvised the index build's freed pages and whether its large-block cache is full by
    /// the time we look), while the live heap is the same bytes and allocation count in both.
    fn live(&self) -> f64 {
        self.footprint - self.held_free
    }
}

/// Parses a `vmmap` size (`65.0M`, `832K`, `1.5G`, `824`) into MB.
fn vmmap_mb(token: &str) -> Option<f64> {
    let (number, scale) = match token.chars().last()? {
        'G' => (&token[..token.len() - 1], 1024.0),
        'M' => (&token[..token.len() - 1], 1.0),
        'K' => (&token[..token.len() - 1], 1.0 / 1024.0),
        _ => (token, 1.0 / (1024.0 * 1024.0)),
    };
    number.parse::<f64>().ok().map(|value| value * scale)
}

/// Reads [`Memory`] from `vmmap --summary` (macOS) or `ps` alone.
fn memory_of(pid: u32) -> Memory {
    let rss = resident_mb(pid);
    let vmmap = std::process::Command::new("vmmap").args(["--summary", &pid.to_string()]).output();
    let Ok(out) = vmmap else { return Memory { footprint: rss, held_free: 0.0, rss } };
    let text = String::from_utf8_lossy(&out.stdout);
    if let Ok(path) = std::env::var("RAVEN_PERF_VMMAP") {
        std::fs::write(path, text.as_bytes()).ok();
    }
    let Some(footprint) = text
        .lines()
        .find_map(|line| line.strip_prefix("Physical footprint:"))
        .and_then(|v| vmmap_mb(v.trim()))
    else {
        return Memory { footprint: rss, held_free: 0.0, rss };
    };
    // Region table: `MALLOC_LARGE (empty)  VIRTUAL RESIDENT DIRTY …` — the third size is dirty.
    let large_empty: f64 = text
        .lines()
        .filter_map(|line| line.strip_prefix("MALLOC_LARGE (empty)"))
        .filter_map(|rest| rest.split_whitespace().nth(2).and_then(vmmap_mb))
        .sum();
    // Zone table: `<zone>  VIRTUAL RESIDENT DIRTY SWAPPED COUNT ALLOCATED FRAG %FRAG REGIONS`.
    let zones = text.lines().skip_while(|line| !line.starts_with("MALLOC ZONE")).skip(2);
    let frag: f64 = zones
        .take_while(|line| !line.trim().is_empty())
        .filter(|line| !line.starts_with("TOTAL"))
        .filter_map(|line| line.split_whitespace().nth(7).and_then(vmmap_mb))
        .sum();
    Memory { footprint, held_free: large_empty + frag, rss }
}

/// "memory, 5 000 notes open ≤ 80 MB": the real binary with P2's 5 000 generated notes (10 MB
/// of text, 35 000 references) listed and indexed and one of them open in the editor. Asserted
/// at the target itself on what the app holds ([`Memory::live`]); the raw footprint, the
/// allocator's freed pages, RSS and the graph of all 5 000 are printed beside it.
#[test]
#[ignore = "perf: npm run test:tui:perf"]
fn memory_with_5_000_notes_open() {
    release_only();
    let data = TempData::new();
    let notes: Vec<(String, String)> =
        super::knowledge::generated_notes().into_iter().map(|note| (note.title, note.content)).collect();
    seed(&data, &notes);
    let mut session = Session::spawn(BIN, &[], &data, 200, 60, &[]);
    session.wait_for("the list", |screen| screen.contains("5000 notes"));
    session.send("\r");
    at_rest(&session, Duration::from_millis(1500));
    let editing = memory_of(session.pid());
    // Back to the list, `M`: the graph page.
    crate::back(&mut session);
    session.send("M");
    session.wait_for("the graph", |screen| {
        screen.lines().next().is_some_and(|header| header.contains(" links"))
    });
    at_rest(&session, Duration::from_millis(500));
    let graph = memory_of(session.pid());
    crate::quit(&mut session);
    assert_eq!(session.wait_exit(), 0);
    let line = |memory: &Memory| {
        format!(
            "live {:.1} MB (footprint {:.1} MB = live + {:.1} MB freed, held by the allocator; RSS {:.1} MB)",
            memory.live(),
            memory.footprint,
            memory.held_free,
            memory.rss
        )
    };
    println!(
        "memory, 5 000 notes listed and indexed (budget 80 MB, live):\n  \
         one note open:              {}\n  \
         and the graph of all 5 000: {} (no budget)",
        line(&editing),
        line(&graph)
    );
    assert!(editing.live() <= 80.0, "{:.1} MB live with a note open", editing.live());
}

/// "idle CPU 0 % (no polling)" for the whole app, not only the graph: a note open in live
/// preview, the explorer, the sync pill (no server configured, so no 30 s timer either), the
/// caret not blinking (the terminal blinks it). Five seconds of watching: no frame written and
/// no measurable CPU.
#[test]
#[ignore = "perf: npm run test:tui:perf"]
fn an_idle_app_uses_no_cpu() {
    release_only();
    let data = TempData::new();
    let body = long_note(400);
    let notes: Vec<(String, String)> = (0..1000).map(|n| (format!("note {n:04}"), body.clone())).collect();
    seed(&data, &notes);
    let mut session = Session::spawn(BIN, &[], &data, 200, 60, &[]);
    session.wait_for("the list", |screen| screen.contains("1000 notes"));
    session.send("\r");
    session.send("i");
    session.wait_for_text("INSERT");
    session.send("typing a few words");
    session.wait_for_text("typing a few words");
    // The autosave runs 800 ms after the last key; then nothing is left to do.
    let written = at_rest(&session, Duration::from_millis(1500));
    let from = cpu_seconds(session.pid());
    std::thread::sleep(Duration::from_secs(5));
    let used = cpu_seconds(session.pid()) - from;
    assert_eq!(session.raw().len(), written, "an idle app writes nothing");
    crate::quit(&mut session);
    assert_eq!(session.wait_exit(), 0);
    println!(
        "idle app, a note open in live preview, 5 s watched: {used:.2} s of CPU, 0 bytes written (budget 0 %)"
    );
    // `ps` counts in hundredths of a second: one tick is rounding, not polling.
    assert!(used <= 0.02, "{used:.2} s of CPU while idle");
}

/// P1's "first launch after a rebuild is slower": the same binary copied to a path the system
/// has never run, then launched five times. The first run of a new file waits for macOS to
/// assess it (the ad-hoc code signature and the malware scan, `syspolicyd` / XProtect) before
/// `main` runs; nothing the app does differs. The launch budget is for the runs after it.
#[test]
#[ignore = "perf: npm run test:tui:perf"]
fn the_first_launch_of_a_binary_never_run_before() {
    release_only();
    let data = TempData::new();
    let body = long_note(40);
    let notes: Vec<(String, String)> =
        (0..1000).map(|n| (format!("note number {n:04}"), body.clone())).collect();
    seed(&data, &notes);
    let mut first = Vec::new();
    let mut later = Vec::new();
    for round in 0..3 {
        let copy = data.path().join(format!("raven-tui-copy-{round}"));
        std::fs::copy(BIN, &copy).expect("the binary is copied");
        for run in 0..5 {
            let spawned = Instant::now();
            let mut session = Session::spawn(&copy, &[], &data, 200, 60, &[]);
            while !session.screen().contains("note number 0999") {
                assert!(spawned.elapsed() < Duration::from_secs(20), "the list never appeared");
                std::thread::sleep(Duration::from_micros(200));
            }
            let took = ms(spawned.elapsed());
            crate::quit(&mut session);
            assert_eq!(session.wait_exit(), 0);
            if run == 0 { first.push(took) } else { later.push(took) }
        }
    }
    let (first, later) = (Timings::of(first), Timings::of(later));
    println!(
        "spawn to the list read off the pty, 1 000 notes (budget 50 ms after the first run):\n  \
         first run of a new copy: median {:.1} ms, worst {:.1} ms (3 copies)\n  \
         runs after it:           median {:.1} ms, worst {:.1} ms (12 runs)",
        first.median(),
        first.worst(),
        later.median(),
        later.worst()
    );
    assert!(later.median() <= 50.0 * HEADROOM);
    assert!(first.worst() <= 2000.0, "a first run that takes seconds is not the system's check");
}
