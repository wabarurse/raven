//! The graph page (v2 §1.1): `‹ notes  graph` and the counts on the header row, a rule, the
//! canvas (or why there is none). The status row and command row under it are the shell's;
//! [`status_left`] and [`hints`] are what the graph puts on the status row. Also what the
//! pointer does (v2 §1.4): a drag pans, the wheel zooms at the pointer, hovering lights a node,
//! a click focuses it, a double click opens it. Nothing is dragged but the view.

use crossterm::event::{MouseButton, MouseEvent, MouseEventKind};
use ratatui::Frame;
use ratatui::layout::{Alignment, Position, Rect};
use ratatui::style::{Modifier, Style};
use ratatui::widgets::{Block, Paragraph, Wrap};
use raven_core::date_groups::plural;
use raven_core::graph::Scope;
use unicode_width::UnicodeWidthStr;

use super::canvas::{DOTS_X, DOTS_Y, Look};
use super::{Counts, DOUBLE_CLICK_MS, Drag, NO_LINKS, areas};
use crate::app::App;
use crate::event::Command;
use crate::keymap::Context;
use crate::screens::rows::BACK;
use crate::screens::{GRAPH, ScreenSpec, fit, no_text};

pub const SCREEN: ScreenSpec =
    ScreenSpec { id: GRAPH, context: Some(Context::Graph), render, mouse, text: no_text };

/// The page's name beside the way back.
pub const TITLE: &str = "graph";
/// The status row's mode on this page.
pub const MODE: &str = "VIEW";
/// The focused (or hovered) node's glyph, and where the status row names it.
pub const MARK: &str = super::canvas::MARK;
/// `partial` in `GraphPane.svelte`.
pub const PARTIAL: &str = "some online items are unavailable. local note links remain available.";

/// `1024` → `1 024`, as the header counts.
pub fn grouped(n: usize) -> String {
    let digits = n.to_string();
    let mut out = String::new();
    for (at, digit) in digits.chars().enumerate() {
        if at > 0 && (digits.len() - at).is_multiple_of(3) {
            out.push(' ');
        }
        out.push(digit);
    }
    out
}

fn counted(count: usize, noun: &str) -> String {
    let words = plural(count, noun);
    let (_, rest) = words.split_once(' ').unwrap_or(("", noun));
    format!("{} {rest}", grouped(count))
}

/// The header's counts, most important first: `312 notes · 41 tags · 1 024 links`. Kinds
/// with none are left out, the notes always shown.
pub fn counts_text(counts: &Counts, room: usize) -> String {
    let mut items = vec![counted(counts.notes, "note")];
    for (count, noun) in [(counts.hnotes, "hnote"), (counts.files, "file"), (counts.tags, "tag")] {
        if count > 0 {
            items.push(counted(count, noun));
        }
    }
    items.push(counted(counts.links, "link"));
    let mut shown = items.len();
    loop {
        let text = items[..shown].join(" · ");
        if text.width() <= room || shown <= 1 {
            return fit(&text, room);
        }
        shown -= 1;
    }
}

/// The left of the status row on this page: `VIEW  ◉ budget · 7 links  /filter`.
pub fn status_left(app: &App) -> String {
    let state = &app.graph;
    let mut out = MODE.to_owned();
    if let Some(node) = state.lit().and_then(|node| state.model.graph.nodes.get(node)) {
        let links = if node.missing { "not created yet".to_owned() } else { plural(node.degree, "link") };
        out.push_str(&format!("  {MARK} {} · {links}", node.label));
    }
    let filter = state.filter.trim();
    if !filter.is_empty() && app.shell.row.input.is_none() {
        out.push_str(&format!("  /{filter} ({} match)", state.matching()));
    }
    out
}

/// What the keys do here (v2 §1.1's two sketches: the long form from 100 columns up).
pub fn hints(app: &App) -> Vec<String> {
    let items: &[&str] = if app.size.0 >= 100 {
        &["hjkl pan", "+/- zoom", "0 centre", "Tab next", "⏎ open", "/ filter", "q back"]
    } else {
        &["hjkl", "+/-", "Tab", "⏎ open", "q"]
    };
    items.iter().map(|item| (*item).to_owned()).collect()
}

fn render(app: &mut App, frame: &mut Frame, area: Rect) {
    let parts = areas(area);
    // A canvas that changed size (the terminal) is fitted again while nobody has moved the view.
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

    let theme = app.theme.clone();
    let base = Style::new().fg(theme.text).bg(theme.bg);
    let muted = base.fg(theme.muted);
    frame.render_widget(Block::new().style(base), area);

    // The header: the way back and the page's name, the counts on the right.
    if parts.header.height > 0 && area.width >= 12 {
        let buffer = frame.buffer_mut();
        buffer.set_string(area.x + 1, parts.header.y, BACK, base.fg(theme.accent));
        let title_x = area.x + 1 + BACK.width() as u16 + 2;
        buffer.set_string(title_x, parts.header.y, TITLE, base.add_modifier(Modifier::BOLD));
        let used = usize::from(title_x - area.x) + TITLE.width() + 3;
        let room = usize::from(area.width).saturating_sub(used + 1);
        if app.graph.built && room >= 8 {
            let counts = counts_text(&app.graph.counts, room);
            let x = area.right() - 1 - counts.width() as u16;
            buffer.set_string(x, parts.header.y, &counts, muted);
        }
    }
    if parts.rule.height > 0 {
        let rule: String = "─".repeat(usize::from(area.width));
        frame.buffer_mut().set_string(area.x, parts.rule.y, &rule, base.fg(theme.border));
    }

    // The canvas, or why there is none.
    let nodes = app.graph.model.graph.nodes.len();
    if parts.canvas.width == 0 || parts.canvas.height == 0 {
        app.graph.canvas.clear(parts.canvas);
    } else if nodes == 0 {
        app.graph.canvas.clear(parts.canvas);
        if app.graph.built {
            // Wrapped on a narrow terminal, in the middle of the canvas.
            let room = parts.canvas.width.saturating_sub(4).max(1);
            let rows = (NO_LINKS.width() as u16).div_ceil(room).clamp(1, parts.canvas.height);
            let middle = Rect {
                x: parts.canvas.x + 2.min(parts.canvas.width.saturating_sub(room)),
                y: parts.canvas.y + (parts.canvas.height - rows) / 2,
                width: room,
                height: rows,
            };
            let message =
                Paragraph::new(NO_LINKS).style(muted).alignment(Alignment::Center).wrap(Wrap { trim: true });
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
            all_labels: state.all_labels,
            matches: &state.matches,
            theme: &app.theme,
        };
        state.canvas.draw(&look, frame.buffer_mut(), parts.canvas);
    }

    // Phase 9: handwritten notes and authored links come from the server; when either could
    // not be had, the desktop's notice says so on top of the canvas.
    let partial =
        app.graph.settings.scope == Scope::All && (app.links.all_error || app.hnotes.error.is_some());
    if partial && parts.canvas.height > 1 && parts.canvas.width > 4 {
        let room = usize::from(parts.canvas.width - 2);
        frame.buffer_mut().set_string(
            parts.canvas.x + 1,
            parts.canvas.y,
            fit(PARTIAL, room),
            base.fg(theme.highlight),
        );
    }
}

/// The pointer moved without a button: the node under it is lit (G6). Says whether the screen
/// changed. Called for every movement, so it does nothing unless the graph is under the pointer.
pub fn hover(app: &mut App, event: MouseEvent) -> bool {
    if !app.graph.shown || app.shell.popup.is_some() || crate::shell::viewer_open(app) {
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
    let parts = areas(area);
    let at = Position::new(event.column, event.row);
    match event.kind {
        MouseEventKind::Down(MouseButton::Left) => {
            app.set_focus(GRAPH);
            if parts.header.contains(at) {
                // `‹ notes` goes back.
                let column = event.column.saturating_sub(area.x);
                if (1..1 + BACK.width() as u16).contains(&column) {
                    return crate::shell::back(app);
                }
                return Vec::new();
            }
            if parts.canvas.contains(at) {
                let node = app.graph.canvas.node_at(event.column, event.row);
                app.graph.drag = Some(Drag { from: (event.column, event.row), origin: app.graph.view, node });
            }
            Vec::new()
        }
        MouseEventKind::Drag(MouseButton::Left) => {
            if let Some(Drag { from, origin, .. }) = app.graph.drag.clone() {
                let state = &mut app.graph;
                let (columns, rows) =
                    (f32::from(event.column) - f32::from(from.0), f32::from(event.row) - f32::from(from.1));
                state.view.x = origin.x - columns * DOTS_X / origin.zoom;
                state.view.y = origin.y - rows * DOTS_Y / origin.zoom;
                state.follow = false;
            }
            Vec::new()
        }
        MouseEventKind::Up(MouseButton::Left) => {
            let Some(drag) = app.graph.drag.take() else { return Vec::new() };
            if drag.from != (event.column, event.row) {
                // A pan ended.
                return Vec::new();
            }
            match drag.node {
                // A click on a node focuses it; a second one soon after opens it.
                Some(node) => {
                    let now = app.now;
                    let double = app
                        .graph
                        .last_click
                        .is_some_and(|(last, at)| last == node && now.saturating_sub(at) <= DOUBLE_CLICK_MS);
                    super::focus_node(app, node);
                    if double {
                        app.graph.last_click = None;
                        return super::open_node(app, node);
                    }
                    app.graph.last_click = Some((node, now));
                    Vec::new()
                }
                // A click on nothing takes the keyboard off the node.
                None => {
                    app.graph.last_click = None;
                    super::unfocus(app);
                    Vec::new()
                }
            }
        }
        MouseEventKind::ScrollUp | MouseEventKind::ScrollDown => {
            if parts.canvas.contains(at) {
                super::wheel(app, event.column, event.row, event.kind == MouseEventKind::ScrollUp);
            }
            Vec::new()
        }
        _ => Vec::new(),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn counts_group_thousands_and_drop_from_the_end_to_fit() {
        assert_eq!(grouped(7), "7");
        assert_eq!(grouped(1024), "1 024");
        assert_eq!(grouped(1_234_567), "1 234 567");
        let counts = Counts { notes: 312, hnotes: 0, files: 0, tags: 41, links: 1024 };
        assert_eq!(counts_text(&counts, 80), "312 notes · 41 tags · 1 024 links");
        assert_eq!(counts_text(&counts, 22), "312 notes · 41 tags");
        assert_eq!(counts_text(&counts, 10), "312 notes");
        let one = Counts { notes: 1, links: 1, ..Counts::default() };
        assert_eq!(counts_text(&one, 80), "1 note · 1 link");
    }
}
