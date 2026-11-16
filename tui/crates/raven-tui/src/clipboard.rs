//! The system clipboard (E17). Copy and cut write it; Ctrl-V reads it. Locally that is the
//! platform clipboard through `arboard`, on its own thread; over SSH — where the platform
//! clipboard is the remote machine's — copies go out as OSC 52 so the local terminal takes them.

use std::thread::JoinHandle;

use base64::Engine;
use crossbeam_channel::{Receiver, Sender};

use crate::event::Event;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Mode {
    System,
    /// Write-only: a terminal does not hand its clipboard back for the asking.
    Osc52,
}

impl Mode {
    /// `RAVEN_TUI_CLIPBOARD=osc52|system` decides; otherwise OSC 52 inside an SSH session.
    pub fn detect(var: impl Fn(&str) -> Option<String>) -> Self {
        match var("RAVEN_TUI_CLIPBOARD").as_deref() {
            Some("osc52") => Self::Osc52,
            Some("system") => Self::System,
            _ if var("SSH_CONNECTION").is_some() || var("SSH_TTY").is_some() => Self::Osc52,
            _ => Self::System,
        }
    }
}

/// The escape sequence that asks the terminal to put `text` on the clipboard.
pub fn osc52(text: &str) -> String {
    format!("\x1b]52;c;{}\x07", base64::engine::general_purpose::STANDARD.encode(text))
}

/// What says why Ctrl-V brought nothing over SSH before this run copied anything.
pub const OSC52_PASTE_HINT: &str = "nothing copied here yet: paste with your terminal's own paste key";

/// The clipboard over SSH (OSC 52), which a terminal never hands back: copies go out as the
/// escape sequence, and the text this run copied last is kept, so Ctrl-V pastes it back. Text
/// copied anywhere else arrives through the terminal's own paste (bracketed paste).
#[derive(Debug, Default)]
pub struct Osc52 {
    last: Option<String>,
}

impl Osc52 {
    /// What to write to the terminal for a copy.
    pub fn copy(&mut self, text: String) -> String {
        let escape = osc52(&text);
        self.last = Some(text);
        escape
    }

    /// The answer to Ctrl-V: the last copy, or a hint when there is none.
    pub fn read(&self) -> Event {
        match &self.last {
            Some(text) => Event::Clipboard(Some(text.clone())),
            None => Event::Notice(OSC52_PASTE_HINT.to_owned()),
        }
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Request {
    Copy(String),
    Read,
    /// As `Read`, quietly: a clipboard that cannot be read says nothing.
    Refresh,
}

/// Said when a copy reached no clipboard (never the platform's raw error).
pub const COPY_FAILED: &str = "couldn't copy";

/// How the system clipboard is written and read.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Backend {
    /// macOS: `pbcopy` / `pbpaste` (owner 2026-11-16: arboard's NSPasteboard write from a
    /// process without an app failed — "NSPasteboard#writeObjects: returned false" — when the
    /// terminal set the pasteboard from raven's OSC 52 at the same moment, and AppKit logged it
    /// over the screen). A child process per copy has its own pasteboard session and its
    /// stderr goes nowhere.
    Commands { copy: std::path::PathBuf, paste: std::path::PathBuf },
    /// Elsewhere: the `arboard` crate.
    Library,
}

impl Backend {
    /// `pbcopy` / `pbpaste` from `PATH` (the system's in `/usr/bin` otherwise) on macOS.
    pub fn detect(path: Option<std::ffi::OsString>) -> Self {
        if !cfg!(target_os = "macos") {
            return Self::Library;
        }
        let find = |name: &str| {
            path.as_ref()
                .and_then(|path| {
                    std::env::split_paths(path).map(|dir| dir.join(name)).find(|at| at.is_file())
                })
                .unwrap_or_else(|| std::path::Path::new("/usr/bin").join(name))
        };
        Self::Commands { copy: find("pbcopy"), paste: find("pbpaste") }
    }
}

/// Whether the terminal is one that takes OSC 52 (so a copy that the system clipboard refused
/// still arrives): Ghostty, kitty, WezTerm, iTerm2.
pub fn terminal_takes_osc52(var: impl Fn(&str) -> Option<String>) -> bool {
    let term = var("TERM").unwrap_or_default();
    let program = var("TERM_PROGRAM").unwrap_or_default();
    var("KITTY_WINDOW_ID").is_some()
        || var("GHOSTTY_RESOURCES_DIR").is_some()
        || var("WEZTERM_EXECUTABLE").is_some()
        || ["xterm-ghostty", "xterm-kitty"].contains(&term.as_str())
        || ["ghostty", "WezTerm", "iTerm.app", "kitty"].contains(&program.as_str())
}

fn run_copy(program: &std::path::Path, text: &str) -> bool {
    use std::io::Write as _;
    use std::process::{Command, Stdio};
    let Ok(mut child) =
        Command::new(program).stdin(Stdio::piped()).stdout(Stdio::null()).stderr(Stdio::null()).spawn()
    else {
        return false;
    };
    let wrote = child.stdin.take().is_some_and(|mut stdin| stdin.write_all(text.as_bytes()).is_ok());
    child.wait().is_ok_and(|status| status.success()) && wrote
}

fn run_paste(program: &std::path::Path) -> Option<String> {
    use std::process::{Command, Stdio};
    let out = Command::new(program).stdin(Stdio::null()).stderr(Stdio::null()).output().ok()?;
    out.status.success().then(|| String::from_utf8_lossy(&out.stdout).into_owned())
}

/// The thread that owns the system clipboard. It ends when the request sender is dropped. A
/// copy that fails says [`COPY_FAILED`], unless `osc52_backup` (the terminal takes the OSC 52
/// copy that went out with it).
pub fn spawn(
    requests: Receiver<Request>,
    events: Sender<Event>,
    backend: Backend,
    osc52_backup: bool,
) -> JoinHandle<()> {
    std::thread::Builder::new()
        .name("clipboard".to_owned())
        .spawn(move || {
            // Opened on first use: most runs never touch it, and it must not delay the first frame.
            let mut library: Option<arboard::Clipboard> = None;
            for request in requests {
                let quiet = request == Request::Refresh;
                let event = match (&backend, request) {
                    (Backend::Commands { copy, .. }, Request::Copy(text)) => {
                        (!run_copy(copy, &text) && !osc52_backup).then_some(Event::CopyFailed)
                    }
                    (Backend::Commands { paste, .. }, Request::Read | Request::Refresh) => {
                        match run_paste(paste) {
                            Some(text) if !text.is_empty() => Some(Event::Clipboard(Some(text))),
                            Some(_) => Some(Event::Clipboard(None)),
                            None if quiet => None,
                            None => Some(Event::Notice("the clipboard could not be read".to_owned())),
                        }
                    }
                    (Backend::Library, request) => {
                        if library.is_none() {
                            library = arboard::Clipboard::new().ok();
                        }
                        let copying = matches!(request, Request::Copy(_));
                        let result = match (&mut library, request) {
                            (Some(clipboard), Request::Copy(text)) => clipboard.set_text(text).map(|()| None),
                            (Some(clipboard), Request::Read | Request::Refresh) => {
                                clipboard.get_text().map(|text| Some(Event::Clipboard(Some(text))))
                            }
                            (None, _) => Err(arboard::Error::ClipboardNotSupported),
                        };
                        match result {
                            Ok(event) => event,
                            // An empty clipboard is not worth a message.
                            Err(arboard::Error::ContentNotAvailable) => Some(Event::Clipboard(None)),
                            Err(_) if quiet => None,
                            Err(_) if copying && osc52_backup => None,
                            Err(_) if copying => Some(Event::CopyFailed),
                            Err(_) => Some(Event::Notice("the clipboard could not be read".to_owned())),
                        }
                    }
                };
                if let Some(event) = event
                    && events.send(event).is_err()
                {
                    break;
                }
            }
        })
        .expect("the clipboard thread starts")
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn osc_52_carries_the_text_as_base64() {
        assert_eq!(osc52("hi there"), "\x1b]52;c;aGkgdGhlcmU=\x07");
        assert_eq!(osc52("日本"), "\x1b]52;c;5pel5pys\x07");
        // P11: Ctrl-V over SSH pastes what this run copied last, and says what to do before.
        let mut clipboard = Osc52::default();
        assert!(matches!(clipboard.read(), Event::Notice(text) if text == OSC52_PASTE_HINT));
        assert_eq!(clipboard.copy("hi there".to_owned()), "\x1b]52;c;aGkgdGhlcmU=\x07");
        assert!(matches!(clipboard.read(), Event::Clipboard(Some(text)) if text == "hi there"));
        clipboard.copy("second".to_owned());
        assert!(matches!(clipboard.read(), Event::Clipboard(Some(text)) if text == "second"));
    }

    #[test]
    fn the_mode_follows_the_override_then_ssh() {
        let env = |pairs: &'static [(&'static str, &'static str)]| {
            move |name: &str| pairs.iter().find(|(key, _)| *key == name).map(|(_, value)| (*value).to_owned())
        };
        assert_eq!(Mode::detect(env(&[])), Mode::System);
        assert_eq!(Mode::detect(env(&[("SSH_CONNECTION", "10.0.0.1 1 10.0.0.2 22")])), Mode::Osc52);
        assert_eq!(
            Mode::detect(env(&[("SSH_TTY", "/dev/pts/1"), ("RAVEN_TUI_CLIPBOARD", "system")])),
            Mode::System
        );
        assert_eq!(Mode::detect(env(&[("RAVEN_TUI_CLIPBOARD", "osc52")])), Mode::Osc52);
    }
}
