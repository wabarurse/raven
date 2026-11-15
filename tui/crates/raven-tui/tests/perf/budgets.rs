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

/// macOS's physical footprint of a process, in MB (`vmmap --summary`): the memory that is the
/// process's own — dirty and compressed pages, what Activity Monitor's "Memory" column shows.
/// RSS also counts clean pages shared with every other process (the system libraries' code)
/// and freed heap pages the allocator has not handed back yet. Elsewhere: RSS.
fn footprint_mb(pid: u32) -> f64 {
    let Ok(out) = std::process::Command::new("vmmap").args(["--summary", &pid.to_string()]).output() else {
        return resident_mb(pid);
    };
    let text = String::from_utf8_lossy(&out.stdout);
    let Some(value) = text.lines().find_map(|line| line.strip_prefix("Physical footprint:")) else {
        return resident_mb(pid);
    };
    let value = value.trim();
    let (number, unit) = value.split_at(value.len() - 1);
    let number: f64 = number.parse().expect("a footprint");
    match unit {
        "G" => number * 1024.0,
        "M" => number,
        "K" => number / 1024.0,
        _ => panic!("an unknown unit in {value:?}"),
    }
}

/// "memory, 5 000 notes open ≤ 80 MB resident": the real binary with P2's 5 000 generated notes
/// (10 MB of text, 35 000 references) listed and indexed and one of them open in the editor.
/// Measured as the physical footprint (see [`footprint_mb`]) and asserted at the target itself,
/// not at five times it; RSS and the graph of all 5 000 are printed beside it.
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
    let (editing, editing_rss) = (footprint_mb(session.pid()), resident_mb(session.pid()));
    // Back to the list, `M`: the graph page.
    crate::back(&mut session);
    session.send("M");
    session.wait_for("the graph", |screen| {
        screen.lines().next().is_some_and(|header| header.contains(" links"))
    });
    at_rest(&session, Duration::from_millis(500));
    let (graph, graph_rss) = (footprint_mb(session.pid()), resident_mb(session.pid()));
    crate::quit(&mut session);
    assert_eq!(session.wait_exit(), 0);
    println!(
        "memory, 5 000 notes listed and indexed (budget 80 MB):\n  \
         one note open:             footprint {editing:.1} MB (RSS {editing_rss:.1} MB)\n  \
         and the graph of all 5 000: footprint {graph:.1} MB (RSS {graph_rss:.1} MB; no budget)"
    );
    assert!(editing <= 80.0, "{editing:.1} MB with a note open");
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
