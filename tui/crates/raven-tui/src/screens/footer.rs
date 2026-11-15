//! The explorer's footer (X11): the app's name, the settings button and the sync pill (D6) —
//! the `.knowledge-vault` row of `NotesList.svelte` with `SyncStatus.svelte` in its compact
//! form. The explorer draws it under the list and hands it the presses that land on it.
//!
//! The pill sits on the footer's one row when it fits. A longer label (an error, or any label
//! in a narrow pane) goes on rows of its own underneath, wrapped at word boundaries, so it is
//! always shown whole.

use ratatui::Frame;
use ratatui::layout::{Position, Rect};
use ratatui::style::{Modifier, Style};
use raven_net::Status;
use unicode_width::UnicodeWidthStr;

use crate::app::App;
use crate::event::Command;

pub const NAME: &str = "raven";
/// The settings button.
pub const SETTINGS_MARK: &str = "⚙";
/// ` raven ⚙`: a blank, the name, a blank, the button.
const LEFT_CELLS: usize = 1 + NAME.len() + 2;
/// The column of the settings button, from the pane's left edge.
const SETTINGS_COLUMN: u16 = (LEFT_CELLS - 1) as u16;

/// The pill's mark: the desktop's cloud, crossed cloud and spinning arrows.
pub fn mark(app: &App) -> &'static str {
    if app.sync.busy() {
        "↻"
    } else if app.sync.shown() == Status::Error {
        "!"
    } else {
        "●"
    }
}

/// Greedy word wrap to `width` cells. A word longer than a row gets a row to itself.
pub(crate) fn wrap(text: &str, width: usize) -> Vec<String> {
    let mut lines: Vec<String> = Vec::new();
    for word in text.split(' ') {
        match lines.last_mut() {
            Some(line) if line.width() + 1 + word.width() <= width => {
                line.push(' ');
                line.push_str(word);
            }
            _ => lines.push(word.to_owned()),
        }
    }
    lines
}

/// Where the pill goes in a pane `width` cells wide.
enum Pill {
    /// Sync is off (a test that never started it): there is nothing to say.
    None,
    /// On the footer's row, right-aligned.
    Inline(String),
    /// On rows of its own under the name; the first carries the mark.
    Below(Vec<String>),
}

fn pill(app: &App, width: u16) -> Pill {
    if !app.sync.enabled {
        return Pill::None;
    }
    let width = usize::from(width);
    let label = app.sync.label(app.now);
    let inline = format!("{} {label}", mark(app));
    // Two blanks between the button and the pill, one after it.
    if LEFT_CELLS + 2 + inline.width() < width {
        return Pill::Inline(inline);
    }
    // A blank either side, and the mark with its blank in front of the first row.
    Pill::Below(wrap(&label, width.saturating_sub(4).max(1)))
}

/// How many rows the footer takes in a pane `width` cells wide; none when there is no pane.
pub fn rows(app: &App, width: u16) -> u16 {
    if width == 0 {
        return 0;
    }
    match pill(app, width) {
        Pill::Below(lines) => 1 + lines.len() as u16,
        Pill::None | Pill::Inline(_) => 1,
    }
}

/// The footer's place at the bottom of the explorer's `area`. It never takes the header's rows.
pub fn area(app: &App, explorer: Rect, header_rows: u16) -> Rect {
    let height = rows(app, explorer.width).min(explorer.height.saturating_sub(header_rows));
    Rect { y: explorer.bottom() - height, height, ..explorer }
}

/// `gear` is off where there is no settings button to show (the settings screen itself).
pub fn render(app: &App, frame: &mut Frame, area: Rect, gear: bool) {
    if area.height == 0 || usize::from(area.width) < LEFT_CELLS + 1 {
        return;
    }
    let theme = &app.theme;
    let quiet = Style::new().fg(theme.muted).bg(theme.panel);
    let width = usize::from(area.width);
    let buffer = frame.buffer_mut();
    buffer.set_style(area, quiet);
    buffer.set_stringn(area.x + 1, area.y, NAME, width, quiet.add_modifier(Modifier::BOLD));
    if gear {
        buffer.set_stringn(area.x + SETTINGS_COLUMN, area.y, SETTINGS_MARK, 1, quiet);
    }
    match pill(app, area.width) {
        Pill::None => {}
        Pill::Inline(text) => {
            let x = area.right() - 1 - text.width() as u16;
            buffer.set_stringn(x, area.y, &text, width, quiet);
        }
        Pill::Below(lines) => {
            for (row, line) in lines.iter().enumerate().take(usize::from(area.height) - 1) {
                let y = area.y + 1 + row as u16;
                if row == 0 {
                    buffer.set_stringn(area.x + 1, y, mark(app), 1, quiet);
                }
                buffer.set_stringn(area.x + 3, y, line, width.saturating_sub(4), quiet);
            }
        }
    }
}

/// A press on the footer: the settings button opens settings.toml, the pill starts a sync.
pub fn click(app: &mut App, at: Position, area: Rect, gear: bool) -> Vec<Command> {
    let column = at.x - area.x;
    if gear && at.y == area.y && column.abs_diff(SETTINGS_COLUMN) <= 1 {
        return app.run_command("settings.edit");
    }
    let on_pill = match pill(app, area.width) {
        Pill::None => false,
        Pill::Inline(text) => at.y == area.y && at.x + 1 + text.width() as u16 >= area.right(),
        Pill::Below(_) => at.y > area.y,
    };
    if on_pill { app.run_command("sync.now") } else { Vec::new() }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_label_wraps_at_words_and_is_never_cut() {
        assert_eq!(
            wrap("api token rejected · check settings", 26),
            ["api token rejected · check", "settings"]
        );
        assert_eq!(
            wrap("api token rejected · check settings", 16),
            ["api token", "rejected · check", "settings"]
        );
        assert_eq!(wrap("synced", 3), ["synced"]);
        assert_eq!(wrap("synced · just now", 40), ["synced · just now"]);
    }
}
