//! The graph page (v2 V7, view only) on the real binary, in a legacy terminal: list → `M` →
//! the graph thread animating the layout and then going quiet, the braille canvas, the vim
//! keys (pan, zoom, recentre, Tab / `n` / `N` from node to node), the pointer as a terminal
//! reports it (SGR mouse: motion, wheel, drag, click), the `/` filter, Enter opening the
//! focused note and back returning to the graph, `q` to the list — and `[graph]` of
//! settings.toml deciding what is drawn.
//!
//! With `RAVEN_TUI_EVIDENCE_DIR` set, every screen the test looks at is also written there as
//! text and as an HTML page with its colours (plus the raw output of the session).

use std::path::PathBuf;
use std::sync::atomic::{AtomicI64, Ordering};
use std::time::Duration;

use raven_store::{NoteWrite, Store};
use raven_testkit::pty::Session;
use raven_testkit::{FakeApi, TempData};

use crate::Keys as _;
use crate::{keys, start_with};

/// `M` on the list: the graph page.
const GRAPH: &str = "M";
const TAB: &str = "\t";
const RIGHT: &str = "\x1b[C";

/// SGR mouse reports at a 0-based cell.
fn motion(column: u16, row: u16) -> String {
    format!("\x1b[<35;{};{}M", column + 1, row + 1)
}
fn wheel_up(column: u16, row: u16) -> String {
    format!("\x1b[<64;{};{}M", column + 1, row + 1)
}
fn drag(from: (u16, u16), to: (u16, u16)) -> String {
    format!("\x1b[<0;{};{}M\x1b[<32;{};{}M\x1b[<0;{2};{3}m", from.0 + 1, from.1 + 1, to.0 + 1, to.1 + 1)
}

struct Evidence {
    dir: Option<PathBuf>,
    step: usize,
}

impl Evidence {
    fn new(name: &str) -> Self {
        let dir = std::env::var_os("RAVEN_TUI_EVIDENCE_DIR").map(|dir| PathBuf::from(dir).join(name));
        if let Some(dir) = &dir {
            std::fs::create_dir_all(dir).expect("the evidence dir can be made");
        }
        Self { dir, step: 0 }
    }

    /// Keeps a screen the test has just asserted on, as text and as a coloured page.
    fn keep(&mut self, name: &str, what: &str, session: &Session) {
        self.step += 1;
        if let Some(dir) = &self.dir {
            let stem = format!("{:02}-{name}", self.step);
            let screen = session.screen();
            std::fs::write(
                dir.join(format!("{stem}.txt")),
                format!("{what}\n{}\n{screen}\n", "=".repeat(120)),
            )
            .expect("evidence is written");
            std::fs::write(dir.join(format!("{stem}.html")), session.html()).expect("evidence is written");
        }
    }

    fn keep_raw(&self, name: &str, session: &Session) {
        if let Some(dir) = &self.dir {
            std::fs::write(dir.join(name), session.raw()).expect("the raw output is written");
        }
    }
}

/// One second per write, so the notes list — and with it the layout — is the same every run.
fn clock() -> i64 {
    static NOW: AtomicI64 = AtomicI64::new(1_763_000_000_000);
    NOW.fetch_add(1000, Ordering::Relaxed)
}

/// A hub and its spokes, two unlinked pairs, a tag, a target that does not exist.
fn seed(data: &TempData) -> String {
    let mut store = Store::open(&data.db_path()).expect("the database opens");
    store.set_clock(clock);
    let spokes = ["Ada", "Babbage", "Curie", "Darwin", "Euler", "Fermi"];
    let mut notes: Vec<(String, String)> =
        vec![("Hub".to_owned(), spokes.iter().map(|name| format!("[[{name}]] ")).collect())];
    for (at, name) in spokes.iter().enumerate() {
        let extra = match at {
            0 => " [[Babbage]] #people",
            2 => " [[a note not written yet]]",
            4 => " [[Fermi]] #people",
            _ => "",
        };
        notes.push(((*name).to_owned(), format!("back to [[Hub]]{extra}")));
    }
    for pair in ["Left", "Right"] {
        notes.push((format!("{pair} one"), format!("[[{pair} two]]")));
        notes.push((format!("{pair} two"), format!("[[{pair} one]]")));
    }
    let mut hub = String::new();
    for (title, text) in notes {
        let write = NoteWrite { title: Some(title.clone()), ..NoteWrite::content(&text) };
        let note = store.create_note(&write).expect("a note is created");
        if title == "Hub" {
            hub = note.id;
        }
    }
    store.connection().execute("UPDATE notes SET is_public = 1 WHERE title = 'Hub'", []).expect("published");
    hub
}

/// The cell of the first of `glyphs` inside the rows `top..bottom`, right of `left`.
fn find_cell(screen: &str, glyphs: &[char], left: usize, top: usize, bottom: usize) -> Option<(u16, u16)> {
    screen.lines().enumerate().skip(top).take(bottom - top).find_map(|(row, line)| {
        let column =
            line.chars().enumerate().position(|(column, c)| column >= left && glyphs.contains(&c))?;
        Some((column as u16, row as u16))
    })
}

/// The graph page's canvas: under its header, the whole width.
fn canvas(screen: &str) -> String {
    let lines = screen.lines().skip(2).map(|line| line.chars().collect::<String>());
    lines.collect::<Vec<_>>().join("\n")
}

/// The page's header row: `‹ notes  graph` and the counts.
fn header(screen: &str) -> &str {
    screen.lines().next().unwrap_or_default()
}

/// The status row: `VIEW`, the lit node, the filter, the hints.
fn status(screen: &str) -> &str {
    screen.lines().find(|line| line.starts_with(" VIEW")).unwrap_or_default()
}

fn braille(screen: &str) -> usize {
    screen.chars().filter(|c| ('\u{2801}'..='\u{28ff}').contains(c)).count()
}

#[test]
fn the_graph_works_in_a_real_terminal() {
    let api = FakeApi::start();
    let data = TempData::new();
    seed(&data);
    let stats = data.path().join("stats.json");
    let env =
        [("RAVEN_TEST_API_URL", api.url()), ("RAVEN_TUI_STATS_FILE", stats.to_string_lossy().into_owned())];
    let env: Vec<(&str, &str)> = env.iter().map(|(key, value)| (*key, value.as_str())).collect();
    let mut evidence = Evidence::new("graph");
    let mut session = start_with(&data, 120, 36, &env);
    session.wait_for("the notes", |screen| screen.contains("Hub") && screen.contains("11 notes"));
    evidence.keep("list", "the list page", &session);

    // 1. `M`: the graph page. The layout moves for about a second, then rests — and then
    //    nothing more is written to the terminal.
    session.send(GRAPH);
    let screen =
        session.wait_for("the graph", |screen| header(screen).contains("11 notes · 1 tag · 21 links"));
    assert!(header(&screen).starts_with(" ‹ notes  graph"), "{screen}");
    assert!(status(&screen).contains("hjkl pan") && status(&screen).contains("q back"), "{screen}");
    let mut written = session.raw().len();
    let screen = loop {
        std::thread::sleep(Duration::from_millis(400));
        let now = session.raw().len();
        if now == written {
            break session.screen();
        }
        written = now;
    };
    assert!(braille(&screen) > 40, "links are braille:\n{screen}");
    assert!(screen.contains("● Hub") || screen.contains("Hub ●"), "the hub is named:\n{screen}");
    let drawn = canvas(&screen);
    for name in ["Ada", "Babbage", "Euler", "Fermi", "#people"] {
        assert!(drawn.contains(name), "{name} has two links or more and a name:\n{screen}");
    }
    assert!(
        drawn.contains("Left ") && drawn.contains("Right "),
        "the unlinked pairs are on the canvas:\n{screen}"
    );
    assert!(!drawn.contains("not written yet"), "one link is not enough for a name:\n{screen}");
    evidence.keep(
        "graph",
        "M: the graph page, settled — braille links, glyph nodes, names on nodes with two links or more",
        &session,
    );
    std::thread::sleep(Duration::from_millis(700));
    assert_eq!(session.raw().len(), written, "a settled graph writes nothing");

    // 2. Tab: the keyboard focus lights the hub and its neighbours; the status row names it.
    //    `n` moves on by degree, `N` comes back.
    session.send(TAB);
    let screen = session.wait_for("the focus", |screen| status(screen).contains("◉ Hub · 12 links"));
    assert!(canvas(&screen).contains('◉'), "the focused node's glyph:\n{screen}");
    evidence.keep("focus", "Tab: the focus is on the most linked node; the rest dims", &session);
    session.send("n");
    let screen = session.wait_for("the next node", |screen| {
        status(screen).contains("◉ ") && !status(screen).contains("◉ Hub")
    });
    evidence.keep("next", &format!("n: the next node by degree — {}", status(&screen).trim()), &session);
    session.send("N");
    session.wait_for("the hub again", |screen| status(screen).contains("◉ Hub · 12 links"));

    // 3. `+` twice and an arrow: zoomed in and panned; `0` fits again.
    let before = canvas(&session.screen());
    session.send("++");
    session.send(RIGHT);
    session.wait_for("a closer view", |now| canvas(now) != before);
    std::thread::sleep(Duration::from_millis(150));
    let closer = canvas(&session.screen());
    assert!(
        !(closer.contains("Left one") && closer.contains("Right one")),
        "zoomed in, the pairs are out of view"
    );
    evidence.keep("zoomed", "+ + →: zoomed in twice and panned right", &session);
    session.send("0");
    session.wait_for("everything back in view", |now| {
        let canvas = canvas(now);
        canvas.contains("Left ") && canvas.contains("Right ") && canvas.contains("Hub")
    });
    std::thread::sleep(Duration::from_millis(1800));

    // 4. The pointer: Esc lets go of the node, moving onto one lights it.
    session.send(keys::ESC);
    session.wait_for("no focus", |screen| !status(screen).contains('◉'));
    let screen = session.screen();
    let canvas_left = 1;
    let (column, row) =
        find_cell(&screen, &['●', '•', '◆', '♦'], canvas_left, 2, 33).expect("a node on the canvas");
    session.send(&motion(column, row));
    session.wait_for("a lit node", |screen| status(screen).contains('◉'));
    evidence.keep("hover", "the pointer moved onto a node: it is lit and named on the status row", &session);

    // 5. The wheel zooms about the pointer; dragging the background pans.
    session.send(&wheel_up(column, row));
    session.send(&wheel_up(column, row));
    std::thread::sleep(Duration::from_millis(200));
    let before = session.screen();
    session.send(&drag((canvas_left as u16 + 1, 3), (canvas_left as u16 + 9, 6)));
    session.wait_for("the view moved", |screen| *screen != before);
    evidence.keep(
        "wheel-and-drag",
        "two notches of the wheel, then the background dragged 8 columns and 3 rows",
        &session,
    );
    session.send("0");
    std::thread::sleep(Duration::from_millis(1800));
    session.send(&motion(0, 0));

    // 6. `/`: what does not match dims; the layout stays.
    session.send("/");
    session.send("tag:people");
    session.send(keys::ENTER);
    session.wait_for("the filter", |screen| status(screen).contains("/tag:people (3 match)"));
    evidence.keep("filter", "/tag:people: the tag and its two notes stay bright", &session);
    session.send("/");
    std::thread::sleep(Duration::from_millis(80));
    session.send(keys::ESC);
    session.wait_for("the filter cleared", |screen| !status(screen).contains("/tag:people"));

    // 7. Enter on the focused node opens the note over the graph; back (Esc in the interim
    //    editor) returns to the graph, `q` to the list (v2 §1: list → graph → note).
    std::thread::sleep(Duration::from_millis(80));
    session.send(TAB);
    session.wait_for("the focus", |screen| status(screen).contains("◉ Hub"));
    session.send(keys::ENTER);
    let screen = session.wait_for("the note's page", |screen| {
        screen.lines().next().is_some_and(|header| header.contains("‹ notes  Hub"))
    });
    assert!(screen.contains("[[Ada]]") || screen.contains("Ada"), "{screen}");
    evidence.keep("note", "Enter on the hub: its note, over the graph", &session);
    std::thread::sleep(Duration::from_millis(80));
    session.send(keys::ESC);
    session.wait_for("the graph again", |screen| header(screen).starts_with(" ‹ notes  graph"));
    evidence.keep("back", "back from the note: the graph, the hub still focused", &session);
    session.send("q");
    session.wait_for("the list", |screen| screen.starts_with(" raven   [notes]"));
    evidence.keep("list-again", "q: back on the list", &session);
    evidence.keep_raw("session.ansi", &session);

    session.quit();
    assert_eq!(session.wait_exit(), 0);

    // Nothing about the graph is written to state.json any more: `[graph]` is settings.toml's.
    let state = std::fs::read_to_string(data.path().join("state.json")).unwrap_or_default();
    assert!(!state.contains("twozero.graph.settings") && !state.contains("twozero.saved-graphs"), "{state}");
    // The layout animated (frames while it moved) and did not spin (not thousands of them).
    let stats: serde_json::Value =
        serde_json::from_str(&std::fs::read_to_string(&stats).expect("stats")).expect("json");
    let frames = stats["frames"].as_u64().expect("frames");
    assert!((40..1500).contains(&frames), "{frames} frames in the whole run");
}

#[test]
fn graph_in_settings_toml_decides_what_is_drawn() {
    let data = TempData::new();
    seed(&data);
    let dir = data.path().to_string_lossy().into_owned();
    for (key, value) in [("graph.tags", "false"), ("graph.labels", "0")] {
        let output = crate::settings_toml::cli(
            data.path(),
            &["settings", "set", key, value],
            &[("RAVEN_USER_DATA_DIR", &dir)],
            None,
        );
        assert!(output.status.success(), "{}", String::from_utf8_lossy(&output.stderr));
    }
    let mut session = start_with(&data, 110, 34, &[]);
    session.wait_for_text("11 notes");
    session.send(GRAPH);
    let screen = session.wait_for("the graph", |screen| header(screen).contains("11 notes · 19 links"));
    std::thread::sleep(Duration::from_millis(1500));
    let drawn = canvas(&session.screen());
    assert!(!drawn.contains("#people") && !drawn.contains("Hub"), "no tags, no names:\n{screen}");
    session.quit();
    assert_eq!(session.wait_exit(), 0);
}
