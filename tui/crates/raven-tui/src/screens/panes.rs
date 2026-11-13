//! The second pane (W5) and what stands in for a tab that is not a note. The pane without the
//! keyboard is drawn by the note screen itself: its editor is swapped in for the frame.

use crossterm::event::{MouseButton, MouseEvent, MouseEventKind};
use ratatui::Frame;
use ratatui::layout::{Alignment, Rect};
use ratatui::style::{Modifier, Style};
use ratatui::text::Line;
use ratatui::widgets::Block;
use raven_core::workspace::{self, TabKind};

use super::{DIVIDER, NOTE, OTHER_PANE, PLACEHOLDER, SPLIT_BAR, ScreenSpec, fit, no_mouse, no_text, tabs};
use crate::app::App;
use crate::event::Command;
use crate::shell::{self, MenuKind};

pub const OTHER: ScreenSpec =
    ScreenSpec { id: OTHER_PANE, context: None, render: render_other, mouse: mouse_other, text: no_text };
pub const BAR: ScreenSpec =
    ScreenSpec { id: SPLIT_BAR, context: None, render: render_bar, mouse: mouse_bar, text: no_text };
pub const EDGE: ScreenSpec =
    ScreenSpec { id: DIVIDER, context: None, render: render_edge, mouse: no_mouse, text: no_text };
pub const STAND_IN: ScreenSpec =
    ScreenSpec { id: PLACEHOLDER, context: None, render: render_stand_in, mouse: no_mouse, text: no_text };

pub const GRAPH_PLACEHOLDER: &str = "the graph is not in this build yet.";
pub const HNOTE_PLACEHOLDER: &str = "handwritten notes are not in this build yet.";

/// Runs `f` with the other pane's editor in `App::note`, and no caret.
fn with_other<T>(app: &mut App, f: impl FnOnce(&mut App) -> T) -> T {
    let focus = std::mem::replace(&mut app.focus, OTHER_PANE);
    std::mem::swap(&mut app.note, &mut app.shell.other);
    let out = f(app);
    std::mem::swap(&mut app.note, &mut app.shell.other);
    app.focus = focus;
    out
}

fn render_other(app: &mut App, frame: &mut Frame, area: Rect) {
    with_other(app, |app| (NOTE_RENDER)(app, frame, area));
}

const NOTE_RENDER: fn(&mut App, &mut Frame, Rect) = super::note::SCREEN.render;

fn mouse_other(app: &mut App, event: MouseEvent, area: Rect) -> Vec<Command> {
    match event.kind {
        // A press gives the pane the keyboard, then lands in it.
        MouseEventKind::Down(_) => {
            let mut commands = shell::focus_pane(app, !app.shell.in_split);
            app.set_focus(NOTE);
            let area = app.layout().note;
            commands.extend((super::note::SCREEN.mouse)(app, event, area));
            commands
        }
        // The wheel scrolls the pane under the pointer and leaves the keyboard where it is.
        MouseEventKind::ScrollDown | MouseEventKind::ScrollUp => {
            with_other(app, |app| (super::note::SCREEN.mouse)(app, event, area))
        }
        // The rest of a drag that began with the press above: the pane has the keyboard now.
        _ => {
            let area = app.layout().note;
            (super::note::SCREEN.mouse)(app, event, area)
        }
    }
}

/// The split pane's note: the one in `App::note` while the keyboard is there.
fn split_title(app: &App) -> String {
    let id = app.shell.split.as_deref().unwrap_or_default();
    shell::tab_title(app, id)
}

fn render_bar(app: &mut App, frame: &mut Frame, area: Rect) {
    let theme = &app.theme;
    let base = Style::new().fg(theme.muted).bg(theme.panel);
    frame.render_widget(Block::new().style(base), area);
    if area.width < 10 {
        return;
    }
    let style = if app.shell.in_split { base.fg(theme.text).add_modifier(Modifier::BOLD) } else { base };
    let title = fit(&split_title(app), usize::from(area.width - 8));
    let buffer = frame.buffer_mut();
    buffer.set_string(area.x + 1, area.y, title, style);
    buffer.set_string(area.right() - 5, area.y, tabs::MENU_MARK, base.fg(theme.text));
    buffer.set_string(area.right() - 2, area.y, tabs::CLOSE_MARK, base.fg(theme.text));
}

fn mouse_bar(app: &mut App, event: MouseEvent, area: Rect) -> Vec<Command> {
    if event.kind != MouseEventKind::Down(MouseButton::Left) {
        return Vec::new();
    }
    let column = event.column;
    if column + 3 >= area.right() {
        return app.run_command("split.close");
    }
    if column + 6 >= area.right() {
        let mut commands = shell::focus_pane(app, true);
        app.set_focus(NOTE);
        shell::menu::open(app, MenuKind::Note, (area.right().saturating_sub(24), area.y + 1));
        commands.extend(Vec::new());
        return commands;
    }
    // The desktop's `<select aria-label="split note">`: which note the pane shows.
    shell::menu::open(app, MenuKind::SplitPicker, (area.x, area.y + 1));
    Vec::new()
}

fn render_edge(app: &mut App, frame: &mut Frame, area: Rect) {
    let style = Style::new().fg(app.theme.border).bg(app.theme.bg);
    let buffer = frame.buffer_mut();
    for y in area.top()..area.bottom() {
        buffer.set_string(area.x, y, "│", style);
    }
}

fn render_stand_in(app: &mut App, frame: &mut Frame, area: Rect) {
    let theme = &app.theme;
    let base = Style::new().fg(theme.muted).bg(theme.bg);
    frame.render_widget(Block::new().style(base), area);
    let kind = app.shell.workspace.active.as_deref().map(workspace::tab_kind);
    let text = if kind == Some(TabKind::Hnote) { HNOTE_PLACEHOLDER } else { GRAPH_PLACEHOLDER };
    if area.height > 0 {
        let middle = Rect { y: area.y + area.height / 2, height: 1, ..area };
        frame.render_widget(Line::styled(text, base).alignment(Alignment::Center), middle);
    }
}
