//! "export pdf…" on the real binary (P2): `desktop/e2e/export-pdf-newlines.spec.ts` — a note
//! typed as two lines, exported, must print as two lines.
//!
//! - Without a desktop app (every pty session's default) the page is saved as `.html`.
//! - With one, the PDF is printed by the REAL `raven-desktop --print-pdf` and its lines are
//!   read back by pdf.js, as the desktop spec does. That test needs the desktop binary, so it
//!   is `#[ignore]`d here and run by `npm run test:tui:pdf`, where a missing binary fails.

use std::path::Path;
use std::time::{Duration, Instant};

use raven_testkit::TempData;

use crate::Keys as _;
use crate::keys;
use crate::refine::{EXPORT, Evidence, start_with_note};

fn lines(token: &str) -> (String, String) {
    (format!("hello1 {token}"), format!("hello2 {token}"))
}

#[test]
fn without_a_desktop_app_export_saves_the_page_as_html() {
    let (line1, line2) = lines("wab194");
    let data = TempData::new();
    let mut evidence = Evidence::new("export-html");
    let mut session = start_with_note(&data, &[], [&line1, &line2]);

    session.send(EXPORT);
    let screen = session.wait_for_text("export pdf to: ~/new note (1).pdf");
    evidence.keep("prompt", ":export: the path prompt, where the desktop shows a save dialog", &screen);
    session.send(keys::ENTER);
    let screen = session.wait_for_text("saved as html");
    evidence.keep("saved", "no desktop app to print with: the page is saved as html", &screen);

    let page = data.path().join("new note (1).html");
    let html = std::fs::read_to_string(&page).expect("the page is read");
    assert!(html.contains(&format!("<p>{line1}<br />{line2}</p>")), "{html}");
    assert!(!data.path().join("new note (1).pdf").exists());
    if let Some(dir) = evidence.dir() {
        std::fs::copy(&page, dir.join("new note (1).html")).expect("the page is kept");
    }
    evidence.finish(&session, "facts: RAVEN_DESKTOP_BIN=none, RAVEN_TUI_OPENER=none");
    session.quit();
    assert_eq!(session.wait_exit(), 0);
}

/// The lines of a PDF, read by pdf.js (`tui/scripts/pdf-lines.mjs`).
fn pdf_lines(pdf: &Path) -> Vec<String> {
    let script = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../scripts/pdf-lines.mjs");
    let output = std::process::Command::new("node")
        .arg(&script)
        .arg(pdf)
        .output()
        .expect("node is needed to read the pdf back");
    assert!(output.status.success(), "pdf-lines.mjs failed: {}", String::from_utf8_lossy(&output.stderr));
    serde_json::from_slice(&output.stdout).expect("pdf-lines.mjs prints a JSON list")
}

#[test]
#[ignore = "needs the desktop binary: run `npm run test:tui:pdf`"]
fn export_pdf_keeps_each_typed_line_on_its_own_line() {
    // A missing native build must FAIL, not skip — a skipped export test proves nothing.
    let desktop = std::env::var("RAVEN_TUI_TEST_DESKTOP_BIN")
        .expect("RAVEN_TUI_TEST_DESKTOP_BIN names the desktop binary (npm run test:tui:pdf sets it)");
    assert!(Path::new(&desktop).is_file(), "no desktop binary at {desktop}");
    let token = format!("wab194-{}", std::process::id());
    let (line1, line2) = lines(&token);
    let data = TempData::new();
    let mut evidence = Evidence::new("export-pdf");
    let mut session = start_with_note(&data, &[("RAVEN_DESKTOP_BIN", &desktop)], [&line1, &line2]);

    session.send(EXPORT);
    let screen = session.wait_for_text("export pdf to: ~/new note (1).pdf");
    evidence.keep("prompt", ":export: the path prompt", &screen);
    session.send(keys::ENTER);
    // The desktop app starts a web view to print: give it the time its own harness does.
    let started = Instant::now();
    let screen = loop {
        let screen = session.screen();
        if screen.contains("note exported as pdf") {
            break screen;
        }
        assert!(!screen.contains("failed to export pdf"), "{screen}");
        assert!(started.elapsed() < Duration::from_secs(90), "the export never finished:\n{screen}");
        std::thread::sleep(Duration::from_millis(20));
    };
    let took = started.elapsed();
    evidence.keep("exported", "printed by raven-desktop --print-pdf: \"note exported as pdf\"", &screen);

    let pdf = data.path().join("new note (1).pdf");
    assert!(pdf.is_file());
    assert!(std::fs::read(&pdf).expect("the pdf is read").starts_with(b"%PDF"));
    // The PDF must print "hello1 …" and "hello2 …" as two separate lines — not glued into one
    // "hello1 … hello2 …" line (the bug in WAB-194).
    let printed = pdf_lines(&pdf);
    let at = printed.iter().position(|line| *line == line1).unwrap_or_else(|| panic!("{printed:?}"));
    assert_eq!(printed.get(at + 1), Some(&line2), "{printed:?}");
    assert!(!printed.iter().any(|line| line.contains(&format!("{line1} {line2}"))), "{printed:?}");

    if let Some(dir) = evidence.dir() {
        std::fs::copy(&pdf, dir.join("new note (1).pdf")).expect("the pdf is kept");
        std::fs::write(dir.join("pdf-lines.json"), serde_json::to_string_pretty(&printed).expect("json"))
            .expect("the lines are kept");
    }
    evidence.finish(
        &session,
        &format!("facts: printed with {desktop} in {took:.1?}; lines read back by pdf.js: {printed:?}"),
    );
    session.quit();
    assert_eq!(session.wait_exit(), 0);
}
