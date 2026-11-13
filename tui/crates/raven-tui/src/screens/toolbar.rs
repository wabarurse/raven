//! The formatting toolbar (W8): the desktop's row of 17 buttons as one row of clickable labels,
//! in the same order (`TOOLS` in `EditorSurface.svelte`). Off unless asked for and never shown
//! while reading; the keys are the main path.

use ratatui::Frame;
use ratatui::layout::Rect;
use ratatui::style::Style;
use raven_core::editor::{Action, Format};

use crate::app::App;
use crate::event::Command;
use crate::theme::Theme;

/// What a button does.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Tool {
    Edit(Action),
    Command(&'static str),
}

/// The buttons, left to right: the label shown and the desktop's name for the button.
pub const TOOLS: [(&str, &str, Tool); 17] = [
    ("undo", "undo", Tool::Edit(Action::Undo)),
    ("redo", "redo", Tool::Edit(Action::Redo)),
    ("task", "checklist", Tool::Edit(Action::ToggleTask)),
    ("wiki", "internal link", Tool::Edit(Action::Format(Format::Wiki))),
    ("h2", "heading", Tool::Edit(Action::Format(Format::Heading))),
    ("bold", "bold", Tool::Edit(Action::Format(Format::Bold))),
    ("italic", "italic", Tool::Edit(Action::Format(Format::Italic))),
    ("strike", "strikethrough", Tool::Edit(Action::Format(Format::Strike))),
    ("mark", "highlight", Tool::Edit(Action::Format(Format::Highlight))),
    ("quote", "quote", Tool::Edit(Action::Format(Format::Quote))),
    ("code", "inline code", Tool::Edit(Action::Format(Format::Code))),
    ("fence", "code block", Tool::Edit(Action::Format(Format::Fence))),
    ("list", "bullet list", Tool::Edit(Action::Format(Format::Bullet))),
    ("1.", "numbered list", Tool::Edit(Action::Format(Format::Ordered))),
    ("link", "web link", Tool::Edit(Action::Format(Format::Link))),
    ("callout", "callout", Tool::Edit(Action::Format(Format::Callout))),
    ("find", "find in note", Tool::Command("editor.find")),
];

const LEFT: u16 = 1;
const GAP: u16 = 1;

/// Each button's first column (from the left edge of the row) and width.
fn slots() -> impl Iterator<Item = (u16, u16, &'static Tool)> {
    let mut x = LEFT;
    TOOLS.iter().map(move |(label, _, tool)| {
        let width = label.len() as u16;
        let slot = (x, width, tool);
        x += width + GAP;
        slot
    })
}

pub fn render(frame: &mut Frame, area: Rect, theme: &Theme) {
    let buffer = frame.buffer_mut();
    buffer.set_style(area, Style::new().fg(theme.muted).bg(theme.bg));
    for ((label, _, _), (x, width, _)) in TOOLS.iter().zip(slots()) {
        // A button that does not fit whole is left out (the desktop's row scrolls sideways).
        if x + width > area.width {
            break;
        }
        buffer.set_string(area.x + x, area.y, label, Style::new().fg(theme.text).bg(theme.hover));
    }
}

/// A press on column `x` of the toolbar row.
pub fn click(app: &mut App, x: u16) -> Vec<Command> {
    let Some((_, _, tool)) = slots().find(|(start, width, _)| (*start..start + width).contains(&x)) else {
        return Vec::new();
    };
    // The editor keeps the focus, as on the desktop (`surface.run` refocuses the view).
    app.set_focus(super::NOTE);
    match tool {
        Tool::Edit(action) => app.edit(action.clone()),
        Tool::Command(id) => app.run_command(id),
    }
}

/// The column a button's label starts at, for tests and scripted runs.
pub fn column_of(label: &str) -> Option<u16> {
    TOOLS.iter().zip(slots()).find(|((name, _, _), _)| *name == label).map(|(_, (x, _, _))| x)
}
