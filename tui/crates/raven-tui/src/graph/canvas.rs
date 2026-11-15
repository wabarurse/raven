//! The graph on a grid of cells (G3, G4): links as braille dots, nodes as glyphs, names beside
//! the nodes that have more than one link.
//!
//! A cell holds 2×4 braille dots and is about twice as tall as it is wide, so a dot is about
//! square: the layout is drawn in dot coordinates with one scale for both axes. What the
//! desktop paints with a radius, a line width and an opacity becomes a glyph of one of three
//! sizes, the brightness of the dots, and a colour mixed with the background.

use ratatui::buffer::Buffer;
use ratatui::layout::Rect;
use ratatui::style::{Color, Modifier, Style};
use raven_core::graph::{GraphNode, GraphSettings, NodeShape, Scope, symbol_for};
use unicode_width::UnicodeWidthStr;

use super::worker::Model;
use crate::screens::fit;
use crate::theme::Theme;

/// Dots per cell.
pub const DOTS_X: f32 = 2.0;
pub const DOTS_Y: f32 = 4.0;
/// Screen pixels a dot stands for (a cell of about 8×16), to read the desktop's zoom rules.
pub const PX_PER_DOT: f32 = 4.0;
/// The closest a fit zooms in: `Math.min(zoom, 2.5)` in `ForceGraph.svelte`, in dots.
pub const MAX_FIT_ZOOM: f32 = 2.5 / PX_PER_DOT;
pub const MIN_ZOOM: f32 = 0.004;
pub const MAX_ZOOM: f32 = 8.0;
/// The widest a name is drawn.
const LABEL_WIDTH: usize = 28;
/// The glyph of the lit node (v2 §1.1).
pub const MARK: &str = "◉";
/// `DIM_OPACITY` in `ForceGraph.svelte`.
const DIM: f32 = 0.2;

/// The desktop's canvas background, and the colours it paints with.
const BACKGROUND: (u8, u8, u8) = (0x1e, 0x1e, 0x1e);
const LINK: (u8, u8, u8) = (150, 150, 150);
const LIT_LINK: (u8, u8, u8) = (168, 139, 250);
const LABEL: (u8, u8, u8) = (0xbc, 0xbc, 0xbc);
const MARKED: (u8, u8, u8) = (0xa8, 0x8b, 0xfa);

/// Which part of the layout is on screen: the world point at the middle of the canvas, and
/// dots per world unit.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct Viewport {
    pub x: f32,
    pub y: f32,
    pub zoom: f32,
}

impl Default for Viewport {
    fn default() -> Self {
        Self { x: 0.0, y: 0.0, zoom: MAX_FIT_ZOOM }
    }
}

impl Viewport {
    /// A world point in dots from the canvas's top-left corner.
    pub fn dot(&self, size: (u16, u16), x: f32, y: f32) -> (f32, f32) {
        let (w, h) = (f32::from(size.0) * DOTS_X, f32::from(size.1) * DOTS_Y);
        ((x - self.x) * self.zoom + w / 2.0, (y - self.y) * self.zoom + h / 2.0)
    }

    /// The world point at the middle of a cell.
    pub fn world(&self, size: (u16, u16), column: u16, row: u16) -> (f32, f32) {
        let (w, h) = (f32::from(size.0) * DOTS_X, f32::from(size.1) * DOTS_Y);
        let (dx, dy) = ((f32::from(column) + 0.5) * DOTS_X, (f32::from(row) + 0.5) * DOTS_Y);
        ((dx - w / 2.0) / self.zoom + self.x, (dy - h / 2.0) / self.zoom + self.y)
    }

    /// The view that shows every node with a margin (`zoomToFit`), no closer than [`MAX_FIT_ZOOM`].
    pub fn fit(xs: &[f32], ys: &[f32], size: (u16, u16)) -> Self {
        let finite = |values: &[f32]| {
            let values = values.iter().copied().filter(|v| v.is_finite());
            values.fold(None, |range: Option<(f32, f32)>, v| match range {
                None => Some((v, v)),
                Some((low, high)) => Some((low.min(v), high.max(v))),
            })
        };
        let (Some((x0, x1)), Some((y0, y1))) = (finite(xs), finite(ys)) else {
            return Self::default();
        };
        // Two columns and a row of margin on each side, and room for a name beside the last node.
        let w = (f32::from(size.0.saturating_sub(14)) * DOTS_X).max(DOTS_X);
        let h = (f32::from(size.1.saturating_sub(2)) * DOTS_Y).max(DOTS_Y);
        let zoom = (w / (x1 - x0).max(1e-3)).min(h / (y1 - y0).max(1e-3)).clamp(MIN_ZOOM, MAX_FIT_ZOOM);
        // The names hang to the right of their nodes: the layout sits a little left of centre.
        Self { x: (x0 + x1) / 2.0 + 5.0 * DOTS_X / zoom * f32::from(size.0 >= 40), y: (y0 + y1) / 2.0, zoom }
    }

    /// Zooms by `factor`, keeping the world point under a cell where it is.
    pub fn zoom_at(&mut self, size: (u16, u16), column: u16, row: u16, factor: f32) {
        let before = self.world(size, column, row);
        self.zoom = (self.zoom * factor).clamp(MIN_ZOOM, MAX_ZOOM);
        let after = self.world(size, column, row);
        self.x += before.0 - after.0;
        self.y += before.1 - after.1;
    }
}

/// Everything a frame reads.
pub struct Look<'a> {
    pub model: &'a Model,
    pub xs: &'a [f32],
    pub ys: &'a [f32],
    pub view: Viewport,
    pub settings: &'a GraphSettings,
    /// The hovered or focused node: it and its neighbours stay bright, the rest dims (G6).
    pub lit: Option<usize>,
    /// `[graph] labels = 2`: nodes with one link or none are named too.
    pub all_labels: bool,
    /// Per node, whether it matches the `/` filter; what does not is dimmed. Empty: no filter.
    pub matches: &'a [bool],
    pub theme: &'a Theme,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Label {
    pub node: u32,
    pub column: u16,
    pub row: u16,
}

/// The canvas's buffers, kept between frames, and what the last frame drew — the pointer is
/// resolved against it.
#[derive(Default)]
pub struct Canvas {
    pub area: Rect,
    /// Braille dots per cell, and how bright the brightest link through the cell is.
    dots: Vec<u8>,
    tone: Vec<u8>,
    /// The node drawn in each cell, or `u32::MAX`.
    hits: Vec<u32>,
    occupied: Vec<bool>,
    /// The names that were drawn, in the order they claimed their cells.
    pub labels: Vec<Label>,
    /// How many nodes are inside the canvas.
    pub visible: usize,
}

const NONE: u32 = u32::MAX;
const TONE_DIM: u8 = 1;
const TONE_NORMAL: u8 = 2;
const TONE_LIT: u8 = 3;

fn mix(color: (u8, u8, u8), alpha: f32) -> (u8, u8, u8) {
    let alpha = alpha.clamp(0.0, 1.0);
    let channel = |c: u8, b: u8| (f32::from(b) + (f32::from(c) - f32::from(b)) * alpha).round() as u8;
    (channel(color.0, BACKGROUND.0), channel(color.1, BACKGROUND.1), channel(color.2, BACKGROUND.2))
}

/// `#rrggbb`.
pub fn hex(color: &str) -> Option<(u8, u8, u8)> {
    let digits = color.strip_prefix('#').filter(|digits| digits.len() == 6 && digits.is_ascii())?;
    let part = |at: usize| u8::from_str_radix(&digits[at..at + 2], 16).ok();
    Some((part(0)?, part(2)?, part(4)?))
}

/// A node's colour before hover and dimming: its group's, or its kind's (`nodeCanvasObject`).
pub fn node_color(node: &GraphNode, settings: &GraphSettings) -> (u8, u8, u8) {
    if let Some(color) = node.color.as_deref().and_then(hex) {
        return color;
    }
    if settings.scope == Scope::Notes {
        return match (node.kind.as_str(), node.missing) {
            ("tag", _) => (0xa8, 0x8b, 0xfa),
            (_, true) => (0x66, 0x66, 0x66),
            _ => (0xb3, 0xb3, 0xb3),
        };
    }
    hex(symbol_for(&node.kind).color).unwrap_or((0x9a, 0xa0, 0xa6))
}

/// How big a node is: the desktop's radius is `sqrt(val)` times a base that depends on the
/// scope, times the node-size slider. A glyph cannot show the base, so the size is the rest.
fn weight(node: &GraphNode, settings: &GraphSettings) -> f32 {
    (node.val.max(1) as f32).sqrt() * settings.node_size as f32
}

/// One of three sizes (G13: node size quantises to the glyph steps). At the default node size:
/// up to one link is small, up to five medium, more large.
pub fn size_step(weight: f32) -> usize {
    if weight < 1.5 {
        0
    } else if weight < 2.5 {
        1
    } else {
        2
    }
}

/// The glyph of a shape at a size step; the largest step is the big glyph in bold.
pub fn glyph(shape: NodeShape, step: usize) -> (&'static str, bool) {
    let (small, big) = match shape {
        NodeShape::Circle => ("•", "●"),
        NodeShape::Diamond => ("♦", "◆"),
        NodeShape::Triangle => ("▴", "▲"),
        NodeShape::Square => ("▪", "■"),
    };
    match step {
        0 => (small, false),
        1 => (big, false),
        _ => (big, true),
    }
}

fn shape_of(node: &GraphNode, settings: &GraphSettings) -> NodeShape {
    if settings.scope == Scope::Notes { NodeShape::Circle } else { symbol_for(&node.kind).shape }
}

/// How visible a link is: the desktop's 0.22 opacity for its default width of 1.5, scaled by
/// the width (G3: link width becomes line brightness). Dots are sparser than a stroke, so the
/// terminal starts from twice the opacity.
fn link_alpha(settings: &GraphSettings) -> f32 {
    (0.44 * settings.link_width as f32 / 1.5).clamp(0.12, 1.0)
}

impl Canvas {
    /// An empty canvas at `area`: nothing drawn, nothing for the pointer to find.
    pub fn clear(&mut self, area: Rect) {
        let cells = usize::from(area.width) * usize::from(area.height);
        self.area = area;
        for (buffer, fill) in [(&mut self.dots, 0u8), (&mut self.tone, 0u8)] {
            buffer.clear();
            buffer.resize(cells, fill);
        }
        self.hits.clear();
        self.hits.resize(cells, NONE);
        self.occupied.clear();
        self.occupied.resize(cells, false);
        self.labels.clear();
        self.visible = 0;
    }

    /// A line between two points in dots, clipped to the canvas.
    fn line(&mut self, from: (f32, f32), to: (f32, f32), tone: u8) {
        let (w, h) = (f32::from(self.area.width) * DOTS_X, f32::from(self.area.height) * DOTS_Y);
        // Liang–Barsky: the part of the segment inside [0, w) × [0, h).
        let (dx, dy) = (to.0 - from.0, to.1 - from.1);
        let (mut t0, mut t1) = (0.0f32, 1.0f32);
        for (p, q) in [(-dx, from.0), (dx, w - 1.0 - from.0), (-dy, from.1), (dy, h - 1.0 - from.1)] {
            if p == 0.0 {
                if q < 0.0 {
                    return;
                }
            } else {
                let t = q / p;
                if p < 0.0 {
                    t0 = t0.max(t);
                } else {
                    t1 = t1.min(t);
                }
            }
        }
        if t0 > t1 || !t0.is_finite() || !t1.is_finite() {
            return;
        }
        let (x0, y0) = (from.0 + dx * t0, from.1 + dy * t0);
        let (x1, y1) = (from.0 + dx * t1, from.1 + dy * t1);
        let steps = (x1 - x0).abs().max((y1 - y0).abs()).ceil().max(1.0);
        let (sx, sy) = ((x1 - x0) / steps, (y1 - y0) / steps);
        let width = usize::from(self.area.width);
        let (max_x, max_y) = (self.area.width as usize * 2 - 1, self.area.height as usize * 4 - 1);
        let (mut x, mut y) = (x0, y0);
        for _ in 0..=steps as usize {
            let (px, py) = ((x.max(0.0) as usize).min(max_x), (y.max(0.0) as usize).min(max_y));
            let cell = py / 4 * width + px / 2;
            // Braille dots are numbered down the left column, then down the right.
            const BITS: [[u8; 4]; 2] = [[0x01, 0x02, 0x04, 0x40], [0x08, 0x10, 0x20, 0x80]];
            self.dots[cell] |= BITS[px % 2][py % 4];
            if self.tone[cell] < tone {
                self.tone[cell] = tone;
            }
            x += sx;
            y += sy;
        }
    }

    fn cell_of(&self, dot: (f32, f32)) -> Option<(u16, u16)> {
        if !dot.0.is_finite() || !dot.1.is_finite() || dot.0 < 0.0 || dot.1 < 0.0 {
            return None;
        }
        let (column, row) = ((dot.0 / DOTS_X) as u32, (dot.1 / DOTS_Y) as u32);
        (column < u32::from(self.area.width) && row < u32::from(self.area.height))
            .then_some((column as u16, row as u16))
    }

    fn index(&self, column: u16, row: u16) -> usize {
        usize::from(row) * usize::from(self.area.width) + usize::from(column)
    }

    /// Draws the graph into `area`.
    pub fn draw(&mut self, look: &Look, buffer: &mut Buffer, area: Rect) {
        self.clear(area);
        if area.width == 0 || area.height == 0 {
            return;
        }
        let Look { model, xs, ys, view, settings, lit, all_labels, matches, theme } = look;
        let nodes = &model.graph.nodes;
        let count = nodes.len().min(xs.len()).min(ys.len());
        let size = (area.width, area.height);
        let at = |node: usize| view.dot(size, xs[node], ys[node]);
        let neighbors: &[u32] = lit.and_then(|node| model.neighbors.get(node)).map_or(&[], Vec::as_slice);
        let matched = |node: usize| matches.is_empty() || matches.get(node).copied().unwrap_or(false);
        let bright = |node: usize| {
            matched(node) && lit.is_none_or(|lit| lit == node || neighbors.contains(&(node as u32)))
        };
        // Anything dims: a lit node, or a filter.
        let dimming = lit.is_some() || !matches.is_empty();

        // Links first: everything else is drawn over them.
        for [source, target] in &model.ends {
            let (source, target) = (*source as usize, *target as usize);
            if source >= count || target >= count {
                continue;
            }
            let tone = match (dimming, lit) {
                (false, _) => TONE_NORMAL,
                (true, _) if !(bright(source) && bright(target)) => TONE_DIM,
                (true, Some(_)) => TONE_LIT,
                (true, None) => TONE_NORMAL,
            };
            self.line(at(source), at(target), tone);
        }
        let alpha = link_alpha(settings);
        let tones = [
            theme.rgb(mix(LINK, alpha * 0.5)),
            theme.rgb(mix(LINK, alpha)),
            theme.rgb(mix(LIT_LINK, 0.65f32.max(alpha))),
        ];
        let background = theme.bg;
        for row in 0..area.height {
            for column in 0..area.width {
                let cell = self.index(column, row);
                let dots = self.dots[cell];
                if dots == 0 {
                    continue;
                }
                let glyph = char::from_u32(0x2800 + u32::from(dots)).unwrap_or(' ');
                let style = Style::new().fg(tones[usize::from(self.tone[cell].max(1)) - 1]).bg(background);
                buffer[(area.x + column, area.y + row)].set_char(glyph).set_style(style);
            }
        }

        // Arrowheads (G3): on a directed link, in the cell before its target.
        if settings.arrows {
            for (link, [source, target]) in model.graph.links.iter().zip(&model.ends) {
                let (source, target) = (*source as usize, *target as usize);
                if !link.directed || source >= count || target >= count || source == target {
                    continue;
                }
                let (from, to) = (at(source), at(target));
                let (dx, dy) = (to.0 - from.0, to.1 - from.1);
                let length = dx.hypot(dy);
                // Too short to have room for a head between the two glyphs.
                if length < 3.0 * DOTS_Y {
                    continue;
                }
                let head = if dx.abs() >= dy.abs() {
                    (to.0 - dx.signum() * 1.5 * DOTS_X, to.1 - dy / dx.abs() * 1.5 * DOTS_X)
                } else {
                    (to.0 - dx / dy.abs() * DOTS_Y, to.1 - dy.signum() * DOTS_Y)
                };
                let Some((column, row)) = self.cell_of(head) else { continue };
                let glyph = match (dx.abs() >= dy.abs(), dx >= 0.0, dy >= 0.0) {
                    (true, true, _) => "▸",
                    (true, false, _) => "◂",
                    (false, _, true) => "▾",
                    (false, _, false) => "▴",
                };
                let tone = match (dimming, lit) {
                    (false, _) => TONE_NORMAL,
                    (true, _) if !(bright(source) && bright(target)) => TONE_DIM,
                    (true, Some(_)) => TONE_LIT,
                    (true, None) => TONE_NORMAL,
                };
                let color = match tone {
                    TONE_LIT => theme.rgb(LIT_LINK),
                    TONE_DIM => tones[0],
                    _ => theme.rgb(mix(LINK, (alpha * 1.8).min(1.0))),
                };
                buffer[(area.x + column, area.y + row)]
                    .set_symbol(glyph)
                    .set_style(Style::new().fg(color).bg(background));
            }
        }

        // Nodes, fewest links first so a hub is on top of what it hides; the lit one last.
        let order = model.order.iter().rev().map(|node| *node as usize).filter(|node| Some(*node) != *lit);
        for node in order.chain(*lit) {
            if node >= count {
                continue;
            }
            let Some((column, row)) = self.cell_of(at(node)) else { continue };
            self.visible += 1;
            let record = &nodes[node];
            let marked = *lit == Some(node);
            let color = if marked { MARKED } else { node_color(record, settings) };
            let color = if bright(node) { color } else { mix(color, DIM) };
            let (glyph, bold) = if marked {
                (MARK, true)
            } else {
                glyph(shape_of(record, settings), size_step(weight(record, settings)))
            };
            let mut style = Style::new().fg(theme.rgb(color)).bg(background);
            if bold || marked {
                style = style.add_modifier(Modifier::BOLD);
            }
            buffer[(area.x + column, area.y + row)].set_symbol(glyph).set_style(style);
            let cell = self.index(column, row);
            self.hits[cell] = node as u32;
            self.occupied[cell] = true;
        }

        // Names (G4): only a node with more than one link has one, and only when zoomed in
        // enough for the `labels` setting; the most linked claim their cells first.
        let labels = settings.labels as f32;
        if labels <= 0.0 || view.zoom * PX_PER_DOT < 0.25 / labels {
            return;
        }
        let first = lit.filter(|node| *node < count);
        let rest = model.order.iter().map(|node| *node as usize).filter(|node| Some(*node) != first);
        for node in first.into_iter().chain(rest) {
            if node >= count || (!all_labels && nodes[node].degree <= 1) {
                continue;
            }
            let Some((column, row)) = self.cell_of(at(node)) else { continue };
            if self.hits[self.index(column, row)] != node as u32 {
                // Another node's glyph is on this cell.
                continue;
            }
            let text = fit(&nodes[node].label, LABEL_WIDTH);
            let width = text.width() as u16;
            if width == 0 {
                continue;
            }
            // Beside the node; under it; on its other side.
            let places = [
                (i32::from(column) + 2, i32::from(row)),
                (i32::from(column) - i32::from(width / 2), i32::from(row) + 1),
                (i32::from(column) - 1 - i32::from(width), i32::from(row)),
                (i32::from(column) - i32::from(width / 2), i32::from(row) - 1),
            ];
            let free = |canvas: &Self, (x, y): (i32, i32)| {
                x >= 0
                    && y >= 0
                    && x + i32::from(width) <= i32::from(area.width)
                    && y < i32::from(area.height)
                    // One free cell either side keeps two names from reading as one.
                    && (x - 1..=x + i32::from(width)).all(|x| {
                        x < 0 || x >= i32::from(area.width) || !canvas.occupied[canvas.index(x as u16, y as u16)]
                    })
            };
            let Some((x, y)) = places.into_iter().find(|place| free(self, *place)) else { continue };
            let (x, y) = (x as u16, y as u16);
            let color = if bright(node) { LABEL } else { mix(LABEL, DIM + 0.1) };
            let style = Style::new().fg(theme.rgb(color)).bg(background);
            buffer.set_string(area.x + x, area.y + y, &text, style);
            // A blank either side, so a link's dots do not run into the letters.
            for beside in [x.checked_sub(1), Some(x + width).filter(|column| *column < area.width)] {
                if let Some(column) = beside.filter(|column| !self.occupied[self.index(*column, y)]) {
                    buffer[(area.x + column, area.y + y)].set_symbol(" ").set_style(style);
                }
            }
            for column in x..x + width {
                let cell = self.index(column, y);
                self.occupied[cell] = true;
            }
            self.labels.push(Label { node: node as u32, column: area.x + x, row: area.y + y });
        }
    }

    /// The node drawn at a screen cell, or beside it: a glyph is one cell, the pointer is not
    /// that exact.
    pub fn node_at(&self, column: u16, row: u16) -> Option<usize> {
        if !self.area.contains(ratatui::layout::Position::new(column, row)) {
            return None;
        }
        let (column, row) = (i32::from(column - self.area.x), i32::from(row - self.area.y));
        [(0, 0), (-1, 0), (1, 0)].into_iter().find_map(|(dx, dy)| {
            let (x, y) = (column + dx, row + dy);
            let inside =
                x >= 0 && y >= 0 && x < i32::from(self.area.width) && y < i32::from(self.area.height);
            let hit = inside.then(|| self.hits[self.index(x as u16, y as u16)])?;
            (hit != NONE).then_some(hit as usize)
        })
    }

    /// The screen cell a node was drawn in.
    pub fn cell_of_node(&self, node: usize) -> Option<(u16, u16)> {
        let at = self.hits.iter().position(|hit| *hit == node as u32)?;
        let width = usize::from(self.area.width);
        Some((self.area.x + (at % width) as u16, self.area.y + (at / width) as u16))
    }
}

/// The colour a group gets until one is chosen (`GraphPane.svelte`).
pub const NEW_GROUP_COLOR: &str = "#a78bfa";
/// The colours a group's swatch steps through: the kinds' colours and the theme's accents.
pub const PALETTE: [&str; 8] =
    ["#a78bfa", "#6ea8fe", "#f7a072", "#7dd3a8", "#f2c94c", "#ef6f6c", "#5ad1e6", "#b3b3b3"];

/// A swatch colour for a group, as this terminal can show it.
pub fn swatch(theme: &Theme, color: &str) -> Color {
    theme.rgb(hex(color).unwrap_or(LABEL))
}

#[cfg(test)]
mod tests {
    use raven_core::graph::{Graph, GraphLink};

    use super::*;

    fn node(id: &str, degree: usize) -> GraphNode {
        GraphNode {
            id: format!("note:{id}"),
            label: id.to_owned(),
            kind: "note".to_owned(),
            val: degree + 1,
            degree,
            missing: false,
            tags: None,
            color: None,
        }
    }

    fn model() -> Model {
        let link = |a: &str, b: &str| GraphLink {
            source: format!("note:{a}"),
            target: format!("note:{b}"),
            directed: true,
        };
        Model::new(Graph {
            nodes: vec![node("hub", 2), node("left", 1), node("right", 1)],
            links: vec![link("hub", "left"), link("hub", "right")],
        })
    }

    fn drawn(look: &Look, size: (u16, u16)) -> (Canvas, String) {
        let area = Rect::new(0, 0, size.0, size.1);
        let mut buffer = Buffer::empty(area);
        let mut canvas = Canvas::default();
        canvas.draw(look, &mut buffer, area);
        (canvas, raven_testkit_text(&buffer))
    }

    /// The buffer as text, row by row.
    fn raven_testkit_text(buffer: &Buffer) -> String {
        let area = buffer.area;
        let mut out = String::new();
        for y in 0..area.height {
            let mut line = String::new();
            for x in 0..area.width {
                line.push_str(buffer[(x, y)].symbol());
            }
            out.push_str(line.trim_end());
            out.push('\n');
        }
        out
    }

    #[test]
    fn a_world_point_and_its_cell_convert_both_ways() {
        let view = Viewport { x: 10.0, y: -4.0, zoom: 0.5 };
        let size = (40, 10);
        // The middle of the canvas is the view's point.
        assert_eq!(view.dot(size, 10.0, -4.0), (40.0, 20.0));
        let (x, y) = view.world(size, 20, 5);
        assert_eq!(view.dot(size, x, y), (41.0, 22.0), "the middle of cell (20, 5)");
        // Zooming at a cell keeps the point under it.
        let mut zoomed = view;
        zoomed.zoom_at(size, 3, 8, 2.0);
        assert_eq!(zoomed.zoom, 1.0);
        let (before, after) = (view.world(size, 3, 8), zoomed.world(size, 3, 8));
        assert!((before.0 - after.0).abs() < 1e-3 && (before.1 - after.1).abs() < 1e-3);
    }

    #[test]
    fn fit_shows_every_node_and_stops_zooming_in() {
        let (xs, ys) = ([-300.0, 300.0, 0.0], [-100.0, 100.0, 0.0]);
        let size = (80, 24);
        let view = Viewport::fit(&xs, &ys, size);
        for i in 0..3 {
            let (x, y) = view.dot(size, xs[i], ys[i]);
            assert!((2.0..158.0).contains(&x) && (2.0..94.0).contains(&y), "node {i} at ({x}, {y})");
        }
        // One node, or a few close together: not blown up to fill the pane.
        assert_eq!(Viewport::fit(&[5.0], &[5.0], size).zoom, MAX_FIT_ZOOM);
        assert_eq!(Viewport::fit(&[], &[], size), Viewport::default());
        assert_eq!(Viewport::fit(&[f32::NAN], &[1.0], size), Viewport::default());
    }

    #[test]
    fn links_are_braille_nodes_are_glyphs_and_only_the_hub_is_named() {
        let model = model();
        let settings = GraphSettings::default();
        let theme = Theme::truecolor();
        let (xs, ys) = ([0.0, -40.0, 40.0], [0.0, 0.0, 10.0]);
        let view = Viewport { x: 0.0, y: 0.0, zoom: 0.5 };
        let look = Look {
            model: &model,
            xs: &xs,
            ys: &ys,
            view,
            settings: &settings,
            lit: None,
            all_labels: false,
            matches: &[],
            theme: &theme,
        };
        let (canvas, text) = drawn(&look, (40, 9));
        assert_eq!(canvas.visible, 3);
        let row = text.lines().nth(4).expect("the middle row");
        assert!(row.contains("● hub"), "the hub, named: {text}");
        assert!(
            !text.contains("left") && !text.contains("right"),
            "one link is not enough for a name: {text}"
        );
        assert_eq!(text.matches('•').count(), 2, "the two ends are small: {text}");
        assert!(text.chars().any(|c| ('\u{2801}'..='\u{28ff}').contains(&c)), "links are braille: {text}");
        assert_eq!(canvas.labels.len(), 1);
        // The pointer finds the hub on its cell and the one beside it.
        let (column, row) = canvas.cell_of_node(0).expect("the hub is on screen");
        assert_eq!(canvas.node_at(column, row), Some(0));
        assert_eq!(canvas.node_at(column - 1, row), Some(0));
        assert_eq!(canvas.node_at(column, row + 2), None);
    }

    #[test]
    fn the_labels_setting_and_the_zoom_hide_names() {
        let model = model();
        let theme = Theme::truecolor();
        let (xs, ys) = ([0.0, -40.0, 40.0], [0.0, 0.0, 10.0]);
        let mut settings = GraphSettings::default();
        let view = Viewport { x: 0.0, y: 0.0, zoom: 0.5 };
        settings.labels = 0.0;
        let look = Look {
            model: &model,
            xs: &xs,
            ys: &ys,
            view,
            settings: &settings,
            lit: None,
            all_labels: false,
            matches: &[],
            theme: &theme,
        };
        assert!(!drawn(&look, (40, 9)).1.contains("hub"));
        // Zoomed far out: `globalScale >= 0.25 / labels` no longer holds.
        settings.labels = 1.0;
        let far = Viewport { zoom: 0.05, ..view };
        let look = Look {
            model: &model,
            xs: &xs,
            ys: &ys,
            view: far,
            settings: &settings,
            lit: None,
            all_labels: false,
            matches: &[],
            theme: &theme,
        };
        assert!(!drawn(&look, (40, 9)).1.contains("hub"));
        settings.labels = 2.0;
        let look = Look {
            model: &model,
            xs: &xs,
            ys: &ys,
            view: far,
            settings: &settings,
            lit: None,
            all_labels: false,
            matches: &[],
            theme: &theme,
        };
        assert!(drawn(&look, (40, 9)).1.contains("hub"), "a higher setting names nodes from farther out");
    }

    #[test]
    fn a_name_that_would_cover_another_is_skipped() {
        let link = |a: &str, b: &str| GraphLink {
            source: format!("note:{a}"),
            target: format!("note:{b}"),
            directed: true,
        };
        let model = Model::new(Graph {
            nodes: vec![node("first", 3), node("second", 2), node("x", 1)],
            links: vec![link("first", "second"), link("first", "x"), link("second", "first")],
        });
        let settings = GraphSettings::default();
        let theme = Theme::truecolor();
        // Two nodes two cells apart on one row of a canvas with no room above or below.
        let (xs, ys) = ([0.0, 4.0, -30.0], [0.0, 0.0, 0.0]);
        let view = Viewport { x: 0.0, y: 0.0, zoom: 1.0 };
        let look = Look {
            model: &model,
            xs: &xs,
            ys: &ys,
            view,
            settings: &settings,
            lit: None,
            all_labels: false,
            matches: &[],
            theme: &theme,
        };
        // Eighteen columns: the second name fits on neither side of its node.
        let (canvas, text) = drawn(&look, (18, 1));
        assert_eq!(canvas.labels.len(), 1, "{text}");
        assert_eq!(canvas.labels[0].node, 0, "the most linked node keeps its name: {text}");
        assert!(text.contains("first") && !text.contains("second"), "{text}");
    }

    #[test]
    fn arrows_point_at_the_target_and_sizes_follow_the_radius() {
        let model = model();
        let theme = Theme::truecolor();
        let (xs, ys) = ([0.0, -40.0, 0.0], [0.0, 0.0, 30.0]);
        let settings = GraphSettings { arrows: true, ..GraphSettings::default() };
        let view = Viewport { x: 0.0, y: 0.0, zoom: 1.0 };
        let look = Look {
            model: &model,
            xs: &xs,
            ys: &ys,
            view,
            settings: &settings,
            lit: None,
            all_labels: false,
            matches: &[],
            theme: &theme,
        };
        let (_, text) = drawn(&look, (100, 20));
        assert!(text.contains('◂'), "an arrow to the node on the left: {text}");
        assert!(text.contains('▾'), "an arrow to the node below: {text}");

        assert_eq!([size_step(1.0), size_step(2.0), size_step(3.0)], [0, 1, 2]);
        assert_eq!(glyph(NodeShape::Circle, 0), ("•", false));
        assert_eq!(glyph(NodeShape::Diamond, 1), ("◆", false));
        assert_eq!(glyph(NodeShape::Square, 2), ("■", true));
        // The node-size slider moves a node up the steps.
        let big = GraphSettings { node_size: 3.0, ..GraphSettings::default() };
        assert!(
            size_step(weight(&node("n", 0), &big))
                > size_step(weight(&node("n", 0), &GraphSettings::default()))
        );
    }

    #[test]
    fn colours_follow_scope_groups_and_kind() {
        let mut settings = GraphSettings::default();
        let mut note = node("n", 1);
        assert_eq!(node_color(&note, &settings), hex("#6ea8fe").unwrap(), "everything: the kind's colour");
        settings.scope = Scope::Notes;
        assert_eq!(node_color(&note, &settings), (0xb3, 0xb3, 0xb3));
        note.missing = true;
        assert_eq!(node_color(&note, &settings), (0x66, 0x66, 0x66));
        note.color = Some("#102030".to_owned());
        assert_eq!(node_color(&note, &settings), (0x10, 0x20, 0x30), "a group's colour wins");
        assert_eq!(hex("#12345"), None);
        assert_eq!(hex("123456"), None);
    }

    #[test]
    fn hovering_dims_everything_but_the_node_and_its_neighbours() {
        let link = |a: &str, b: &str| GraphLink {
            source: format!("note:{a}"),
            target: format!("note:{b}"),
            directed: true,
        };
        let model = Model::new(Graph {
            nodes: vec![node("hub", 2), node("left", 1), node("right", 1), node("far", 1), node("away", 1)],
            links: vec![link("hub", "left"), link("hub", "right"), link("far", "away")],
        });
        let settings = GraphSettings { scope: Scope::Notes, ..GraphSettings::default() };
        let theme = Theme::truecolor();
        let (xs, ys) = ([0.0, -40.0, 40.0, -40.0, 40.0], [0.0, 0.0, 0.0, 12.0, 12.0]);
        let view = Viewport { x: 0.0, y: 0.0, zoom: 0.5 };
        let area = Rect::new(0, 0, 60, 9);
        let mut buffer = Buffer::empty(area);
        let mut canvas = Canvas::default();
        let look = Look {
            model: &model,
            xs: &xs,
            ys: &ys,
            view,
            settings: &settings,
            lit: Some(1),
            all_labels: false,
            matches: &[],
            theme: &theme,
        };
        canvas.draw(&look, &mut buffer, area);
        let color = |node: usize| {
            let (column, row) = canvas.cell_of_node(node).expect("on screen");
            buffer[(column, row)].fg
        };
        assert_eq!(color(1), Color::Rgb(0xa8, 0x8b, 0xfa), "the hovered node is the accent");
        assert_eq!(color(0), Color::Rgb(0xb3, 0xb3, 0xb3), "its neighbour stays bright");
        let dimmed = mix((0xb3, 0xb3, 0xb3), DIM);
        assert_eq!(color(2), Color::Rgb(dimmed.0, dimmed.1, dimmed.2), "the rest dims");
        assert_eq!(color(3), color(2));
    }
}
