//! A handwritten page with real strokes, on the real binary in an Apple Terminal-like pty (no
//! graphics protocol: half-blocks, truecolour): the writing is visible in the pane, `p`
//! previews the page full-screen, `o` writes a temp .png and hands it to the system viewer
//! (here a recording script, never `open` / `xdg-open`), and the note menu (Alt-M) has both.
//!
//! With `RAVEN_TUI_EVIDENCE_DIR` set, the screens are written there as text and HTML.

use std::path::PathBuf;

use raven_testkit::pages::{INK, written_page_png};
use raven_testkit::pty::Session;
use raven_testkit::{FakeApi, TempData};
use serde_json::json;

use crate::{keys, start_with};

const ALT_2: &str = "\x1b2";
const ALT_M: &str = "\x1bm";
const TOKEN: &str = "pty-preview-token";
const PREVIEW: &str = "/api/hnotes/hn-a/pages/p1/blobs/preview";

fn ink_hex() -> String {
    format!("#{:02x}{:02x}{:02x}", INK[0], INK[1], INK[2])
}

/// The rows of the screen that show ink.
fn inked_rows(session: &Session) -> usize {
    let ink = ink_hex();
    session.html().lines().filter(|line| line.contains(&ink)).count()
}

fn keep(name: &str, what: &str, session: &Session) {
    if let Some(dir) =
        std::env::var_os("RAVEN_TUI_EVIDENCE_DIR").map(|dir| PathBuf::from(dir).join("hnote-preview"))
    {
        std::fs::create_dir_all(&dir).expect("the evidence dir can be made");
        std::fs::write(
            dir.join(format!("{name}.txt")),
            format!("{what}\n{}\n{}\n", "=".repeat(120), session.screen()),
        )
        .expect("evidence is written");
        std::fs::write(dir.join(format!("{name}.html")), session.html()).expect("evidence is written");
    }
}

#[cfg(unix)]
#[test]
fn a_written_page_shows_its_strokes_previews_full_screen_and_opens_externally() {
    let api = FakeApi::start();
    api.require_token(Some(TOKEN));
    api.remote(|remote| {
        remote.set_hnotes(vec![
            json!({ "id": "hn-a", "title": "Whiteboard", "previewUrl": null, "isPinned": false,
            "createdAt": "2026-09-01T00:00:00Z", "updatedAt": "2026-09-03T00:00:00Z" }),
        ]);
        remote.set_pages(
            "hn-a",
            vec![json!({ "id": "p1", "hnoteId": "hn-a", "position": 0,
                "previewUrl": format!("{{origin}}{PREVIEW}?v=2026-09-03"), "drawingUrl": null,
                "backgroundUrl": null, "template": "lined", "images": [],
                "createdAt": "2026-09-01T00:00:00Z", "updatedAt": "2026-09-03T00:00:00Z" })],
        );
        remote.set_blob(PREVIEW, "image/png", written_page_png(1224, 1584));
    });
    let data = TempData::new();
    // The "system viewer": a script that writes down what it was asked to open.
    let log = data.path().join("viewer.log");
    let viewer = data.path().join("viewer.sh");
    std::fs::write(&viewer, format!("#!/bin/sh\necho \"$1\" >> '{}'\n", log.display())).expect("script");
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        std::fs::set_permissions(&viewer, std::fs::Permissions::from_mode(0o755)).expect("executable");
    }
    let env = [
        ("RAVEN_TEST_API_URL", api.url()),
        ("RAVEN_API_TOKEN", TOKEN.to_owned()),
        ("RAVEN_TUI_OPENER", viewer.to_string_lossy().into_owned()),
        ("TERM_PROGRAM", "Apple_Terminal".to_owned()),
    ];
    let env: Vec<(&str, &str)> = env.iter().map(|(key, value)| (*key, value.as_str())).collect();
    let mut session = start_with(&data, 120, 40, &env);
    session.wait_for_text("no notes yet");

    session.send(ALT_2);
    let screen = session.wait_for_text("Whiteboard");
    let (row, line) =
        screen.lines().enumerate().find(|(_, line)| line.contains("Whiteboard")).expect("the row");
    let column = line[..line.find("Whiteboard").expect("on the row")].chars().count() as u16;
    session.send(&keys::click(column, row as u16));
    session.wait_for("the page", |screen| screen.contains("1 page") && screen.contains('▀'));
    // Give the picture its frame, then look at it.
    session.wait_for("the writing", |_| inked_rows(&session) >= 8);
    keep("01-pane", "Whiteboard open: page 1 in half-blocks, strokes kept (ink.rs)", &session);
    let pane_rows = inked_rows(&session);
    assert!(pane_rows >= 8, "the writing shows on {pane_rows} rows");
    let screen = session.screen();
    assert!(screen.contains("p preview · o open externally"), "{screen}");

    // `p`: the page full-screen in the viewer, bigger than in the column.
    session.send("p");
    session.wait_for_text("+/- zoom");
    session.wait_for("the preview's writing", |_| inked_rows(&session) > pane_rows.min(20));
    keep("02-preview", "p: the page full-screen in the viewer (zoom and pan)", &session);
    session.send(keys::ESC);
    session.wait_for("back in the pane", |screen| screen.contains("p preview · o open externally"));

    // `o`: a temp .png, handed to the system viewer (the recording script).
    session.send("o");
    let deadline = std::time::Instant::now() + std::time::Duration::from_secs(10);
    let opened = loop {
        if let Ok(text) = std::fs::read_to_string(&log)
            && !text.trim().is_empty()
        {
            break PathBuf::from(text.trim());
        }
        assert!(std::time::Instant::now() < deadline, "the viewer was never asked");
        std::thread::sleep(std::time::Duration::from_millis(50));
    };
    assert!(opened.extension().is_some_and(|ext| ext == "png"), "{opened:?}");
    assert_eq!(std::fs::read(&opened).ok(), Some(written_page_png(1224, 1584)), "the copy is the page");

    // Alt-M: the handwritten tab's menu.
    session.send(ALT_M);
    let screen = session.wait_for_text("open page externally");
    assert!(screen.contains("preview page"), "{screen}");
    keep("03-menu", "Alt-M on a handwritten tab: preview page, open page externally", &session);
    session.send(keys::ESC);
    // A legacy terminal reads Esc then Ctrl-Q sent together as Alt-Ctrl-Q: wait between.
    session.wait_for("the menu closed", |screen| !screen.contains("open page externally"));
    session.send(keys::CTRL_Q);
    assert_eq!(session.wait_exit(), 0);
}
