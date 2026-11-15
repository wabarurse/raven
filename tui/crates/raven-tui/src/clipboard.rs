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

/// The thread that owns the platform clipboard. It ends when the request sender is dropped.
pub fn spawn(requests: Receiver<Request>, events: Sender<Event>) -> JoinHandle<()> {
    std::thread::Builder::new()
        .name("clipboard".to_owned())
        .spawn(move || {
            // Opened on first use: most runs never touch it, and it must not delay the first frame.
            let mut clipboard: Option<arboard::Clipboard> = None;
            for request in requests {
                if clipboard.is_none() {
                    clipboard = arboard::Clipboard::new().ok();
                }
                let quiet = request == Request::Refresh;
                let result = match (&mut clipboard, request) {
                    (Some(clipboard), Request::Copy(text)) => clipboard.set_text(text).map(|()| None),
                    (Some(clipboard), Request::Read | Request::Refresh) => {
                        clipboard.get_text().map(|text| Some(Event::Clipboard(Some(text))))
                    }
                    (None, _) => Err(arboard::Error::ClipboardNotSupported),
                };
                let event = match result {
                    Ok(event) => event,
                    // An empty clipboard is not worth a message.
                    Err(arboard::Error::ContentNotAvailable) => Some(Event::Clipboard(None)),
                    Err(_) if quiet => None,
                    Err(error) => Some(Event::Notice(format!("the clipboard is not available: {error}"))),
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
