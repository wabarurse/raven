//! Dumps of a ratatui buffer: the text a user would read, and a separate list of the styles, so
//! a snapshot diff shows whether words or colours changed.

use std::fmt::Write as _;

use ratatui::buffer::Buffer;
use ratatui::style::{Color, Modifier, Style};

/// The screen as text, one line per row, trailing spaces removed.
pub fn text(buffer: &Buffer) -> String {
    let area = buffer.area;
    let mut out = String::new();
    for y in area.top()..area.bottom() {
        let mut line = String::new();
        let mut skip = 0usize;
        for x in area.left()..area.right() {
            // A wide grapheme owns the next cell too; ratatui leaves that cell blank.
            if skip > 0 {
                skip -= 1;
                continue;
            }
            let symbol = buffer[(x, y)].symbol();
            line.push_str(symbol);
            skip = unicode_cells(symbol).saturating_sub(1);
        }
        out.push_str(line.trim_end());
        out.push('\n');
    }
    out
}

fn unicode_cells(symbol: &str) -> usize {
    // Wide characters in this app are CJK and emoji; ratatui measures them the same way.
    ratatui::text::Span::raw(symbol).width().max(1)
}

fn color(color: Color) -> String {
    match color {
        Color::Reset => "-".to_owned(),
        Color::Rgb(r, g, b) => format!("#{r:02x}{g:02x}{b:02x}"),
        Color::Indexed(n) => format!("i{n}"),
        other => format!("{other:?}").to_lowercase(),
    }
}

/// What a cell looks like, with "unset" and "reset" treated as the same thing.
fn look(style: Style) -> (Color, Color, Modifier) {
    (style.fg.unwrap_or(Color::Reset), style.bg.unwrap_or(Color::Reset), style.add_modifier)
}

fn describe(style: Style) -> String {
    let mut out =
        format!("{} on {}", color(style.fg.unwrap_or(Color::Reset)), color(style.bg.unwrap_or(Color::Reset)));
    let modifiers = style.add_modifier;
    for (flag, name) in [
        (Modifier::BOLD, "bold"),
        (Modifier::DIM, "dim"),
        (Modifier::ITALIC, "italic"),
        (Modifier::UNDERLINED, "underline"),
        (Modifier::REVERSED, "reversed"),
        (Modifier::CROSSED_OUT, "strike"),
    ] {
        if modifiers.contains(flag) {
            let _ = write!(out, " {name}");
        }
    }
    out
}

/// Every run of cells sharing a style, as `row  from..to  fg on bg [modifiers]`. Runs in the
/// style given as `base` (the screen's background) are left out to keep the dump short.
pub fn styles(buffer: &Buffer, base: Style) -> String {
    let area = buffer.area;
    let mut out = String::new();
    for y in area.top()..area.bottom() {
        let mut run: Option<(u16, Style)> = None;
        // A wide grapheme's second cell is painted in the grapheme's style by the terminal;
        // ratatui leaves that cell's own style at the default.
        let mut wide: Option<(usize, Style)> = None;
        for x in area.left()..=area.right() {
            let style = (x < area.right()).then(|| match wide.take() {
                Some((left, style)) => {
                    wide = (left > 1).then(|| (left - 1, style));
                    style
                }
                None => {
                    let cell = &buffer[(x, y)];
                    let extra = unicode_cells(cell.symbol()).saturating_sub(1);
                    wide = (extra > 0).then(|| (extra, cell.style()));
                    cell.style()
                }
            });
            if let Some((start, current)) = run
                && style.map(look) != Some(look(current))
            {
                if look(current) != look(base) {
                    let _ = writeln!(out, "{y:>3}  {start:>3}..{x:<3}  {}", describe(current));
                }
                run = None;
            }
            if run.is_none()
                && let Some(style) = style
            {
                run = Some((x, style));
            }
        }
    }
    out
}

#[cfg(test)]
mod tests {
    use ratatui::layout::Rect;

    use super::*;

    #[test]
    fn dumps_text_and_only_the_styled_runs() {
        let mut buffer = Buffer::empty(Rect::new(0, 0, 10, 2));
        let accent = Style::new().fg(Color::Rgb(0xa8, 0x8b, 0xfa)).add_modifier(Modifier::BOLD);
        buffer.set_string(1, 0, "日本 ok", Style::new());
        buffer.set_string(0, 1, "hey", accent);
        assert_eq!(text(&buffer), " 日本 ok\nhey\n");
        assert_eq!(styles(&buffer, Style::new()), "  1    0..3    #a88bfa on - bold\n");
    }

    #[test]
    fn a_wide_character_is_one_run_two_cells_long() {
        let mut buffer = Buffer::empty(Rect::new(0, 0, 6, 1));
        buffer.set_string(0, 0, "a日b", Style::new().bg(Color::Indexed(4)));
        assert_eq!(styles(&buffer, Style::new()), "  0    0..4    - on i4\n");
    }
}
