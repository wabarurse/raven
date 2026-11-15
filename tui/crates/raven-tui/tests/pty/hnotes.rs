//! Phase 9 on the real binary, in a legacy terminal, against the fake API with an api token:
//! the handwritten list, a note's page drawn in half-blocks, the link picker POSTing
//! `/api/links`, the focus coming back refreshing the pages, and a note published from its menu
//! and opened in the browser (recorded in `RAVEN_TUI_OPEN_LOG`, never opened). Google connect
//! went with the settings screen (v2 V1).
//!
//! With `RAVEN_TUI_EVIDENCE_DIR` set, each screen the test looks at is also written there as text
//! and as an HTML page with its colours, plus the session's raw output.

use std::path::PathBuf;

use raven_store::{NoteWrite, Store};
use raven_testkit::pty::Session;
use raven_testkit::{FakeApi, TempData};
use serde_json::json;

use crate::{keys, start_with};

const ALT_1: &str = "\x1b1";
const ALT_2: &str = "\x1b2";
const ALT_M: &str = "\x1bm";
const DOWN: &str = "\x1b[B";
const FOCUS_IN: &str = "\x1b[I";
const TOKEN: &str = "pty-p9-token";
const PREVIEW: &str = "/api/hnotes/hn-a/pages/p1/blobs/preview";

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

    fn keep(&mut self, name: &str, what: &str, session: &Session) {
        self.step += 1;
        if let Some(dir) = &self.dir {
            let stem = format!("{:02}-{name}", self.step);
            let text = format!("{what}\n{}\n{}\n", "=".repeat(120), session.screen());
            std::fs::write(dir.join(format!("{stem}.txt")), text).expect("evidence is written");
            std::fs::write(dir.join(format!("{stem}.html")), session.html()).expect("evidence is written");
        }
    }

    fn keep_raw(&self, session: &Session) {
        if let Some(dir) = &self.dir {
            std::fs::write(dir.join("session.ansi"), session.raw()).expect("the raw output is written");
        }
    }
}

/// A US Letter page at 2× with thin strokes of writing on ruled paper (`raven_testkit::pages`).
fn page_png() -> Vec<u8> {
    raven_testkit::pages::written_page_png(1224, 1584)
}

fn serve(api: &FakeApi) {
    api.require_token(Some(TOKEN));
    api.remote(|remote| {
        let hnote = |id: &str, title: Option<&str>, updated: &str| {
            json!({ "id": id, "title": title, "previewUrl": null, "isPinned": false,
                "createdAt": "2026-09-01T00:00:00Z", "updatedAt": updated })
        };
        remote.set_hnotes(vec![
            hnote("hn-a", Some("Whiteboard"), "2026-09-03T00:00:00Z"),
            hnote("hn-b", None, "2026-09-04T00:00:00Z"),
        ]);
        let page = |id: &str, position: i64, preview: Option<String>| {
            json!({ "id": id, "hnoteId": "hn-a", "position": position, "previewUrl": preview, "drawingUrl": null,
                "backgroundUrl": null, "template": "blank", "images": [],
                "createdAt": "2026-09-01T00:00:00Z", "updatedAt": "2026-09-03T00:00:00Z" })
        };
        remote.set_pages(
            "hn-a",
            vec![page("p2", 1, None), page("p1", 0, Some(format!("{{origin}}{PREVIEW}?v=2026-09-03")))],
        );
        remote.set_pages("hn-b", Vec::new());
        remote.set_blob(PREVIEW, "image/png", page_png());
    });
}

/// The cell where `needle` starts on screen.
fn cell(screen: &str, needle: &str, from_column: usize) -> (u16, u16) {
    screen
        .lines()
        .enumerate()
        .find_map(|(row, line)| {
            let chars: Vec<char> = line.chars().collect();
            let wanted: Vec<char> = needle.chars().collect();
            (from_column..chars.len().saturating_sub(wanted.len() - 1))
                .find(|&column| chars[column..column + wanted.len()] == wanted[..])
                .map(|column| (column as u16, row as u16))
        })
        .unwrap_or_else(|| panic!("{needle:?} is not on screen:\n{screen}"))
}

#[test]
fn handwritten_notes_links_connections_and_sharing_work_in_a_real_terminal() {
    let api = FakeApi::start();
    serve(&api);
    let data = TempData::new();
    {
        let mut store = Store::open(&data.db_path()).expect("the database opens");
        let note = NoteWrite { title: Some("Linked note".to_owned()), ..NoteWrite::content("body") };
        store.create_note(&note).expect("a note is created");
    }
    let opened = data.path().join("opened.log");
    let env = [
        ("RAVEN_TEST_API_URL", api.url()),
        ("RAVEN_API_TOKEN", TOKEN.to_owned()),
        ("RAVEN_TUI_OPEN_LOG", opened.to_string_lossy().into_owned()),
    ];
    let env: Vec<(&str, &str)> = env.iter().map(|(key, value)| (*key, value.as_str())).collect();
    let mut evidence = Evidence::new("hnotes");
    let mut session = start_with(&data, 120, 36, &env);
    session.wait_for_text("Linked note");

    // 1. Alt-2: the handwritten list, from the server.
    session.send(ALT_2);
    let screen =
        session.wait_for("the list", |screen| screen.contains("Whiteboard") && screen.contains("untitled"));
    assert!(screen.contains("select a handwritten note"), "{screen}");
    evidence.keep("list", "Alt-2: the handwritten list from GET /api/hnotes", &session);

    // 2. A click on the row: the note's tab, its title with "link...", page 1 in half-blocks.
    let (x, y) = cell(&screen, "Whiteboard", 3);
    session.send(&keys::click(x, y));
    let screen = session.wait_for("the page", |screen| {
        screen.contains("link...") && screen.contains("2 pages") && screen.contains('▀')
    });
    evidence.keep(
        "pane",
        "Whiteboard open: page 1 drawn with half-blocks (the fallback of phase 8)",
        &session,
    );
    assert!(screen.contains("2 handwritten notes"), "{screen}");

    // 3. `l`: the link picker; typing and Enter POSTs the link.
    session.send("l");
    session.wait_for_text("link picker");
    session.send("Linked");
    session.wait_for_text("Linked note");
    evidence.keep("picker", "l: the link picker, filtered", &session);
    session.send(keys::ENTER);
    api.wait_for("the link", |api| api.remote(|remote| !remote.links().is_empty()));
    session.wait_for_text("linked");
    session.send(keys::ESC);
    session.wait_for("the picker closed", |screen| !screen.contains("link picker"));

    // 4. The window gets the focus back: the pages are asked for again.
    let pages =
        |api: &FakeApi| api.api_calls().iter().filter(|call| call.path() == "/api/hnotes/hn-a/pages").count();
    let before = pages(&api);
    session.send(FOCUS_IN);
    api.wait_for("a refresh", |api| pages(api) > before);

    // 5. A note published from its menu, then opened in the browser (recorded).
    session.send(ALT_1);
    session.wait_for_text("Linked note");
    session.send(keys::ENTER);
    session.wait_for_text("live preview");
    // Walk to "public link" by its place in the menu: from "live", seven items down.
    session.send(ALT_M);
    session.wait_for_text("public link");
    for _ in 0..7 {
        session.send(DOWN);
    }
    session.send(keys::ENTER);
    session.wait_for_text("✓ public link");
    evidence.keep("published", "public link: on (the menu stays open)", &session);
    session.send(DOWN);
    session.send(keys::ENTER);
    let deadline = std::time::Instant::now() + std::time::Duration::from_secs(10);
    let log = loop {
        let log = std::fs::read_to_string(&opened).unwrap_or_default();
        if log.lines().count() >= 1 || std::time::Instant::now() > deadline {
            break log;
        }
        std::thread::sleep(std::time::Duration::from_millis(50));
    };
    let lines: Vec<&str> = log.lines().collect();
    assert_eq!(lines.len(), 1, "only the public link was opened: {log}");
    assert!(
        lines.first().is_some_and(|line| line.starts_with(&format!("{}/share/note/", api.url()))),
        "{log}"
    );

    session.send(keys::CTRL_Q);
    assert_eq!(session.wait_exit(), 0);
    evidence.keep_raw(&session);
    // Every request reached the fake API on loopback with the token, the preview included.
    let calls = api.api_calls();
    assert!(calls.iter().any(|call| call.path() == PREVIEW));
    for call in &calls {
        assert_eq!(call.authorization.as_deref(), Some("Bearer pty-p9-token"), "{}", call.url);
    }
}
