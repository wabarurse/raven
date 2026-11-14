//! The graph (plan §6 P7, inventory G2–G17): the graph tab, its canvas and its settings pane.
//!
//! - [`sim`]: the force simulation — d3's forces and `raven_core`'s cohesion over flat arrays.
//! - [`worker`]: the graph thread. It builds the model (`raven_core::graph::build_graph`) and
//!   steps the simulation; this thread only draws the positions it was last sent.
//! - [`canvas`]: braille links, glyph nodes, names; the viewport.
//! - [`pane`]: the settings pane — search, scope, local graph, filters, groups, display,
//!   forces, saved views (`GraphPane.svelte`'s options).
//! - [`screen`]: the screen registry entries, the header and footer, the pointer.
//!
//! This file is the state and what changes it: the settings and saved views as the desktop
//! stores them (`twozero.graph.settings`, `twozero.saved-graphs`), the view, the focus, and
//! what a node does when it is opened.

pub mod canvas;
pub mod pane;
pub mod screen;
pub mod sim;
pub mod worker;

use std::sync::Arc;

use ratatui::layout::Rect;
use raven_core::graph::{GraphSettings, SavedGraph, Scope, normalize_graph_settings, parse_graph_views};
use raven_core::knowledge::NoteIndex;
use raven_core::share_links::{self, ToastKind as LinkToast};
use raven_core::workspace::{self, TabKind};
use raven_store::Settings;
use raven_store::settings::keys;
use serde_json::{Value, json};

use self::canvas::{Canvas, DOTS_X, DOTS_Y, Viewport};
use self::worker::{GraphEvent, GraphRequest, Model};
use crate::app::App;
use crate::event::{Command, StoreRequest};
use crate::screens::{EXPLORER, GRAPH, GRAPH_PANE, NOTE, POPUP};
use crate::shell::{self, View, toast};

/// `GraphPane.svelte`'s empty states.
pub const NO_MATCH: &str = "no notes match these graph filters.";
pub const NO_LINKS: &str = "no linked items yet. link items to see them in the graph.";
/// What a new saved view is called until it is renamed.
pub const UNTITLED_GRAPH: &str = "untitled graph";
/// Said when a node's kind has no screen yet (handwritten notes, attachments).
pub const CANNOT_OPEN: &str = "this item cannot be opened in this build yet.";
/// One press of an arrow pans this many columns (twice as many dots as a row is tall).
const PAN_COLUMNS: f32 = 4.0;
const PAN_ROWS: f32 = 2.0;
/// One press of `+` or `-`, and one notch of the wheel.
const ZOOM_KEY: f32 = 1.25;
const ZOOM_WHEEL: f32 = 1.15;
/// The settings pane's width, when the tab is wide enough for it beside the canvas.
const PANE_WIDTH: u16 = 40;

/// What the pointer is dragging on the canvas.
#[derive(Clone, Debug, PartialEq)]
pub enum Drag {
    /// The background: the view follows. `origin` is the view when the press landed.
    Pan { from: (u16, u16), origin: Viewport },
    /// A node (G8). `moved` once the pointer has left the cell it was pressed on.
    Node { node: usize, from: (u16, u16), moved: bool },
}

pub struct State {
    /// The settings in force (`twozero.graph.settings`).
    pub settings: GraphSettings,
    stored_settings: Option<GraphSettings>,
    /// The saved views (`twozero.saved-graphs`).
    pub views: Vec<SavedGraph>,
    stored_views: Vec<SavedGraph>,
    /// The saved view being edited: changes to the settings are kept in it too.
    pub active_view: Option<String>,
    /// The model the graph thread last built, and where its nodes are.
    pub model: Arc<Model>,
    pub xs: Arc<[f32]>,
    pub ys: Arc<[f32]>,
    /// A model has arrived since the tab was first shown (so "no linked items" is true).
    pub built: bool,
    /// The layout is still moving: frames are arriving.
    pub settling: bool,
    /// Counts the loads sent, so a frame of an older graph is dropped.
    generation: u64,
    /// The index the last load was made from.
    sent: Option<Arc<NoteIndex>>,
    /// The settings changed since the last load.
    dirty: bool,
    /// The next load reheats the layout and the view fits again (recentre, a saved view).
    reset: bool,
    /// The graph thread is stepping for this tab (it is paused while the tab is hidden).
    live: bool,
    /// The graph tab is the active tab.
    shown: bool,
    pub view: Viewport,
    /// The view fits the layout when the next frame arrives.
    fit_pending: bool,
    /// The view has not been moved by hand since it last fitted: it follows the layout while
    /// that moves, and the canvas when that changes size.
    pub(crate) follow: bool,
    /// The node the keyboard is on (Tab, Shift-arrows), by id so it survives a rebuild.
    pub focused: Option<String>,
    /// The node under the pointer.
    pub hovered: Option<String>,
    pub drag: Option<Drag>,
    pub canvas: Canvas,
    pub pane: pane::State,
    /// Counts the saved views made in this run, for their ids.
    made: u64,
}

impl Default for State {
    fn default() -> Self {
        Self {
            settings: GraphSettings::default(),
            stored_settings: None,
            views: Vec::new(),
            stored_views: Vec::new(),
            active_view: None,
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
            canvas: Canvas::default(),
            pane: pane::State::default(),
            made: 0,
        }
    }
}

impl State {
    /// The node that is lit: the one under the pointer, else the one the keyboard is on (G6).
    pub fn lit(&self) -> Option<usize> {
        let id = self.hovered.as_deref().or(self.focused.as_deref())?;
        self.model.position(id)
    }

    /// The loads sent so far.
    pub fn generation(&self) -> u64 {
        self.generation
    }

    /// `local graph` or `graph view`, as the desktop's breadcrumb says.
    pub fn title(&self) -> &'static str {
        if self.settings.focus.is_empty() { "graph view" } else { "local graph" }
    }
}

// --- launch and storage ------------------------------------------------------------------------

/// Takes what `settings.json` holds for the graph.
pub fn restore(app: &mut App, settings: &Settings) {
    let stored = settings.get(keys::GRAPH_SETTINGS);
    app.graph.settings = normalize_graph_settings(stored.unwrap_or(&Value::Null));
    // What is stored may be older or hand-edited; it is written again only when it changes.
    app.graph.stored_settings = stored.map(|_| app.graph.settings.clone());
    let raw = settings.get(keys::SAVED_GRAPHS).map(Value::to_string);
    app.graph.views = parse_graph_views(raw.as_deref());
    app.graph.stored_views = app.graph.views.clone();
}

/// The graph tab is the active tab.
pub fn is_shown(app: &App) -> bool {
    app.shell
        .workspace
        .active
        .as_deref()
        .is_some_and(|id| !id.is_empty() && workspace::tab_kind(id) == TabKind::Graph)
}

/// The end of every `App::update`: the graph thread hears what changed while the tab is
/// shown and is paused while it is not, the keyboard follows the tab, and changed settings and
/// saved views are written. Anything added goes before a `Quit`.
pub fn after_update(app: &mut App, commands: &mut Vec<Command>) {
    let mut extra = Vec::new();
    let shown = is_shown(app) && !app.quitting;
    if shown != app.graph.shown {
        app.graph.shown = shown;
        if shown {
            if app.focus != POPUP && app.full_screen.is_none() {
                extra.extend(shell::focus_pane(app, false));
                app.set_focus(GRAPH);
            }
        } else {
            app.graph.drag = None;
            app.graph.hovered = None;
            if app.focus == GRAPH || app.focus == GRAPH_PANE {
                app.focus =
                    if app.note.is_some() || app.layout().explorer.is_none() { NOTE } else { EXPLORER };
            }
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
    let state = &mut app.graph;
    if state.stored_settings.as_ref() != Some(&state.settings)
        && (state.stored_settings.is_some() || state.settings != GraphSettings::default())
    {
        state.stored_settings = Some(state.settings.clone());
        let value = serde_json::to_value(&state.settings).unwrap_or(Value::Null);
        extra.push(Command::SaveSetting { key: keys::GRAPH_SETTINGS, value });
    }
    if state.stored_views != state.views {
        state.stored_views = state.views.clone();
        let value = serde_json::to_value(&state.views).unwrap_or_else(|_| json!([]));
        extra.push(Command::SaveSetting { key: keys::SAVED_GRAPHS, value });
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
            for id in [&mut state.focused, &mut state.hovered] {
                if id.as_deref().is_some_and(|id| state.model.position(id).is_none()) {
                    *id = None;
                }
            }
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

// --- settings ----------------------------------------------------------------------------------

/// `patch` in `GraphPane.svelte`: changes the settings in force and, when a saved view is
/// being edited, that view's too.
pub fn patch(app: &mut App, change: impl FnOnce(&mut GraphSettings)) {
    let state = &mut app.graph;
    let before = state.settings.clone();
    change(&mut state.settings);
    if state.settings == before {
        return;
    }
    state.dirty = true;
    if let Some(view) =
        state.active_view.as_ref().and_then(|id| state.views.iter_mut().find(|view| view.id == *id))
    {
        view.settings = state.settings.clone();
    }
}

/// Reheats the layout and fits the view again: the header's "recenter" (`resetToken++`).
pub fn recenter(app: &mut App) {
    let state = &mut app.graph;
    state.reset = true;
    state.fit_pending = true;
    state.follow = true;
    fit(app);
}

/// The note menu's "local graph": the graph around the open note (`openGraph` in
/// `NoteScreen.svelte`).
pub fn local(app: &mut App) -> Vec<Command> {
    let Some(id) = app.note.as_ref().map(|open| open.id.clone()) else { return Vec::new() };
    patch(app, |settings| {
        settings.scope = Scope::Notes;
        settings.focus = format!("note:{id}");
        settings.orphans = true;
        settings.query.clear();
    });
    app.graph.reset = true;
    app.graph.fit_pending = true;
    app.graph.focused = Some(format!("note:{id}"));
    shell::set_view(app, View::Graph)
}

/// A saved view's id. The desktop uses `crypto.randomUUID()`; this is shaped like one and made
/// from the clock and a counter, which is as unique as a list of views on one device needs.
fn view_id(app: &mut App) -> String {
    app.graph.made += 1;
    let mut seed = (app.shell.clock.wall_base as u64).wrapping_add(app.now)
        ^ app.graph.made.wrapping_mul(0x9e37_79b9_7f4a_7c15);
    let mut next = || {
        // splitmix64
        seed = seed.wrapping_add(0x9e37_79b9_7f4a_7c15);
        let mut z = seed;
        z = (z ^ (z >> 30)).wrapping_mul(0xbf58_476d_1ce4_e5b9);
        z = (z ^ (z >> 27)).wrapping_mul(0x94d0_49bb_1331_11eb);
        z ^ (z >> 31)
    };
    let (a, b) = (next(), next());
    format!(
        "{:08x}-{:04x}-4{:03x}-{:04x}-{:012x}",
        a >> 32,
        (a >> 16) & 0xffff,
        a & 0xfff,
        0x8000 | (b >> 48) & 0x3fff,
        b & 0xffff_ffff_ffff
    )
}

/// "new graph": the settings in force become a saved view, which is then the one being edited.
pub fn new_view(app: &mut App) {
    let id = view_id(app);
    let settings = app.graph.settings.clone();
    app.graph.views.push(SavedGraph { id: id.clone(), name: UNTITLED_GRAPH.to_owned(), settings });
    app.graph.active_view = Some(id);
}

/// "open saved view".
pub fn open_view(app: &mut App, at: usize) {
    let Some(view) = app.graph.views.get(at).cloned() else { return };
    app.graph.active_view = Some(view.id);
    if app.graph.settings != view.settings {
        app.graph.settings = view.settings;
        app.graph.dirty = true;
    }
    recenter(app);
}

pub fn remove_view(app: &mut App, at: usize) {
    if at >= app.graph.views.len() {
        return;
    }
    let view = app.graph.views.remove(at);
    if app.graph.active_view.as_deref() == Some(view.id.as_str()) {
        app.graph.active_view = None;
    }
}

/// "restore default settings": everything but the scope goes back.
pub fn restore_defaults(app: &mut App) {
    patch(app, |settings| {
        let notes = settings.scope == Scope::Notes;
        *settings = normalize_graph_settings(
            &json!({ "scope": if notes { "notes" } else { "all" }, "orphans": notes }),
        );
    });
    recenter(app);
}

// --- the view ----------------------------------------------------------------------------------

/// Where the graph screen is, when it is on screen.
pub fn screen_area(app: &App) -> Option<Rect> {
    app.layout().regions().find(|(id, _)| *id == GRAPH).map(|(_, area)| area)
}

/// The parts of the graph screen.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Areas {
    pub header: Rect,
    pub canvas: Rect,
    pub footer: Rect,
    pub pane: Option<Rect>,
}

pub fn areas(app: &App, area: Rect) -> Areas {
    let header = Rect { height: area.height.min(1), ..area };
    let footer_rows = u16::from(area.height >= 3);
    let footer = Rect { y: area.bottom() - footer_rows, height: footer_rows, ..area };
    let body = Rect { y: area.y + header.height, height: area.height - header.height - footer_rows, ..area };
    if !app.graph.pane.open {
        return Areas { header, canvas: body, footer, pane: None };
    }
    // A narrow tab gives the pane the whole body, as the desktop's popover covers the canvas.
    let width = if body.width >= 2 * PANE_WIDTH - 10 { PANE_WIDTH } else { body.width };
    let pane = Rect { x: body.right() - width, width, ..body };
    Areas { header, canvas: Rect { width: body.width - width, ..body }, footer, pane: Some(pane) }
}

fn canvas_size(app: &App) -> Option<(u16, u16)> {
    let canvas = areas(app, screen_area(app)?).canvas;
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
    let canvas = areas(app, area).canvas;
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

/// Tab and Shift-Tab: the next node in the model's order (most links first), around the ends.
pub fn focus_step(app: &mut App, by: isize) {
    let state = &app.graph;
    let order = &state.model.order;
    if order.is_empty() {
        return;
    }
    let current = state.focused.as_deref().and_then(|id| state.model.position(id));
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
    let current =
        state.focused.as_deref().and_then(|id| state.model.position(id)).filter(|node| *node < count);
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

/// Esc: the keyboard leaves the node.
pub fn unfocus(app: &mut App) {
    app.graph.focused = None;
}

/// F6: the explorer, the graph, its settings pane or the split pane's note, and round again.
/// `None` when the graph is not on screen.
pub fn focus_next(app: &mut App) -> Option<Vec<Command>> {
    if !is_shown(app) || app.full_screen.is_some() {
        return None;
    }
    let has_split = app.shell.split.is_some() && app.layout().other.is_some();
    let has_explorer = app.layout().explorer.is_some();
    let mut commands = Vec::new();
    if app.focus == EXPLORER || app.focus == NOTE && app.shell.in_split && !has_explorer {
        commands.extend(shell::focus_pane(app, false));
        app.set_focus(GRAPH);
    } else if app.focus == GRAPH && app.graph.pane.open {
        app.set_focus(GRAPH_PANE);
    } else if (app.focus == GRAPH || app.focus == GRAPH_PANE) && has_split {
        commands.extend(shell::focus_pane(app, true));
        app.set_focus(NOTE);
    } else if has_explorer {
        app.set_focus(EXPLORER);
    } else {
        commands.extend(shell::focus_pane(app, false));
        app.set_focus(GRAPH);
    }
    Some(commands)
}

// --- nodes -------------------------------------------------------------------------------------

/// A click or Enter on a node (`open` in `GraphPane.svelte`): a tag filters by it, a target
/// that does not exist yet becomes a note, a note opens.
pub fn open_node(app: &mut App, node: usize) -> Vec<Command> {
    let Some(id) = app.graph.model.graph.nodes.get(node).map(|node| node.id.clone()) else {
        return Vec::new();
    };
    let (kind, target) = id.split_once(':').unwrap_or((id.as_str(), ""));
    match kind {
        "tag" => {
            patch(app, |settings| settings.query = format!("tag:{target}"));
            Vec::new()
        }
        "missing" => vec![Command::Store(StoreRequest::CreateTitled { title: target.to_owned() })],
        "note" => app.open_note(target),
        // Phase 9: `app.openEntity` for a handwritten note and a stored file.
        "hnote" => crate::hnotes::open(app, target),
        "file" if app.attach.file(target).is_some() => crate::attach::viewer::open_file(app, target),
        _ => {
            toast::info(app, CANNOT_OPEN);
            Vec::new()
        }
    }
}

/// Enter: opens the focused node.
pub fn open_focused(app: &mut App) -> Vec<Command> {
    match app.graph.lit() {
        Some(node) => open_node(app, node),
        None => Vec::new(),
    }
}

fn say(app: &mut App, said: Option<share_links::Toast>) {
    if let Some(said) = said {
        match said.kind {
            LinkToast::Error => toast::error(app, said.message),
            _ => toast::success(app, said.message),
        }
    }
}

/// The note a node stands for; only a note has a page to link to.
fn note_of<'a>(app: &'a App, id: &str) -> Option<&'a raven_core::Note> {
    let note_id = id.strip_prefix("note:")?;
    app.notes.iter().find(|note| note.id == note_id)
}

/// "copy link" (G15): the link to a note's local graph on the web goes on the clipboard; a
/// private note gets the explanation instead. Acts on the lit node: the one a menu was opened
/// on, the one under the pointer, the one the keyboard is on.
pub fn copy_link(app: &mut App) -> Vec<Command> {
    let id = app.graph.hovered.clone().or_else(|| app.graph.focused.clone());
    let Some((note_id, public)) =
        id.and_then(|id| note_of(app, &id).map(|note| (note.id.clone(), note.is_public)))
    else {
        return Vec::new();
    };
    let base = app.sync.server.clone();
    let mut copied = None;
    let said = share_links::copy_subgraph_link(&note_id, public, &base, |url| {
        // Without a server there is no page to link to.
        if base.is_empty() {
            return Err(());
        }
        copied = Some(url.to_owned());
        Ok(())
    });
    say(app, said);
    copied.map(Command::Copy).into_iter().collect()
}

/// A right-click or `m` on a node (`nodeMenu`): a note gets a menu with "copy link"; a tag,
/// an attachment or an unresolved target gets none.
pub fn node_menu(app: &mut App, node: usize, at: (u16, u16)) {
    let Some(id) = app.graph.model.graph.nodes.get(node).map(|node| node.id.clone()) else { return };
    if note_of(app, &id).is_none() {
        return;
    }
    // The menu acts on the focused node, whatever the pointer passes over meanwhile.
    app.graph.focused = Some(id);
    app.graph.hovered = None;
    shell::menu::open(app, shell::menu::MenuKind::GraphNode, at);
}

/// `m`: the menu of the focused node, hung from where it is drawn.
pub fn focused_menu(app: &mut App) {
    let Some(node) = app.graph.lit() else { return };
    let at = app.graph.canvas.cell_of_node(node).map_or((0, 0), |(column, row)| (column + 1, row + 1));
    node_menu(app, node, at);
}

/// "open in browser" (G16): the read-only web graph, where every note name is hidden.
pub fn open_in_browser(app: &mut App) -> Vec<Command> {
    let base = app.sync.server.clone();
    let mut opened = None;
    let said = share_links::open_graph_link(&base, |url| {
        if base.is_empty() {
            return Err(());
        }
        opened = Some(url.to_owned());
        Ok(())
    });
    say(app, said);
    opened.map(Command::OpenUrl).into_iter().collect()
}

/// What the graph gets besides the notes (phase 9): the stored files always (their nodes show
/// with the "attachments" switch), the handwritten notes and the authored links in the
/// "everything" scope, as the desktop asks for them only then.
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
    if app.graph.settings.scope != raven_core::graph::Scope::All {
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

/// The settings pane opens (with the keyboard in it) or closes.
pub fn toggle_pane(app: &mut App) {
    if app.graph.pane.open {
        close_pane(app);
    } else {
        app.graph.pane.open = true;
        pane::clamp(app);
        app.set_focus(GRAPH_PANE);
    }
}

pub fn close_pane(app: &mut App) {
    app.graph.pane.open = false;
    if app.focus == GRAPH_PANE {
        app.set_focus(GRAPH);
    }
}

/// `/`: the pane opens on its search field.
pub fn search(app: &mut App) {
    app.graph.pane.open = true;
    pane::select(app, &pane::Row::Search);
    app.set_focus(GRAPH_PANE);
}
