//! Heading sizes (owner 2026-11-16: "# ## and ### sizing doesn't work").
//!
//! Where the terminal sizes text — the kitty text-sizing protocol (OSC 66, kitty 0.40+), found
//! by asking (`attach::probe::TEXT_SIZING_QUERY`), never assumed — `#` is drawn three times the
//! base size, `##` twice, `###` and deeper at the base size; a heading too long for its size on
//! one row takes the next size down. The editor core lays sized headings out (each character
//! `scale` cells wide, the line `scale` rows tall: `Editor::set_heading_scales`), so the
//! cursor, motions, selection and the mouse stay on their characters; this module only turns
//! a sized row into the escapes: every character its own multicell (`OSC 66 ; s=N ; c BEL`) in
//! its first cell, the cells it covers left to it (ratatui never writes them).
//!
//! Everywhere else (Ghostty today) the levels differ by colour ([`style`], owner 2026-11-16: "#=strong
//! purple ##=lighter purple ###=light purple but not too light"): all bold, `#` the accent and
//! underlined (and the rule under it), `##` a lighter purple, `###` a light one
//! (`Theme::headings`), deeper ones muted grey. The sized path uses the same colours.

use ratatui::buffer::{Buffer, CellDiffOption};
use ratatui::layout::Rect;
use ratatui::style::{Modifier, Style};
use raven_core::editor::ViewRow;
use unicode_segmentation::UnicodeSegmentation;
use unicode_width::UnicodeWidthStr;

use crate::app::App;
use crate::theme::Theme;

/// The size of each level, `#` first, in a terminal that sizes text.
pub const SIZED: [u8; 6] = [3, 2, 1, 1, 1, 1];
/// Everywhere else.
pub const UNSIZED: [u8; 6] = [1; 6];

/// What the editors are told: the sizes when the terminal sizes text.
pub fn scales(app: &App) -> [u8; 6] {
    if app.attach.text_sizing { SIZED } else { UNSIZED }
}

/// Called after every event: the open note follows what the terminal can do.
pub fn after_update(app: &mut App) {
    let scales = scales(app);
    if let Some(open) = app.note.as_mut() {
        open.editor.set_heading_scales(scales);
    }
}

/// The style of a heading of `level` (1–6) over the base style.
pub fn style(level: u8, base: Style, theme: &Theme) -> Style {
    let bold = base.add_modifier(Modifier::BOLD);
    match level {
        1 => bold.fg(theme.headings[0]).add_modifier(Modifier::UNDERLINED),
        2 => bold.fg(theme.headings[1]),
        3 => bold.fg(theme.headings[2]),
        _ => bold.fg(theme.muted),
    }
}

/// The escape that draws `text` at `scale` times the base size.
pub fn multicell(scale: u8, text: &str) -> String {
    format!("\x1b]66;s={scale};{text}\x07")
}

/// Draws a sized row (its segments are laid out at `scale` cells a character) at `y` in `text`
/// as multicell characters. `false` (and nothing drawn) when its rows do not all fit in `text`
/// — the caller draws it as plain text then.
pub fn paint_sized(
    buffer: &mut Buffer,
    text: Rect,
    y: u16,
    row: &ViewRow,
    style_of: impl Fn(&raven_core::editor::Seg) -> Style,
) -> bool {
    let scale = row.layout.scale;
    if scale < 2 || y + u16::from(scale) > text.bottom() {
        return false;
    }
    let s = u16::from(scale);
    for seg in row.segs() {
        let style = style_of(seg);
        let mut x = seg.x;
        for grapheme in seg.text.graphemes(true) {
            let cells = (grapheme.width() as u16).max(1) * s;
            if x + cells > text.width {
                return true;
            }
            let shown = if grapheme == "\t" { " " } else { grapheme };
            for dy in 0..s {
                for dx in 0..cells {
                    if let Some(cell) = buffer.cell_mut((text.x + x + dx, y + dy)) {
                        if dx == 0 && dy == 0 {
                            cell.reset();
                            cell.set_symbol(&multicell(scale, shown))
                                .set_style(style)
                                .set_diff_option(CellDiffOption::ForcedWidth(std::num::NonZeroU16::MIN));
                        } else {
                            cell.reset();
                            cell.set_style(style).set_diff_option(CellDiffOption::Skip);
                        }
                    }
                }
            }
            x += cells;
        }
    }
    true
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn three_levels_look_different_without_sizes() {
        let theme = Theme::truecolor();
        let base = theme.base();
        let [one, two, three] = [1, 2, 3].map(|level| style(level, base, &theme));
        assert_ne!(one, two);
        assert_ne!(two, three);
        assert_ne!(one, three);
        assert!(one.add_modifier.contains(Modifier::UNDERLINED | Modifier::BOLD));
        assert!(
            two.add_modifier.contains(Modifier::BOLD) && !two.add_modifier.contains(Modifier::UNDERLINED)
        );
        // Three purples, the first the accent, none the body text's colour, `####` grey.
        assert_eq!(one.fg, Some(theme.accent));
        let colours = [one.fg, two.fg, three.fg];
        assert!(colours[0] != colours[1] && colours[1] != colours[2] && colours[0] != colours[2]);
        assert!(colours.iter().all(|c| *c != Some(theme.text)));
        assert_eq!(style(4, base, &theme).fg, Some(theme.muted));
        // In the 256-colour palette they stay three different entries, on dark and on light.
        let indexed = Theme::indexed();
        let [a, b, c] = indexed.headings;
        assert!(a != b && b != c && a != c, "{:?}", indexed.headings);
        assert_eq!(indexed.headings, [141, 147, 183].map(ratatui::style::Color::Indexed));
        let light = Theme::indexed().on_light_background();
        assert_eq!(light.headings, [56, 99, 141].map(ratatui::style::Color::Indexed));
    }

    #[test]
    fn the_background_is_light_only_when_colorfgbg_says_so() {
        use crate::theme::light_background;
        assert!(light_background(Some("0;15")));
        assert!(light_background(Some("0;default;7")));
        assert!(!light_background(Some("15;0")));
        assert!(!light_background(Some("7;8")));
        assert!(!light_background(None));
    }

    #[test]
    fn a_multicell_is_the_protocols_escape() {
        assert_eq!(multicell(3, "H"), "\x1b]66;s=3;H\x07");
    }
}
