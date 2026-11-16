//! Taking the terminal and giving it back.
//!
//! Entering switches to the alternate screen in raw mode with mouse reporting, bracketed paste
//! and focus events on. [`restore`] undoes all of it, is safe to call twice and from any
//! thread, and is called on every way out: the guard's drop (quit, SIGTERM, SIGHUP, an error)
//! and the panic hook.

use std::io::{self, Write};
use std::os::fd::{AsFd as _, OwnedFd};
use std::path::PathBuf;
use std::sync::Mutex;
use std::sync::atomic::{AtomicBool, Ordering};

use crossterm::event::{
    DisableBracketedPaste, DisableFocusChange, DisableMouseCapture, EnableBracketedPaste, EnableFocusChange,
    EnableMouseCapture, KeyboardEnhancementFlags, PopKeyboardEnhancementFlags, PushKeyboardEnhancementFlags,
};
use crossterm::terminal::{EnterAlternateScreen, LeaveAlternateScreen, disable_raw_mode, enable_raw_mode};
use crossterm::{cursor, execute, queue};

static ACTIVE: AtomicBool = AtomicBool::new(false);
static ENHANCED_KEYS: AtomicBool = AtomicBool::new(false);
/// Where stderr goes while raven has the terminal (`~/.raven/logs/raven-tui.log`).
static STDERR_LOG: Mutex<Option<PathBuf>> = Mutex::new(None);
/// The terminal's own stderr, kept while fd 2 points at the log.
static SAVED_STDERR: Mutex<Option<OwnedFd>> = Mutex::new(None);

/// While raven has the terminal, fd 2 (stderr) goes to `path` instead (owner 2026-11-16: AppKit's
/// NSLog wrote "-[NSPasteboard _setData:…] returns false" over the note). Anything a library or
/// the system logs lands there and never on the screen; [`restore`] gives fd 2 back, so a panic
/// message still reaches the terminal.
pub fn set_stderr_log(path: PathBuf) {
    if let Ok(mut log) = STDERR_LOG.lock() {
        *log = Some(path);
    }
}

fn redirect_stderr() {
    let Some(path) = STDERR_LOG.lock().ok().and_then(|log| log.clone()) else { return };
    let Ok(mut saved) = SAVED_STDERR.lock() else { return };
    if saved.is_some() {
        return;
    }
    if let Some(dir) = path.parent() {
        let _ = std::fs::create_dir_all(dir);
    }
    let file = {
        use std::os::unix::fs::OpenOptionsExt as _;
        std::fs::OpenOptions::new().create(true).append(true).mode(0o600).open(&path)
    };
    let Ok(file) = file else { return };
    let Ok(original) = rustix::io::dup(io::stderr().as_fd()) else { return };
    if rustix::stdio::dup2_stderr(&file).is_ok() {
        *saved = Some(original);
    }
}

fn restore_stderr() {
    // `try_lock`: the panic hook may run while this thread holds it.
    if let Ok(mut saved) = SAVED_STDERR.try_lock()
        && let Some(original) = saved.take()
    {
        let _ = rustix::stdio::dup2_stderr(&original);
    }
}

/// Restores the terminal when dropped.
pub struct Guard(());

impl Drop for Guard {
    fn drop(&mut self) {
        restore();
    }
}

/// Whether the terminal is known to speak the kitty keyboard protocol, from its environment.
/// Asking the terminal instead would cost a round trip before the first frame, and a terminal
/// that never answers would block it; the ones listed here set a variable.
pub fn speaks_kitty_keys(var: impl Fn(&str) -> Option<String>) -> bool {
    let term = var("TERM").unwrap_or_default();
    let program = var("TERM_PROGRAM").unwrap_or_default();
    var("KITTY_WINDOW_ID").is_some()
        || var("WEZTERM_EXECUTABLE").is_some()
        || ["xterm-kitty", "xterm-ghostty", "foot", "foot-extra"].contains(&term.as_str())
        || ["ghostty", "WezTerm", "kitty"].contains(&program.as_str())
}

pub fn enter(enhanced_keys: bool) -> io::Result<Guard> {
    redirect_stderr();
    enable_raw_mode()?;
    ACTIVE.store(true, Ordering::SeqCst);
    let guard = Guard(());
    let mut out = io::stdout();
    // `CSI 22 ; 0 t` keeps the terminal's own title on its title stack (xterm's XTWINOPS; a
    // terminal without it ignores it), so the title S10 sets can be taken back on exit.
    out.write_all(PUSH_TITLE.as_bytes())?;
    queue!(out, EnterAlternateScreen, EnableMouseCapture, EnableBracketedPaste, EnableFocusChange)?;
    if enhanced_keys {
        // Lets Ctrl-Shift-Z, Ctrl-I and Ctrl-Enter arrive as themselves (see `keymap`).
        queue!(out, PushKeyboardEnhancementFlags(KeyboardEnhancementFlags::DISAMBIGUATE_ESCAPE_CODES))?;
        ENHANCED_KEYS.store(true, Ordering::SeqCst);
    }
    out.flush()?;
    Ok(guard)
}

/// Gives the terminal back to the shell for `run` (an editor), then takes it again as
/// [`enter`] did. The guard of the first [`enter`] still restores it at the end.
pub fn suspended<T>(enhanced_keys: bool, run: impl FnOnce() -> T) -> io::Result<T> {
    restore();
    let result = run();
    std::mem::forget(enter(enhanced_keys)?);
    Ok(result)
}

/// Gives the terminal back. Best effort: the terminal may already be gone (SIGHUP).
pub fn restore() {
    if !ACTIVE.swap(false, Ordering::SeqCst) {
        restore_stderr();
        return;
    }
    let mut out = io::stdout();
    if ENHANCED_KEYS.swap(false, Ordering::SeqCst) {
        let _ = queue!(out, PopKeyboardEnhancementFlags);
    }
    let _ = execute!(
        out,
        DisableFocusChange,
        DisableBracketedPaste,
        DisableMouseCapture,
        LeaveAlternateScreen,
        cursor::Show
    );
    // The terminal's own cursor shape again (the editor's follows the vim mode).
    let _ = out.write_all(b"\x1b[0 q");
    let _ = out.write_all(POP_TITLE.as_bytes()).and_then(|()| out.flush());
    let _ = disable_raw_mode();
    restore_stderr();
}

const PUSH_TITLE: &str = "\x1b[22;0t";
const POP_TITLE: &str = "\x1b[23;0t";

/// S10: the terminal's title, set with OSC 2 — the desktop's window shows the app and its note
/// there. Control characters are left out so a title cannot end the sequence early.
pub fn title_sequence(title: &str) -> String {
    let clean: String = title.chars().filter(|c| !c.is_control()).collect();
    format!("\x1b]2;{clean}\x07")
}

/// A panic anywhere restores the terminal before the message is printed, so the message lands
/// on the normal screen in cooked mode. A panic off the UI thread ends the process too: the
/// app cannot go on without its store or its input. The index thread is the exception: it
/// catches its own panics (`index_worker::answer`), and the screen is left alone.
pub fn install_panic_hook() {
    let previous = std::panic::take_hook();
    std::panic::set_hook(Box::new(move |info| {
        let thread = std::thread::current();
        // The graph thread catches its own too (`graph::worker::answer`).
        // And the files thread (`attach::worker::spawn`).
        if matches!(
            thread.name(),
            Some(crate::index_worker::THREAD | crate::graph::worker::THREAD | crate::attach::worker::THREAD)
        ) {
            return;
        }
        restore();
        crate::attach::worker::close_quick_look_now();
        previous(info);
        if std::thread::current().name() != Some("main") {
            std::process::exit(101);
        }
    }));
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn the_kitty_protocol_is_only_switched_on_for_terminals_known_to_have_it() {
        let env = |pairs: &'static [(&'static str, &'static str)]| {
            move |name: &str| pairs.iter().find(|(key, _)| *key == name).map(|(_, value)| (*value).to_owned())
        };
        assert!(speaks_kitty_keys(env(&[("TERM", "xterm-kitty")])));
        assert!(speaks_kitty_keys(env(&[("TERM", "xterm-256color"), ("TERM_PROGRAM", "ghostty")])));
        assert!(speaks_kitty_keys(env(&[("TERM", "xterm-256color"), ("TERM_PROGRAM", "WezTerm")])));
        assert!(!speaks_kitty_keys(env(&[("TERM", "xterm-256color"), ("TERM_PROGRAM", "Apple_Terminal")])));
        assert!(!speaks_kitty_keys(env(&[])));
    }

    #[test]
    fn a_title_cannot_end_its_own_sequence() {
        assert_eq!(title_sequence("raven \u{b7} plan"), "\x1b]2;raven \u{b7} plan\x07");
        assert_eq!(title_sequence("evil\x07\x1b]2;x"), "\x1b]2;evil]2;x\x07");
    }

    #[test]
    fn restore_without_enter_writes_nothing() {
        // Nothing was entered in this process, so this must be a no-op (and not touch stdout).
        restore();
        assert!(!ACTIVE.load(Ordering::SeqCst));
    }
}
