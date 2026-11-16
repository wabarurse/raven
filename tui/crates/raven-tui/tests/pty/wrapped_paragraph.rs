//! Moving through a long paragraph on the real binary (owner 2026-11-16: "navigation doesnt
//! work in paragraph, it just jumps to the end of a paragraph"). A paragraph is one source line
//! wrapped over several screen rows; `j` / `k` / ↓ / ↑ step one screen row at a time (as `gj` /
//! `gk`, keeping the column), while a count (`3j`) and an operator (`dj`) stay on source lines
//! as in vim. Insert mode's ↓ / ↑ step by screen row too. The paragraph has live-preview markup
//! (bold, a wiki link) and wide characters, so the rows on screen are not the source's columns.

use raven_store::{NoteWrite, Store};
use raven_testkit::TempData;
use raven_testkit::pty::Session;

use crate::{Keys, keys, start_with};

const COLS: u16 = 60;

/// One source line, about six screen rows at 60 columns: plain words first (so a column in
/// the first rows is plain text), then **bold**, a [[link]], wide characters, a short tail.
fn paragraph() -> String {
    let plain = "alpha bravo charlie delta echo foxtrot golf hotel india juliet kilo lima mike \
                 november oscar papa quebec romeo sierra tango uniform victor whiskey xray yankee";
    format!(
        "{plain} **bold words here** then a [[target note]] and [[a much longer target note name|alias]] and 日本語の文章も入る and some more plain words to wrap end"
    )
}

fn seed(data: &TempData) {
    let mut store = Store::open(&data.db_path()).expect("the store opens");
    let text = format!("intro\n{}\nshort\nafter", paragraph());
    store
        .create_note(&NoteWrite { title: Some("para".to_owned()), ..NoteWrite::content(text) })
        .expect("a note");
}

/// The status row's `ln L, col C`.
fn line_col(screen: &str) -> (usize, usize) {
    let at = screen.find(" ln ").expect("ln on the status row");
    let rest = &screen[at + 4..];
    let (line, rest) = rest.split_once(", col ").expect("col");
    let col: String = rest.chars().take_while(char::is_ascii_digit).collect();
    (line.trim().parse().expect("a line"), col.parse().expect("a col"))
}

/// The screen rows from `intro` down to `short`: how many rows the paragraph takes.
fn paragraph_rows(screen: &str) -> (usize, usize) {
    let lines: Vec<&str> = screen.lines().collect();
    let intro = lines.iter().position(|line| line.trim() == "intro").expect("intro on screen");
    let short = lines.iter().position(|line| line.trim() == "short").expect("short on screen");
    (intro + 1, short - intro - 1)
}

/// Sends a key and waits until the cursor (or the status row) changed from what it was.
fn step(session: &mut Session, key: &str) -> ((usize, usize), (u16, u16)) {
    let before = (line_col(&session.screen()), session.cursor());
    session.send(key);
    for _ in 0..100 {
        std::thread::sleep(std::time::Duration::from_millis(20));
        if (line_col(&session.screen()), session.cursor()) != before {
            break;
        }
    }
    // Settle: the status row and the cursor are written in one frame, but read twice.
    std::thread::sleep(std::time::Duration::from_millis(40));
    (line_col(&session.screen()), session.cursor())
}
// `Session::cursor` is `(row, column)`: the tuples below read `(y, x)`.

#[cfg(unix)]
#[test]
fn j_and_k_step_one_screen_row_through_a_wrapped_paragraph() {
    let data = TempData::new();
    seed(&data);
    let mut session = start_with(&data, COLS, 30, &[]);
    session.wait_for_text("1 note");
    session.send(keys::ENTER);
    session.wait_for_text("NORMAL  ln 1, col 1");
    let screen = session.screen();
    let (first_row, shown_rows) = paragraph_rows(&screen);
    assert!(shown_rows >= 4, "the paragraph wraps:\n{screen}");

    // `j` from `intro`: the paragraph's first row, then one row at a time, all on ln 2.
    let ((line, _), (y, _)) = step(&mut session, "j");
    assert_eq!((line, usize::from(y)), (2, first_row), "{}", session.screen());
    // With the cursor in it the paragraph shows its markup (live preview): more rows.
    let (first_row, rows) = paragraph_rows(&session.screen());
    for row in 1..rows {
        let ((line, _), (y, _)) = step(&mut session, "j");
        assert_eq!((line, usize::from(y)), (2, first_row + row), "row {row}:\n{}", session.screen());
    }
    // One more: `short`.
    let ((line, _), _) = step(&mut session, "j");
    assert_eq!(line, 3, "{}", session.screen());
    // `k` back up through every row; ↑ and ↓ do the same.
    for row in (0..rows).rev() {
        let ((line, _), (y, _)) = step(&mut session, "k");
        assert_eq!((line, usize::from(y)), (2, first_row + row), "k to row {row}:\n{}", session.screen());
    }
    let ((_, _), (y, _)) = step(&mut session, "\x1b[B");
    assert_eq!(usize::from(y), first_row + 1, "↓:\n{}", session.screen());
    let ((_, _), (y, _)) = step(&mut session, "\x1b[A");
    assert_eq!(usize::from(y), first_row, "↑:\n{}", session.screen());

    // The column is kept across rows: 30 cells in on the first row, down every full row at the
    // same cell, onto the short `short` line (its end), and back up to the same cell.
    session.send("0");
    session.wait_for_text("ln 2, col 1 ");
    let (_, (_, x0)) = step(&mut session, "30l");
    for row in 1..rows - 1 {
        let (_, (y, x)) = step(&mut session, "j");
        assert_eq!(usize::from(y), first_row + row);
        // A wide character under the column moves the caret by at most one cell.
        assert!(x.abs_diff(x0) <= 1, "row {row}: x {x} vs {x0}\n{}", session.screen());
    }
    step(&mut session, "j");
    let ((line, _), _) = step(&mut session, "j");
    assert_eq!(line, 3, "on `short`:\n{}", session.screen());
    step(&mut session, "k");
    let (_, (y, x)) = step(&mut session, "k");
    assert_eq!(usize::from(y), first_row + rows - 2);
    assert!(x.abs_diff(x0) <= 1, "the column came back: x {x} vs {x0}\n{}", session.screen());

    // A count stays on source lines: `gg` then `3j` is `after` (ln 4).
    session.send("gg");
    session.wait_for_text("ln 1, col 1 ");
    let ((line, _), _) = step(&mut session, "3j");
    assert_eq!(line, 4, "3j:\n{}", session.screen());
    // `gj` / `gk` are the same screen-row steps.
    session.send("gg");
    session.wait_for_text("ln 1, col 1 ");
    step(&mut session, "gj");
    let ((line, _), (y, _)) = step(&mut session, "gj");
    assert_eq!((line, usize::from(y)), (2, first_row + 1), "gj:\n{}", session.screen());
    let ((line, _), (y, _)) = step(&mut session, "gk");
    assert_eq!((line, usize::from(y)), (2, first_row), "gk:\n{}", session.screen());

    // Insert mode: ↓ / ↑ by screen row, still in Insert mode.
    session.send("i");
    session.wait_for_text("INSERT");
    let ((line, _), (y, _)) = step(&mut session, "\x1b[B");
    assert_eq!((line, usize::from(y)), (2, first_row + 1), "insert ↓:\n{}", session.screen());
    let ((line, _), (y, _)) = step(&mut session, "\x1b[B");
    assert_eq!((line, usize::from(y)), (2, first_row + 2), "insert ↓ again:\n{}", session.screen());
    let ((line, _), (y, _)) = step(&mut session, "\x1b[A");
    assert_eq!((line, usize::from(y)), (2, first_row + 1), "insert ↑:\n{}", session.screen());
    assert!(session.screen().contains("INSERT"));
    session.send(keys::ESC);
    session.wait_for_text("NORMAL");

    // Visual mode extends by screen row too.
    session.send("gg");
    session.wait_for_text("ln 1, col 1 ");
    step(&mut session, "j");
    session.send("v");
    session.wait_for_text("VISUAL");
    let ((line, _), (y, _)) = step(&mut session, "j");
    assert_eq!((line, usize::from(y)), (2, first_row + 1), "vj:\n{}", session.screen());
    let ((line, _), (y, _)) = step(&mut session, "gk");
    assert_eq!((line, usize::from(y)), (2, first_row), "v gk:\n{}", session.screen());
    assert!(session.screen().contains("VISUAL"), "still Visual:\n{}", session.screen());
    session.send(keys::ESC);
    session.wait_for_text("NORMAL");

    // `w` at the end of a row goes on to the first word of the next row (same source line).
    session.send("0");
    session.wait_for_text("ln 2, col 1 ");
    std::thread::sleep(std::time::Duration::from_millis(60));
    let x_start = session.cursor().1;
    let mut y = first_row as u16;
    for _ in 0..12 {
        let ((line, _), (now_y, x)) = step(&mut session, "w");
        assert_eq!(line, 2);
        if now_y != y {
            assert_eq!((usize::from(now_y), x), (first_row + 1, x_start), "w wraps:\n{}", session.screen());
            y = now_y;
            break;
        }
    }
    assert_eq!(usize::from(y), first_row + 1, "w reached the next row");

    // An operator stays on source lines: `dj` on `intro` takes it and the whole paragraph.
    session.send("gg");
    session.wait_for_text("ln 1, col 1 ");
    session.send("dj");
    session.wait_for("dj", |screen| !screen.contains("alpha bravo") && screen.contains("short"));
    let screen = session.screen();
    assert!(!screen.lines().any(|line| line.trim() == "intro"), "{screen}");
    session.quit();
    assert_eq!(session.wait_exit(), 0);
}
