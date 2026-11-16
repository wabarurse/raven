//! The share marks on the list, on the real binary, with data shaped like the owner's ~/.raven
//! (owner 2026-11-16: "the lock and globe are only shown when i enter the note, also dont use
//! emojis"): ~60 notes spread over four months (so the date groups split them), a few public,
//! tags in the text. Every note row on screen, the selected one and the rest, has its mark in
//! the same column with the title one blank after it: at launch, after the wheel, at the end of
//! the list, after a note and back, at 80 columns. The marks are Nerd Font symbols, never
//! emoji; `raven-tui settings set icons ascii` turns them into ASCII.

use raven_store::{NoteWrite, Store};
use raven_testkit::TempData;
use raven_testkit::pty::Session;

use crate::{keys, start_with};

const LOCK: char = '\u{f023}';
const GLOBE: char = '\u{f0ac}';
const COUNT: usize = 60;

fn title(n: usize) -> String {
    format!("note {n:02} of the owner")
}

fn is_public(n: usize) -> bool {
    n % 7 == 3
}

/// The notes, each a day or two older than the last, the way the server hands them over.
fn seed(data: &TempData) {
    let mut store = Store::open(&data.db_path()).expect("the store opens");
    let now =
        std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH).expect("after 1970").as_secs()
            as i64;
    for n in 1..=COUNT {
        let write = NoteWrite {
            title: Some(title(n)),
            ..NoteWrite::content(format!("# {}\n\nsome text #tag{}", title(n), n % 4))
        };
        let note = store.create_note(&write).expect("a note");
        // As a pull leaves it: published elsewhere, dated by the server.
        let at = now - (n as i64) * 2 * 86_400;
        let stamp = raven_core::time::iso_from_millis(at * 1000);
        let public = if is_public(n) { "1" } else { "0" }.to_owned();
        store
            .connection()
            .execute(
                "UPDATE notes SET updated_at = ?1, created_at = ?1, is_public = ?2, dirty = 0 WHERE id = ?3",
                [&stamp, &public, &note.id],
            )
            .expect("dated");
    }
}

/// Checks every note row on screen; returns how many there were.
fn check(screen: &str, lock: char, globe: char) -> usize {
    assert!(!screen.contains('\u{1f512}') && !screen.contains('\u{1f310}'), "no emoji: {screen}");
    let mut rows = 0;
    for line in screen.lines().skip(2) {
        let chars: Vec<char> = line.chars().collect();
        let text: String = chars.iter().skip(4).collect();
        let Some(n) = text.strip_prefix("note ").and_then(|rest| rest.get(..2)).and_then(|n| n.parse().ok())
        else {
            continue;
        };
        let want = if is_public(n) { globe } else { lock };
        assert_eq!(chars.get(2), Some(&want), "note {n}'s mark in column 2:\n{screen}");
        assert_eq!(chars.get(3), Some(&' '), "note {n}: a blank after the mark:\n{screen}");
        assert!(matches!(chars.first(), Some('▌' | ' ')), "{screen}");
        rows += 1;
    }
    rows
}

fn wait_rows(session: &Session, what: &str, lock: char, globe: char, at_least: usize) {
    // The frame is complete once its status row is out (drawn after the rows).
    session.wait_for(what, |screen| {
        screen.contains("NORMAL  ")
            && screen.lines().skip(2).filter(|line| line.contains("of the owner")).count() >= at_least
    });
    std::thread::sleep(std::time::Duration::from_millis(150));
    let screen = session.screen();
    let rows = check(&screen, lock, globe);
    assert!(rows >= at_least, "{what}: {rows} note rows:\n{screen}");
}

fn wheel_down(session: &mut Session) {
    session.send("\x1b[<65;20;10M");
}

#[cfg(unix)]
#[test]
fn every_note_row_shows_its_mark_aligned_in_a_real_terminal_and_ascii_is_a_setting() {
    let data = TempData::new();
    seed(&data);
    let mut session = start_with(&data, 120, 40, &[]);
    session.wait_for_text(&format!("{COUNT} notes"));
    wait_rows(&session, "the list", LOCK, GLOBE, 25);
    session.send("5j");
    wait_rows(&session, "a row further down selected", LOCK, GLOBE, 25);
    for _ in 0..3 {
        wheel_down(&mut session);
    }
    wait_rows(&session, "the wheel", LOCK, GLOBE, 25);
    session.send("G");
    session.wait_for_text(&format!("NORMAL  {COUNT}/{COUNT}"));
    wait_rows(&session, "the end of the list", LOCK, GLOBE, 25);
    session.send(keys::ENTER);
    session
        .wait_for("the editor", |screen| screen.lines().next().is_some_and(|line| line.contains("‹ notes")));
    std::thread::sleep(std::time::Duration::from_millis(100));
    session.send(keys::ESC);
    std::thread::sleep(std::time::Duration::from_millis(80));
    session.send(keys::BACK);
    session.wait_for("the list again", |screen| screen.starts_with(" raven"));
    wait_rows(&session, "back from the note", LOCK, GLOBE, 25);
    session.resize(80, 24);
    session.send("gg");
    wait_rows(&session, "80 columns", LOCK, GLOBE, 10);
    session.send("q");
    assert_eq!(session.wait_exit(), 0);

    // `raven-tui settings set icons ascii`: the short name of `[display] icons`.
    let dir = data.path().to_string_lossy().into_owned();
    let output = crate::settings_toml::cli(
        data.path(),
        &["settings", "set", "icons", "ascii"],
        &[("RAVEN_USER_DATA_DIR", &dir)],
        None,
    );
    assert!(output.status.success(), "{}", String::from_utf8_lossy(&output.stderr));
    let toml = std::fs::read_to_string(data.path().join("settings.toml")).expect("settings.toml");
    assert!(toml.contains("icons = \"ascii\""), "{toml}");
    let mut session = start_with(&data, 120, 40, &[]);
    session.wait_for_text(&format!("{COUNT} notes"));
    wait_rows(&session, "the list in ascii", '-', '@', 25);
    let screen = session.screen();
    assert!(!screen.chars().any(|c| ('\u{e000}'..='\u{f8ff}').contains(&c)), "no symbols: {screen}");
    session.send("q");
    assert_eq!(session.wait_exit(), 0);
}
