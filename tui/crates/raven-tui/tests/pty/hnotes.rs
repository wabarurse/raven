//! Phase 9 on the v2 pages, on the real binary in a legacy terminal, against the fake API with an
//! api token: `Tab` to the hnotes, an hnote's page drawn in half-blocks (view only: the link
//! picker went with the v2 redesign), the focus coming back refreshing the pages, and a note
//! published with `:share` and opened with `:open` (recorded in `RAVEN_TUI_OPEN_LOG`, never
//! opened).
//!
//! With `RAVEN_TUI_EVIDENCE_DIR` set, each screen the test looks at is also written there as text
//! and as an HTML page with its colours, plus the session's raw output.

use std::path::PathBuf;

use raven_store::{NoteWrite, Store};
use raven_testkit::pty::Session;
use raven_testkit::{FakeApi, TempData};
use serde_json::json;

use crate::Keys as _;
use crate::{keys, start_with};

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

    // 1. Tab: the hnotes, from the server, newest first.
    session.send("\t");
    let screen = session.wait_for("the list", |screen| {
        screen.contains("\u{f040} Whiteboard") && screen.contains("\u{f040} untitled")
    });
    assert!(screen.starts_with(" raven   notes  [hnotes]"), "{screen}");
    evidence.keep("list", "Tab: the hnotes from GET /api/hnotes", &session);

    // 2. `j`, Enter: Whiteboard's pages, page 1 in half-blocks. View only: no "link...".
    session.send("j");
    session.send(keys::ENTER);
    let screen = session.wait_for("the page", |screen| screen.contains("page 1 / 2") && screen.contains('▀'));
    assert!(!screen.contains("link..."), "{screen}");
    evidence.keep("pages", "Whiteboard: page 1 drawn with half-blocks (the fallback of phase 8)", &session);

    // 3. The window gets the focus back: the pages are asked for again.
    let pages =
        |api: &FakeApi| api.api_calls().iter().filter(|call| call.path() == "/api/hnotes/hn-a/pages").count();
    let before = pages(&api);
    session.send(FOCUS_IN);
    api.wait_for("a refresh", |api| pages(api) > before);

    // 4. `q`: back to the list; Tab: the notes; Enter: the note. `:share` publishes it, `:open`
    //    opens its page in the browser (recorded).
    session.send("q");
    session.wait_for("the hnotes", |screen| screen.starts_with(" raven   notes  [hnotes]"));
    session.send("\t");
    session.wait_for_text("Linked note");
    session.send(keys::ENTER);
    session.wait_for_text("live preview");
    // `:share` opens the share settings (owner 2026-11-16); `p` makes the note public.
    session.editor_ex("share");
    session.wait_for_text("p  make public");
    session.send("p");
    session.wait_for_text("the note is public");
    session.send(keys::ESC);
    evidence.keep("published", ":share: the note is public", &session);
    session.editor_ex("open");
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

    session.quit();
    assert_eq!(session.wait_exit(), 0);
    evidence.keep_raw(&session);
    // Every request reached the fake API on loopback with the token, the preview included; none
    // wrote a link.
    let calls = api.api_calls();
    assert!(calls.iter().any(|call| call.path() == PREVIEW));
    assert!(!calls.iter().any(|call| call.path() == "/api/links" && call.method == "POST"));
    for call in &calls {
        assert_eq!(call.authorization.as_deref(), Some("Bearer pty-p9-token"), "{}", call.url);
    }
}
