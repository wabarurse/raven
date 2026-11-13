//! The ribbon (S2): notes, handwritten, graph, settings down the left edge, the current view
//! marked — `AppSidebar.svelte` in three columns.

use crossterm::event::{MouseButton, MouseEvent, MouseEventKind};
use ratatui::Frame;
use ratatui::layout::Rect;
use ratatui::style::{Modifier, Style};
use ratatui::widgets::Block;

use super::{RIBBON, ScreenSpec, no_text};
use crate::app::App;
use crate::event::Command;
use crate::shell::{self, View};

pub const SCREEN: ScreenSpec = ScreenSpec { id: RIBBON, context: None, render, mouse, text: no_text };

/// A glyph per view, in the ribbon's order.
pub const GLYPHS: [(View, &str); 4] =
    [(View::Notes, "≡"), (View::Hnotes, "✎"), (View::Graph, "◈"), (View::Settings, "⚙")];

/// The row of the `index`-th view: one blank row between buttons.
const fn row_of(index: u16) -> u16 {
    1 + index * 2
}

fn render(app: &mut App, frame: &mut Frame, area: Rect) {
    let theme = &app.theme;
    let base = Style::new().fg(theme.muted).bg(theme.panel);
    frame.render_widget(Block::new().style(base), area);
    let current = shell::current_view(app);
    let buffer = frame.buffer_mut();
    for (index, (view, glyph)) in GLYPHS.iter().enumerate() {
        let y = area.y + row_of(index as u16);
        if y >= area.bottom() || area.width < 3 {
            break;
        }
        if *view == current {
            buffer.set_string(area.x, y, "▎", base.fg(theme.accent));
            buffer.set_string(area.x + 1, y, *glyph, base.fg(theme.text).add_modifier(Modifier::BOLD));
        } else {
            buffer.set_string(area.x + 1, y, *glyph, base);
        }
    }
}

fn mouse(app: &mut App, event: MouseEvent, area: Rect) -> Vec<Command> {
    if event.kind != MouseEventKind::Down(MouseButton::Left) {
        return Vec::new();
    }
    let hit = GLYPHS.iter().enumerate().find(|(index, _)| area.y + row_of(*index as u16) == event.row);
    match hit {
        Some((_, (view, _))) => shell::set_view(app, *view),
        None => Vec::new(),
    }
}
