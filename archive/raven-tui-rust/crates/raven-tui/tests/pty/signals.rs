use raven_testkit::TempData;
use raven_testkit::pty::Modes;

use crate::{relaunch_and_read, start_and_write};

/// A signal arrives right after typing, before the autosave pause has passed.
fn leaves_cleanly_on(signal: &str) {
    let data = TempData::new();
    let text = format!("typed before SIG{signal}");
    let mut session = start_and_write(&data, &text, &[]);
    session.signal(signal);
    assert_eq!(session.wait_exit(), 0, "saving and leaving is a clean exit");
    assert_eq!(session.modes(), Modes::RESTORED);
    relaunch_and_read(&data, &text);
}

#[test]
fn sigterm_saves_and_restores_the_terminal() {
    leaves_cleanly_on("TERM");
}

#[test]
fn sighup_saves_and_restores_the_terminal() {
    leaves_cleanly_on("HUP");
}

#[test]
fn sigint_saves_and_restores_the_terminal() {
    leaves_cleanly_on("INT");
}
