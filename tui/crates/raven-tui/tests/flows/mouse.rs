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
    // The cursor stays on screen, as `Ctrl-Y` leaves it with `scrolloff` (5 by default): on
    // the last line it may rest on, 5 lines above the last one in view.
    harness.vim("G");
    for _ in 0..3 {
        harness.mouse(MouseEventKind::ScrollUp, x + 2, y + 2);
    }
    let (top, bottom) = harness.app.note.as_mut().expect("open").editor.visible_lines();
    let line = harness.cursor_line();
    assert!(line >= top && line <= bottom, "line {line} in {top}..={bottom}");
    assert_eq!(line, bottom - usize::from(raven_tui::vim_editor::SCROLLOFF), "Ctrl-Y carries the cursor");
    // Scrolling changes no text.
    harness.advance(5000);
    assert_eq!(harness.saves(), [] as [&str; 0]);
}

/// Owner 2026-11-16: the wheel broke on notes with pictures. A notch is `3 Ctrl-E` / `3 Ctrl-Y`:
/// the same view, cursor and screen after every notch down past a picture and back up, and each
/// notch moves the view (it used to go nowhere inside a picture, or jump all of it).
#[test]
fn the_wheel_past_a_picture_is_three_ctrl_e() {
    use std::io::Cursor;

    use base64::Engine as _;
    let picture = image::RgbaImage::from_pixel(160, 80, image::Rgba([250, 120, 20, 255]));
    let mut png = Vec::new();
    picture.write_to(&mut Cursor::new(&mut png), image::ImageFormat::Png).expect("a png is written");
    let src = format!("data:image/png;base64,{}", base64::engine::general_purpose::STANDARD.encode(png));
    let mut body: String = (1..=12).map(|n| format!("above {n}\n")).collect();
    body.push_str(&format!("![photo]({src})\n"));
    body.extend((1..=60).map(|n| format!("below {n}\n")));
    let mut by_wheel = Harness::with_notes(80, 24, &[("pics", &body)]);
    let mut by_keys = Harness::with_notes(80, 24, &[("pics", &body)]);
    by_wheel.open("pics");
    by_keys.open("pics");
    let (x, y) = text_origin(&by_wheel);
    let top = |harness: &mut Harness| harness.app.note.as_mut().expect("open").editor.visible_lines();
    let mut seen_picture = false;
    for step in 0..24 {
        let down = step < 12;
        let before = top(&mut by_wheel);
        by_wheel.mouse(
            if down { MouseEventKind::ScrollDown } else { MouseEventKind::ScrollUp },
            x + 2,
            y + 2,
        );
        by_keys.vim(if down { "3<C-e>" } else { "3<C-y>" });
        assert_eq!(top(&mut by_wheel), top(&mut by_keys), "step {step}: the view");
        assert_eq!(by_wheel.cursor_line(), by_keys.cursor_line(), "step {step}: the cursor");
        assert_eq!(by_wheel.screen(), by_keys.screen(), "step {step}: the screen");
        assert_ne!(top(&mut by_wheel), before, "step {step}: a notch moves the view");
        seen_picture |= !by_wheel.coloured((250, 120, 20)).is_empty();
    }
    assert!(seen_picture, "the picture came by");
    assert!(by_wheel.screen().contains("above 1\n"), "back at the top");
}
