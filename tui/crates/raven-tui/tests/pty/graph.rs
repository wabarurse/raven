//! Phase 7 on the real binary, in a legacy terminal: the graph thread animating the layout and
//! then going quiet, the braille canvas, the keys, the pointer as a terminal reports it (SGR
//! mouse: motion, wheel, drag, right-click), the settings pane, "copy link", "open in
//! browser" (recorded, never opened), the local graph — and saved views landing in the dev
//! state file (`dev/state.json`) under `IS_DEV=true`.
//!
//! With `RAVEN_TUI_EVIDENCE_DIR` set, every screen the test looks at is also written there as
//! text and as an HTML page with its colours (plus the raw output of the session).

use std::path::PathBuf;
use std::sync::atomic::{AtomicI64, Ordering};
use std::time::Duration;

use base64::Engine as _;
use raven_store::{NoteWrite, Store};
use raven_testkit::pty::Session;
use raven_testkit::{FakeApi, TempData};

use crate::{keys, start_with};

const ALT_3: &str = "\x1b3";
const ALT_M: &str = "\x1bm";
const TAB: &str = "\t";
const DOWN: &str = "\x1b[B";
const RIGHT: &str = "\x1b[C";

/// SGR mouse reports at a 0-based cell.
fn motion(column: u16, row: u16) -> String {
    format!("\x1b[<35;{};{}M", column + 1, row + 1)
}
fn wheel_up(column: u16, row: u16) -> String {
    format!("\x1b[<64;{};{}M", column + 1, row + 1)
}
fn right_click(column: u16, row: u16) -> String {
    format!("\x1b[<2;{0};{1}M\x1b[<2;{0};{1}m", column + 1, row + 1)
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

/// The screen right of the explorer: the graph tab.
fn canvas(screen: &str) -> String {
    let lines = screen.lines().skip(2).map(|line| line.chars().skip(31).collect::<String>());
    lines.collect::<Vec<_>>().join("\n")
}

fn footer(screen: &str) -> &str {
    screen.lines().find(|line| line.contains(" items · ")).unwrap_or_default()
}

fn braille(screen: &str) -> usize {
    screen.chars().filter(|c| ('\u{2801}'..='\u{28ff}').contains(c)).count()
}

#[test]
fn the_graph_works_in_a_real_terminal() {
    let api = FakeApi::start();
    let data = TempData::new();
    let hub = seed(&data);
    let opened = data.path().join("opened.log");
    let stats = data.path().join("stats.json");
    let env = [
        ("RAVEN_TEST_API_URL", api.url()),
        ("RAVEN_TUI_OPEN_LOG", opened.to_string_lossy().into_owned()),
        ("RAVEN_TUI_STATS_FILE", stats.to_string_lossy().into_owned()),
    ];
    let env: Vec<(&str, &str)> = env.iter().map(|(key, value)| (*key, value.as_str())).collect();
    let mut evidence = Evidence::new("graph");
    let mut session = start_with(&data, 120, 36, &env);
    session.wait_for("the notes", |screen| screen.contains("Hub") && screen.contains("11 notes"));

    // 1. Alt-3: the graph tab. The layout moves for about a second, then rests — and then
    //    nothing more is written to the terminal.
    session.send(ALT_3);
    let screen = session.wait_for("the graph", |screen| footer(screen).contains("12 items · 19 links"));
    assert!(screen.contains("graph view") && screen.contains("⌖ recenter"), "{screen}");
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
    for name in ["Ada", "Babbage", "Euler", "Fermi"] {
        assert!(drawn.contains(name), "{name} has two links or more and a name:\n{screen}");
    }
    assert!(
        drawn.contains("Left ") && drawn.contains("Right "),
        "the unlinked pairs are on the canvas:\n{screen}"
    );
    assert!(!drawn.contains("not written yet"), "one link is not enough for a name:\n{screen}");
    evidence.keep(
        "graph",
        "Alt-3: the graph tab, settled — braille links, glyph nodes, names on nodes with two links or more",
        &session,
    );
    std::thread::sleep(Duration::from_millis(700));
    assert_eq!(session.raw().len(), written, "a settled graph writes nothing");

    // 2. Tab: the keyboard focus lights the hub and its neighbours; the footer names it.
    session.send(TAB);
    session.wait_for("the focus", |screen| footer(screen).contains("Hub · note · 12 links"));
    evidence.keep("focus", "Tab: the focus is on the most linked node; the rest dims", &session);

    // 3. `y`: its link goes to the clipboard (OSC 52 here), with a toast.
    session.send("y");
    session.wait_for_text("link copied");
    let link = format!("{}/share/graph/{hub}", api.url());
    let osc52 = format!("\x1b]52;c;{}\x07", base64::engine::general_purpose::STANDARD.encode(&link));
    let raw = session.raw();
    assert!(
        raw.windows(osc52.len()).any(|window| window == osc52.as_bytes()),
        "the subgraph link was copied"
    );
    evidence.keep("copy-link", &format!("y: {link} is on the clipboard"), &session);

    // 4. `+` twice and an arrow: zoomed in and panned; `0` fits again.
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

    // 5. The pointer: moving onto a node lights it (the footer says which).
    session.send(keys::ESC);
    // (The toast hangs over the footer's corner for four seconds.)
    session.wait_for("the toast gone", |screen| !screen.contains("link copied"));
    session.wait_for("no focus", |screen| !footer(screen).contains(" · note · "));
    let screen = session.screen();
    let canvas_left = 32;
    let (column, row) = find_cell(&screen, &['●', '•'], canvas_left, 2, 34).expect("a node on the canvas");
    session.send(&motion(column, row));
    let lit =
        |screen: &str| footer(screen).contains(" · note · ") || footer(screen).contains("not created yet");
    session.wait_for("a lit node", lit);
    evidence.keep("hover", "the pointer moved onto a node: it is lit and named in the footer", &session);

    // 6. The wheel zooms about the pointer; dragging the background pans.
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

    // 7. Right-click on the hub: a menu with "copy link".
    let screen = session.screen();
    let hub_cell = screen.lines().enumerate().find_map(|(row, line)| {
        let at = line.find("● Hub")?;
        Some((line[..at].chars().count() as u16, row as u16))
    });
    if let Some((column, row)) = hub_cell {
        session.send(&right_click(column, row));
        session.wait_for("the node menu", |screen| screen.contains("copy link") && screen.contains("y"));
        evidence.keep("node-menu", "right-click on the hub: the menu with `copy link`", &session);
        session.send(keys::ESC);
        session.wait_for("the menu closed", |screen| !screen.contains("copy link"));
    }

    // 8. `s`: the settings pane. Tags on (five rows down), then a saved view.
    session.send("s");
    session.wait_for_text("graph settings");
    session.send(&DOWN.repeat(5));
    session.send(keys::ENTER);
    let screen = session.wait_for("the tag", |screen| footer(screen).contains("13 items · 21 links"));
    assert!(screen.contains("tags") && screen.contains("[x]"), "{screen}");
    session.send(&DOWN.repeat(8));
    session.send(keys::ENTER);
    session.wait_for_text("untitled graph");
    session.send(" of people");
    session.wait_for_text("untitled graph of people");
    evidence.keep("pane", "s: the settings pane — tags switched on, a saved view named", &session);
    session.send(keys::ESC);
    session.wait_for("the pane closed", |screen| !screen.contains("graph settings"));

    // 9. `o`: the read-only web graph. The address is recorded; no browser is started.
    session.send("o");
    session.wait_for("the address in the log", |_| opened.exists());
    assert_eq!(std::fs::read_to_string(&opened).expect("the log"), format!("{}/share/graph\n", api.url()));

    // 10. Enter on the focused node opens the note; its menu has "local graph".
    session.send(keys::ESC);
    session.wait_for("no focus", |screen| !footer(screen).contains(" · note · "));
    session.send(TAB);
    session.wait_for("the focus", |screen| footer(screen).contains("Hub · note"));
    session.send(keys::ENTER);
    let screen = session.wait_for("the note's tab", |screen| {
        screen.lines().next().is_some_and(|strip| strip.contains("Hub ×"))
    });
    assert!(screen.contains("[[Ada]]") || screen.contains("Ada"), "{screen}");
    session.send(ALT_M);
    let screen = session.wait_for_text("local graph");
    let (column, row) = screen
        .lines()
        .enumerate()
        .find_map(|(row, line)| {
            line.find("local graph").map(|at| (line[..at].chars().count() as u16, row as u16))
        })
        .expect("the menu item");
    session.send(&keys::click(column, row));
    let screen = session.wait_for("the local graph", |screen| {
        screen.contains("local graph") && footer(screen).contains("7 items")
    });
    assert!(footer(&screen).contains("7 items · 12 links"), "only the notes around the hub:\n{screen}");
    std::thread::sleep(Duration::from_millis(1500));
    evidence.keep("local-graph", "note menu → local graph: the notes around Hub", &session);
    evidence.keep_raw("session.ansi", &session);

    session.send(keys::CTRL_Q);
    assert_eq!(session.wait_exit(), 0);

    // The settings and the view are in state.json under the desktop's keys (until V7 moves the
    // switches to `[graph]` in settings.toml).
    let settings = std::fs::read_to_string(data.path().join("state.json")).expect("state.json");
    let settings: serde_json::Value = serde_json::from_str(&settings).expect("json");
    assert_eq!(settings["twozero.saved-graphs"][0]["name"], "untitled graph of people");
    assert_eq!(settings["twozero.graph.settings"]["scope"], "notes");
    assert_eq!(settings["twozero.graph.settings"]["focus"], format!("note:{hub}"));
    // The layout animated (frames while it moved) and did not spin (not thousands of them).
    let stats: serde_json::Value =
        serde_json::from_str(&std::fs::read_to_string(&stats).expect("stats")).expect("json");
    let frames = stats["frames"].as_u64().expect("frames");
    assert!((40..1500).contains(&frames), "{frames} frames in the whole run");
}

#[test]
fn a_dev_run_keeps_its_graph_settings_in_the_dev_state_file() {
    let data = TempData::new();
    let mut session = start_with(&data, 110, 34, &[("IS_DEV", "true")]);
    session.wait_for_text("no notes yet");
    session.send(ALT_3);
    session.wait_for_text("0 items · 0 links");
    session.send("s");
    session.wait_for_text("graph settings");
    // From the scope row: thirteen rows down is "new graph".
    session.send(&DOWN.repeat(13));
    session.send(keys::ENTER);
    session.wait_for_text("untitled graph");
    session.send(" dev");
    session.wait_for_text("untitled graph dev");
    session.send(keys::CTRL_Q);
    assert_eq!(session.wait_exit(), 0);
    let dev = std::fs::read_to_string(data.path().join("dev/state.json")).expect("dev/state.json");
    let dev: serde_json::Value = serde_json::from_str(&dev).expect("json");
    assert_eq!(dev["twozero.saved-graphs"][0]["name"], "untitled graph dev");
    assert!(!data.path().join("state.json").exists(), "the real state file is not touched by a dev run");
}
