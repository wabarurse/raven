//! Room under the text (owner 2026-11-16: "when editing the note at the bottom of the page, i
//! need more room at the bottom"). The editor keeps `scrolloff` rows (5 by default, `:set so=N`)
//! between the cursor and the bottom of the editor area — typing on the last line, `G`, `o` that
//! grows the note — and the view scrolls past the end until the last line is about halfway up
//! (Ctrl-E, `zt`, `zz`, the wheel), empty rows under it.

use crossterm::event::MouseEventKind;
use raven_tui::vim_editor::SCROLLOFF;

use crate::support::Harness;

fn long_note() -> String {
    (1..=200).map(|n| format!("line {n}\n")).collect::<String>().trim_end().to_owned()
}

/// The cursor's row in the editor area and how many rows the area has.
fn cursor_row(harness: &mut Harness) -> (u16, u16) {
    let text = harness.text_area();
    let at = harness.cursor().expect("the cursor is shown");
    (at.y - text.y, text.height)
}

/// The row of the editor area that shows `text`, if any.
fn row_of(harness: &mut Harness, text: &str) -> Option<usize> {
    harness.editor_rows().iter().position(|row| row == text)
}

fn top_line(harness: &mut Harness) -> usize {
    harness.app.note.as_mut().expect("open").editor.visible_lines().0
}

#[test]
fn typing_on_the_last_line_keeps_scrolloff_rows_under_the_cursor() {
    let mut harness = Harness::with_notes(80, 24, &[("long", &long_note())]);
    harness.open("long");
    let so = SCROLLOFF;
    // `G`: the last line, with `scrolloff` empty rows under it (it used to sit on the bottom row).
    harness.vim("G");
    let (row, height) = cursor_row(&mut harness);
    assert_eq!(height - 1 - row, so, "G leaves {so} rows under the last line: row {row} of {height}");
    assert_eq!(row_of(&mut harness, "line 200"), Some(usize::from(row)));
    // Typing at the end of the last line, in Insert mode, then new lines that grow the note:
    // the cursor never comes nearer the bottom than `scrolloff` rows.
    harness.vim("A more text");
    let (row, height) = cursor_row(&mut harness);
    assert_eq!(height - 1 - row, so, "{:?}", harness.editor_rows());
    for n in 0..12 {
        harness.vim(&format!("<CR>new line {n}"));
        let (row, height) = cursor_row(&mut harness);
        assert!(height - 1 - row >= so, "line {n}: row {row} of {height}");
        assert_eq!(height - 1 - row, so, "the view follows a growing note: row {row}");
    }
    harness.vim("<Esc>");
    // Normal mode `k` / `j` near the top keep the same margin above the cursor.
    harness.vim("gg");
    for _ in 0..12 {
        harness.vim("j");
    }
    let (row, _) = cursor_row(&mut harness);
    assert!(row as usize <= 12, "{row}");
    harness.vim("20j");
    let (row, height) = cursor_row(&mut harness);
    assert_eq!(height - 1 - row, so, "j keeps {so} rows under the cursor");
    harness.vim("10k");
    let (row, _) = cursor_row(&mut harness);
    assert!(row >= so, "k keeps {so} rows above the cursor: row {row}");
}

#[test]
fn the_view_scrolls_past_the_end_until_the_last_line_is_halfway_up() {
    let mut harness = Harness::with_notes(80, 24, &[("long", &long_note())]);
    harness.open("long");
    let height = harness.text_area().height as usize;
    let half = (height - 1) / 2;
    // `zt` on the last line: as far as it goes, the last line halfway up, empty rows under it.
    harness.vim("Gzt");
    let last = row_of(&mut harness, "line 200").expect("the last line is shown");
    assert_eq!(last, height - 1 - half, "{:?}", harness.editor_rows());
    assert_eq!(harness.editor_rows().len(), last + 1, "only empty rows under the last line");
    // Ctrl-E stops there too.
    harness.vim("5<C-e>");
    assert_eq!(row_of(&mut harness, "line 200"), Some(last));
    // `zz`: the last line in the middle.
    harness.vim("zz");
    let mid = row_of(&mut harness, "line 200").expect("shown");
    assert!(mid.abs_diff(height / 2) <= 1, "zz: row {mid} of {height}");
    // Ctrl-Y comes back up a line at a time; `G` puts the last line `scrolloff` rows above the
    // bottom again.
    harness.vim("3<C-y>");
    assert_eq!(row_of(&mut harness, "line 200"), Some(mid + 3));
    harness.vim("gg");
    assert_eq!(top_line(&mut harness), 0);
    harness.vim("G");
    assert_eq!(row_of(&mut harness, "line 200"), Some(height - 1 - usize::from(SCROLLOFF)));
    // Ctrl-D at the end moves the cursor only: the view never backs up.
    let top = top_line(&mut harness);
    harness.vim("<C-d>");
    assert!(top_line(&mut harness) >= top);
}

#[test]
fn the_wheel_at_the_end_scrolls_past_it_three_lines_a_notch_and_stops_halfway() {
    let mut harness = Harness::with_notes(100, 40, &[("long", &long_note())]);
    harness.open("long");
    let text = harness.text_area();
    let height = text.height as usize;
    harness.vim("G");
    let start = row_of(&mut harness, "line 200").expect("shown");
    harness.mouse(MouseEventKind::ScrollDown, text.x + 2, text.y + 2);
    assert_eq!(row_of(&mut harness, "line 200"), Some(start - 3), "a notch is 3 Ctrl-E");
    for _ in 0..10 {
        harness.mouse(MouseEventKind::ScrollDown, text.x + 2, text.y + 2);
    }
    let last = row_of(&mut harness, "line 200").expect("the last line stays on screen");
    assert_eq!(last, height - 1 - (height - 1) / 2, "the wheel stops with the last line halfway up");
    // The cursor came along and is on screen; the next key does not throw the view back.
    let (row, _) = cursor_row(&mut harness);
    assert!(usize::from(row) <= last);
    harness.mouse(MouseEventKind::ScrollUp, text.x + 2, text.y + 2);
    assert_eq!(row_of(&mut harness, "line 200"), Some(last + 3));
}

#[test]
fn set_scrolloff_changes_the_margin() {
    let mut harness = Harness::with_notes(80, 24, &[("long", &long_note())]);
    harness.open("long");
    harness.vim(":set so=0<CR>");
    harness.vim("G");
    let (row, height) = cursor_row(&mut harness);
    assert_eq!(row, height - 1, "scrolloff=0: the last line on the bottom row, as before");
    harness.vim(":set scrolloff=2<CR>gg");
    harness.vim("G");
    let (row, height) = cursor_row(&mut harness);
    assert_eq!(height - 1 - row, 2);
    // Larger than half the area: clamped, the cursor stays in the middle band.
    harness.vim(":set so=99<CR>");
    harness.vim("gg50j");
    let (row, height) = cursor_row(&mut harness);
    assert!(row.abs_diff(height / 2) <= 1, "row {row} of {height}");
    harness.vim(":set so?<CR>");
    assert!(harness.screen().contains("scrolloff=99"), "{}", harness.screen());
}

/// A picture on the last lines: scrolled past the end, it stays inside the rows of its line —
/// never in the empty rows under the note, nor on the status row.
#[test]
fn a_picture_at_the_end_never_draws_into_the_empty_rows_or_the_status_row() {
    use std::io::Cursor;

    use base64::Engine as _;
    let picture = image::RgbaImage::from_pixel(160, 80, image::Rgba([250, 120, 20, 255]));
    let mut png = Vec::new();
    picture.write_to(&mut Cursor::new(&mut png), image::ImageFormat::Png).expect("a png is written");
    let src = format!("data:image/png;base64,{}", base64::engine::general_purpose::STANDARD.encode(png));
    let mut body: String = (1..=60).map(|n| format!("line {n}\n")).collect();
    body.push_str(&format!("![photo]({src})\nlast words"));
    let mut harness = Harness::with_notes(100, 40, &[("pics", &body)]);
    harness.open("pics");
    let text = harness.text_area();
    let mut seen = false;
    for keys in ["G", "Gzt", "Gzz", "G5<C-e>", "G3<C-y>", "Gk"] {
        harness.vim(keys);
        let rows = harness.editor_rows();
        let last = rows.iter().position(|row| row == "last words").map(|row| row as u16);
        let painted = harness.coloured((250, 120, 20));
        seen |= !painted.is_empty();
        for (y, _, _) in &painted {
            assert!(*y >= text.y && *y < text.y + text.height, "{keys}: picture row {y} outside the text");
            if let Some(last) = last {
                assert!(*y < text.y + last, "{keys}: the picture is above the last line, row {y}");
            }
        }
    }
    assert!(seen, "the picture was drawn");
}
