use raven_testkit::TempData;

use crate::{keys, start_and_write};

/// The row the status bar is on, if it is on screen.
fn status_row(screen: &str) -> Option<usize> {
    screen.lines().position(|line| line.contains("live preview"))
}

#[test]
fn the_screen_follows_the_terminal_size() {
    let data = TempData::new();
    let text = "a line that wraps once the terminal gets narrow";
    let mut session = start_and_write(&data, text, &[]);
    assert_eq!(status_row(&session.screen()), Some(29));

    // Smaller: the status bar moves to the new last row and the line wraps.
    session.resize(60, 16);
    let screen = session.wait_for("the status bar on row 15", |screen| status_row(screen) == Some(15));
    assert!(screen.contains("new note (1)") && !screen.contains(text), "{screen}");
    assert!(screen.lines().all(|line| line.chars().count() <= 60), "{screen}");

    // Too narrow for the explorer: the note takes the whole width.
    session.resize(30, 10);
    let screen = session.wait_for("the status bar on row 9", |screen| status_row(screen) == Some(9));
    // The tab strip is the first row (phase 5); the note's title is the first text under it.
    let title = screen.lines().skip(1).find(|line| !line.trim().is_empty()).unwrap_or_default();
    assert_eq!(title.trim_end(), " new note (1)", "{screen}");

    // Typing still works at this size, and growing again shows the whole line.
    session.send("!");
    session.resize(140, 40);
    let screen = session.wait_for("the status bar on row 39", |screen| status_row(screen) == Some(39));
    assert!(screen.contains(&format!("{text}!")), "{screen}");

    session.send(keys::CTRL_Q);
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
    session.send(keys::CTRL_Q);
    assert_eq!(session.wait_exit(), 0);
}
