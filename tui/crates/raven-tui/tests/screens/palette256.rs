//! The 256-colour fallback (S11, P11): a terminal whose `COLORTERM` does not say `truecolor` /
//! `24bit` gets the palette's nearest entries, and nothing on screen goes out as RGB — not the
//! tokens, not the code highlighter's colours, not the graph's mixed tones and not a picture
//! drawn in half-blocks (whose pixels `ratatui-image` paints as RGB).

use ratatui::buffer::Buffer;
use ratatui::style::Color;
use raven_tui::theme::Theme;

use crate::support::Harness;

fn rgb_cells(buffer: &Buffer) -> Vec<(u16, u16, Color)> {
    let area = buffer.area;
    let mut found = Vec::new();
    for y in area.top()..area.bottom() {
        for x in area.left()..area.right() {
            let cell = &buffer[(x, y)];
            for color in [cell.fg, cell.bg, cell.underline_color] {
                if matches!(color, Color::Rgb(..)) {
                    found.push((x, y, color));
                }
            }
        }
    }
    found
}

fn indexed(harness: &mut Harness) {
    harness.app.theme = Theme::detect(Some(""));
    assert!(!harness.app.theme.is_truecolor());
}

#[test]
fn a_256_colour_terminal_gets_no_rgb_in_the_note_with_code_and_highlights() {
    let mut harness = Harness::with_notes(
        120,
        40,
        &[(
            "colours",
            "# heading\n\nsome ==highlighted== and `code`, a [[link]] and #tag\n\n```rust\nfn main() { let x = 1; }\n```\n\n> [!info] a callout\n",
        )],
    );
    indexed(&mut harness);
    harness.open("colours");
    let buffer = harness.buffer();
    assert_eq!(rgb_cells(&buffer), [], "{}", harness.screen());
    // The tokens are there, as palette entries: the text's colour; the ground is the
    // terminal's own (owner 2026-11-16), so no cell paints `--workspace-bg` (234).
    assert!(buffer.content.iter().any(|cell| cell.fg == Color::Indexed(253)), "the text's colour");
    assert!(buffer.content.iter().all(|cell| cell.bg != Color::Indexed(234)), "no background of its own");
}

#[test]
fn a_256_colour_terminal_gets_a_half_block_picture_as_palette_entries() {
    let mut harness = Harness::new(120, 40);
    indexed(&mut harness);
    crate::attachments::with_attachments(&mut harness);
    let buffer = harness.buffer();
    assert_eq!(rgb_cells(&buffer), [], "{}", harness.screen());
    // The picture's red quarter (220, 40, 40) is drawn as its nearest entry, 160.
    assert!(
        buffer.content.iter().any(|cell| cell.bg == Color::Indexed(160) || cell.fg == Color::Indexed(160)),
        "the picture is drawn: {}",
        harness.screen()
    );
    // The same picture with 24-bit colour is RGB: the fallback is the only difference.
    harness.app.theme = Theme::truecolor();
    assert!(!rgb_cells(&harness.buffer()).is_empty());
}

#[test]
fn a_256_colour_terminal_gets_no_rgb_in_the_graph() {
    let notes = crate::graph::sixty();
    let notes: Vec<(&str, &str)> =
        notes.iter().map(|(title, text)| (title.as_str(), text.as_str())).collect();
    let mut harness = Harness::with_notes(120, 40, &notes);
    indexed(&mut harness);
    harness.show_graph();
    harness.key(crossterm::event::KeyCode::Tab);
    harness.key(crossterm::event::KeyCode::Char('s'));
    assert_eq!(rgb_cells(&harness.buffer()), [], "{}", harness.screen());
}
