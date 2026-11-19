use raven_testkit::TempData;
use raven_testkit::pty::Modes;

use crate::Keys as _;
use crate::{keys, relaunch_and_read, start_and_write};

#[test]
fn a_panic_gives_the_terminal_back_and_says_why() {
    let data = TempData::new();
    let mut session = start_and_write(&data, "typed before the crash", &[("RAVEN_TUI_FORCE_PANIC", "1")]);
    // Let the autosave run, so there is something on disk to find afterwards.
    std::thread::sleep(std::time::Duration::from_millis(1500));
    assert!(session.modes().alternate_screen && session.modes().mouse_capture);

    session.send(keys::F12);
    assert_eq!(session.wait_exit(), 101, "a panic is not a clean exit");
    assert_eq!(session.modes(), Modes::RESTORED);
    // The message lands on the main screen, readable, after the app's screen is gone.
    let screen = session.screen();
    assert!(screen.contains("forced panic"), "{screen}");
    assert!(!screen.contains("typed before the crash"), "the app's screen is not left behind: {screen}");
    let message_row =
        screen.lines().find(|line| line.contains("forced panic")).expect("the message is on screen");
    assert!(!message_row.starts_with(' '), "the message starts at the left edge: {message_row:?}");

    // The database survived, with what had been saved.
    relaunch_and_read(&data, "typed before the crash");
}

#[test]
fn f12_is_an_ordinary_key_without_the_switch() {
    let data = TempData::new();
    let mut session = start_and_write(&data, "still here", &[]);
    session.send(keys::F12);
    session.send("!");
    session.wait_for_text("still here!");
    session.quit();
    assert_eq!(session.wait_exit(), 0);
}
