//! The built binary in a pseudo-terminal. Keys go in as the bytes a terminal would send; the
//! screen is read back through a terminal emulator (`vt100`), so what a test asserts on is what
//! a person would see, including whether the terminal was put back the way it was found.
//!
//! Every session gets a clean environment: a temp data dir, the loopback guard on, the system
//! clipboard off (OSC 52 only), and a `HOME` inside the temp dir so nothing can reach real data.

use std::ffi::OsStr;
use std::io::{Read, Write};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

use portable_pty::{Child, CommandBuilder, MasterPty, PtySize, native_pty_system};

use crate::TempData;

/// How long a wait may take before the test fails with the screen in the message.
pub const TIMEOUT: Duration = Duration::from_secs(10);

struct Shared {
    parser: vt100::Parser,
    raw: Vec<u8>,
    closed: bool,
}

/// What the emulator knows about the terminal's modes.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Modes {
    pub alternate_screen: bool,
    pub mouse_capture: bool,
    pub bracketed_paste: bool,
    pub cursor_hidden: bool,
}

impl Modes {
    /// A terminal as a shell expects it: main screen, no mouse reports, no paste brackets, cursor shown.
    pub const RESTORED: Self =
        Self { alternate_screen: false, mouse_capture: false, bracketed_paste: false, cursor_hidden: false };
}

pub struct Session {
    master: Box<dyn MasterPty + Send>,
    writer: Box<dyn Write + Send>,
    child: Box<dyn Child + Send + Sync>,
    shared: Arc<Mutex<Shared>>,
}

/// A terminal dimension; a zero is treated as one cell.
fn cells(n: u16) -> std::num::NonZeroU16 {
    std::num::NonZeroU16::new(n).unwrap_or(std::num::NonZeroU16::MIN)
}

fn size(cols: u16, rows: u16) -> PtySize {
    PtySize { rows, cols, pixel_width: 0, pixel_height: 0 }
}

impl Session {
    /// Starts `program` in a `cols`×`rows` terminal with `data` as its data dir.
    pub fn spawn<S: AsRef<OsStr>>(
        program: S,
        args: &[&str],
        data: &TempData,
        cols: u16,
        rows: u16,
        env: &[(&str, &str)],
    ) -> Self {
        let pair = native_pty_system().openpty(size(cols, rows)).expect("a pty can be opened");
        let mut command = CommandBuilder::new(program);
        command.args(args);
        command.env_clear();
        command.env("PATH", std::env::var_os("PATH").unwrap_or_default());
        command.env("TERM", "xterm-256color");
        command.env("COLORTERM", "truecolor");
        command.env("HOME", data.path());
        command.env("RAVEN_USER_DATA_DIR", data.path());
        command.env("RAVEN_TUI_LOOPBACK_ONLY", "1");
        command.env("RAVEN_TUI_CLIPBOARD", "osc52");
        // No test prints with the desktop app installed on this machine or starts a browser,
        // unless it names a binary or an opener itself.
        command.env("RAVEN_DESKTOP_BIN", "none");
        command.env("RAVEN_TUI_OPENER", "none");
        // The emulator answers no question, so none is asked about graphics (a silent terminal
        // is waited on for 150 ms after the first frame); a test of the probe sets `auto`.
        command.env("RAVEN_TUI_IMAGES", "halfblocks");
        for (key, value) in env {
            command.env(key, value);
        }
        command.cwd(data.path());
        let child = pair.slave.spawn_command(command).expect("the program starts");
        drop(pair.slave);

        let shared = Arc::new(Mutex::new(Shared {
            parser: vt100::Parser::new(cells(rows), cells(cols), 0),
            raw: Vec::new(),
            closed: false,
        }));
        let mut reader = pair.master.try_clone_reader().expect("the pty can be read");
        let sink = Arc::clone(&shared);
        std::thread::spawn(move || {
            let mut buffer = [0u8; 8192];
            loop {
                match reader.read(&mut buffer) {
                    Ok(0) | Err(_) => break,
                    Ok(n) => {
                        let mut shared = sink.lock().expect("pty state lock");
                        shared.parser.process(&buffer[..n]);
                        shared.raw.extend_from_slice(&buffer[..n]);
                    }
                }
            }
            sink.lock().expect("pty state lock").closed = true;
        });
        let writer = pair.master.take_writer().expect("the pty can be written");
        Self { master: pair.master, writer, child, shared }
    }

    /// Sends bytes as if typed (or reported by the terminal).
    pub fn send(&mut self, bytes: &str) {
        self.writer.write_all(bytes.as_bytes()).expect("the pty accepts input");
        self.writer.flush().expect("the pty flushes");
    }

    /// The screen as text, trailing spaces and blank lines removed.
    pub fn screen(&self) -> String {
        let shared = self.shared.lock().expect("pty state lock");
        shared.parser.screen().contents()
    }

    /// The screen as a self-contained HTML page — every cell with its colours — for evidence a
    /// person can look at (a browser turns it into a picture).
    pub fn html(&self) -> String {
        let shared = self.shared.lock().expect("pty state lock");
        let screen = shared.parser.screen();
        let (rows, cols) = screen.size();
        let css = |color: vt100::Color, fallback: &str| match color {
            vt100::Color::Default => fallback.to_owned(),
            vt100::Color::Rgb(r, g, b) => format!("#{r:02x}{g:02x}{b:02x}"),
            vt100::Color::Idx(index) => {
                // The 6×6×6 cube and the greys; the first 16 are left to the page's defaults.
                const STEPS: [u8; 6] = [0, 95, 135, 175, 215, 255];
                match index {
                    16..=231 => {
                        let n = index - 16;
                        let (r, g, b) = (
                            STEPS[usize::from(n / 36)],
                            STEPS[usize::from(n / 6 % 6)],
                            STEPS[usize::from(n % 6)],
                        );
                        format!("#{r:02x}{g:02x}{b:02x}")
                    }
                    232..=255 => {
                        let v = 8 + 10 * (index - 232);
                        format!("#{v:02x}{v:02x}{v:02x}")
                    }
                    _ => fallback.to_owned(),
                }
            }
        };
        let mut out = String::from(
            "<!doctype html><meta charset=\"utf-8\"><body style=\"margin:0;background:#1e1e1e\">\
             <pre style=\"margin:12px;font:14px/1.25 Menlo,'SF Mono',monospace;color:#dadada\">",
        );
        for row in 0..rows.get() {
            for col in 0..cols.get() {
                let Some(cell) = screen.cell(row, col) else { continue };
                if cell.is_wide_continuation() {
                    continue;
                }
                let (mut fg, mut bg) = (css(cell.fgcolor(), "#dadada"), css(cell.bgcolor(), "#1e1e1e"));
                if cell.inverse() {
                    std::mem::swap(&mut fg, &mut bg);
                }
                let weight = if cell.bold() { ";font-weight:bold" } else { "" };
                let line = if cell.underline() { ";text-decoration:underline" } else { "" };
                let text = match cell.contents() {
                    "" => " ",
                    "<" => "&lt;",
                    ">" => "&gt;",
                    "&" => "&amp;",
                    other => other,
                };
                out.push_str(&format!(
                    "<span style=\"color:{fg};background:{bg}{weight}{line}\">{text}</span>"
                ));
            }
            out.push('\n');
        }
        out.push_str("</pre></body>\n");
        out
    }

    pub fn modes(&self) -> Modes {
        let shared = self.shared.lock().expect("pty state lock");
        let screen = shared.parser.screen();
        Modes {
            alternate_screen: screen.alternate_screen(),
            mouse_capture: screen.mouse_protocol_mode() != vt100::MouseProtocolMode::None,
            bracketed_paste: screen.bracketed_paste(),
            cursor_hidden: screen.hide_cursor(),
        }
    }

    /// `(row, column)` of the cursor.
    pub fn cursor(&self) -> (u16, u16) {
        self.shared.lock().expect("pty state lock").parser.screen().cursor_position()
    }

    /// Everything the program wrote, unparsed.
    pub fn raw(&self) -> Vec<u8> {
        self.shared.lock().expect("pty state lock").raw.clone()
    }

    /// Waits until `ready` holds for the screen text; fails the test with the screen otherwise.
    pub fn wait_for(&self, what: &str, ready: impl Fn(&str) -> bool) -> String {
        let deadline = Instant::now() + TIMEOUT;
        loop {
            let screen = self.screen();
            if ready(&screen) {
                return screen;
            }
            assert!(
                Instant::now() < deadline,
                "timed out waiting for {what}; the screen was:\n{screen}\n(modes: {:?})",
                self.modes()
            );
            std::thread::sleep(Duration::from_millis(10));
        }
    }

    pub fn wait_for_text(&self, needle: &str) -> String {
        self.wait_for(&format!("{needle:?} on screen"), |screen| screen.contains(needle))
    }

    /// Resizes the terminal; the program receives SIGWINCH.
    pub fn resize(&mut self, cols: u16, rows: u16) {
        self.master.resize(size(cols, rows)).expect("the pty resizes");
        self.shared.lock().expect("pty state lock").parser.screen_mut().set_size(cells(rows), cells(cols));
    }

    pub fn pid(&self) -> u32 {
        self.child.process_id().expect("the child has a pid")
    }

    /// Sends a signal by name (`TERM`, `HUP`) to the program.
    pub fn signal(&self, name: &str) {
        let status = std::process::Command::new("kill")
            .args([&format!("-{name}"), &self.pid().to_string()])
            .status()
            .expect("kill runs");
        assert!(status.success(), "kill -{name} failed");
    }

    /// Waits for the program to exit and for its last output to be read; returns the exit code.
    pub fn wait_exit(&mut self) -> u32 {
        let deadline = Instant::now() + TIMEOUT;
        let code = loop {
            if let Some(status) = self.child.try_wait().expect("the child can be polled") {
                break status.exit_code();
            }
            assert!(
                Instant::now() < deadline,
                "the program did not exit; the screen was:\n{}",
                self.screen()
            );
            std::thread::sleep(Duration::from_millis(10));
        };
        // The reader thread sees end-of-file once the last output has been parsed. On macOS the
        // master stays readable until it is closed, so settle on a quiet period instead of waiting forever.
        let mut seen = self.raw().len();
        let mut quiet = Instant::now();
        while Instant::now() < deadline {
            if self.shared.lock().expect("pty state lock").closed {
                break;
            }
            let now = self.raw().len();
            if now != seen {
                seen = now;
                quiet = Instant::now();
            } else if quiet.elapsed() > Duration::from_millis(150) {
                break;
            }
            std::thread::sleep(Duration::from_millis(10));
        }
        code
    }
}

impl Drop for Session {
    fn drop(&mut self) {
        let _ = self.child.kill();
    }
}
