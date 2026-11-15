//! Phase 6's blocks beside phase 8's pictures: a note embed, a table and a fold in a note that
//! also holds a picture (rows kept under a line for an image, M5). The picture keeps its rows
//! next to a note embed's block and a table, a fold hides it with the rest of its section and
//! gives it back at the same size, and a picture inside an embedded note shows as its card.

use std::io::Cursor;

use base64::Engine as _;
use crossterm::event::{KeyCode, KeyModifiers};
use raven_tui::screens::NOTE;

use crate::support::Harness;

/// An orange no other part of the screen uses.
const ORANGE: (u8, u8, u8) = (250, 120, 20);

fn data_uri() -> String {
    use image::ImageEncoder as _;
    use image::codecs::png::PngEncoder;
    let (r, g, b) = ORANGE;
    let picture = image::RgbaImage::from_pixel(160, 80, image::Rgba([r, g, b, 255]));
    let mut png = Vec::new();
    PngEncoder::new(Cursor::new(&mut png))
        .write_image(picture.as_raw(), 160, 80, image::ExtendedColorType::Rgba8)
        .expect("a png is written");
    format!("data:image/png;base64,{}", base64::engine::general_purpose::STANDARD.encode(png))
}

fn picture_rows(harness: &mut Harness) -> usize {
    harness.coloured(ORANGE).len()
}

#[test]
fn a_picture_keeps_its_rows_beside_an_embed_and_a_table_and_folds_with_its_section() {
    let mut harness = Harness::with_notes(120, 60, &[("Plan", "plan text\n\n![inner](pic.png)")]);
    harness.new_note();
    harness.type_text("# Top");
    harness.paste(&format!(
        "\n\n![photo|320]({})\n\n![[Plan]]\n\n| a | b |\n| --- | --- |\n| 1 | 2 |\n\n# Next\n\nafter",
        data_uri()
    ));
    harness.app.set_focus(NOTE);
    harness.chord(KeyCode::End, KeyModifiers::CONTROL);
    let rows = picture_rows(&mut harness);
    assert!(rows > 0, "the picture is drawn:\n{}", harness.screen());
    let screen = harness.screen();
    assert!(screen.contains("▣ photo"), "the picture's card: {screen}");
    assert!(screen.contains("│ Plan") && screen.contains("│ plan text"), "the embed's block: {screen}");
    // Inside the embed the picture of the embedded note is its card only.
    assert!(screen.contains("│ ▣ inner"), "{screen}");
    assert!(screen.contains("┌─────┬─────┐"), "the table: {screen}");

    // Fold "# Top": the picture, the block and the table go with the section.
    harness.chord(KeyCode::Home, KeyModifiers::CONTROL);
    harness.alt('{');
    let screen = harness.screen();
    assert_eq!(picture_rows(&mut harness), 0, "{screen}");
    assert!(!screen.contains("│ Plan") && !screen.contains("┌─────┬─────┐"), "{screen}");
    assert!(screen.contains("# Top …") && screen.contains("Next"), "{screen}");

    // Unfolded, everything is back, the picture at the same size.
    harness.alt('}');
    harness.chord(KeyCode::End, KeyModifiers::CONTROL);
    assert_eq!(picture_rows(&mut harness), rows);
    let screen = harness.screen();
    assert!(screen.contains("│ Plan") && screen.contains("┌─────┬─────┐"), "{screen}");
}
