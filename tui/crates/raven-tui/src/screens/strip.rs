//! The bar on the note pane's last row (R2, E20, P2): what the note's refine is doing
//! (`RefineStatus.svelte` — a pill while it works, "refined · revert" once the text is in the
//! note, the error if it failed), the path prompt of "export pdf…", and the shimmer over the
//! text being refined (`.cm-refining` in `refine.css`).
//!
//! It is drawn by the note pane, like the find bar. The prompt is a screen of its own for the
//! focus and its keys.

use ratatui::Frame;
use ratatui::buffer::Buffer;
use ratatui::layout::Rect;
use ratatui::style::{Color, Modifier, Style};
use raven_core::editor::ViewRow;
use raven_core::refine::{RefineState, refine_needs_check, refine_summary};
use unicode_width::UnicodeWidthStr;

use super::note::Open;
use super::{EXPORT_PROMPT, ScreenSpec, fit, no_mouse};
use crate::app::App;
use crate::event::Command;
use crate::keymap::Context;
use crate::refine::{SHIMMER_STEP_MS, SHIMMER_SWEEP_MS};
use crate::theme::Theme;
use crate::{export, refine};

/// The export prompt: drawn by the note pane, a screen of its own for the focus and its keys.
pub const PROMPT: ScreenSpec = ScreenSpec {
    id: EXPORT_PROMPT,
    context: Some(Context::Prompt),
    render: |_, _, _| {},
    mouse: no_mouse,
    text: export::type_text,
};

/// The refine bar's mark (`raven_core::icons::Icon::Refine`).
pub fn mark() -> &'static str {
    raven_core::icons::Icon::Refine.glyph()
}
pub const QUEUED: &str = "waiting for another refine to finish…";
pub const REFINED: &str = "refined";
pub const EXPORT_LABEL: &str = "export pdf to: ";
pub const EXPORT_HINT: &str = "enter save · esc cancel";
/// The label once a file is already at the path. It is at the left, where no toast covers it.
pub const EXPORT_REPLACE_LABEL: &str = "exists — enter replaces: ";
pub const EXPORTING: &str = "exporting pdf…";
/// `.refine-review.is-warning p { color: #fbbf24 }`.
const WARNING: (u8, u8, u8) = (0xfb, 0xbf, 0x24);

/// What a press on the bar does.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Act {
    Revert,
    Dismiss,
}

/// The refine bar of one note.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Bar {
    pub text: String,
    /// The report says the result needs a look, or the refine failed.
    pub warning: bool,
    pub error: bool,
    /// What the refine cost, shown quietly when there is room.
    pub usage: Option<String>,
    /// The buttons, left to right, with the key that does the same.
    pub buttons: Vec<(&'static str, Act)>,
}

/// The bar for the note in this pane, if its refine has anything to say.
pub fn bar(app: &App, open: &Open) -> Option<Bar> {
    let job = app.refine.manager.job(&open.id)?;
    let name = app.refine.manager.name();
    let working = |text: String| Bar {
        text,
        warning: false,
        error: false,
        usage: None,
        buttons: vec![("cancel esc", Act::Dismiss)],
    };
    Some(match &job.state {
        RefineState::Queued => working(QUEUED.to_owned()),
        RefineState::Loading { text, .. } => working(text.clone()),
        // A result that has not landed yet (its note changed underneath) still reads as working.
        RefineState::Refining | RefineState::Review { .. } => working(format!("refining with {name}…")),
        RefineState::Applied { report, .. } => {
            let check = refine_needs_check(report);
            Bar {
                text: if check {
                    format!("{REFINED} · {}", refine_summary(report))
                } else {
                    REFINED.to_owned()
                },
                warning: check,
                error: false,
                usage: app.refine.usage(&open.id).map(raven_net::refine::Usage::line),
                buttons: vec![("u revert", Act::Revert), ("esc close", Act::Dismiss)],
            }
        }
        RefineState::Error { message } => Bar {
            text: message.clone(),
            warning: true,
            error: true,
            usage: None,
            buttons: vec![("close esc", Act::Dismiss)],
        },
    })
}

/// Whether the pane showing this note gives its last row to the bar.
pub fn wanted(app: &App, open: &Open) -> bool {
    let export = &app.export;
    export.prompt.as_ref().is_some_and(|prompt| prompt.note_id == open.id)
        || export.exporting.as_deref() == Some(open.id.as_str())
        || app.refine.manager.job(&open.id).is_some()
}

/// Where the bar's parts go on the row: the cells its text gets, and each button after it —
/// `(act, first column, cells)`. Everything sits at the left: the corner at the right is where
/// toasts come up. A row too narrow for all of it drops buttons from the left, so the one that
/// closes the bar is the last to go; a sentence that fits the row only without the buttons gets
/// the row (Esc still closes the bar).
fn layout(row: Rect, bar: &Bar) -> (usize, Vec<(Act, u16, u16)>) {
    // The mark and a blank before the text, a blank at each edge.
    let inner = usize::from(row.width.saturating_sub(4));
    let cells = |buttons: &[(&'static str, Act)]| {
        buttons.iter().map(|(label, _)| label.width() + 3).sum::<usize>().saturating_sub(1)
    };
    let mut shown = &bar.buttons[..];
    let text = bar.text.width();
    while !shown.is_empty()
        && (cells(shown) + 2 + 8 > inner || (text <= inner && text + 2 + cells(shown) > inner))
    {
        shown = &shown[1..];
    }
    let room = if shown.is_empty() { inner } else { inner - cells(shown) - 2 };
    let text = text.min(room);
    let mut x = row.x + 3 + text as u16 + 2;
    let mut placed = Vec::new();
    for (label, act) in shown {
        let width = label.width() as u16 + 2;
        placed.push((*act, x, width));
        x += width + 1;
    }
    (room, placed)
}

pub fn render(app: &mut App, frame: &mut Frame, row: Rect) {
    let theme = app.theme.clone();
    let base = Style::new().fg(theme.text).bg(theme.panel);
    let quiet = base.fg(theme.muted);
    let Some(open) = &app.note else { return };
    let width = usize::from(row.width);
    frame.buffer_mut().set_style(row, base);
    if row.width < 8 {
        return;
    }

    // The path prompt takes the row while it is open.
    if let Some(prompt) = app.export.prompt.as_ref().filter(|prompt| prompt.note_id == open.id) {
        let replacing = prompt.exists.as_deref() == Some(prompt.path.trim());
        let label = if replacing { EXPORT_REPLACE_LABEL } else { EXPORT_LABEL };
        let hint = EXPORT_HINT;
        let hint_cells = hint.width() + 2;
        // The hint is shown when the whole path fits next to it.
        let show_hint = width > label.width() + prompt.path.width() + hint_cells + 3;
        let field = width.saturating_sub(label.width() + 2 + if show_hint { hint_cells } else { 0 });
        let field_x = row.x + 1 + label.width() as u16;
        let buffer = frame.buffer_mut();
        let label_style = if replacing { base.fg(theme.rgb(WARNING)) } else { quiet };
        buffer.set_stringn(row.x + 1, row.y, label, width - 1, label_style);
        // The end of the path is what is being typed: keep it in view.
        let chars: Vec<char> = prompt.path.chars().collect();
        let mut from = chars.len();
        let mut cells = 0;
        while from > 0 {
            let w = unicode_width::UnicodeWidthChar::width(chars[from - 1]).unwrap_or(0);
            if cells + w + 1 > field {
                break;
            }
            cells += w;
            from -= 1;
        }
        let shown: String = chars[from..].iter().collect();
        let style = if prompt.selected { base.bg(theme.selection) } else { base };
        buffer.set_stringn(field_x, row.y, &shown, field, style);
        if show_hint {
            let x = row.right() - hint_cells as u16;
            buffer.set_stringn(x, row.y, hint, hint_cells, quiet);
        }
        if app.focus == EXPORT_PROMPT {
            frame.set_cursor_position((field_x + cells as u16, row.y));
        }
        return;
    }
    if app.export.exporting.as_deref() == Some(open.id.as_str()) {
        frame.buffer_mut().set_stringn(row.x + 1, row.y, EXPORTING, width - 1, quiet);
        return;
    }

    let Some(bar) = bar(app, open) else { return };
    let (room, placed) = layout(row, &bar);
    let buffer = frame.buffer_mut();
    buffer.set_stringn(row.x + 1, row.y, mark(), 1, base.fg(theme.accent));
    let style = if bar.error {
        base.fg(theme.danger)
    } else if bar.warning {
        base.fg(theme.rgb(WARNING))
    } else if bar.text.starts_with(REFINED) {
        base.add_modifier(Modifier::BOLD)
    } else {
        base
    };
    buffer.set_stringn(row.x + 3, row.y, fit(&bar.text, room), room, style);
    let shown = &bar.buttons[bar.buttons.len() - placed.len()..];
    for ((label, _), (_, x, cells)) in shown.iter().zip(&placed) {
        let style = base.bg(theme.hover);
        buffer.set_style(Rect { x: *x, y: row.y, width: *cells, height: 1 }, style);
        buffer.set_stringn(x + 1, row.y, label, usize::from(*cells) - 2, style);
    }
    // What the refine cost, in what is left of the row.
    if let Some(usage) = &bar.usage {
        let from =
            placed.last().map_or(row.x + 3 + bar.text.width().min(room) as u16, |(_, x, cells)| x + cells)
                + 2;
        let left = usize::from(row.right().saturating_sub(from + 1));
        // The whole line (`gpt-6-luna · 1 712 in · 1 540 out · $0.0009`), or without the
        // model's name, or the cost alone.
        let tokens = usage.split_once(" · ").map_or(usage.as_str(), |(_, rest)| rest);
        let cost = usage
            .rsplit_once(" · ")
            .filter(|(_, cost)| cost.starts_with('$'))
            .map_or(tokens, |(_, cost)| cost);
        if let Some(fits) = [usage.as_str(), tokens, cost].into_iter().find(|text| text.width() <= left) {
            buffer.set_stringn(from, row.y, fits, left, quiet);
        }
    }
}

/// A press on the bar: its buttons revert, cancel or close.
pub fn click(app: &mut App, column: u16, row: Rect) -> Vec<Command> {
    let Some(open) = &app.note else { return Vec::new() };
    if app.export.prompt.as_ref().is_some_and(|prompt| prompt.note_id == open.id) {
        app.set_focus(EXPORT_PROMPT);
        return Vec::new();
    }
    let Some(bar) = bar(app, open) else { return Vec::new() };
    let hit = layout(row, &bar).1.into_iter().find(|(_, x, width)| column >= *x && column < x + width);
    match hit {
        Some((Act::Revert, ..)) => refine::revert_open(app),
        Some((Act::Dismiss, ..)) => refine::dismiss_open(app),
        None => Vec::new(),
    }
}

fn mix(from: (u8, u8, u8), to: (u8, u8, u8), share: f64) -> (u8, u8, u8) {
    let channel = |a: u8, b: u8| (f64::from(a) + (f64::from(b) - f64::from(a)) * share).round() as u8;
    (channel(from.0, to.0), channel(from.1, to.1), channel(from.2, to.2))
}

fn rgb_of(color: Color, fallback: (u8, u8, u8)) -> (u8, u8, u8) {
    match color {
        Color::Rgb(r, g, b) => (r, g, b),
        _ => fallback,
    }
}

/// The shimmer over one row of text that is being refined (E20): the row's text dims onto a
/// bar, and a brighter band crosses the text column once every [`SHIMMER_SWEEP_MS`], moving
/// every [`SHIMMER_STEP_MS`] — the desktop's `refine-skeleton` gradient, in cells.
pub fn shimmer(buffer: &mut Buffer, text: Rect, y: u16, row: &ViewRow, now: u64, theme: &Theme) {
    let from = row.lead().min(text.width);
    let to = (row.layout.row_width(row.row) as u16).min(text.width);
    if to <= from || row.is_virtual() {
        return;
    }
    // `linear-gradient(hover 20%, color-mix(accent, hover 55%) 50%, hover 80%)`.
    let hover = rgb_of(theme.hover, (0x33, 0x33, 0x33));
    let accent = rgb_of(theme.accent, (0xa8, 0x8b, 0xfa));
    let peak = mix(accent, hover, 0.55);
    let width = f64::from(text.width.max(1));
    let band = (width * 0.3).max(4.0);
    let step = (now % SHIMMER_SWEEP_MS) / SHIMMER_STEP_MS;
    let steps = (SHIMMER_SWEEP_MS / SHIMMER_STEP_MS) as f64;
    let centre = (step as f64 / steps) * (width + 2.0 * band) - band;
    for x in from..to {
        let near = (1.0 - (f64::from(x) - centre).abs() / band).max(0.0);
        let cell = &mut buffer[(text.x + x, y)];
        cell.set_bg(theme.rgb(mix(hover, peak, near)));
        cell.set_fg(theme.muted);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn buttons_follow_the_text_and_drop_out_when_the_row_is_too_narrow() {
        let bar = Bar {
            text: REFINED.to_owned(),
            warning: false,
            error: false,
            usage: None,
            buttons: vec![("u revert", Act::Revert), ("esc close", Act::Dismiss)],
        };
        // "✦ refined", two blanks, then the buttons a blank apart.
        let row = Rect::new(10, 5, 50, 1);
        assert_eq!(layout(row, &bar), (22, vec![(Act::Revert, 22, 10), (Act::Dismiss, 33, 11)]));
        // No room for both: the one that closes the bar stays.
        let narrow = Rect::new(10, 5, 30, 1);
        assert_eq!(layout(narrow, &bar), (13, vec![(Act::Dismiss, 22, 11)]));
        assert_eq!(layout(Rect::new(0, 0, 16, 1), &bar), (12, vec![]));
        // A sentence too long for the row anyway is cut, and the buttons stay.
        let long = Bar { text: "x".repeat(200), ..bar.clone() };
        assert_eq!(layout(row, &long), (22, vec![(Act::Revert, 37, 10), (Act::Dismiss, 48, 11)]));
        // One that fits the row only without the buttons gets the row.
        let sentence = Bar { text: "x".repeat(40), ..bar };
        assert_eq!(layout(row, &sentence), (46, vec![]));
        assert_eq!(layout(Rect::new(10, 5, 60, 1), &sentence), (43, vec![(Act::Dismiss, 55, 11)]));
    }

    #[test]
    fn the_band_blends_towards_the_accent() {
        assert_eq!(mix((0x33, 0x33, 0x33), (0xa8, 0x8b, 0xfa), 0.0), (0x33, 0x33, 0x33));
        // `color-mix(in srgb, accent, hover 55%)`.
        assert_eq!(mix((0xa8, 0x8b, 0xfa), (0x33, 0x33, 0x33), 0.55), (104, 91, 141));
    }
}
