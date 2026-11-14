//! The export thread (P2): a note as PDF, off the UI thread.
//!
//! The HTML is the desktop's (`raven_core::export::build_note_html`, held byte for byte to
//! `exportNotePdf.ts`). A terminal has no web view to print it, so the printing is done by the
//! desktop app itself: `raven-desktop --print-pdf <in.html> <out.pdf>` — the same hidden WebKit
//! view its own "export pdf…" uses, and what its e2e suite runs. When no desktop app is found
//! the HTML is saved next to where the PDF would be and opened in the browser to print.
//!
//! The desktop binary runs headless on a scratch data dir of its own
//! (`RAVEN_USER_DATA_DIR`), which also pins it to loopback (`test_api_override` in
//! `desktop/src-tauri/src/lib.rs`): it never opens the desktop's notes and never syncs.

use std::path::{Path, PathBuf};
use std::process::{Command as Process, Stdio};
use std::sync::Arc;
use std::time::{Duration, Instant};

use crossbeam_channel::{Receiver, Sender, unbounded};
use raven_core::export::build_note_html;
use raven_core::knowledge::NoteIndex;

use crate::event::Event;

/// `RAVEN_DESKTOP_BIN`: the desktop binary to print with. `none` turns printing off (the HTML
/// fallback applies); unset, the installed app is looked for.
pub const DESKTOP_BIN_ENV: &str = "RAVEN_DESKTOP_BIN";
/// `RAVEN_TUI_OPENER`: the program that opens the exported HTML (given the file's path) instead
/// of the system's. `none` opens nothing. Every test sets it.
pub const OPENER_ENV: &str = "RAVEN_TUI_OPENER";
/// The desktop app's executable.
pub const DESKTOP_BIN_NAME: &str = "raven-desktop";
/// The desktop harness gives a print the same time (`execFile(..., { timeout: 60_000 })`).
const PRINT_TIMEOUT: Duration = Duration::from_secs(60);

/// The knowledge index, compared by identity so a request can sit in a `Command`.
#[derive(Clone)]
pub struct IndexRef(pub Arc<NoteIndex>);

impl PartialEq for IndexRef {
    fn eq(&self, other: &Self) -> bool {
        Arc::ptr_eq(&self.0, &other.0)
    }
}
impl Eq for IndexRef {}
impl std::fmt::Debug for IndexRef {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str("IndexRef")
    }
}

/// One note to export.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct ExportRequest {
    pub id: String,
    pub title: String,
    /// The text as the editor has it.
    pub content: Arc<str>,
    /// For the notes it embeds.
    pub index: IndexRef,
    /// Where the PDF goes, as typed (a leading `~/` is the home directory; a relative path is
    /// relative to where the app was started).
    pub path: String,
    /// Write over a file that is already there.
    pub replace: bool,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum ExportEvent {
    /// The PDF is written.
    Pdf {
        path: PathBuf,
    },
    /// No desktop app to print with: the HTML is written instead, and `opened` says whether
    /// a browser was started on it.
    Html {
        path: PathBuf,
        opened: bool,
    },
    /// Something is already at the path, and the request did not say to replace it.
    Exists {
        request: ExportRequest,
        path: PathBuf,
    },
    Failed(String),
}

/// What opens the exported HTML.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Opener {
    /// `open` on macOS, `xdg-open` elsewhere.
    System,
    /// This program, with the file's path as its argument.
    Program(PathBuf),
    None,
}

/// What the export thread prints and opens with.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Printer {
    /// `RAVEN_DESKTOP_BIN`, as set.
    pub desktop_bin: Option<String>,
    pub opener: Opener,
    pub home: Option<PathBuf>,
    /// `PATH`, to look for the desktop binary on.
    pub path_var: Option<String>,
    /// Where the app was started: what a relative export path is relative to.
    pub cwd: PathBuf,
}

impl Printer {
    pub fn from_env(var: impl Fn(&str) -> Option<String>) -> Self {
        let opener = match var(OPENER_ENV) {
            None => Opener::System,
            Some(value) if value == "none" => Opener::None,
            Some(program) => Opener::Program(program.into()),
        };
        Self {
            desktop_bin: var(DESKTOP_BIN_ENV),
            opener,
            home: var("HOME").map(PathBuf::from),
            path_var: var("PATH"),
            cwd: std::env::current_dir().unwrap_or_else(|_| PathBuf::from(".")),
        }
    }

    /// The desktop binary to print with, if there is one: `RAVEN_DESKTOP_BIN` when set (`none`
    /// means there is none), otherwise the installed app (macOS: `/Applications/raven.app`,
    /// then `~/Applications`), otherwise `raven-desktop` on `PATH`.
    pub fn desktop_binary(&self) -> Option<PathBuf> {
        if let Some(set) = &self.desktop_bin {
            let path = PathBuf::from(set);
            return (set != "none" && path.is_file()).then_some(path);
        }
        let mut candidates = Vec::new();
        if cfg!(target_os = "macos") {
            let inside = Path::new("raven.app/Contents/MacOS").join(DESKTOP_BIN_NAME);
            candidates.push(Path::new("/Applications").join(&inside));
            if let Some(home) = &self.home {
                candidates.push(home.join("Applications").join(&inside));
            }
        }
        if let Some(path_var) = &self.path_var {
            candidates.extend(std::env::split_paths(path_var).map(|dir| dir.join(DESKTOP_BIN_NAME)));
        }
        candidates.into_iter().find(|path| path.is_file())
    }

    /// The path as the file system has it: `~/` is the home directory, a relative path starts
    /// where the app was started.
    pub fn resolve(&self, typed: &str) -> PathBuf {
        let typed = typed.trim();
        if let Some(rest) = typed.strip_prefix("~/")
            && let Some(home) = &self.home
        {
            return home.join(rest);
        }
        let path = PathBuf::from(typed);
        if path.is_absolute() { path } else { self.cwd.join(path) }
    }

    /// Where a new export is offered: the downloads folder when there is one, otherwise the
    /// home directory, otherwise where the app was started. Shown with `~` for the home.
    pub fn default_dir(&self) -> String {
        match &self.home {
            Some(home) if home.join("Downloads").is_dir() => "~/Downloads".to_owned(),
            Some(home) if home.is_dir() => "~".to_owned(),
            _ => self.cwd.to_string_lossy().into_owned(),
        }
    }
}

/// A directory of this run's own for the print: the input page, and the desktop binary's
/// throwaway data dir. Removed when dropped.
struct Scratch(PathBuf);

impl Scratch {
    fn new() -> std::io::Result<Self> {
        // The clock alone named two prints of one process the same when they started in the
        // same microsecond (macOS's clock steps by 1 µs): the first to finish removed the
        // directory under the other's printer. A counter makes every name of a process its own,
        // and `create_dir` (not `create_dir_all`) refuses a directory that is already there.
        static NEXT: std::sync::atomic::AtomicU64 = std::sync::atomic::AtomicU64::new(0);
        let nanos =
            std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).map_or(0, |at| at.as_nanos());
        let count = NEXT.fetch_add(1, std::sync::atomic::Ordering::Relaxed);
        let dir =
            std::env::temp_dir().join(format!("raven-tui-print-{}-{nanos}-{count}", std::process::id()));
        std::fs::create_dir(&dir)?;
        Ok(Self(dir))
    }
}

impl Drop for Scratch {
    fn drop(&mut self) {
        let _ = std::fs::remove_dir_all(&self.0);
    }
}

/// `raven-desktop --print-pdf in.html out.pdf`, headless, on a data dir of its own.
fn print_pdf(binary: &Path, html: &str, out: &Path) -> Result<(), String> {
    let scratch = Scratch::new().map_err(|error| error.to_string())?;
    let input = scratch.0.join("print-input.html");
    std::fs::write(&input, html).map_err(|error| format!("{}: {error}", input.display()))?;
    let mut child = Process::new(binary)
        .arg("--print-pdf")
        .arg(&input)
        .arg(out)
        // Its own data dir: the desktop's notes are not opened, and a headless run with its own
        // data dir only ever talks to loopback. Nothing listens on port 1.
        .env("RAVEN_USER_DATA_DIR", scratch.0.join("print-app"))
        .env("RAVEN_TEST_API_URL", "http://127.0.0.1:1")
        .env("RAVEN_HEADLESS", "1")
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .spawn()
        .map_err(|error| format!("{}: {error}", binary.display()))?;
    let started = Instant::now();
    let status = loop {
        match child.try_wait() {
            Ok(Some(status)) => break status,
            Ok(None) if started.elapsed() > PRINT_TIMEOUT => {
                let _ = child.kill();
                let _ = child.wait();
                return Err("the desktop app took too long to print".to_owned());
            }
            Ok(None) => std::thread::sleep(Duration::from_millis(25)),
            Err(error) => return Err(error.to_string()),
        }
    };
    if !status.success() {
        return Err(format!("the desktop app could not print it ({status})"));
    }
    if !out.is_file() {
        return Err("the desktop app wrote no pdf".to_owned());
    }
    Ok(())
}

fn open_in_browser(opener: &Opener, path: &Path) -> bool {
    let program: PathBuf = match opener {
        Opener::None => return false,
        Opener::Program(program) => program.clone(),
        Opener::System if cfg!(target_os = "macos") => "open".into(),
        Opener::System => "xdg-open".into(),
    };
    Process::new(program)
        .arg(path)
        .stdin(Stdio::null())
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .spawn()
        .is_ok()
}

/// Carries out one export.
pub fn export(printer: &Printer, request: ExportRequest) -> ExportEvent {
    let typed = printer.resolve(&request.path);
    if request.path.trim().ends_with('/') || typed.is_dir() {
        return ExportEvent::Failed(format!("that is a folder: {}", typed.display()));
    }
    let binary = printer.desktop_binary();
    // Without a printer the page itself is what gets written, under its own extension.
    let target = if binary.is_some() { typed } else { typed.with_extension("html") };
    if target.is_dir() {
        return ExportEvent::Failed(format!("that is a folder: {}", target.display()));
    }
    if target.exists() && !request.replace {
        return ExportEvent::Exists { request, path: target };
    }
    if let Some(parent) = target.parent().filter(|parent| !parent.as_os_str().is_empty())
        && !parent.is_dir()
    {
        return ExportEvent::Failed(format!("no such folder: {}", parent.display()));
    }
    let html = build_note_html(&request.id, &request.title, &request.content, &request.index.0);
    match binary {
        Some(binary) => match print_pdf(&binary, &html, &target) {
            Ok(()) => ExportEvent::Pdf { path: target },
            Err(error) => ExportEvent::Failed(error),
        },
        None => match std::fs::write(&target, html) {
            Ok(()) => {
                let opened = open_in_browser(&printer.opener, &target);
                ExportEvent::Html { path: target, opened }
            }
            Err(error) => ExportEvent::Failed(format!("{error}: {}", target.display())),
        },
    }
}

/// Starts the thread. It ends when the sender is dropped; it is not waited for at exit.
pub fn spawn(printer: Printer, events: Sender<Event>) -> Sender<ExportRequest> {
    let (requests_tx, requests): (Sender<ExportRequest>, Receiver<ExportRequest>) = unbounded();
    let _ = std::thread::Builder::new().name("export".to_owned()).spawn(move || {
        for request in requests {
            if events.send(Event::Export(export(&printer, request))).is_err() {
                break;
            }
        }
    });
    requests_tx
}

#[cfg(test)]
mod tests {
    use super::*;

    /// The export_pdf_newlines flake (seen by P9 and P10): two prints at once shared one scratch
    /// directory, and the first to end removed the other's input page before it was printed.
    #[test]
    fn prints_started_together_never_share_a_scratch_dir() {
        let scratches: Vec<Scratch> = std::thread::scope(|scope| {
            let handles: Vec<_> = (0..16).map(|_| scope.spawn(|| Scratch::new().expect("made"))).collect();
            handles.into_iter().map(|handle| handle.join().expect("joined")).collect()
        });
        let mut names: Vec<&PathBuf> = scratches.iter().map(|scratch| &scratch.0).collect();
        names.sort();
        names.dedup();
        assert_eq!(names.len(), 16, "every print has its own directory");
        let kept = scratches[1].0.clone();
        std::fs::write(kept.join("print-input.html"), "<p>kept</p>").expect("written");
        let mut scratches = scratches;
        drop(scratches.remove(0));
        assert!(kept.join("print-input.html").is_file(), "ending one print leaves the others' pages");
    }

    fn printer(dir: &Path) -> Printer {
        Printer {
            desktop_bin: Some("none".to_owned()),
            opener: Opener::None,
            home: Some(dir.to_path_buf()),
            path_var: None,
            cwd: dir.join("cwd"),
        }
    }

    fn request(path: &str, replace: bool) -> ExportRequest {
        ExportRequest {
            id: "n1".to_owned(),
            title: "Two lines".to_owned(),
            content: "hello1\nhello2".into(),
            index: IndexRef(Arc::default()),
            path: path.to_owned(),
            replace,
        }
    }

    #[test]
    fn paths_resolve_against_home_and_the_starting_directory() {
        let dir = tempfile::tempdir().expect("temp dir");
        let printer = printer(dir.path());
        assert_eq!(printer.resolve("~/a.pdf"), dir.path().join("a.pdf"));
        assert_eq!(printer.resolve(" b.pdf "), dir.path().join("cwd/b.pdf"));
        assert_eq!(printer.resolve("/tmp/c.pdf"), PathBuf::from("/tmp/c.pdf"));
        assert_eq!(printer.default_dir(), "~");
        std::fs::create_dir(dir.path().join("Downloads")).expect("mkdir");
        assert_eq!(printer.default_dir(), "~/Downloads");
    }

    #[test]
    fn the_desktop_binary_is_the_one_named_or_none() {
        let dir = tempfile::tempdir().expect("temp dir");
        let mut printer = printer(dir.path());
        assert_eq!(printer.desktop_binary(), None, "`none` turns printing off");
        printer.desktop_bin = Some(dir.path().join("missing").to_string_lossy().into_owned());
        assert_eq!(printer.desktop_binary(), None, "a named binary that is not there is not replaced");
        let binary = dir.path().join(DESKTOP_BIN_NAME);
        std::fs::write(&binary, "").expect("writes");
        printer.desktop_bin = Some(binary.to_string_lossy().into_owned());
        assert_eq!(printer.desktop_binary(), Some(binary.clone()));
        // Unset: the first `raven-desktop` on PATH (after the installed app, on macOS).
        printer.desktop_bin = None;
        printer.path_var = Some(dir.path().to_string_lossy().into_owned());
        let found = printer.desktop_binary().expect("found");
        assert!(found == binary || found.starts_with("/Applications"), "{}", found.display());
    }

    #[test]
    fn without_a_desktop_app_the_html_is_saved_and_an_existing_file_is_asked_about() {
        let dir = tempfile::tempdir().expect("temp dir");
        let printer = printer(dir.path());
        let saved = dir.path().join("out.html");
        assert_eq!(
            export(&printer, request("~/out.pdf", false)),
            ExportEvent::Html { path: saved.clone(), opened: false }
        );
        let html = std::fs::read_to_string(&saved).expect("reads");
        assert!(html.starts_with("<!doctype html>"), "{html}");
        assert!(html.contains("hello1") && html.contains("hello2"));

        let again = request("~/out.pdf", false);
        assert_eq!(
            export(&printer, again.clone()),
            ExportEvent::Exists { request: again, path: saved.clone() }
        );
        assert!(matches!(export(&printer, request("~/out.pdf", true)), ExportEvent::Html { .. }));
        assert!(matches!(export(&printer, request("~/nowhere/out.pdf", false)), ExportEvent::Failed(_)));
        assert!(matches!(export(&printer, request("~/", false)), ExportEvent::Failed(_)));
    }

    #[cfg(unix)]
    #[test]
    fn a_binary_prints_through_print_pdf_on_a_data_dir_of_its_own_and_the_html_opens_through_the_opener() {
        use std::os::unix::fs::PermissionsExt as _;
        let dir = tempfile::tempdir().expect("temp dir");
        let script = |name: &str, body: &str| {
            let path = dir.path().join(name);
            std::fs::write(&path, format!("#!/bin/sh\n{body}\n")).expect("writes");
            std::fs::set_permissions(&path, std::fs::Permissions::from_mode(0o755)).expect("chmod");
            path
        };
        // A stand-in for the desktop binary: it records how it was called and "prints".
        let log = dir.path().join("call.log");
        let fake = script(
            DESKTOP_BIN_NAME,
            &format!(
                "echo \"$1|$RAVEN_USER_DATA_DIR|$RAVEN_TEST_API_URL|$RAVEN_HEADLESS\" > {log}\ncp \"$2\" \"$3\"",
                log = log.display()
            ),
        );
        let mut printer = printer(dir.path());
        printer.desktop_bin = Some(fake.to_string_lossy().into_owned());
        let out = dir.path().join("note.pdf");
        assert_eq!(export(&printer, request("~/note.pdf", false)), ExportEvent::Pdf { path: out.clone() });
        assert!(std::fs::read_to_string(&out).expect("reads").contains("hello1"));
        let call = std::fs::read_to_string(&log).expect("reads");
        let fields: Vec<&str> = call.trim().split('|').collect();
        assert_eq!(fields[0], "--print-pdf");
        assert!(fields[1].contains("raven-tui-print-") && fields[1].ends_with("print-app"), "{call}");
        assert_eq!((fields[2], fields[3]), ("http://127.0.0.1:1", "1"));
        assert!(!Path::new(fields[1]).parent().expect("a parent").exists(), "the scratch dir is removed");

        // A binary that fails is an error, not a silent fallback.
        let failing = script("failing", "exit 3");
        printer.desktop_bin = Some(failing.to_string_lossy().into_owned());
        assert!(matches!(export(&printer, request("~/other.pdf", false)), ExportEvent::Failed(_)));

        // No binary: the page is opened through the opener.
        let opened = dir.path().join("opened.log");
        let opener = script("opener", &format!("echo \"$1\" > {}", opened.display()));
        printer.desktop_bin = Some("none".to_owned());
        printer.opener = Opener::Program(opener);
        let page = dir.path().join("page.html");
        assert_eq!(
            export(&printer, request("~/page.pdf", false)),
            ExportEvent::Html { path: page.clone(), opened: true }
        );
        // The opener is spawned, not waited for: read its file once its line is whole.
        let deadline = Instant::now() + Duration::from_secs(10);
        let text = loop {
            match std::fs::read_to_string(&opened) {
                Ok(text) if text.ends_with('\n') => break text,
                _ if Instant::now() > deadline => panic!("the opener never wrote its line"),
                _ => std::thread::sleep(Duration::from_millis(10)),
            }
        };
        assert_eq!(text.trim(), page.to_string_lossy());
    }
}
