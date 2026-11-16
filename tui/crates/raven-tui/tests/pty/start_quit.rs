use std::path::Path;
use std::time::Duration;

use raven_core::ident::APP_NAME;
use raven_testkit::TempData;
use raven_testkit::pty::Modes;

use crate::Keys as _;
use crate::{BIN, keys, start};

#[test]
fn the_binary_is_named_after_the_app() {
    // `[[bin]] name` in Cargo.toml cannot read a constant; this is what keeps the two together.
    let name = Path::new(BIN).file_stem().and_then(|name| name.to_str());
    assert_eq!(name, Some(APP_NAME));
}

#[test]
fn it_takes_the_terminal_over_and_gives_it_back() {
    let data = TempData::new();
    let mut session = start(&data, 120, 40);
    let screen = session.wait_for_text("no notes yet");
    assert!(screen.starts_with(" raven   [notes]  hnotes") && screen.contains("NORMAL"), "{screen}");
    assert_eq!(
        session.modes(),
        Modes { alternate_screen: true, mouse_capture: true, bracketed_paste: true, cursor_hidden: true },
        "nothing is focused that has a cursor, so it is hidden"
    );

    session.quit();
    assert_eq!(session.wait_exit(), 0);
    assert_eq!(session.modes(), Modes::RESTORED);
    assert_eq!(session.screen().trim(), "", "the main screen is left as it was found");
}

#[test]
fn nothing_is_written_while_idle() {
    let data = TempData::new();
    let mut session = start(&data, 120, 40);
    session.wait_for_text("no notes yet");
    std::thread::sleep(Duration::from_millis(200));
    let written = session.raw().len();
    std::thread::sleep(Duration::from_millis(1200));
    assert_eq!(session.raw().len(), written, "an idle app draws no frames");

    // Still alive and listening.
    session.send(keys::NEW);
    session.wait_for_text("new note (1)");
    session.quit();
    assert_eq!(session.wait_exit(), 0);
}

#[test]
fn it_refuses_to_start_without_a_terminal() {
    let data = TempData::new();
    let run = |headless: bool| {
        let mut command = std::process::Command::new(BIN);
        command.env_clear().env("RAVEN_USER_DATA_DIR", data.path()).stdin(std::process::Stdio::null());
        if headless {
            command.env("RAVEN_HEADLESS", "1");
        }
        command.output().expect("the binary runs")
    };
    for headless in [false, true] {
        let output = run(headless);
        assert_eq!(output.status.code(), Some(2), "headless: {headless}");
        assert!(output.stdout.is_empty(), "no escape sequences on a pipe");
        assert!(String::from_utf8_lossy(&output.stderr).starts_with(APP_NAME));
    }
    assert!(!data.db_path().exists(), "a refused start touches no data");
}

/// Several apps on one data dir (owner 2026-11-16, replacing S14's "one app a data dir"): a
/// second launch on the same data dir starts as well, and both quit cleanly.
#[test]
fn a_second_app_on_the_same_data_dir_starts_too() {
    let data = TempData::new();
    let mut first = start(&data, 100, 30);
    first.wait_for_text("no notes yet");
    let mut second = start(&data, 100, 30);
    let said = second.wait_for_text("no notes yet");
    assert!(!said.contains("already running"), "{said}");
    second.quit();
    assert_eq!(second.wait_exit(), 0);
    assert_eq!(second.modes(), Modes::RESTORED);
    first.quit();
    assert_eq!(first.wait_exit(), 0);
}

/// S10 (P11): the terminal's title names the active note (OSC 2), follows the tab, and the
/// terminal's own title is pushed on entry and taken back on exit (XTWINOPS 22 / 23).
#[test]
fn the_terminal_title_follows_the_active_note_and_is_given_back() {
    let has = |raw: &[u8], needle: &str| raw.windows(needle.len()).any(|window| window == needle.as_bytes());
    let data = TempData::new();
    let mut session = start(&data, 100, 30);
    session.wait_for_text("no notes yet");
    session.wait_for("the app's title", |_| has(&session.raw(), "\x1b]2;raven\x07"));
    assert!(has(&session.raw(), "\x1b[22;0t"), "the terminal's own title is kept first");
    session.send(keys::NEW);
    session.wait_for_text("new note (1)");
    // Owner 2026-11-16: "the terminal tab name should be raven . <note name>".
    session.wait_for("the note's title", |_| has(&session.raw(), "\x1b]2;raven \u{b7} new note (1)\x07"));
    // A rename follows (`:rename`).
    let mark = session.raw().len();
    session.ex("rename plan b");
    session.wait_for("the renamed title", |_| has(&session.raw()[mark..], "\x1b]2;raven \u{b7} plan b\x07"));
    // Back on the list: "raven" alone.
    let mark = session.raw().len();
    session.back();
    session.wait_for("the list's title", |_| has(&session.raw()[mark..], "\x1b]2;raven\x07"));
    session.quit();
    assert_eq!(session.wait_exit(), 0);
    let raw = session.raw();
    let popped = raw.windows(7).rposition(|window| window == b"\x1b[23;0t").expect("the title is given back");
    let last_set = raw.windows(4).rposition(|window| window == b"\x1b]2;").expect("a title was set");
    assert!(popped > last_set, "nothing sets a title after it is given back");
}
