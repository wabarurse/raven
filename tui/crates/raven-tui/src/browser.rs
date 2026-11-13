//! Opening an address in the system's browser (G16: the read-only web graph).
//!
//! A run confined to this machine (pinned to a test server, or under the loopback guard — every
//! test) never starts a browser: with `RAVEN_TUI_OPEN_LOG` set the
//! address is appended to that file instead (the pty suite reads it), otherwise it is dropped.

use std::ffi::OsString;
use std::io::Write as _;
use std::path::PathBuf;
use std::process::{Command, Stdio};

/// The file a test run records opened addresses in, one per line.
pub const LOG_ENV: &str = "RAVEN_TUI_OPEN_LOG";

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Opener {
    /// The operating system's opener.
    System,
    /// Record the address in this file; start nothing.
    Log(PathBuf),
    /// A test run without a log: do nothing.
    Off,
}

impl Opener {
    /// `log` is `RAVEN_TUI_OPEN_LOG`; `confined` says the run may only reach this machine.
    pub fn choose(log: Option<OsString>, confined: bool) -> Self {
        match log {
            Some(path) if !path.is_empty() => Self::Log(path.into()),
            _ if confined => Self::Off,
            _ => Self::System,
        }
    }

    /// Opens `url`. Only web addresses are handed on: nothing else comes from the app, and
    /// nothing else should reach the opener.
    pub fn open(&self, url: &str) -> Result<(), String> {
        if !(url.starts_with("https://") || url.starts_with("http://")) {
            return Err(format!("not a web address: {url}"));
        }
        match self {
            Self::Off => Ok(()),
            Self::Log(path) => {
                let mut file = std::fs::OpenOptions::new()
                    .create(true)
                    .append(true)
                    .open(path)
                    .map_err(|error| error.to_string())?;
                writeln!(file, "{url}").map_err(|error| error.to_string())
            }
            Self::System => {
                let mut command = system_command(url);
                command.stdin(Stdio::null()).stdout(Stdio::null()).stderr(Stdio::null());
                let mut child = command.spawn().map_err(|error| error.to_string())?;
                // Reaped off this thread, so the opener never leaves a zombie or a wait behind.
                std::thread::spawn(move || drop(child.wait()));
                Ok(())
            }
        }
    }
}

fn system_command(url: &str) -> Command {
    if cfg!(target_os = "macos") {
        let mut command = Command::new("open");
        command.arg(url);
        command
    } else if cfg!(target_os = "windows") {
        let mut command = Command::new("cmd");
        command.args(["/C", "start", "", url]);
        command
    } else {
        let mut command = Command::new("xdg-open");
        command.arg(url);
        command
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_test_run_never_reaches_the_system_opener() {
        assert_eq!(Opener::choose(None, false), Opener::System);
        assert_eq!(Opener::choose(None, true), Opener::Off);
        assert_eq!(Opener::choose(Some("".into()), true), Opener::Off);
        assert_eq!(Opener::choose(Some("/tmp/x".into()), false), Opener::Log("/tmp/x".into()));
        assert_eq!(Opener::Off.open("http://127.0.0.1:9/share/graph"), Ok(()));
    }

    #[test]
    fn the_log_records_each_address_and_only_web_addresses_are_opened() {
        let dir = tempfile::tempdir().expect("a temp dir");
        let path = dir.path().join("opened.log");
        let opener = Opener::Log(path.clone());
        opener.open("http://127.0.0.1:9/share/graph").expect("recorded");
        opener.open("https://example.invalid/share/graph").expect("recorded");
        assert!(opener.open("file:///etc/passwd").is_err());
        assert!(opener.open("-a Calculator").is_err());
        assert!(Opener::System.open("javascript:alert(1)").is_err(), "refused before anything is started");
        let log = std::fs::read_to_string(path).expect("the log");
        assert_eq!(log, "http://127.0.0.1:9/share/graph\nhttps://example.invalid/share/graph\n");
    }
}
