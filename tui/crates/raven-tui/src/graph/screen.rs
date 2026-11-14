//! The graph tab's screen (G17): the header with its three buttons, the canvas or the empty
//! state, the count under it, and the settings pane when it is open. Also what the pointer
//! does on the canvas (G5–G8, G15).

use crossterm::event::{MouseButton, MouseEvent, MouseEventKind};
use ratatui::Frame;
use ratatui::layout::{Alignment, Position, Rect};
use ratatui::style::{Modifier, Style};
use ratatui::widgets::{Block, Paragraph, Wrap};
use raven_core::date_groups::plural;
use raven_core::graph::Scope;
use unicode_width::UnicodeWidthStr;

use super::canvas::{DOTS_X, DOTS_Y, Look};
use super::worker::GraphRequest;
use super::{Drag, NO_LINKS, NO_MATCH, areas, pane};
use crate::app::App;
use crate::event::Command;
use crate::keymap::Context;
use crate::screens::{GRAPH, GRAPH_PANE, ScreenSpec, fit, no_mouse, no_text};
use crate::shell;

pub const SCREEN: ScreenSpec =
    ScreenSpec { id: GRAPH, context: Some(Context::Graph), render, mouse, text: no_text };
/// The settings pane: drawn by the graph screen, a screen of its own for the focus and its keys.
pub const PANE: ScreenSpec = ScreenSpec {
    id: GRAPH_PANE,
    context: Some(Context::GraphPane),
    render: no_render,
    mouse: no_mouse,
    text: pane::text,
};

fn no_render(_: &mut App, _: &mut Frame, _: Rect) {}

/// The header's buttons, left to right (`recenter`, `open in browser`, `graph settings`).
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Button {
    Recenter,
    Browser,
    Settings,
}

pub const BUTTONS: [(Button, &str); 3] =
    [(Button::Recenter, "⌖ recenter"), (Button::Browser, "↗ browser"), (Button::Settings, "≡ settings")];

/// Where each button is in the header: right-aligned, two cells apart. Empty when there is no
/// room beside the title.
pub fn buttons(header: Rect, title: &str) -> Vec<(Button, Rect)> {
    let total: u16 = BUTTONS.iter().map(|(_, label)| label.width() as u16 + 2).sum();
    if header.height == 0 || header.width < total + title.width() as u16 + 3 {
        return Vec::new();
    }
    let mut x = header.right() - total;
    BUTTONS
        .iter()
        .map(|(button, label)| {
            let width = label.width() as u16;
            let area = Rect::new(x, header.y, width, 1);
            x += width + 2;
            (*button, area)
        })
        .collect()
}

/// `partial` in `GraphPane.svelte`.
pub const PARTIAL: &str = "some online items are unavailable. local note links remain available.";

fn render(app: &mut App, frame: &mut Frame, area: Rect) {
    let parts = areas(app, area);
    // A canvas that changed size (the pane, the terminal) is fitted again while nobody has
    // moved the view.
    let size = (parts.canvas.width, parts.canvas.height);
    let before = app.graph.canvas.area;
    if (before.width, before.height) != size
        && app.graph.follow
        && !app.graph.xs.is_empty()
        && size.0 > 0
        && size.1 > 0
    {
        app.graph.view = super::canvas::Viewport::fit(&app.graph.xs, &app.graph.ys, size);
    }

    let theme = &app.theme;
    let base = Style::new().fg(theme.text).bg(theme.bg);
    let muted = base.fg(theme.muted);
    frame.render_widget(Block::new().style(base), area);
    let focused = app.focus == GRAPH;
    let state = &app.graph;

    // The header: the breadcrumb and the buttons.
    if parts.header.height > 0 {
        let title = state.title();
        let title_style = if focused { base.add_modifier(Modifier::BOLD) } else { muted };
        let buffer = frame.buffer_mut();
        buffer.set_string(
            area.x + 1,
            parts.header.y,
            fit(title, usize::from(area.width.saturating_sub(2))),
            title_style,
        );
        for (button, at) in buttons(parts.header, title) {
            let label = BUTTONS.iter().find(|(other, _)| *other == button).map_or("", |(_, label)| label);
            let on = button == Button::Settings && state.pane.open;
            buffer.set_string(at.x, at.y, label, if on { base.fg(theme.accent) } else { muted });
        }
    }

    // The canvas, or why there is none.
    let nodes = state.model.graph.nodes.len();
    if parts.canvas.width == 0 || parts.canvas.height == 0 {
        app.graph.canvas.clear(parts.canvas);
    } else {
        if nodes == 0 {
            app.graph.canvas.clear(parts.canvas);
            if app.graph.built {
                let settings = &app.graph.settings;
                let text = if !settings.query.is_empty() || settings.scope == Scope::Notes {
                    NO_MATCH
                } else {
                    NO_LINKS
                };
                // Wrapped on a narrow pane, in the middle of it.
                let room = parts.canvas.width.saturating_sub(4).max(1);
                let rows = (text.width() as u16).div_ceil(room).clamp(1, parts.canvas.height);
                let middle = Rect {
                    x: parts.canvas.x + 2.min(parts.canvas.width.saturating_sub(room)),
                    y: parts.canvas.y + (parts.canvas.height - rows) / 2,
                    width: room,
                    height: rows,
                };
                let message =
                    Paragraph::new(text).style(muted).alignment(Alignment::Center).wrap(Wrap { trim: true });
                frame.render_widget(message, middle);
            }
        } else {
            let state = &mut app.graph;
            let lit = state.lit();
            let look = Look {
                model: &state.model,
                xs: &state.xs,
                ys: &state.ys,
                view: state.view,
                settings: &state.settings,
                lit,
                theme: &app.theme,
            };
            state.canvas.draw(&look, frame.buffer_mut(), parts.canvas);
        }
    }

    // Phase 9: in "everything", handwritten notes and authored links come from the server; when
    // either could not be had, the desktop's notice says so on top of the canvas.
    let partial =
        app.graph.settings.scope == Scope::All && (app.links.all_error || app.hnotes.error.is_some());
    if partial && parts.canvas.height > 1 && parts.canvas.width > 4 {
        let room = usize::from(parts.canvas.width - 2);
        frame.buffer_mut().set_string(
            parts.canvas.x + 1,
            parts.canvas.y,
            fit(PARTIAL, room),
            base.fg(app.theme.highlight),
        );
    }

    // The footer: the count, and the lit node — the only place a node with one link is named.
    if parts.footer.height > 0 {
        let state = &app.graph;
        let count = format!("{nodes} items · {} links", state.model.graph.links.len());
        let buffer = frame.buffer_mut();
        buffer.set_string(
            area.x + 1,
            parts.footer.y,
            fit(&count, usize::from(area.width.saturating_sub(2))),
            muted,
        );
        if let Some(node) = state.lit().and_then(|node| state.model.graph.nodes.get(node)) {
            let kind = if node.missing { "not created yet" } else { node.kind.as_str() };
            let text = format!("{} · {kind} · {}", node.label, plural(node.degree, "link"));
            let room = usize::from(area.width).saturating_sub(count.width() + 5);
            let text = fit(&text, room);
            if room >= 8 {
                let x = area.right().saturating_sub(text.width() as u16 + 1);
                buffer.set_string(x, parts.footer.y, text, base.fg(app.theme.accent));
            }
        }
    }

    if let Some(pane_area) = parts.pane {
        pane::render(app, frame, pane_area);
    }
}

/// The pointer moved without a button: the node under it is lit (G6). Says whether the screen
/// changed. Called for every movement, so it does nothing unless the graph is under the pointer.
pub fn hover(app: &mut App, event: MouseEvent) -> bool {
    if !app.graph.shown || app.shell.popup.is_some() || app.full_screen.is_some() {
        return false;
    }
    let at = app.graph.canvas.node_at(event.column, event.row);
    let id = at.and_then(|node| app.graph.model.graph.nodes.get(node)).map(|node| node.id.clone());
    if id == app.graph.hovered {
        return false;
    }
    app.graph.hovered = id;
    true
}

fn mouse(app: &mut App, event: MouseEvent, area: Rect) -> Vec<Command> {
    let parts = areas(app, area);
    let at = Position::new(event.column, event.row);
    let in_pane = parts.pane.filter(|pane| pane.contains(at));
    let on_canvas = parts.canvas.contains(at);
    let size = (parts.canvas.width, parts.canvas.height);
    let cell = (event.column.saturating_sub(parts.canvas.x), event.row.saturating_sub(parts.canvas.y));
    match event.kind {
        MouseEventKind::Down(button) => {
            // A press gives the graph the keyboard, wherever it was.
            let mut commands = shell::focus_pane(app, false);
            if let Some(pane_area) = in_pane {
                if button == MouseButton::Left {
                    commands.extend(pane::click(app, event.column, event.row, pane_area));
                }
                return commands;
            }
            app.set_focus(GRAPH);
            if parts.header.contains(at) && button == MouseButton::Left {
                let hit =
                    buttons(parts.header, app.graph.title()).into_iter().find(|(_, area)| area.contains(at));
                match hit.map(|(button, _)| button) {
                    Some(Button::Recenter) => super::recenter(app),
                    Some(Button::Browser) => commands.extend(super::open_in_browser(app)),
                    Some(Button::Settings) => super::toggle_pane(app),
                    None => {}
                }
                return commands;
            }
            if !on_canvas {
                return commands;
            }
            let node = app.graph.canvas.node_at(event.column, event.row);
            match (button, node) {
                (MouseButton::Left, Some(node)) => {
                    app.graph.drag = Some(Drag::Node { node, from: (event.column, event.row), moved: false });
                }
                (MouseButton::Left, None) => {
                    app.graph.drag =
                        Some(Drag::Pan { from: (event.column, event.row), origin: app.graph.view });
                }
                (MouseButton::Right, Some(node)) => super::node_menu(app, node, (event.column, event.row)),
                _ => {}
            }
            commands
        }
        MouseEventKind::Drag(MouseButton::Left) => match app.graph.drag.clone() {
            Some(Drag::Pan { from, origin }) => {
                let state = &mut app.graph;
                let (columns, rows) =
                    (f32::from(event.column) - f32::from(from.0), f32::from(event.row) - f32::from(from.1));
                state.view.x = origin.x - columns * DOTS_X / origin.zoom;
                state.view.y = origin.y - rows * DOTS_Y / origin.zoom;
                state.follow = false;
                Vec::new()
            }
            Some(Drag::Node { node, from, .. }) => {
                if (event.column, event.row) == from || size.0 == 0 || size.1 == 0 {
                    return Vec::new();
                }
                app.graph.drag = Some(Drag::Node { node, from, moved: true });
                let column = cell.0.min(size.0 - 1);
                let row = cell.1.min(size.1 - 1);
                let (x, y) = app.graph.view.world(size, column, row);
                vec![Command::Graph(GraphRequest::Drag { node: node as u32, x, y })]
            }
            None => Vec::new(),
        },
        MouseEventKind::Up(MouseButton::Left) => match app.graph.drag.take() {
            // A press and release on one cell is a click: the node opens (G7).
            Some(Drag::Node { node, moved: false, .. }) => {
                super::focus_node(app, node);
                super::open_node(app, node)
            }
            // The node goes back to the simulation where it was dropped (`onNodeDragEnd`).
            Some(Drag::Node { moved: true, .. }) => vec![Command::Graph(GraphRequest::Release)],
            // A click on nothing takes the keyboard off the node.
            Some(Drag::Pan { from, .. }) if from == (event.column, event.row) => {
                super::unfocus(app);
                Vec::new()
            }
            _ => Vec::new(),
        },
        MouseEventKind::ScrollUp | MouseEventKind::ScrollDown => {
            let up = event.kind == MouseEventKind::ScrollUp;
            if let Some(pane_area) = in_pane {
                pane::scroll(app, if up { -3 } else { 3 }, pane_area);
            } else if on_canvas {
                super::wheel(app, event.column, event.row, up);
            }
            Vec::new()
        }
        _ => Vec::new(),
    }
}
