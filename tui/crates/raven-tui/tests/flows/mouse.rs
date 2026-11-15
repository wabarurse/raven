//! The pointer in the note: click, drag, double and triple click, wheel (E17).

use crossterm::event::MouseEventKind;
use raven_tui::screens::{NOTE, note};

use crate::support::Harness;

/// The top-left cell of the note's text.
fn text_origin(harness: &Harness) -> (u16, u16) {
    let text = note::areas(harness.app.layout().note, note::chrome(&harness.app)).text;
    (text.x, text.y)
}

fn selected(harness: &Harness) -> Option<String> {
    harness.selected()
}

#[test]
fn a_click_places_the_cursor_and_takes_the_focus() {
    let mut harness = Harness::with_notes(120, 40, &[("a", "hello world\nsecond line")]);
    harness.open("a");
    // The keyboard is somewhere else (the title field); a click in the text takes it back.
    harness.ex("rename");
    assert_ne!(harness.app.focus, NOTE);
    let (x, y) = text_origin(&harness);
    harness.click(x + 6, y);
    assert_eq!(harness.app.focus, NOTE);
    assert_eq!(harness.mode(), "NORMAL");
    harness.vim("ibig <Esc>");
    assert_eq!(harness.text(), "hello big world\nsecond line");
    // A click past the end of a line lands on its last char (Normal mode).
    harness.click(x + 60, y + 1);
    harness.vim("a!<Esc>");
    assert_eq!(harness.text(), "hello big world\nsecond line!");
    // In Insert mode a click moves the cursor and Insert mode stays.
    harness.vim("A");
    harness.click(x, y);
    assert_eq!(harness.mode(), "INSERT");
    harness.type_text(">");
    assert_eq!(harness.text(), ">hello big world\nsecond line!");
}

#[test]
fn a_drag_selects_and_a_drag_that_leaves_the_pane_still_belongs_to_it() {
    let mut harness = Harness::with_notes(120, 40, &[("a", "hello world\nsecond line")]);
    harness.open("a");
    let (x, y) = text_origin(&harness);
    // A drag is Visual mode from the press to the pointer (v2 §1.3).
    harness.drag((x + 6, y), (x + 11, y));
    assert_eq!(harness.mode(), "VISUAL");
    assert_eq!(selected(&harness).as_deref(), Some("world"));
    harness.vim("d");
    assert_eq!(harness.text(), "hello \nsecond line");
    harness.vim("u");
    // Dragging left out of the text keeps selecting in the note; the pressed char is in it.
    harness.drag((x + 5, y), (2, y));
    assert_eq!(selected(&harness).as_deref(), Some("hello "));
    assert_eq!(harness.app.focus, NOTE);
}

#[test]
fn a_double_click_takes_the_word_and_a_triple_click_the_line() {
    let mut harness = Harness::with_notes(120, 40, &[("a", "hello world\nsecond line")]);
    harness.open("a");
    let (x, y) = text_origin(&harness);
    harness.click(x + 8, y);
    harness.now += 100;
    harness.click(x + 8, y);
    assert_eq!(selected(&harness).as_deref(), Some("world"));
    assert_eq!(harness.mode(), "VISUAL");
    harness.now += 100;
    harness.click(x + 8, y);
    assert_eq!(selected(&harness).map(|text| text.trim_end().to_owned()).as_deref(), Some("hello world"));
    assert_eq!(harness.mode(), "V-LINE");
    // A slow second click is a new single click.
    harness.now += 5000;
    harness.click(x + 8, y);
    assert_eq!(selected(&harness), None);
}

#[test]
fn the_wheel_scrolls_a_long_note() {
    let body: String = (1..=200).map(|n| format!("line {n}\n")).collect();
    let mut harness = Harness::with_notes(80, 24, &[("long", &body)]);
    harness.open("long");
    assert!(harness.screen().contains("line 1\n"));
    let (x, y) = text_origin(&harness);
    for _ in 0..5 {
        harness.mouse(MouseEventKind::ScrollDown, x + 2, y + 2);
    }
    let screen = harness.screen();
    assert!(!screen.contains("line 1\n") && screen.contains("line 20"), "{screen}");
    for _ in 0..50 {
        harness.mouse(MouseEventKind::ScrollUp, x + 2, y + 2);
    }
    assert!(harness.screen().contains("line 1\n"));
    // The cursor stays on screen, three lines from the edge (vim's `scrolloff`).
    harness.vim("G");
    for _ in 0..3 {
        harness.mouse(MouseEventKind::ScrollUp, x + 2, y + 2);
    }
    let (top, bottom) = harness.app.note.as_mut().expect("open").editor.visible_lines();
    let line = harness.cursor_line();
    assert!(line >= top && line + 3 <= bottom, "line {line} in {top}..={bottom}");
    // Scrolling changes no text.
    harness.advance(5000);
    assert_eq!(harness.saves(), [] as [&str; 0]);
}
