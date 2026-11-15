use raven_testkit::TempData;

use crate::Keys as _;
use crate::start_and_write;

/// The row the status row is on (the editor's: INSERT, until V5), if it is on screen.
fn status_row(screen: &str) -> Option<usize> {
    screen.lines().position(|line| line.starts_with(" INSERT"))
}

#[test]
fn the_screen_follows_the_terminal_size() {
    let data = TempData::new();
    let text = "a line that wraps once the terminal gets narrow";
    let mut session = start_and_write(&data, text, &[]);
    // The status row is the last but one: the command row is under it.
    assert_eq!(status_row(&session.screen()), Some(28));

    // Smaller: the status row moves with the bottom.
    session.resize(60, 16);
    let screen = session.wait_for("the status row on row 14", |screen| status_row(screen) == Some(14));
    assert!(screen.contains("new note (1)"), "{screen}");
    assert!(screen.lines().all(|line| line.chars().count() <= 60), "{screen}");

    // Tiny: no room for the page header; the note's title is the first text.
    session.resize(30, 10);
    let screen = session.wait_for("the status row on row 8", |screen| status_row(screen) == Some(8));
    let title = screen.lines().find(|line| !line.trim().is_empty()).unwrap_or_default();
    assert_eq!(title.trim(), "new note (1)", "{screen}");

    // Typing still works at this size, and growing again shows the whole line.
    session.send("!");
    session.resize(140, 40);
    let screen = session.wait_for("the status row on row 38", |screen| status_row(screen) == Some(38));
    assert!(screen.contains(&format!("{text}!")), "{screen}");

    session.quit();
    assert_eq!(session.wait_exit(), 0);
}

#[test]
fn a_tiny_terminal_does_not_crash_it() {
    let data = TempData::new();
    let mut session = start_and_write(&data, "tiny", &[]);
    for (cols, rows) in [(1, 1), (3, 2), (10, 1), (1, 10)] {
        session.resize(cols, rows);
        session.send("x");
        std::thread::sleep(std::time::Duration::from_millis(60));
    }
    session.resize(100, 30);
    session.wait_for_text("tinyxxxx");
    session.quit();
    assert_eq!(session.wait_exit(), 0);
}
