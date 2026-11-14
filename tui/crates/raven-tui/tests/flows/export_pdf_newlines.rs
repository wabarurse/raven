//! `desktop/e2e/export-pdf-newlines.spec.ts` (WAB-194, "export pdf doesnt show new lines"): a
//! note typed as `hello1⏎hello2` must export as two lines. The spec creates a note, types two
//! lines, chooses "export pdf…" and reads the lines back out of the PDF the real Tauri binary
//! rendered; only the save dialog is replaced by a fixed path.
//!
//! Here the save dialog is a path prompt, and what prints is whatever stands in for the desktop
//! binary: these flows check the page the export thread hands over (each typed line on its own)
//! and everything around it — the prompt, the fallback when no desktop app is found, a file
//! that is already there, a print that fails. The same scenario on the real `raven-tui` binary
//! with the real `raven-desktop --print-pdf`, lines read back by pdf.js, is
//! `tests/pty/export_pdf.rs` (`npm run test:tui:pdf`).

use std::path::{Path, PathBuf};

use crossterm::event::KeyCode;
use raven_tui::export::{EXPORTED, SAVED_HTML, SAVED_HTML_OPENED};
use raven_tui::export_worker::{ExportEvent, Opener};
use raven_tui::screens::strip::{EXPORT_LABEL, EXPORT_REPLACE_LABEL};
use raven_tui::screens::{EXPORT_PROMPT, NOTE};

use crate::support::Harness;

const LINE1: &str = "hello1 wab194";
const LINE2: &str = "hello2 wab194";

/// An executable shell script in the data dir.
#[cfg(unix)]
fn script(harness: &Harness, name: &str, body: &str) -> PathBuf {
    use std::os::unix::fs::PermissionsExt as _;
    let path = harness.data.path().join(name);
    std::fs::write(&path, format!("#!/bin/sh\n{body}\n")).expect("the script is written");
    std::fs::set_permissions(&path, std::fs::Permissions::from_mode(0o755)).expect("chmod");
    path
}

/// A new note holding the two typed lines, saved.
fn two_lines() -> Harness {
    let mut harness = Harness::new(120, 40);
    harness.ctrl('n');
    harness.type_text(&format!("{LINE1}\n{LINE2}"));
    // The note autosaves (debounced) as two lines.
    harness.advance(800);
    assert_eq!(harness.stored("new note (1)").as_deref(), Some(format!("{LINE1}\n{LINE2}").as_str()));
    harness
}

/// Note options → "export pdf…".
fn choose_export(harness: &mut Harness) {
    harness.alt('m');
    assert!(harness.menu().iter().any(|item| item == "export pdf…"), "{:?}", harness.menu());
    harness.choose("export pdf…");
    assert_eq!(harness.app.focus, EXPORT_PROMPT);
}

fn prompt_path(harness: &Harness) -> String {
    harness.app.export.prompt.as_ref().map(|prompt| prompt.path.clone()).unwrap_or_default()
}

/// The text a stand-in program writes to `path`, once it is whole. The program runs on its own
/// (the opener is spawned, not waited for), so the file can exist before its line is in it:
/// `echo … > file` creates the file, then writes. Reading as soon as it existed is the race
/// that failed this flow once (P9, P10): an empty read. A file counts as written when it ends
/// with the newline `echo` puts last.
fn wait_for_line(path: &Path) -> String {
    let deadline = std::time::Instant::now() + std::time::Duration::from_secs(10);
    loop {
        if let Ok(text) = std::fs::read_to_string(path)
            && text.ends_with('\n')
        {
            return text;
        }
        assert!(std::time::Instant::now() < deadline, "{} was never written", path.display());
        std::thread::sleep(std::time::Duration::from_millis(10));
    }
}

#[cfg(unix)]
#[test]
fn export_pdf_keeps_each_typed_line_on_its_own_line() {
    let mut harness = two_lines();
    // What stands in for `raven-desktop`: it keeps the page it was asked to print and "prints".
    let page = harness.data.path().join("printed.html");
    let args = harness.data.path().join("args.txt");
    let desktop = script(
        &harness,
        "raven-desktop",
        &format!(
            "echo \"$1|$RAVEN_HEADLESS|$RAVEN_TEST_API_URL\" > '{}'\ncp \"$2\" '{}'\necho '%PDF-stand-in' > \"$3\"",
            args.display(),
            page.display()
        ),
    );
    harness.printer.desktop_bin = Some(desktop.to_string_lossy().into_owned());

    choose_export(&mut harness);
    // The save dialog's stand-in: `<title>.pdf`, in the home directory of this run.
    assert_eq!(prompt_path(&harness), "~/new note (1).pdf");
    let screen = harness.screen();
    assert!(screen.contains(EXPORT_LABEL.trim_end()) && screen.contains("~/new note (1).pdf"), "{screen}");
    harness.key(KeyCode::Enter);

    let pdf = harness.data.path().join("new note (1).pdf");
    assert_eq!(harness.exports, [ExportEvent::Pdf { path: pdf.clone() }]);
    assert!(harness.screen().contains(EXPORTED), "{}", harness.screen());
    assert!(pdf.exists());
    assert_eq!(harness.app.focus, NOTE, "the keyboard is back in the note");
    assert!(harness.app.export.prompt.is_none() && harness.app.export.exporting.is_none());

    // The page must hold "hello1 …" and "hello2 …" as two separate lines — not glued into one
    // "hello1 … hello2 …" line (the bug in WAB-194).
    let html = std::fs::read_to_string(&page).expect("the printed page is read");
    assert!(html.contains(&format!("<p>{LINE1}<br />{LINE2}</p>")), "{html}");
    assert!(!html.contains(&format!("{LINE1} {LINE2}")), "{html}");
    assert!(html.contains("<title>new note (1)</title>"), "{html}");
    // The desktop binary was asked to print, headless and pinned to loopback.
    let args = std::fs::read_to_string(&args).expect("the arguments are read");
    assert_eq!(args.trim(), "--print-pdf|1|http://127.0.0.1:1");
}

#[cfg(unix)]
#[test]
fn without_a_desktop_app_the_page_is_saved_as_html_and_opened_in_the_browser() {
    let mut harness = two_lines();
    let opened = harness.data.path().join("opened.txt");
    // Written beside the file and moved into place, so the file never exists half-written.
    let browser = script(
        &harness,
        "browser",
        &format!("echo \"$1\" > '{0}.part' && mv '{0}.part' '{0}'", opened.display()),
    );
    // No desktop binary (every flow's default); the "browser" records what it is given.
    assert_eq!(harness.printer.desktop_binary(), None);
    harness.printer.opener = Opener::Program(browser);

    // Alt-p is the menu item's key.
    harness.alt('p');
    assert_eq!(prompt_path(&harness), "~/new note (1).pdf");
    harness.key(KeyCode::Enter);

    let page = harness.data.path().join("new note (1).html");
    assert_eq!(harness.exports, [ExportEvent::Html { path: page.clone(), opened: true }]);
    assert!(harness.screen().contains(SAVED_HTML_OPENED), "{}", harness.screen());
    assert!(!harness.data.path().join("new note (1).pdf").exists(), "nothing pretends to be a pdf");
    let html = std::fs::read_to_string(&page).expect("the page is read");
    assert!(html.contains(&format!("<p>{LINE1}<br />{LINE2}</p>")), "{html}");
    assert_eq!(wait_for_line(&opened).trim(), page.to_string_lossy());

    // With nothing to open it either, the message says to open it.
    harness.printer.opener = Opener::None;
    harness.alt('p');
    harness.type_text("~/second.pdf");
    harness.key(KeyCode::Enter);
    assert!(harness.screen().contains(SAVED_HTML), "{}", harness.screen());
    assert!(harness.data.path().join("second.html").exists());
}

#[test]
fn the_path_prompt_edits_cancels_and_asks_before_writing_over_a_file() {
    let mut harness = two_lines();

    // Esc cancels: nothing is exported and the keyboard is back in the note.
    harness.alt('p');
    assert_eq!(harness.app.focus, EXPORT_PROMPT);
    harness.key(KeyCode::Esc);
    assert!(harness.app.export.prompt.is_none());
    assert_eq!(harness.app.focus, NOTE);
    assert!(harness.exports.is_empty());

    // The offered path is selected: typing replaces it, Backspace edits it. `~/` is the home
    // directory, and a folder that is not there is an error, not a new folder.
    harness.alt('p');
    harness.type_text("~/nowhere/out.pdX");
    harness.key(KeyCode::Backspace);
    harness.type_text("f");
    assert_eq!(prompt_path(&harness), "~/nowhere/out.pdf");
    harness.key(KeyCode::Enter);
    assert!(matches!(harness.exports.last(), Some(ExportEvent::Failed(_))), "{:?}", harness.exports);
    assert!(harness.screen().contains("failed to export pdf"), "{}", harness.screen());

    // The next export is offered in the folder last typed.
    harness.alt('p');
    assert_eq!(prompt_path(&harness), "~/nowhere/new note (1).pdf");
    harness.type_text("~/out.pdf");
    harness.key(KeyCode::Enter);
    let page = harness.data.path().join("out.html");
    assert!(matches!(harness.exports.last(), Some(ExportEvent::Html { .. })));
    std::fs::write(&page, "kept").expect("the file is replaced by hand");

    // A file is already there: the prompt comes back and says so; Enter again replaces it.
    harness.alt('p');
    harness.type_text("~/out.pdf");
    harness.key(KeyCode::Enter);
    assert!(matches!(harness.exports.last(), Some(ExportEvent::Exists { .. })));
    assert_eq!(std::fs::read_to_string(&page).expect("read"), "kept");
    assert_eq!(harness.app.focus, EXPORT_PROMPT);
    assert!(harness.screen().contains(EXPORT_REPLACE_LABEL), "{}", harness.screen());
    // Editing the path is a new question, not a yes.
    harness.type_text("x");
    assert!(!harness.screen().contains(EXPORT_REPLACE_LABEL));
    harness.key(KeyCode::Backspace);
    assert!(harness.screen().contains(EXPORT_REPLACE_LABEL));
    harness.key(KeyCode::Enter);
    assert!(matches!(harness.exports.last(), Some(ExportEvent::Html { .. })));
    assert!(std::fs::read_to_string(&page).expect("read").starts_with("<!doctype html>"));
}

#[cfg(unix)]
#[test]
fn a_print_that_fails_says_so_and_the_text_typed_since_the_last_save_is_exported() {
    let mut harness = two_lines();
    let failing = script(&harness, "raven-desktop", "exit 3");
    harness.printer.desktop_bin = Some(failing.to_string_lossy().into_owned());
    harness.alt('p');
    harness.key(KeyCode::Enter);
    assert!(matches!(harness.exports.last(), Some(ExportEvent::Failed(_))));
    assert!(harness.screen().contains("failed to export pdf"), "{}", harness.screen());
    assert!(!harness.data.path().join("new note (1).pdf").exists());

    // `exportPdf` saves first and exports what the editor holds: text typed a moment ago is in.
    harness.printer.desktop_bin = Some("none".to_owned());
    harness.type_text("\nhello3");
    harness.alt('p');
    assert_eq!(
        harness.stored("new note (1)").as_deref(),
        Some(format!("{LINE1}\n{LINE2}\nhello3").as_str()),
        "the note was saved before the prompt opened"
    );
    harness.key(KeyCode::Enter);
    let html = std::fs::read_to_string(harness.data.path().join("new note (1).html")).expect("read");
    assert!(html.contains(&format!("<p>{LINE1}<br />{LINE2}<br />hello3</p>")), "{html}");
}

/// The race of `without_a_desktop_app_…` (P9 saw it fail once): a program that creates its file
/// first and writes its line later. Reading on existence alone got "" here; `wait_for_line`
/// waits for the line.
#[cfg(unix)]
#[test]
fn a_file_the_opener_is_still_writing_is_read_once_whole() {
    let dir = tempfile::tempdir().expect("temp dir");
    let file = dir.path().join("opened.txt");
    let mut writer = std::process::Command::new("sh")
        .arg("-c")
        .arg(format!(": > '{0}'; sleep 0.3; echo /the/page.html >> '{0}'", file.display()))
        .spawn()
        .expect("sh runs");
    let deadline = std::time::Instant::now() + std::time::Duration::from_secs(10);
    while !file.exists() {
        assert!(std::time::Instant::now() < deadline, "the file was never created");
        std::thread::sleep(std::time::Duration::from_millis(5));
    }
    assert_eq!(std::fs::read_to_string(&file).expect("read"), "", "it exists before its line is in it");
    assert_eq!(wait_for_line(&file), "/the/page.html\n");
    writer.wait().expect("sh ends");
}
