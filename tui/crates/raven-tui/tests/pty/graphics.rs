//! v2 V6 on the real binary: what each graphics terminal is sent for an image in a note, a PDF
//! page (in the note and in the viewer, flipped with `]`) and a handwritten page — decoded back
//! into pixels and compared with the source. The test is the terminal: it answers the graphics
//! questions the way Ghostty, kitty, iTerm2, WezTerm, a sixel terminal and Apple Terminal do (or
//! is tmux with passthrough on), and reads the bytes. Nothing is shown on a real screen here.
//!
//! With `RAVEN_TUI_EVIDENCE_DIR` set, the decoded pictures are written there as PNGs
//! (`graphics/<terminal>-<what>.png`) next to the raw output (`<terminal>.raw`) and the text of
//! every page as the terminal's screen held it (`<terminal>-<page>.txt`: list, note, graph,
//! viewer, hnotes, hnote page) — the V8 recordings. Apple Terminal's run writes the same.

use std::io::Cursor;
use std::path::PathBuf;
use std::time::{Duration, Instant};

use image::{Rgba, RgbaImage};
use raven_pages::fixture::{PAGE, square_x};
use raven_store::{BlobDir, NoteWrite, Store};
use raven_testkit::graphics::{self, Found};
use raven_testkit::pty::Session;
use raven_testkit::{FakeApi, TempData};
use serde_json::json;

use crate::Keys as _;
use crate::{keys, start_with};

const TITLE: &str = "pictures";
const TOKEN: &str = "pty-v6-token";
const PREVIEW: &str = "/api/hnotes/hn-a/pages/p1/blobs/preview";
const ASKED: &[u8] = b"\x1b[16t\x1b[c";
const KITTY_ASKED: &[u8] = b"\x1b_Gi=31,s=1,v=1,a=q";
const CELL_ANSWER: &str = "\x1b[6;20;10t";

/// How a terminal is reached and what it should be sent.
struct Terminal {
    name: &'static str,
    env: &'static [(&'static str, &'static str)],
    /// What it answers the graphics questions with; `None`: it is never asked.
    answer: Option<String>,
    protocol: &'static str,
}

fn terminals() -> Vec<Terminal> {
    let kitty_answer = format!("\x1b_Gi=31;OK\x1b\\{CELL_ANSWER}\x1b[?62;c");
    vec![
        Terminal {
            name: "ghostty",
            env: &[("TERM", "xterm-ghostty"), ("TERM_PROGRAM", "ghostty")],
            answer: Some(kitty_answer.clone()),
            protocol: "kitty",
        },
        Terminal {
            name: "kitty",
            env: &[("TERM", "xterm-kitty"), ("KITTY_WINDOW_ID", "1")],
            answer: Some(kitty_answer),
            protocol: "kitty",
        },
        Terminal {
            name: "iterm2",
            env: &[("TERM_PROGRAM", "iTerm.app"), ("LC_TERMINAL", "iTerm2")],
            answer: Some(format!("{CELL_ANSWER}\x1b[?62;4c")),
            protocol: "iterm2",
        },
        Terminal {
            name: "wezterm",
            env: &[("TERM_PROGRAM", "WezTerm")],
            answer: Some(format!("{CELL_ANSWER}\x1b[?62;4c")),
            protocol: "iterm2",
        },
        Terminal {
            name: "sixel",
            env: &[("TERM", "foot")],
            answer: Some(format!("{CELL_ANSWER}\x1b[?62;4;22c")),
            protocol: "sixel",
        },
        Terminal {
            name: "tmux-ghostty-passthrough",
            env: &[
                ("TERM", "tmux-256color"),
                ("TMUX", "/tmp/tmux-501/default,1,0"),
                ("TERM_PROGRAM", "tmux"),
                ("GHOSTTY_RESOURCES_DIR", "/Applications/Ghostty.app/Contents/Resources/ghostty"),
                ("RAVEN_TUI_TMUX_PASSTHROUGH", "1"),
            ],
            answer: None,
            protocol: "kitty",
        },
    ]
}

/// 240×120: red, green / blue, yellow quarters, with a white cross through the middle.
fn quarters() -> RgbaImage {
    RgbaImage::from_fn(240, 120, |x, y| {
        if (118..122).contains(&x) || (58..62).contains(&y) {
            return Rgba([255, 255, 255, 255]);
        }
        match (x < 120, y < 60) {
            (true, true) => Rgba([220, 40, 40, 255]),
            (false, true) => Rgba([40, 180, 80, 255]),
            (true, false) => Rgba([40, 80, 220, 255]),
            (false, false) => Rgba([230, 200, 40, 255]),
        }
    })
}

/// A handwritten page's preview: 300×400, four bands of colour top to bottom.
fn page_preview() -> RgbaImage {
    RgbaImage::from_fn(300, 400, |_, y| match y / 100 {
        0 => Rgba([250, 245, 230, 255]),
        1 => Rgba([200, 60, 120, 255]),
        2 => Rgba([60, 140, 200, 255]),
        _ => Rgba([30, 30, 40, 255]),
    })
}

fn png(image: &RgbaImage) -> Vec<u8> {
    let mut out = Vec::new();
    image.write_to(&mut Cursor::new(&mut out), image::ImageFormat::Png).expect("a png is written");
    out
}

/// A data dir with a note holding the picture and a 3-page PDF, and the fake API with one
/// handwritten note of one page.
fn setup() -> (TempData, FakeApi) {
    let data = TempData::new();
    let mut store = Store::open(&data.db_path()).expect("the store opens");
    let blobs = BlobDir::new(data.path().join("blobs"));
    let picture =
        store.create_file_from_bytes(&blobs, "quarters.png", "image/png", &png(&quarters())).expect("cached");
    let pdf = store
        .create_file_from_bytes(&blobs, "pages.pdf", "application/pdf", &raven_pages::fixture::pdf(3))
        .expect("cached");
    let text = format!(
        "intro\n\n![quarters.png](/api/files/{picture}/content)\n\n\
         ![\u{1f4c4} pages.pdf](/api/files/{pdf}/content \"open:/api/files/{pdf}/content\")\n\nend\n"
    );
    store
        .create_note(&NoteWrite { title: Some(TITLE.to_owned()), ..NoteWrite::content(text) })
        .expect("a note");
    let api = FakeApi::start();
    api.require_token(Some(TOKEN));
    api.remote(|remote| {
        remote.set_hnotes(vec![json!({ "id": "hn-a", "title": "Whiteboard", "previewUrl": null,
            "isPinned": false, "createdAt": "2026-09-01T00:00:00Z", "updatedAt": "2026-09-03T00:00:00Z" })]);
        remote.set_pages(
            "hn-a",
            vec![json!({ "id": "p1", "hnoteId": "hn-a", "position": 0,
                "previewUrl": format!("{{origin}}{PREVIEW}?v=1"), "drawingUrl": null, "backgroundUrl": null,
                "template": "blank", "images": [],
                "createdAt": "2026-09-01T00:00:00Z", "updatedAt": "2026-09-03T00:00:00Z" })],
        );
        remote.set_blob(PREVIEW, "image/png", png(&page_preview()));
    });
    (data, api)
}

fn position(haystack: &[u8], needle: &[u8]) -> Option<usize> {
    haystack.windows(needle.len()).position(|window| window == needle)
}

fn decode(protocol: &str, raw: &[u8]) -> Vec<Found> {
    match protocol {
        "kitty" => graphics::kitty(raw),
        "iterm2" => graphics::iterm2(raw),
        _ => graphics::sixel(raw),
    }
}

/// The pictures written after byte `from`. iTerm2's are read off the screen instead (every
/// picture its rows make there): a row whose image did not change is not sent again.
fn pictures_since(session: &Session, protocol: &str, from: usize) -> Vec<RgbaImage> {
    let raw = session.raw();
    if protocol != "iterm2" {
        return decode(protocol, &raw[from.min(raw.len())..]).into_iter().map(|found| found.image).collect();
    }
    let screen = graphics::iterm2_screen(&raw);
    screen
        .keys()
        // A picture starts where the row above has none, or one of another width.
        .filter(|(row, col)| {
            let width = screen.get(&(*row, *col)).map(|image| image.width());
            screen.get(&(row.wrapping_sub(1), *col)).map(|image| image.width()) != width
        })
        .filter_map(|(row, col)| graphics::iterm2_picture_at(&screen, *col, *row))
        .collect()
}

/// Waits for a picture written after `from` that `wanted` accepts.
fn wait_picture(
    session: &Session,
    protocol: &str,
    from: usize,
    what: &str,
    wanted: impl Fn(&RgbaImage) -> bool,
) -> RgbaImage {
    let deadline = Instant::now() + Duration::from_secs(20);
    loop {
        let largest = pictures_since(session, protocol, from)
            .into_iter()
            .filter(|image| wanted(image))
            .max_by_key(|image| u64::from(image.width()) * u64::from(image.height()));
        if let Some(found) = largest {
            return found;
        }
        if Instant::now() >= deadline {
            let sizes: Vec<(u32, u32)> =
                pictures_since(session, protocol, from).iter().map(|image| image.dimensions()).collect();
            panic!(
                "timed out waiting for {what}; pictures sent: {sizes:?}; the screen was:\n{}",
                session.screen()
            );
        }
        std::thread::sleep(Duration::from_millis(20));
    }
}

fn evidence(terminal: &str, what: &str, image: &RgbaImage) {
    if let Some(dir) =
        std::env::var_os("RAVEN_TUI_EVIDENCE_DIR").map(|dir| PathBuf::from(dir).join("graphics"))
    {
        std::fs::create_dir_all(&dir).expect("the evidence dir can be made");
        image.save(dir.join(format!("{terminal}-{what}.png"))).expect("the evidence is written");
    }
}

/// The page on screen now, as text, for the recordings.
fn record(terminal: &str, page: &str, session: &Session) {
    if let Some(dir) =
        std::env::var_os("RAVEN_TUI_EVIDENCE_DIR").map(|dir| PathBuf::from(dir).join("graphics"))
    {
        std::fs::create_dir_all(&dir).expect("the evidence dir can be made");
        std::fs::write(dir.join(format!("{terminal}-{page}.txt")), session.screen()).expect("written");
    }
}

fn aspect(image: &RgbaImage) -> f64 {
    f64::from(image.width()) / f64::from(image.height().max(1))
}

fn dark(px: &Rgba<u8>) -> bool {
    px[0] < 80 && px[1] < 80 && px[2] < 80
}

fn light(px: &Rgba<u8>) -> bool {
    px[0] > 200 && px[1] > 200 && px[2] > 200
}

/// A whole fixture page (`raven_pages::fixture`): page `n`'s square is ink, the others' places
/// are paper, the bar is red.
fn assert_page(image: &RgbaImage, n: u32, what: &str) {
    let at = |x: u32, y: u32| {
        *image.get_pixel(
            (x * image.width() / PAGE.0).min(image.width() - 1),
            (y * image.height() / PAGE.1).min(image.height() - 1),
        )
    };
    assert!(
        dark(&at(square_x(n) + 30, 70)),
        "{what}: page {n}'s square is ink: {:?}",
        at(square_x(n) + 30, 70)
    );
    for other in 1..=3 {
        if square_x(other) != square_x(n) {
            assert!(light(&at(square_x(other) + 30, 70)), "{what}: no square at page {other}'s place");
        }
    }
    let bar = at(150, 365);
    assert!(bar[0] > 180 && bar[1] < 90 && bar[2] < 90, "{what}: the bar is red: {bar:?}");
}

fn run(terminal: &Terminal) {
    let (data, api) = setup();
    let mut env: Vec<(&str, String)> = terminal.env.iter().map(|(k, v)| (*k, (*v).to_owned())).collect();
    env.push(("RAVEN_TUI_IMAGES", "auto".to_owned()));
    env.push(("RAVEN_TEST_API_URL", api.url()));
    env.push(("RAVEN_API_TOKEN", TOKEN.to_owned()));
    let env: Vec<(&str, &str)> = env.iter().map(|(k, v)| (*k, v.as_str())).collect();
    let mut session = start_with(&data, 100, 64, &env);
    session.wait_for_text(TITLE);
    let raw = session.raw();
    match &terminal.answer {
        Some(answer) => {
            let deadline = Instant::now() + Duration::from_secs(20);
            while position(&session.raw(), ASKED).is_none() {
                assert!(Instant::now() < deadline, "{}: never asked about graphics", terminal.name);
                std::thread::sleep(Duration::from_millis(10));
            }
            let kitty_asked = position(&session.raw(), KITTY_ASKED).is_some();
            assert_eq!(kitty_asked, terminal.protocol == "kitty", "{}: the kitty question", terminal.name);
            session.send(answer);
        }
        None => {
            std::thread::sleep(Duration::from_millis(300));
            assert!(
                position(&session.raw(), ASKED).is_none(),
                "{}: nothing is asked inside tmux",
                terminal.name
            );
        }
    }
    let _ = raw;
    let (protocol, name) = (terminal.protocol, terminal.name);
    record(name, "list", &session);

    // 1. The note: the picture at the text's width, the PDF's first page beside its caption.
    session.send(keys::ENTER);
    session.wait_for_text("intro");
    let picture = wait_picture(&session, protocol, 0, "the picture in the note", |image| {
        (aspect(image) - 2.0).abs() < 0.15
    });
    let off = graphics::mean_difference(&picture, &quarters());
    evidence(name, "note-picture", &picture);
    record(name, "note", &session);
    assert!(off < 14.0, "{name}: the picture in the note is {off:.1} off its source");
    // Down to the blank line under the PDF's line (up from the empty last line, past "end"):
    // its first page, beside its caption — the cursor's own line would show its markdown.
    session.send(keys::CTRL_END);
    session.send("\x1b[A\x1b[A");
    session.wait_for_text("pages.pdf · page 1 of 3");
    let first = wait_picture(&session, protocol, 0, "page 1 in the note", |image| {
        (aspect(image) - 0.75).abs() < 0.08
    });
    evidence(name, "note-pdf-page-1", &first);
    assert_page(&first, 1, &format!("{name}: the note's pdf embed"));

    // 2. The viewer on the PDF (Alt-o on its line: `k` onto it), the whole page (`0`), then
    //    page 2 (`]`).
    session.send("k");
    std::thread::sleep(Duration::from_millis(80));
    let mark = session.raw().len();
    session.send("\x1bo");
    session.wait_for_text("page 1 / 3");
    std::thread::sleep(Duration::from_millis(80));
    session.send("0");
    session.wait_for_text("page 1 / 3 · fit");
    let page = wait_picture(&session, protocol, mark, "page 1 in the viewer", |image| {
        (aspect(image) - 0.75).abs() < 0.08 && image.height() > first.height()
    });
    evidence(name, "viewer-pdf-page-1", &page);
    record(name, "viewer-pdf", &session);
    assert_page(&page, 1, &format!("{name}: the viewer, page 1"));
    let mark = session.raw().len();
    session.send("]");
    session.wait_for_text("page 2 / 3 · fit");
    let second = wait_picture(&session, protocol, mark, "page 2 in the viewer", |image| {
        (aspect(image) - 0.75).abs() < 0.08
    });
    evidence(name, "viewer-pdf-page-2", &second);
    assert_page(&second, 2, &format!("{name}: the viewer, page 2"));

    // 3. Back to the list (Esc closes the viewer, `Q` the editor), the hnotes, Whiteboard's page.
    session.send(keys::ESC);
    std::thread::sleep(Duration::from_millis(80));
    session.send(keys::BACK);
    std::thread::sleep(Duration::from_millis(80));
    session.wait_for_text("[notes]");
    // The graph page (`M`) and back.
    session.send("M");
    session
        .wait_for("the graph", |screen| screen.lines().next().is_some_and(|header| header.contains("graph")));
    std::thread::sleep(Duration::from_millis(300));
    record(name, "graph", &session);
    session.send("q");
    session.wait_for_text("[notes]");
    session.send("\t");
    session.wait_for_text("Whiteboard");
    record(name, "hnotes", &session);
    let mark = session.raw().len();
    session.send(keys::ENTER);
    session.wait_for_text("page 1 / 1");
    // The page is as wide as the column; what is taller than the view is not drawn (iTerm2 and
    // sixel send only the rows on screen), so the top of the preview is what it is held to.
    let hnote = wait_picture(&session, protocol, mark, "the hnote page", |image| {
        image.width() > 600 && aspect(image) <= 0.84
    });
    evidence(name, "hnote-page", &hnote);
    record(name, "hnote-page", &session);
    let preview = page_preview();
    let shown = (u64::from(preview.width()) * u64::from(hnote.height()) / u64::from(hnote.width())) as u32;
    let top =
        image::imageops::crop_imm(&preview, 0, 0, preview.width(), shown.min(preview.height())).to_image();
    let off = graphics::mean_difference(&hnote, &top);
    assert!(off < 14.0, "{name}: the hnote page is {off:.1} off its preview");

    let raw = session.raw();
    match protocol {
        "kitty" => {
            assert!(graphics::kitty_placeholders(&raw) > 100, "{name}: placed by unicode placeholders");
            assert!(position(&raw, b"\x1b]1337;File=").is_none() && graphics::sixel(&raw).is_empty());
        }
        "iterm2" => {
            assert!(graphics::kitty(&raw).is_empty() && graphics::sixel(&raw).is_empty(), "{name}");
            assert_eq!(graphics::kitty_placeholders(&raw), 0);
        }
        _ => {
            assert!(graphics::kitty(&raw).is_empty() && position(&raw, b"\x1b]1337;File=").is_none());
        }
    }
    let wrapped = graphics::has_tmux_passthrough(&raw);
    assert_eq!(wrapped, name.starts_with("tmux"), "{name}: tmux passthrough wrapping");
    if let Some(dir) =
        std::env::var_os("RAVEN_TUI_EVIDENCE_DIR").map(|dir| PathBuf::from(dir).join("graphics"))
    {
        std::fs::write(dir.join(format!("{name}.raw")), &raw).expect("the evidence is written");
    }
    session.quit();
    assert_eq!(session.wait_exit(), 0);
    assert!(api.api_calls().iter().any(|call| call.path() == PREVIEW), "the preview came from the fake API");
}

#[cfg(unix)]
#[test]
fn ghostty_and_kitty_get_kitty_graphics_for_pictures_pdf_pages_and_hnote_pages() {
    for terminal in terminals().iter().filter(|t| t.name == "ghostty" || t.name == "kitty") {
        run(terminal);
    }
}

#[cfg(unix)]
#[test]
fn iterm2_and_wezterm_get_inline_images_for_pictures_pdf_pages_and_hnote_pages() {
    for terminal in terminals().iter().filter(|t| t.name == "iterm2" || t.name == "wezterm") {
        run(terminal);
    }
}

#[cfg(unix)]
#[test]
fn a_sixel_terminal_gets_sixel_for_pictures_pdf_pages_and_hnote_pages() {
    for terminal in terminals().iter().filter(|t| t.name == "sixel") {
        run(terminal);
    }
}

#[cfg(unix)]
#[test]
fn inside_tmux_with_passthrough_the_outer_ghostty_gets_wrapped_kitty_graphics() {
    for terminal in terminals().iter().filter(|t| t.name.starts_with("tmux")) {
        run(terminal);
    }
}

/// A recording stand-in for `qlmanage` (and `open`): it writes its arguments, then waits to be
/// terminated and writes that too — so the app's spawn and kill are both seen, and no window is
/// ever opened.
fn recording_opener(data: &TempData) -> (PathBuf, PathBuf) {
    let log = data.path().join("opener.log");
    let script = data.path().join("opener.sh");
    std::fs::write(
        &script,
        format!(
            "#!/bin/sh\necho \"args: $*\" >> '{log}'\ntrap 'echo terminated >> \"{log}\"; exit 0' TERM\n\
             i=0\nwhile [ $i -lt 600 ]; do sleep 0.1; i=$((i+1)); done\n",
            log = log.display()
        ),
    )
    .expect("the script is written");
    {
        use std::os::unix::fs::PermissionsExt;
        std::fs::set_permissions(&script, std::fs::Permissions::from_mode(0o755)).expect("executable");
    }
    (script, log)
}

fn wait_log(log: &std::path::Path, what: &str, ready: impl Fn(&str) -> bool) -> String {
    let deadline = Instant::now() + Duration::from_secs(10);
    loop {
        let text = std::fs::read_to_string(log).unwrap_or_default();
        if ready(&text) {
            return text;
        }
        assert!(Instant::now() < deadline, "timed out waiting for {what}: {text:?}");
        std::thread::sleep(Duration::from_millis(30));
    }
}

#[cfg(unix)]
#[test]
fn apple_terminal_gets_half_blocks_and_quick_look_opens_and_closes_from_raven() {
    let (data, api) = setup();
    let (script, log) = recording_opener(&data);
    let env = [
        ("TERM_PROGRAM", "Apple_Terminal".to_owned()),
        ("RAVEN_TUI_IMAGES", "auto".to_owned()),
        ("RAVEN_TEST_API_URL", api.url()),
        ("RAVEN_API_TOKEN", TOKEN.to_owned()),
        ("RAVEN_TUI_OPENER", script.to_string_lossy().into_owned()),
    ];
    let env: Vec<(&str, &str)> = env.iter().map(|(k, v)| (*k, v.as_str())).collect();
    let mut session = start_with(&data, 100, 64, &env);
    session.wait_for_text(TITLE);
    let deadline = Instant::now() + Duration::from_secs(20);
    while position(&session.raw(), ASKED).is_none() {
        assert!(Instant::now() < deadline, "never asked");
        std::thread::sleep(Duration::from_millis(10));
    }
    // Apple Terminal's device attributes: no sixel; no kitty question was asked.
    assert!(position(&session.raw(), KITTY_ASKED).is_none());
    session.send("\x1b[?1;2c");
    record("apple-terminal", "list", &session);
    session.send(keys::ENTER);
    session.wait_for_text("intro");
    session.wait_for("half-blocks", |screen| screen.contains('▀') || screen.contains('▄'));
    record("apple-terminal", "note", &session);
    let raw = session.raw();
    assert!(
        graphics::kitty(&raw).is_empty()
            && graphics::iterm2(&raw).is_empty()
            && graphics::sixel(&raw).is_empty()
    );

    // The hnotes: Space on Whiteboard's row shows its pages in Quick Look (the recording
    // stand-in gets `-p <the page's png>`); Space again closes it (SIGTERM).
    session.send(keys::BACK);
    std::thread::sleep(Duration::from_millis(80));
    session.wait_for_text("[notes]");
    session.send("\t");
    session.wait_for_text("Whiteboard");
    record("apple-terminal", "hnotes", &session);
    session.send(" ");
    let text = wait_log(&log, "quick look", |text| text.contains("args: -p "));
    assert!(text.contains(".png"), "{text}");
    session.send(" ");
    wait_log(&log, "quick look closed", |text| text.contains("terminated"));
    // In the hnote's page: Space opens it, `q` closes Quick Look before going back.
    session.send(keys::ENTER);
    session.wait_for_text("page 1 / 1");
    session.send(" ");
    wait_log(&log, "a second quick look", |text| text.matches("args: -p ").count() == 2);
    session.wait_for_text("␣ close quick look");
    record("apple-terminal", "hnote-page", &session);
    session.send("q");
    wait_log(&log, "the second closed", |text| text.matches("terminated").count() == 2);
    session.wait_for_text("page 1 / 1");
    // Quitting with Quick Look open closes it too.
    session.send(" ");
    wait_log(&log, "a third quick look", |text| text.matches("args: -p ").count() == 3);
    if let Some(dir) =
        std::env::var_os("RAVEN_TUI_EVIDENCE_DIR").map(|dir| PathBuf::from(dir).join("graphics"))
    {
        std::fs::create_dir_all(&dir).expect("the evidence dir can be made");
        std::fs::write(dir.join("apple-terminal.raw"), session.raw()).expect("the evidence is written");
    }
    session.quit();
    assert_eq!(session.wait_exit(), 0);
    wait_log(&log, "closed at exit", |text| text.matches("terminated").count() == 3);
}
