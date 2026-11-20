//! The graph page, view only (v2 §1.1, §1.4, V7): `M` on the list pushes it, `q` / `Esc` go
//! back. What it shows comes from `[graph]` in settings.toml (tags, attachments, orphans,
//! labels); nothing on it edits a node or a link.
//!
//! - [`sim`]: the force simulation — d3's forces and `raven_core`'s cohesion over flat arrays.
//! - [`worker`]: the graph thread. It builds the model (`raven_core::graph::build_graph`) and
//!   steps the simulation; this thread only draws the positions it was last sent.
//! - [`canvas`]: braille links, glyph nodes, names; the viewport.
//! - [`screen`]: the page (header, canvas), its status row text and what the pointer does.
//!
//! This file is the state and what changes it: the settings in force, the `/` filter (it dims
//! what does not match; the layout stays), the view, the focus, and what Enter on a node does.
//! v1's settings pane, saved views, colour groups, node drag, "open in browser" and "copy link"
//! are gone (v2 §6).

pub mod canvas;
pub mod screen;
pub mod sim;
pub mod worker;

use std::sync::Arc;

use ratatui::layout::Rect;
use raven_core::graph::{GraphNode, GraphSettings, Scope};
use raven_core::knowledge::NoteIndex;

use self::canvas::{Canvas, DOTS_X, DOTS_Y, Viewport};
use self::worker::{GraphEvent, GraphRequest, Model};
use crate::app::App;
use crate::event::Command;
use crate::screens::GRAPH;
use crate::shell::{self, Page, toast};

/// The empty state: nothing to draw.
pub const NO_LINKS: &str = "no linked items yet. link items to see them in the graph.";
/// Said when a node's kind has no page (yet).
pub const CANNOT_OPEN: &str = "this item cannot be opened in this build yet.";
/// One press of `h j k l` pans this many columns (twice as many dots as a row is tall);
/// `H J K L` pan [`FAST`] times as far.
const PAN_COLUMNS: f32 = 4.0;
const PAN_ROWS: f32 = 2.0;
pub const FAST: f32 = 4.0;
/// One press of `+` or `-`, and one notch of the wheel.
const ZOOM_KEY: f32 = 1.25;
const ZOOM_WHEEL: f32 = 1.15;
/// Two clicks on one node this close together (ms) open it.
pub const DOUBLE_CLICK_MS: u64 = 400;

/// What the pointer is dragging on the canvas: always the view (there is no node drag).
#[derive(Clone, Debug, PartialEq)]
pub struct Drag {
    /// Where the press landed, and the view then.
    pub from: (u16, u16),
    pub origin: Viewport,
    /// The node the press landed on: a release on the same cell is a click on it.
    pub node: Option<usize>,
}

/// What the header counts, by kind, as the last model had them.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct Counts {
    pub notes: usize,
    pub hnotes: usize,
    pub files: usize,
    pub tags: usize,
    pub links: usize,
}

pub struct State {
    /// What the graph is built from: `[graph]` of settings.toml, everything else at the desktop's
    /// defaults (scope "everything", no local graph, no groups).
    pub settings: GraphSettings,
    /// `[graph] labels = 2`: every node is named, not only the hubs.
    pub all_labels: bool,
    /// `/`: what the nodes are matched against; the rest is dimmed.
    pub filter: String,
    /// Per node of the model, whether it matches [`State::filter`]; empty when there is none.
    pub matches: Vec<bool>,
    pub counts: Counts,
    /// The model the graph thread last built, and where its nodes are.
    pub model: Arc<Model>,
    pub xs: Arc<[f32]>,
    pub ys: Arc<[f32]>,
    /// A model has arrived since the page was first shown (so "no linked items" is true).
    pub built: bool,
    /// The layout is still moving: frames are arriving.
    pub settling: bool,
    /// Counts the loads sent, so a frame of an older graph is dropped.
    generation: u64,
    /// The index the last load was made from.
    sent: Option<Arc<NoteIndex>>,
    /// The settings changed since the last load.
    dirty: bool,
    /// The next load reheats the layout and the view fits again (`0`).
    reset: bool,
    /// The graph thread is stepping for this page (it is paused while the page is hidden).
    live: bool,
    /// The graph page is on top.
    shown: bool,
    pub view: Viewport,
    /// The view fits the layout when the next frame arrives.
    fit_pending: bool,
    /// The view has not been moved by hand since it last fitted: it follows the layout while
    /// that moves, and the canvas when that changes size.
    pub(crate) follow: bool,
    /// The node the keyboard is on (Tab, `n`, a click), by id so it survives a rebuild.
    pub focused: Option<String>,
    /// The node under the pointer.
    pub hovered: Option<String>,
    pub drag: Option<Drag>,
    /// The last click on a node and when, for a double click.
    pub last_click: Option<(usize, u64)>,
    pub canvas: Canvas,
}

impl Default for State {
    fn default() -> Self {
        let (settings, all_labels) = settings_of(&raven_store::settings::Settings::default().graph);
        Self {
            settings,
            all_labels,
            filter: String::new(),
            matches: Vec::new(),
            counts: Counts::default(),
            model: Arc::default(),
            xs: Arc::from([]),
            ys: Arc::from([]),
            built: false,
            settling: false,
            generation: 0,
            sent: None,
            dirty: false,
            reset: false,
            live: false,
            shown: false,
            view: Viewport::default(),
            fit_pending: true,
            follow: true,
            focused: None,
            hovered: None,
            drag: None,
            last_click: None,
            canvas: Canvas::default(),
        }
    }
}

impl State {
    /// The node that is lit: the one under the pointer, else the one the keyboard is on (G6).
    pub fn lit(&self) -> Option<usize> {
        let id = self.hovered.as_deref().or(self.focused.as_deref())?;
        self.model.position(id)
    }

    /// The node the keyboard is on.
    pub fn focused_node(&self) -> Option<usize> {
        self.model.position(self.focused.as_deref()?)
    }

    /// The loads sent so far.
    pub fn generation(&self) -> u64 {
        self.generation
    }

    /// How many nodes match the filter (all of them when there is none).
    pub fn matching(&self) -> usize {
        if self.matches.is_empty() {
            self.model.graph.nodes.len()
        } else {
            self.matches.iter().filter(|matched| **matched).count()
        }
    }
}

// --- settings ----------------------------------------------------------------------------------

/// `[graph]` as the graph builder's settings, and whether every node is named.
pub fn settings_of(graph: &raven_store::settings::Graph) -> (GraphSettings, bool) {
    let settings = GraphSettings {
        scope: Scope::All,
        tags: graph.tags,
        attachments: graph.attachments,
        orphans: graph.orphans,
        labels: if graph.labels == 0 { 0.0 } else { 1.0 },
        ..GraphSettings::default()
    };
    (settings, graph.labels >= 2)
}

/// `[graph]` from settings.toml, at launch and whenever the file is read again: a change
/// rebuilds the graph (the layout keeps the places of the nodes it already had).
pub fn configure(app: &mut App, graph: &raven_store::settings::Graph) {
    let (settings, all_labels) = settings_of(graph);
    let state = &mut app.graph;
    if state.settings != settings {
        state.settings = settings;
        state.dirty = true;
    }
    state.all_labels = all_labels;
}

// --- the page ----------------------------------------------------------------------------------

/// The graph page is on top.
pub fn is_shown(app: &App) -> bool {
    *shell::top(app) == Page::Graph
}

/// `M` on the list: the graph page.
pub fn open(app: &mut App) -> Vec<Command> {
    shell::push(app, Page::Graph);
    Vec::new()
}

/// Esc on the graph: lets go of a focused node, else back to the list.
pub fn escape(app: &mut App) -> Vec<Command> {
    if app.graph.focused.take().is_some() {
        return Vec::new();
    }
    shell::back(app)
}

/// The end of every `App::update`: the graph thread hears what changed while the page is
/// shown and is paused while it is not. Anything added goes before a `Quit`.
pub fn after_update(app: &mut App, commands: &mut Vec<Command>) {
    let mut extra = Vec::new();
    let shown = is_shown(app) && !app.quitting;
    if shown != app.graph.shown {
        app.graph.shown = shown;
        if !shown {
            app.graph.drag = None;
            app.graph.hovered = None;
        }
    }
    if shown {
        // The index follows the note list one event behind; a graph of a list that is already
        // gone would only be thrown away.
        let current = app.loaded && Arc::ptr_eq(app.index.snapshot(), &app.notes);
        let state = &mut app.graph;
        let stale = state.dirty
            || state.reset
            || !state.live
            || !state.sent.as_ref().is_some_and(|sent| Arc::ptr_eq(sent, &app.index));
        if current && stale {
            state.generation += 1;
            state.sent = Some(app.index.clone());
            state.live = true;
            state.dirty = false;
            let reset = std::mem::take(&mut state.reset);
            let inputs = Arc::new(extra_inputs(app));
            let state = &app.graph;
            extra.push(Command::Graph(GraphRequest::Load {
                generation: state.generation,
                index: app.index.clone(),
                settings: Box::new(state.settings.clone()),
                reset,
                extra: inputs,
            }));
        }
    } else if std::mem::take(&mut app.graph.live) {
        extra.push(Command::Graph(GraphRequest::Pause));
    }
    if !extra.is_empty() {
        let at = commands.iter().position(|command| *command == Command::Quit).unwrap_or(commands.len());
        commands.splice(at..at, extra);
    }
}

/// News from the graph thread. Says whether the screen changed.
pub fn on_event(app: &mut App, event: GraphEvent) -> bool {
    let shown = app.graph.shown;
    let state = &mut app.graph;
    match event {
        GraphEvent::Built { generation, model, xs, ys, changed, settled } => {
            if generation != state.generation {
                return false;
            }
            state.model = model;
            (state.xs, state.ys) = (xs, ys);
            state.built = true;
            state.settling = !settled;
            state.last_click = None;
            for id in [&mut state.focused, &mut state.hovered] {
                if id.as_deref().is_some_and(|id| state.model.position(id).is_none()) {
                    *id = None;
                }
            }
            state.counts = count(&state.model);
            rematch(state);
            if changed {
                state.fit_pending = true;
                state.follow = true;
            }
            // A layout that will not move again fits now; a moving one after its first steps.
            if settled && state.fit_pending {
                fit(app);
            }
        }
        GraphEvent::Frame { generation, xs, ys, settled } => {
            if generation != state.generation {
                return false;
            }
            (state.xs, state.ys) = (xs, ys);
            state.settling = !settled;
            // `onEngineTick` fits after the first eight ticks — one frame here — and the
            // view keeps following the layout until the user moves it.
            if state.fit_pending || state.follow && state.drag.is_none() {
                fit(app);
            }
        }
    }
    shown
}

fn count(model: &Model) -> Counts {
    let mut counts = Counts { links: model.graph.links.len(), ..Counts::default() };
    for node in &model.graph.nodes {
        match (node.kind.as_str(), node.missing) {
            (_, true) => {}
            ("note", _) => counts.notes += 1,
            ("hnote", _) => counts.hnotes += 1,
            ("file", _) => counts.files += 1,
            ("tag", _) => counts.tags += 1,
            _ => {}
        }
    }
    counts
}

// --- the filter --------------------------------------------------------------------------------

/// Whether a node matches `/`'s text (already trimmed and lower-case): `tag:x` a note with
/// that tag or the tag itself, anything else a name that holds it (v1 G9's rules).
pub fn node_matches(node: &GraphNode, query: &str) -> bool {
    if let Some(tag) = query.strip_prefix("tag:") {
        let tag = tag.trim().trim_start_matches('#');
        if tag.is_empty() {
            return true;
        }
        let is_tag =
            node.kind == "tag" && node.id.strip_prefix("tag:").is_some_and(|id| id.to_lowercase() == tag);
        return is_tag || node.tags.iter().flatten().any(|other| other.to_lowercase() == tag);
    }
    node.label.to_lowercase().contains(query)
}

fn rematch(state: &mut State) {
    let query = state.filter.trim().to_lowercase();
    state.matches.clear();
    if !query.is_empty() {
        state.matches.extend(state.model.graph.nodes.iter().map(|node| node_matches(node, &query)));
    }
}

/// `/` typed something on the graph: what does not match dims as it is typed.
pub fn set_filter(app: &mut App, text: &str) -> Vec<Command> {
    if app.graph.filter != text {
        app.graph.filter = text.to_owned();
        rematch(&mut app.graph);
    }
    Vec::new()
}

/// Reheats the layout and fits the view again (`0`).
pub fn recenter(app: &mut App) {
    let state = &mut app.graph;
    state.reset = true;
    state.fit_pending = true;
    state.follow = true;
    fit(app);
}

// --- the view ----------------------------------------------------------------------------------

/// Where the graph page is, when it is on screen.
pub fn screen_area(app: &App) -> Option<Rect> {
    app.layout().regions().find(|(id, _)| *id == GRAPH).map(|(_, area)| area)
}

/// The parts of the graph page: the header row (`‹ notes  graph`, the counts), the rule under
/// it, and the canvas.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Areas {
    pub header: Rect,
    pub rule: Rect,
    pub canvas: Rect,
}

pub fn areas(area: Rect) -> Areas {
    let header = Rect { height: area.height.min(1), ..area };
    let rule_rows = u16::from(area.height >= 4);
    let rule = Rect { y: area.y + header.height, height: rule_rows, ..area };
    let used = header.height + rule_rows;
    let canvas = Rect { y: area.y + used, height: area.height - used, ..area };
    Areas { header, rule, canvas }
}

fn canvas_size(app: &App) -> Option<(u16, u16)> {
    let canvas = areas(screen_area(app)?).canvas;
    (canvas.width > 0 && canvas.height > 0).then_some((canvas.width, canvas.height))
}

/// Fits the view to the layout as it is now.
pub fn fit(app: &mut App) {
    let Some(size) = canvas_size(app) else { return };
    let state = &mut app.graph;
    if state.xs.is_empty() {
        return;
    }
    state.view = Viewport::fit(&state.xs, &state.ys, size);
    state.fit_pending = false;
}

/// Pans by a number of key presses in each direction.
pub fn pan(app: &mut App, columns: f32, rows: f32) {
    let state = &mut app.graph;
    state.view.x += columns * PAN_COLUMNS * DOTS_X / state.view.zoom;
    state.view.y += rows * PAN_ROWS * DOTS_Y / state.view.zoom;
    state.follow = false;
    state.fit_pending = false;
}

/// Zooms in (`steps` > 0) or out about the middle of the canvas.
pub fn zoom(app: &mut App, steps: i32) {
    let Some(size) = canvas_size(app) else { return };
    let state = &mut app.graph;
    state.view.zoom_at(size, size.0 / 2, size.1 / 2, ZOOM_KEY.powi(steps));
    state.follow = false;
    state.fit_pending = false;
}

/// The wheel: zooms about the cell under the pointer.
pub fn wheel(app: &mut App, column: u16, row: u16, up: bool) {
    let Some(area) = screen_area(app) else { return };
    let canvas = areas(area).canvas;
    if canvas.width == 0 || canvas.height == 0 {
        return;
    }
    let state = &mut app.graph;
    let factor = if up { ZOOM_WHEEL } else { 1.0 / ZOOM_WHEEL };
    state.view.zoom_at(
        (canvas.width, canvas.height),
        column.saturating_sub(canvas.x).min(canvas.width - 1),
        row.saturating_sub(canvas.y).min(canvas.height - 1),
        factor,
    );
    state.follow = false;
    state.fit_pending = false;
}

// --- focus -------------------------------------------------------------------------------------

/// Puts the keyboard on a node and brings it into view.
pub fn focus_node(app: &mut App, node: usize) {
    let Some(id) = app.graph.model.graph.nodes.get(node).map(|node| node.id.clone()) else { return };
    app.graph.focused = Some(id);
    app.graph.hovered = None;
    let Some(size) = canvas_size(app) else { return };
    let state = &mut app.graph;
    let (Some(x), Some(y)) = (state.xs.get(node).copied(), state.ys.get(node).copied()) else { return };
    let (dx, dy) = state.view.dot(size, x, y);
    let (w, h) = (f32::from(size.0) * DOTS_X, f32::from(size.1) * DOTS_Y);
    if !(0.0..w).contains(&dx) || !(0.0..h).contains(&dy) {
        (state.view.x, state.view.y) = (x, y);
        state.follow = false;
    }
}

/// Tab / `n` and Shift-Tab / `N`: the next node by degree (the model's order: most links first),
/// around the ends. With a filter, only the nodes that match.
pub fn focus_step(app: &mut App, by: isize) {
    let state = &app.graph;
    let order: Vec<u32> = state
        .model
        .order
        .iter()
        .copied()
        .filter(|node| {
            state.matches.is_empty() || state.matches.get(*node as usize).copied().unwrap_or(false)
        })
        .collect();
    if order.is_empty() {
        return;
    }
    let current = state.focused_node();
    let at = current.and_then(|node| order.iter().position(|other| *other as usize == node));
    let next = match at {
        Some(at) => (at as isize + by).rem_euclid(order.len() as isize) as usize,
        None if by >= 0 => 0,
        None => order.len() - 1,
    };
    let node = order[next] as usize;
    focus_node(app, node);
}

/// Shift with an arrow: the nearest node in that direction from the focused one (from the
/// middle of the view when none is).
pub fn focus_toward(app: &mut App, dx: f32, dy: f32) {
    let state = &app.graph;
    let count = state.model.graph.nodes.len().min(state.xs.len());
    let current = state.focused_node().filter(|node| *node < count);
    let (x, y) = current.map_or((state.view.x, state.view.y), |node| (state.xs[node], state.ys[node]));
    let best = (0..count)
        .filter(|node| Some(*node) != current)
        .filter_map(|node| {
            let (ox, oy) = (state.xs[node] - x, state.ys[node] - y);
            let along = ox * dx + oy * dy;
            let across = (ox * dy - oy * dx).abs();
            // Inside a quarter-turn cone; a node straight ahead beats a nearer one off to the side.
            (along > 0.0 && across <= along).then_some((node, along + 2.0 * across))
        })
        .min_by(|a, b| a.1.total_cmp(&b.1));
    match (best, current) {
        (Some((node, _)), _) => focus_node(app, node),
        // Nothing that way: from no focus, start somewhere.
        (None, None) => focus_step(app, 1),
        (None, Some(_)) => {}
    }
}

/// The keyboard leaves the node.
pub fn unfocus(app: &mut App) {
    app.graph.focused = None;
}

// --- nodes -------------------------------------------------------------------------------------

/// What `Enter` (or a double click) on a node does: a note opens in the editor page (back
/// returns here), an hnote shows its pages, a stored file the viewer, a tag the list filtered
/// by it. A link to a note that does not exist creates nothing: the graph is view only.
pub fn open_node(app: &mut App, node: usize) -> Vec<Command> {
    let Some(record) = app.graph.model.graph.nodes.get(node) else { return Vec::new() };
    let (id, label) = (record.id.clone(), record.label.clone());
    let (kind, target) = id.split_once(':').unwrap_or((id.as_str(), ""));
    match kind {
        "note" => app.open_note(target),
        "tag" => {
            let mut commands = Vec::new();
            while *shell::top(app) != Page::List {
                commands.extend(shell::back(app));
            }
            if app.list.mode != crate::screens::list::ListMode::Notes {
                crate::screens::list::set_mode(app, crate::screens::list::ListMode::Notes);
            }
            commands.extend(crate::screens::list::set_filter(app, &format!("tag:{target}")));
            crate::screens::list::commit_filter(app);
            commands
        }
        "missing" => {
            toast::info(app, &format!("“{label}” does not exist yet (the graph is view only)"));
            Vec::new()
        }
        "hnote" => crate::hnotes::open(app, target),
        "file" if app.attach.file(target).is_some() => crate::attach::viewer::open_file(app, target),
        _ => {
            toast::info(app, CANNOT_OPEN);
            Vec::new()
        }
    }
}

/// Enter: opens the node the keyboard is on, else the one under the pointer.
pub fn open_focused(app: &mut App) -> Vec<Command> {
    match app.graph.focused_node().or_else(|| app.graph.lit()) {
        Some(node) => open_node(app, node),
        None => Vec::new(),
    }
}

/// What the graph gets besides the notes (phase 9): the stored files always (their nodes show
/// with `attachments = true`), the handwritten notes and the authored links, as the desktop
/// asks for them in the "everything" scope.
fn extra_inputs(app: &App) -> worker::Extra {
    let server = app.sync.server.clone();
    let files = app
        .attach
        .files
        .iter()
        .map(|file| {
            let url = raven_core::attachments::stable_file_url(&server, &file.id);
            (file.id.clone(), file.name.clone(), url)
        })
        .collect();
    if app.graph.settings.scope != Scope::All {
        return worker::Extra { files, ..worker::Extra::default() };
    }
    let hnotes = app.hnotes.listed().iter().map(|h| (h.id.clone(), h.label().to_owned())).collect();
    let links = app
        .links
        .all
        .iter()
        .flatten()
        .map(|link| raven_core::graph::EntityLink {
            entity_a_type: link.entity_a_type.clone(),
            entity_a_id: link.entity_a_id.clone(),
            entity_b_type: link.entity_b_type.clone(),
            entity_b_id: link.entity_b_id.clone(),
        })
        .collect();
    worker::Extra { files, hnotes, links }
}

/// The handwritten notes changed (phase 9): the graph is built again with them.
pub fn hnotes_changed(app: &mut App) {
    app.graph.dirty = true;
}

/// The stored files changed (phase 9): the graph is built again with them.
pub fn files_changed(app: &mut App) {
    app.graph.dirty = true;
}

/// The authored links (`/api/links`) changed (phase 9): the graph is built again with them.
pub fn links_changed(app: &mut App) {
    app.graph.dirty = true;
}
