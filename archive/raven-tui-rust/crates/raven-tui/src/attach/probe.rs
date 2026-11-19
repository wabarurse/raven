//! Which graphics the terminal has (M5), found out without holding up the first frame.
//!
//! Asking takes a round trip, and a terminal that never answers would block for as long as one
//! waits (plan A.3: 2 s with ratatui-image's own query). So the question is written after the
//! first frame is on screen, the answers are read for at most [`TIMEOUT`], and what was learnt
//! is kept in `settings.json` under the terminal's name: the next launch in the same terminal
//! asks nothing.
//!
//! The answers come in on the same stream as the keys, so they are read here, by the thread
//! that then becomes the input thread, before crossterm sees a byte. Reading stops at the end
//! of the last answer; a key typed in between is handed on as that key.

use std::time::{Duration, Instant};

use crossterm::event::{KeyCode, KeyEvent, KeyModifiers};
use serde_json::{Map, Value, json};

use super::worker::Graphics;

/// How long the answers are waited for.
pub const TIMEOUT: Duration = Duration::from_millis(150);
/// `twozero.tui.graphics`: what each terminal answered, by [`terminal_id`].
pub const CACHE_KEY: &str = "twozero.tui.graphics";
/// `twozero.tui.images`: `auto` (ask the terminal) or a [`Graphics`] name to force.
pub const MODE_KEY: &str = "twozero.tui.images";
/// `RAVEN_TUI_IMAGES`: the same, for one run. It wins over the setting.
pub const MODE_ENV: &str = "RAVEN_TUI_IMAGES";
/// A cell in pixels when the terminal does not say.
pub const DEFAULT_CELL: (u16, u16) = (8, 16);

/// The kitty graphics query: a one-pixel picture that is not shown. Its answer is an APC
/// string, which a terminal library that reads it late would take for keys — so it is asked
/// only of a terminal whose environment says it speaks the protocol.
pub const KITTY_QUERY: &str = "\x1b_Gi=31,s=1,v=1,a=q,t=d,f=24;AAAA\x1b\\";
/// The cell size in pixels, and the device attributes — which every terminal answers, so its
/// answer marks the end. Both answers are control sequences: read late, they are dropped.
pub const CELL_AND_DEVICE_QUERY: &str = "\x1b[16t\x1b[c";

/// Whether the terminal sizes text (the kitty text-sizing protocol, OSC 66; owner 2026-11-16:
/// real `#` / `##` sizes where the terminal can), asked as the protocol's own documentation
/// says: three cursor position reports around a space drawn two cells wide (`w=2`) and one
/// drawn at twice the size (`s=2`). A terminal that knows neither ignores both OSCs and its
/// three reports agree; one that sizes text moves two cells each time. It is drawn at the
/// top-left corner (cursor saved and restored around it) and the screen is drawn afresh
/// afterwards (`App::clear_screen`), so nothing of it stays.
pub const TEXT_SIZING_QUERY: &str =
    "\x1b7\x1b[1;1H\x1b[6n\x1b]66;w=2; \x07\x1b[6n\x1b]66;s=2; \x07\x1b[6n\x1b8";

/// The question for this terminal.
pub fn query(env: &Env) -> String {
    let kitty = if env.kitty { KITTY_QUERY } else { "" };
    format!("{kitty}{TEXT_SIZING_QUERY}{CELL_AND_DEVICE_QUERY}")
}

/// `RAVEN_TUI_TEXT_SIZING`: `on` or `off` instead of what the terminal answered (tests, and a
/// way out if a terminal answers wrongly).
pub const TEXT_SIZING_ENV: &str = "RAVEN_TUI_TEXT_SIZING";

/// A cell in pixels as the terminal driver reports it (no round trip), when it does.
pub fn cell_from_window() -> Option<(u16, u16)> {
    let size = crossterm::terminal::window_size().ok()?;
    (size.columns > 0 && size.rows > 0 && size.width >= size.columns && size.height >= size.rows)
        .then(|| (size.width / size.columns, size.height / size.rows))
}

/// What the terminal can show and how big a cell is.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Probe {
    pub graphics: Graphics,
    pub cell: (u16, u16),
    /// It draws text at twice the size and more (OSC 66 `s=`), as [`TEXT_SIZING_QUERY`] found.
    pub text_sizing: bool,
}

impl Probe {
    /// The same, showing pictures `graphics`' way.
    pub fn with(self, graphics: Graphics) -> Self {
        Self { graphics, ..self }
    }
}

impl Default for Probe {
    fn default() -> Self {
        Self { graphics: Graphics::Halfblocks, cell: DEFAULT_CELL, text_sizing: false }
    }
}

/// What the user asked for: ask the terminal, or one way whatever it says.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub enum ImagesMode {
    #[default]
    Auto,
    Force(Graphics),
}

impl ImagesMode {
    pub fn named(name: &str) -> Option<Self> {
        if name == "auto" { Some(Self::Auto) } else { Graphics::named(name).map(Self::Force) }
    }

    pub const fn name(self) -> &'static str {
        match self {
            Self::Auto => "auto",
            Self::Force(graphics) => graphics.name(),
        }
    }

    /// The next choice of "images: …" in the command list.
    pub fn next(self) -> Self {
        match self {
            Self::Auto => Self::Force(Graphics::Off),
            Self::Force(Graphics::Off) => Self::Force(Graphics::Halfblocks),
            Self::Force(Graphics::Halfblocks) => Self::Force(Graphics::Kitty),
            Self::Force(Graphics::Kitty) => Self::Force(Graphics::Iterm2),
            Self::Force(Graphics::Iterm2) => Self::Force(Graphics::Sixel),
            Self::Force(Graphics::Sixel) => Self::Auto,
        }
    }
}

/// What the environment says about the terminal.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct Env {
    /// The name answers are cached under.
    pub id: String,
    /// Inside tmux: the questions would need passthrough, so none is asked.
    pub tmux: bool,
    /// Says it speaks the kitty graphics protocol: it is asked to confirm.
    pub kitty: bool,
    /// Speaks the iTerm2 inline-image protocol (it has no query of its own).
    pub iterm2: bool,
    /// Answers the kitty query but does not place pictures by placeholder (WezTerm, Konsole).
    pub no_kitty: bool,
    /// Inside tmux with `allow-passthrough` on (`RAVEN_TUI_TMUX_PASSTHROUGH`, else asked of
    /// tmux by [`Env::detect`]): pictures go through to the terminal outside tmux.
    pub passthrough: bool,
}

impl Env {
    pub fn read(var: impl Fn(&str) -> Option<String>) -> Self {
        let term = var("TERM").unwrap_or_default();
        let program = var("TERM_PROGRAM").unwrap_or_default();
        let lc_terminal = var("LC_TERMINAL").unwrap_or_default();
        let tmux = var("TMUX").is_some() || term.starts_with("tmux") || term.starts_with("screen");
        let wezterm = var("WEZTERM_EXECUTABLE").is_some() || program == "WezTerm";
        let iterm2 = wezterm
            || lc_terminal.contains("iTerm")
            || var("ITERM_SESSION_ID").is_some()
            || ["iTerm.app", "mintty", "vscode", "Tabby", "Hyper", "rio"].contains(&program.as_str());
        let name = if program.is_empty() { lc_terminal } else { program.clone() };
        let id = [name.as_str(), term.as_str(), if tmux { "tmux" } else { "" }]
            .into_iter()
            .filter(|part| !part.is_empty())
            .collect::<Vec<_>>()
            .join("/");
        let kitty = var("KITTY_WINDOW_ID").is_some()
            || var("GHOSTTY_RESOURCES_DIR").is_some()
            || term.contains("kitty")
            || term.contains("ghostty")
            || ["ghostty", "kitty"].contains(&program.as_str());
        Self {
            id: if id.is_empty() { "unknown".to_owned() } else { id },
            tmux,
            kitty,
            iterm2,
            no_kitty: wezterm || var("KONSOLE_VERSION").is_some(),
            passthrough: tmux && var(PASSTHROUGH_ENV).is_some_and(|value| value == "1"),
        }
    }

    /// [`Env::read`], and inside tmux (unless `RAVEN_TUI_TMUX_PASSTHROUGH` says) tmux is asked
    /// whether `allow-passthrough` is on for this pane. raven never turns it on itself.
    pub fn detect(var: impl Fn(&str) -> Option<String>) -> Self {
        let told = var(PASSTHROUGH_ENV).is_some();
        let mut env = Self::read(var);
        if env.tmux && !told {
            env.passthrough = tmux_allows_passthrough();
        }
        env
    }

    /// Whether the terminal is asked about its graphics: never inside tmux, whose own answers
    /// would stand for the terminal outside (and which needs passthrough to ask that one).
    pub const fn asks(&self) -> bool {
        !self.tmux
    }

    /// Inside tmux with passthrough on, what the terminal outside it speaks, from what its
    /// environment left behind (nothing is asked through tmux). `None`: half-blocks.
    pub fn through_tmux(&self, cell: (u16, u16)) -> Option<Probe> {
        if !self.tmux || !self.passthrough {
            return None;
        }
        let graphics = if self.kitty && !self.no_kitty {
            Graphics::Kitty
        } else if self.iterm2 {
            Graphics::Iterm2
        } else {
            return None;
        };
        Some(Probe { graphics, cell, text_sizing: false })
    }
}

/// `RAVEN_TUI_TMUX_PASSTHROUGH`: `1` or `0`, instead of asking tmux (tests).
pub const PASSTHROUGH_ENV: &str = "RAVEN_TUI_TMUX_PASSTHROUGH";

/// `tmux display -p '#{allow-passthrough}'`: `on` or `all` lets pictures through.
fn tmux_allows_passthrough() -> bool {
    std::process::Command::new("tmux")
        .args(["display", "-p", "#{allow-passthrough}"])
        .stdin(std::process::Stdio::null())
        .stderr(std::process::Stdio::null())
        .output()
        .ok()
        .filter(|out| out.status.success())
        .is_some_and(|out| matches!(String::from_utf8_lossy(&out.stdout).trim(), "on" | "all"))
}

/// What has been read of the answers so far.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct Answers {
    pub kitty: bool,
    pub sixel: bool,
    pub cell: Option<(u16, u16)>,
    /// The cursor position reports of [`TEXT_SIZING_QUERY`], `(row, column)`, in order.
    pub positions: Vec<(u16, u16)>,
    /// The device attributes arrived: nothing more is coming.
    pub done: bool,
    /// Bytes that are not an answer: keys typed while the answers were on their way.
    pub typed: Vec<u8>,
    /// A sequence that has begun and not ended.
    pending: Vec<u8>,
}

impl Answers {
    /// Takes the next byte from the terminal.
    pub fn feed(&mut self, byte: u8) {
        if self.pending.is_empty() {
            if byte == 0x1b {
                self.pending.push(byte);
            } else {
                self.typed.push(byte);
            }
            return;
        }
        self.pending.push(byte);
        let pending = &self.pending;
        match pending[1] {
            // APC: the kitty answer, up to its `ESC \`.
            b'_' => {
                if pending.ends_with(b"\x1b\\") {
                    let body = &pending[2..pending.len() - 2];
                    if body.starts_with(b"Gi=31") {
                        self.kitty |= body.ends_with(b";OK");
                    }
                    self.pending.clear();
                } else if pending.len() > 256 {
                    self.pending.clear();
                }
            }
            b'[' => {
                // A control sequence ends at its first byte from `@` to `~`.
                if pending.len() > 2 && (0x40..=0x7e).contains(&byte) {
                    let body = String::from_utf8_lossy(&pending[2..pending.len() - 1]).into_owned();
                    match byte {
                        b'c' if body.starts_with('?') => {
                            self.sixel |= body[1..].split(';').any(|attribute| attribute == "4");
                            self.done = true;
                        }
                        b'R' if body.contains(';') && self.positions.len() < 3 => {
                            let mut numbers = body.split(';').map(|n| n.parse::<u16>().ok());
                            if let (Some(Some(row)), Some(Some(column))) = (numbers.next(), numbers.next()) {
                                self.positions.push((row, column));
                            }
                        }
                        b't' if body.starts_with("6;") => {
                            let mut numbers = body[2..].split(';').map(|n| n.parse::<u16>().ok());
                            if let (Some(Some(height)), Some(Some(width))) = (numbers.next(), numbers.next())
                                && width > 0
                                && height > 0
                            {
                                self.cell = Some((width, height));
                            }
                        }
                        // Not an answer: a key (an arrow, a mouse report) typed meanwhile.
                        _ => self.typed.extend_from_slice(&self.pending),
                    }
                    self.pending.clear();
                } else if pending.len() > 64 {
                    self.pending.clear();
                }
            }
            // Escape and a key: Alt with it, typed meanwhile.
            _ => {
                self.typed.extend_from_slice(&self.pending);
                self.pending.clear();
            }
        }
    }

    /// The reading ended: an escape with nothing after it was the Escape key.
    pub fn finish(&mut self) {
        self.typed.append(&mut self.pending);
    }

    pub fn decide(&self, env: &Env) -> Probe {
        let graphics = if self.kitty && !env.no_kitty {
            Graphics::Kitty
        } else if env.iterm2 {
            Graphics::Iterm2
        } else if self.sixel && !env.no_kitty {
            Graphics::Sixel
        } else {
            Graphics::Halfblocks
        };
        Probe { graphics, cell: self.cell.unwrap_or(DEFAULT_CELL), text_sizing: self.text_sizing() }
    }

    /// The three reports moved two cells for `w=2` and two more for `s=2`, on one row.
    pub fn text_sizing(&self) -> bool {
        match self.positions[..] {
            [a, b, c, ..] => a.0 == b.0 && b.0 == c.0 && b.1 == a.1 + 2 && c.1 == b.1 + 2,
            _ => false,
        }
    }
}

/// The keys in bytes that were typed while the answers were read. Plain text, Enter, Tab,
/// Backspace, Escape, Ctrl with a letter, Alt with a key and the arrows are understood; anything
/// else in so short a time is dropped.
pub fn typed_keys(bytes: &[u8]) -> Vec<KeyEvent> {
    let mut keys = Vec::new();
    let text = String::from_utf8_lossy(bytes);
    let mut chars = text.chars().peekable();
    let plain = |c: char| -> Option<KeyEvent> {
        let key = |code, modifiers| Some(KeyEvent::new(code, modifiers));
        match c {
            '\r' | '\n' => key(KeyCode::Enter, KeyModifiers::NONE),
            '\t' => key(KeyCode::Tab, KeyModifiers::NONE),
            '\x7f' | '\x08' => key(KeyCode::Backspace, KeyModifiers::NONE),
            '\x01'..='\x1a' => key(KeyCode::Char((b'a' + (c as u8 - 1)) as char), KeyModifiers::CONTROL),
            c if !c.is_control() => key(KeyCode::Char(c), KeyModifiers::NONE),
            _ => None,
        }
    };
    while let Some(c) = chars.next() {
        if c != '\x1b' {
            keys.extend(plain(c));
            continue;
        }
        match chars.peek().copied() {
            None => keys.push(KeyEvent::new(KeyCode::Esc, KeyModifiers::NONE)),
            Some('[') => {
                chars.next();
                let mut body = String::new();
                let mut last = None;
                for c in chars.by_ref() {
                    if ('\x40'..='\x7e').contains(&c) {
                        last = Some(c);
                        break;
                    }
                    body.push(c);
                }
                let code = match (body.as_str(), last) {
                    ("", Some('A')) => Some(KeyCode::Up),
                    ("", Some('B')) => Some(KeyCode::Down),
                    ("", Some('C')) => Some(KeyCode::Right),
                    ("", Some('D')) => Some(KeyCode::Left),
                    ("", Some('H')) => Some(KeyCode::Home),
                    ("", Some('F')) => Some(KeyCode::End),
                    _ => None,
                };
                keys.extend(code.map(|code| KeyEvent::new(code, KeyModifiers::NONE)));
            }
            Some(next) => {
                chars.next();
                if let Some(mut key) = plain(next) {
                    key.modifiers |= KeyModifiers::ALT;
                    keys.push(key);
                }
            }
        }
    }
    keys
}

/// Reads the answers to [`query`] from the terminal, a byte at a time so that nothing after
/// the last answer is taken, until it has arrived or `timeout` has passed.
pub fn read_answers(timeout: Duration) -> Answers {
    use rustix::event::{PollFd, PollFlags, Timespec, poll};
    let stdin = rustix::stdio::stdin();
    let deadline = Instant::now() + timeout;
    let mut answers = Answers::default();
    while !answers.done {
        let left = deadline.saturating_duration_since(Instant::now());
        if left.is_zero() {
            break;
        }
        let wait = Timespec { tv_sec: 0, tv_nsec: left.subsec_nanos().into() };
        let mut fds = [PollFd::new(&stdin, PollFlags::IN)];
        match poll(&mut fds, Some(&wait)) {
            Ok(0) => break,
            Ok(_) => {}
            Err(rustix::io::Errno::INTR) => continue,
            Err(_) => break,
        }
        let mut byte = [0u8; 1];
        match rustix::io::read(stdin, &mut byte) {
            Ok(1) => answers.feed(byte[0]),
            Ok(_) => break,
            Err(rustix::io::Errno::INTR | rustix::io::Errno::AGAIN) => {}
            Err(_) => break,
        }
    }
    answers.finish();
    answers
}

/// The cached answer for this terminal, if `settings.json` has one.
pub fn cached(cache: Option<&Value>, id: &str) -> Option<Probe> {
    let entry = cache?.get(id)?;
    let graphics = Graphics::named(entry.get("protocol")?.as_str()?)?;
    let cell = entry.get("cell").and_then(Value::as_array).and_then(|cell| {
        let side = |at: usize| cell.get(at)?.as_u64().and_then(|n| u16::try_from(n).ok()).filter(|n| *n > 0);
        Some((side(0)?, side(1)?))
    });
    // An answer from before the text-sizing question (2026-11-16) is asked again, once.
    let text_sizing = entry.get("textSizing")?.as_bool()?;
    Some(Probe { graphics, cell: cell.unwrap_or(DEFAULT_CELL), text_sizing })
}

/// The cache with this terminal's answer added.
pub fn with_cached(cache: Option<&Value>, id: &str, probe: Probe) -> Value {
    let mut entries = cache.and_then(Value::as_object).cloned().unwrap_or_else(Map::new);
    entries.insert(
        id.to_owned(),
        json!({ "protocol": probe.graphics.name(), "cell": [probe.cell.0, probe.cell.1],
            "textSizing": probe.text_sizing }),
    );
    Value::Object(entries)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn env(pairs: &'static [(&'static str, &'static str)]) -> Env {
        Env::read(move |name| {
            pairs.iter().find(|(key, _)| *key == name).map(|(_, value)| (*value).to_owned())
        })
    }

    fn fed(bytes: &[u8]) -> Answers {
        let mut answers = Answers::default();
        for byte in bytes {
            answers.feed(*byte);
        }
        answers.finish();
        answers
    }

    #[test]
    fn kitty_answers_its_query_and_reports_the_cell() {
        let answers = fed(b"\x1b_Gi=31;OK\x1b\\\x1b[6;20;10t\x1b[?62;c");
        assert!(answers.kitty && answers.done && !answers.sixel);
        assert_eq!(answers.cell, Some((10, 20)));
        assert_eq!(
            answers.decide(&env(&[])),
            Probe { graphics: Graphics::Kitty, cell: (10, 20), text_sizing: false }
        );
        // WezTerm answers too, but its inline-image protocol is the one that works.
        assert_eq!(answers.decide(&env(&[("TERM_PROGRAM", "WezTerm")])).graphics, Graphics::Iterm2);
    }

    #[test]
    fn a_fourth_device_attribute_is_sixel() {
        let answers = fed(b"\x1b[?62;4;22c");
        assert!(answers.sixel && answers.done && !answers.kitty);
        assert_eq!(
            answers.decide(&env(&[])),
            Probe { graphics: Graphics::Sixel, cell: DEFAULT_CELL, text_sizing: false }
        );
        // 14 and 41 are not 4.
        assert!(!fed(b"\x1b[?64;14;41c").sixel);
        // A kitty error is not support.
        assert!(!fed(b"\x1b_Gi=31;ENOTSUPPORTED:nope\x1b\\\x1b[?1;2c").kitty);
    }

    #[test]
    fn iterm2_is_known_by_its_name_and_wins_over_its_sixel() {
        let answers = fed(b"\x1b[6;34;15t\x1b[?62;4c");
        let probe = answers.decide(&env(&[("TERM_PROGRAM", "iTerm.app")]));
        assert_eq!(probe, Probe { graphics: Graphics::Iterm2, cell: (15, 34), text_sizing: false });
        assert_eq!(fed(b"").decide(&env(&[("LC_TERMINAL", "iTerm2")])).graphics, Graphics::Iterm2);
    }

    #[test]
    fn a_silent_terminal_gets_half_blocks() {
        let answers = fed(b"");
        assert!(!answers.done);
        assert_eq!(answers.decide(&env(&[("TERM", "xterm-256color")])), Probe::default());
        assert_eq!(fed(b"\x1b[?1;2c").decide(&env(&[])), Probe::default());
    }

    #[test]
    fn keys_typed_between_the_answers_are_kept_as_keys() {
        let answers = fed(b"a\x1b_Gi=31;OK\x1b\\\x0e\x1b[A\x1b[?62c");
        assert!(answers.kitty && answers.done);
        assert_eq!(answers.typed, b"a\x0e\x1b[A");
        let keys = typed_keys(&answers.typed);
        assert_eq!(
            keys,
            [
                KeyEvent::new(KeyCode::Char('a'), KeyModifiers::NONE),
                KeyEvent::new(KeyCode::Char('n'), KeyModifiers::CONTROL),
                KeyEvent::new(KeyCode::Up, KeyModifiers::NONE),
            ]
        );
        // Escape alone, Alt with a letter, Enter, text in another script.
        assert_eq!(typed_keys(b"\x1b"), [KeyEvent::new(KeyCode::Esc, KeyModifiers::NONE)]);
        assert_eq!(typed_keys(b"\x1bm"), [KeyEvent::new(KeyCode::Char('m'), KeyModifiers::ALT)]);
        assert_eq!(typed_keys("\ré".as_bytes()).len(), 2);
        // A mouse report is dropped whole, not typed as text.
        assert_eq!(typed_keys(b"\x1b[<0;3;4M"), []);
        assert_eq!(fed(b"\x1b").typed, b"\x1b");
    }

    #[test]
    fn the_terminal_is_named_from_its_environment() {
        assert_eq!(env(&[("TERM", "xterm-kitty")]).id, "xterm-kitty");
        assert_eq!(
            env(&[("TERM", "xterm-256color"), ("TERM_PROGRAM", "iTerm.app")]).id,
            "iTerm.app/xterm-256color"
        );
        let inside = env(&[("TERM", "tmux-256color"), ("TMUX", "/tmp/tmux-1/default,1,0")]);
        assert!(inside.tmux && !inside.passthrough && !inside.asks());
        assert_eq!(inside.id, "tmux-256color/tmux");
        assert_eq!(inside.through_tmux((10, 20)), None, "no passthrough: half-blocks");
        assert_eq!(env(&[]).id, "unknown");
    }

    #[test]
    fn inside_tmux_with_passthrough_the_outer_terminal_is_read_from_its_environment() {
        // Ghostty or kitty outside tmux: kitty graphics, wrapped for tmux.
        let ghostty = env(&[
            ("TERM", "tmux-256color"),
            ("TMUX", "/tmp/tmux-1/default,1,0"),
            ("GHOSTTY_RESOURCES_DIR", "/Applications/Ghostty.app/Contents/Resources/ghostty"),
            ("RAVEN_TUI_TMUX_PASSTHROUGH", "1"),
        ]);
        assert!(ghostty.passthrough && !ghostty.asks());
        assert_eq!(
            ghostty.through_tmux((10, 20)),
            Some(Probe { graphics: Graphics::Kitty, cell: (10, 20), text_sizing: false })
        );
        // iTerm2 outside: its inline images.
        let iterm = env(&[
            ("TERM", "screen-256color"),
            ("TMUX", "/tmp/tmux-1/default,1,0"),
            ("LC_TERMINAL", "iTerm2"),
            ("RAVEN_TUI_TMUX_PASSTHROUGH", "1"),
        ]);
        assert_eq!(iterm.through_tmux((9, 18)).map(|probe| probe.graphics), Some(Graphics::Iterm2));
        // Apple Terminal outside (no hint): half-blocks, passthrough or not.
        let apple = env(&[("TERM", "tmux-256color"), ("TMUX", "x"), ("RAVEN_TUI_TMUX_PASSTHROUGH", "1")]);
        assert_eq!(apple.through_tmux((10, 20)), None);
        // `0` is off; outside tmux the setting means nothing.
        assert!(!env(&[("TMUX", "x"), ("RAVEN_TUI_TMUX_PASSTHROUGH", "0")]).passthrough);
        assert!(!env(&[("RAVEN_TUI_TMUX_PASSTHROUGH", "1")]).passthrough);
    }

    #[test]
    fn the_answer_is_kept_per_terminal() {
        let probe = Probe { graphics: Graphics::Sixel, cell: (9, 18), text_sizing: false };
        let cache = with_cached(None, "foot", probe);
        assert_eq!(cached(Some(&cache), "foot"), Some(probe));
        assert_eq!(cached(Some(&cache), "xterm-kitty"), None);
        let both = with_cached(
            Some(&cache),
            "xterm-kitty",
            Probe { graphics: Graphics::Kitty, cell: (10, 20), text_sizing: false },
        );
        assert_eq!(cached(Some(&both), "foot"), Some(probe));
        assert_eq!(cached(Some(&both), "xterm-kitty").map(|probe| probe.graphics), Some(Graphics::Kitty));
        // A hand-edited entry that names no protocol is asked again.
        assert_eq!(cached(Some(&json!({ "foot": { "protocol": "pixels" } })), "foot"), None);
        assert_eq!(cached(None, "foot"), None);
    }

    #[test]
    fn the_mode_cycles_through_every_choice() {
        let mut mode = ImagesMode::Auto;
        let mut names = Vec::new();
        for _ in 0..6 {
            names.push(mode.name());
            assert_eq!(ImagesMode::named(mode.name()), Some(mode));
            mode = mode.next();
        }
        assert_eq!(names, ["auto", "off", "halfblocks", "kitty", "iterm2", "sixel"]);
        assert_eq!(mode, ImagesMode::Auto);
        assert_eq!(ImagesMode::named("pixels"), None);
    }

    #[test]
    fn three_position_reports_two_cells_apart_mean_the_terminal_sizes_text() {
        // kitty 0.40+: `w=2` moves two cells, `s=2` two more.
        let sized = fed(b"\x1b[1;1R\x1b[1;3R\x1b[1;5R\x1b[?62;c");
        assert!(sized.text_sizing() && sized.done);
        assert!(sized.decide(&env(&[])).text_sizing);
        // Width only (`s=` ignored): not sized.
        assert!(!fed(b"\x1b[1;1R\x1b[1;3R\x1b[1;3R\x1b[?62;c").text_sizing());
        // Neither: the OSCs were ignored and nothing moved.
        assert!(!fed(b"\x1b[1;1R\x1b[1;1R\x1b[1;1R\x1b[?62;c").text_sizing());
        // No reports at all (a terminal that does not answer CPR in time).
        assert!(!fed(b"\x1b[?62;c").text_sizing());
        // The answer is kept with the terminal's, and an answer kept before the question
        // existed is asked again.
        let probe = Probe { graphics: Graphics::Kitty, cell: (10, 20), text_sizing: true };
        assert_eq!(cached(Some(&with_cached(None, "kitty", probe)), "kitty"), Some(probe));
        let old = json!({ "kitty": { "protocol": "kitty", "cell": [10, 20] } });
        assert_eq!(cached(Some(&old), "kitty"), None);
        assert!(query(&env(&[])).contains(TEXT_SIZING_QUERY));
    }
}
