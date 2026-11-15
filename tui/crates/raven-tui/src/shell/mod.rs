//! The workspace shell (phase 5): tabs, history and the split pane on the ported workspace
//! model (`raven_core::workspace`), the ribbon's view, popups, toasts, pane sizes and where
//! each note was left.
//!
//! `App::note` stays what every editor command works on: it is the note of the pane that has
//! the keyboard. The other pane's note waits in [`State::other`]; giving it the keyboard swaps
//! the two ([`focus_pane`]), so nothing that edits `App::note` needs to know about panes.
//! `app.rs` calls in here at a few fixed points (layout, the end of `update`, a new note list,
//! the pointer); everything else is this module's own.

pub mod help;
pub mod layout;
pub mod menu;
pub mod overlay;
pub mod palette;
pub mod toast;

use std::collections::BTreeMap;
use std::sync::Arc;

use raven_core::Note;
use raven_core::editor::{Selection, UndoHistory};
use raven_core::workspace::{self, Direction, Side, TabKind, Workspace};
use raven_store::State as Saved;
use raven_store::state::keys;
use serde_json::{Value, json};

use crate::app::App;
use crate::event::{Command, StoreEvent, StoreRequest};
use crate::screens::note::Open;
use crate::screens::{self, EXPLORER, FIND, NOTE, POPUP, ScreenId};

pub use menu::{Menu, MenuKind};
pub use palette::Palette;
pub use toast::{Toast, ToastKind};

/// The explorer's width in columns (S9: the desktop's 220–480 px).
pub const EXPLORER_MIN: u16 = 24;
pub const EXPLORER_MAX: u16 = 56;
/// The split pane's share of the note area, in percent.
pub const SPLIT_MIN: u16 = 25;
pub const SPLIT_MAX: u16 = 75;
/// One column is about this many of the desktop's pixels: what `twozero.notes.filesWidth` holds.
const COLUMN_PX: u16 = 9;

/// The ribbon's views (S2, `VIEW_TABS` of `AppSidebar.svelte`).
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub enum View {
    #[default]
    Notes,
    Hnotes,
    Graph,
    Settings,
}

impl View {
    pub const ALL: [View; 4] = [View::Notes, View::Hnotes, View::Graph, View::Settings];

    pub const fn label(self) -> &'static str {
        match self {
            View::Notes => "notes",
            View::Hnotes => "handwritten",
            View::Graph => "graph",
            View::Settings => "settings",
        }
    }
}

/// The wall clock, for the explorer's date groups. The app's own clock is monotonic; this says
/// where its zero is and how local time differs from UTC.
#[derive(Clone, Copy, Debug)]
pub struct Clock {
    /// Unix milliseconds when the app clock read zero.
    pub wall_base: i64,
    /// Milliseconds to add to a UTC instant for the wall clock then.
    pub zone: fn(i64) -> i64,
}

impl Default for Clock {
    fn default() -> Self {
        Self { wall_base: 0, zone: |_| 0 }
    }
}

impl Clock {
    /// The system's clock and zone, read when the app starts.
    pub fn system(wall_base: i64) -> Self {
        Self { wall_base, zone: system_offset_ms }
    }
}

fn system_offset_ms(utc_ms: i64) -> i64 {
    use chrono::{Offset as _, TimeZone as _};
    chrono::Local
        .timestamp_millis_opt(utc_ms)
        .single()
        .map_or(0, |at| i64::from(at.offset().fix().local_minus_utc()) * 1000)
}

/// Where a note was left (W10): the desktop's `EditorPosition`. Offsets are characters and
/// `scroll_top` is the line at the top of the pane — a terminal has no pixels.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Position {
    pub anchor: usize,
    pub head: usize,
    pub scroll_top: usize,
}

/// What the pointer is dragging.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Drag {
    /// The explorer's right edge.
    Explorer,
    /// The border between the two panes.
    Split,
    /// A tab; `moved` once the pointer has left the cell it was pressed on.
    Tab { id: String, from: (u16, u16), moved: bool },
}

pub enum Popup {
    /// The quick switcher (W11).
    Switcher(Palette),
    /// The spotlight (S4).
    Spotlight(Palette),
    Menu(Menu),
    /// The key overlay (S13); `scroll` is its first shown line.
    Help {
        scroll: usize,
    },
    /// The link picker (H3, phase 9).
    LinkPicker(crate::links::Picker),
}

#[derive(Default)]
pub struct State {
    /// Tabs and history (W1, W3). The active tab is the main pane's.
    pub workspace: Workspace,
    /// The workspace as `state.json` has it.
    saved_workspace: Workspace,
    /// The note in the second pane (W5). Never the active tab's note.
    pub split: Option<String>,
    /// The editor of the pane that does not have the keyboard.
    pub other: Option<Open>,
    /// The keyboard is in the split pane: `App::note` is its note and `other` the main pane's.
    pub in_split: bool,
    /// The split pane's share of the width; 50 until it is dragged, as on the desktop.
    pub split_percent: Option<u16>,
    /// The explorer's width, once the user has set one.
    pub explorer_width: Option<u16>,
    pub view: View,
    /// The notes in the trash (X8).
    pub trash: Arc<Vec<Note>>,
    pub popup: Option<Popup>,
    /// Where the keyboard goes back to when the popup closes.
    return_focus: Option<ScreenId>,
    pub toasts: Vec<Toast>,
    pub positions: BTreeMap<String, Position>,
    positions_dirty: bool,
    /// The undo history of each open tab whose note is in no pane (W1): a tab switched away
    /// from and back keeps its undo and redo, as a desktop tab keeps its editor state. Dropped
    /// when the tab closes; never written to disk (the desktop's is not either).
    pub histories: BTreeMap<String, UndoHistory>,
    pub clock: Clock,
    /// The note list could not be read (S7): the explorer shows this with "try again".
    pub load_error: Option<String>,
    pub drag: Option<Drag>,
    /// The first tab the strip shows when they do not all fit.
    pub tab_offset: usize,
}

// --- launch ----------------------------------------------------------------------------------

/// Takes what `state.json` holds for the shell. The tabs open once the notes have arrived.
pub fn restore(app: &mut App, settings: &Saved) {
    let raw = settings.get(keys::NOTES_WORKSPACE).map(Value::to_string);
    app.shell.workspace = workspace::parse_workspace(raw.as_deref());
    app.shell.saved_workspace = app.shell.workspace.clone();
    app.shell.explorer_width = settings.get(keys::NOTES_FILES_WIDTH).and_then(width_from_setting);
    if let Some(Value::Object(entries)) = settings.get(keys::NOTES_POSITIONS) {
        let number = |value: &Value, key: &str| value.get(key).and_then(Value::as_u64).map(|n| n as usize);
        app.shell.positions = entries
            .iter()
            .filter_map(|(id, value)| {
                let position = Position {
                    anchor: number(value, "anchor")?,
                    head: number(value, "head")?,
                    scroll_top: number(value, "scrollTop").unwrap_or(0),
                };
                Some((id.clone(), position))
            })
            .collect();
    }
    // Phase 7: the graph's settings and saved views.
    crate::graph::restore(app, settings);
    // Phase 9: the handwritten list's order.
    crate::hnotes::restore(app, settings);
}

/// The desktop writes the width as a string of pixels; a number is read too.
fn width_from_setting(value: &Value) -> Option<u16> {
    let px = match value {
        Value::String(text) => text.trim().parse::<f64>().ok()?,
        other => other.as_f64()?,
    };
    (px.is_finite() && px > 0.0)
        .then(|| ((px / f64::from(COLUMN_PX)).round() as u16).clamp(EXPLORER_MIN, EXPLORER_MAX))
}

fn positions_setting(positions: &BTreeMap<String, Position>) -> Value {
    Value::Object(
        positions
            .iter()
            .map(|(id, at)| {
                (id.clone(), json!({ "anchor": at.anchor, "head": at.head, "scrollTop": at.scroll_top }))
            })
            .collect(),
    )
}

// --- the hooks `app.rs` calls ------------------------------------------------------------------

/// The end of every `App::update`: expired toasts go, and what changed in the shell's stored
/// state is written. Anything added goes before a `Quit`, which ends the run.
pub fn after_update(app: &mut App, commands: &mut Vec<Command>) {
    // A popup has the keyboard or it is closed: a command that took the focus elsewhere
    // (a new note from under the quick switcher) ends it.
    if app.shell.popup.is_some() && app.focus != POPUP {
        let focus = app.focus;
        close_popup(app);
        app.focus = focus;
    }
    let now = app.now;
    let before = app.shell.toasts.len();
    app.shell.toasts.retain(|toast| toast.until > now);
    if app.shell.toasts.len() != before {
        app.request_draw();
    }
    if app.quitting {
        remember_position(app);
        if let Some(open) = app.shell.other.take() {
            remember(&mut app.shell, &open);
            app.shell.other = Some(open);
        }
    }
    let mut extra = Vec::new();
    if app.shell.workspace != app.shell.saved_workspace {
        app.shell.saved_workspace = app.shell.workspace.clone();
        let value = serde_json::to_value(&app.shell.workspace).unwrap_or(Value::Null);
        extra.push(Command::SaveSetting { key: keys::NOTES_WORKSPACE, value });
    }
    if std::mem::take(&mut app.shell.positions_dirty) {
        let value = positions_setting(&app.shell.positions);
        extra.push(Command::SaveSetting { key: keys::NOTES_POSITIONS, value });
    }
    if !extra.is_empty() {
        let at = commands.iter().position(|command| *command == Command::Quit).unwrap_or(commands.len());
        commands.splice(at..at, extra);
    }
}

/// When the shell next needs a tick: the first toast to expire.
pub fn next_deadline(app: &App) -> Option<u64> {
    app.shell.toasts.iter().map(|toast| toast.until).min()
}

/// A store event, before the app handles it: the pane without the keyboard hears about its
/// saves too, and a list that cannot be read becomes the error view.
pub fn store_event(app: &mut App, event: &StoreEvent) {
    match event {
        StoreEvent::Saved { id, seq } => {
            if let Some(open) = &mut app.shell.other
                && open.id == *id
                && let Some((sent, revision)) = open.in_flight
                && sent == *seq
            {
                open.saved_revision = revision;
                open.in_flight = None;
            }
        }
        StoreEvent::SaveFailed { id, seq, .. } => {
            if let Some(open) = &mut app.shell.other
                && open.id == *id
                && open.in_flight.is_some_and(|(sent, _)| sent == *seq)
            {
                open.in_flight = None;
            }
        }
        StoreEvent::Failed(error) => {
            if app.loaded {
                toast::error(app, error);
            } else {
                app.shell.load_error = Some(error.clone());
            }
        }
        StoreEvent::Notes(_) => app.shell.load_error = None,
        _ => {}
    }
}

/// The trash changed.
pub fn set_trash(app: &mut App, notes: Arc<Vec<Note>>) {
    app.shell.trash = notes;
    screens::explorer::rebuild(app, None, false);
}

/// A new note list has been taken: tabs of notes that are gone close, and the panes follow.
pub fn notes_changed(app: &mut App) -> Vec<Command> {
    let exists = |app: &App, id: &str| app.notes.iter().any(|note| note.id == id);
    let gone: Vec<String> = app
        .shell
        .workspace
        .tabs
        .iter()
        .filter(|tab| workspace::tab_kind(tab) == TabKind::Note && !exists(app, tab))
        .cloned()
        .collect();
    for id in gone {
        app.shell.workspace = workspace::close_note(&app.shell.workspace, &id);
        app.shell.positions_dirty |= app.shell.positions.remove(&id).is_some();
    }
    // The other pane's note follows its stored title and text, as the focused one does.
    let mut other = app.shell.other.take();
    if let Some(open) = &mut other {
        match app.notes.iter().find(|note| note.id == open.id) {
            Some(note) => {
                open.title.clone_from(&note.title);
                let settled = open.dirty_at.is_none() && open.in_flight.is_none() && !open.is_unsaved();
                if settled && open.editor.text() != note.content {
                    let mode = open.editor.mode();
                    *open = Open::new(note);
                    open.editor.set_mode(mode);
                }
            }
            None => other = None,
        }
    }
    app.shell.other = other;
    reconcile(app, false)
}

// --- panes -------------------------------------------------------------------------------------

/// The note the main pane should show: the active tab's, when it is a note that exists.
fn active_note(app: &App) -> Option<String> {
    let id = app.shell.workspace.active.as_deref().filter(|id| !id.is_empty())?;
    if workspace::tab_kind(id) != TabKind::Note {
        return None;
    }
    let open_here = |open: &Option<Open>| open.as_ref().is_some_and(|open| open.id == id);
    // A note the store has just made is open before the list that holds it arrives.
    let known =
        app.notes.iter().any(|note| note.id == id) || open_here(&app.note) || open_here(&app.shell.other);
    known.then(|| id.to_owned())
}

/// A fresh editor for a listed note, in its mode and where it was left.
fn make_open(app: &mut App, id: &str) -> Option<Open> {
    let note = app.notes.iter().find(|note| note.id == id)?;
    let mut open = Open::new(note);
    open.editor.set_mode(app.modes.get(id).copied().unwrap_or_default());
    // Undo carries on where the note was left, when its text is still what it was then.
    if let Some(history) = app.shell.histories.remove(id) {
        open.editor.adopt_history(history);
    }
    Some(open)
}

/// A note leaves its pane: its undo history is kept for when its tab is shown again.
/// A note with nothing to undo copies nothing (copying its text on every open measurably
/// fragmented the heap: the 5 000-note memory budget read ~89 MB instead of ~64 MB).
pub fn park(shell: &mut State, open: &mut Open) {
    if open.editor.has_history() {
        shell.histories.insert(open.id.clone(), open.editor.take_history());
    } else if !shell.histories.is_empty() {
        shell.histories.remove(&open.id);
    }
}

/// Histories of notes that are no longer a tab (or the split pane's note) go.
fn prune_histories(app: &mut App) {
    // Nothing kept, nothing to do.
    if app.shell.histories.is_empty() {
        return;
    }
    let shell = &mut app.shell;
    let tabs = &shell.workspace.tabs;
    let split = shell.split.as_deref();
    shell.histories.retain(|id, _| tabs.iter().any(|tab| tab == id) || split == Some(id.as_str()));
}

fn remember(shell: &mut State, open: &Open) {
    let selection = open.editor.selection();
    let position =
        Position { anchor: selection.anchor, head: selection.head, scroll_top: open.editor.scroll_line() };
    if shell.positions.get(&open.id) != Some(&position) {
        shell.positions.insert(open.id.clone(), position);
        shell.positions_dirty = true;
    }
}

/// Notes where the focused pane's note is (W10), before it is left.
pub fn remember_position(app: &mut App) {
    if let Some(open) = app.note.take() {
        remember(&mut app.shell, &open);
        app.note = Some(open);
    }
}

/// Puts the focused pane's note back where it was left. The pane's size must be known first.
pub fn restore_position(app: &mut App) {
    let Some(open) = &mut app.note else { return };
    if let Some(at) = app.shell.positions.get(&open.id) {
        open.editor.set_selection(Selection { anchor: at.anchor, head: at.head });
        open.editor.set_scroll_line(at.scroll_top);
    }
}

/// Gives the keyboard to the main pane (`split: false`) or the split pane. The pane that loses
/// it is saved first.
pub fn focus_pane(app: &mut App, split: bool) -> Vec<Command> {
    if app.shell.in_split == split || (split && app.shell.split.is_none()) {
        return Vec::new();
    }
    let commands = app.flush_draft();
    std::mem::swap(&mut app.note, &mut app.shell.other);
    app.shell.in_split = split;
    if app.focus == FIND {
        app.focus = NOTE;
    }
    app.sync_viewport();
    commands
}

/// Makes the panes show what the workspace says: the main pane the active tab, the split pane
/// its note while that differs from the active one. `take_focus` puts the keyboard in the main
/// pane's note.
pub fn reconcile(app: &mut App, take_focus: bool) -> Vec<Command> {
    let mut commands = Vec::new();
    let active = active_note(app);
    let main_id = |app: &App| {
        let open = if app.shell.in_split { &app.shell.other } else { &app.note };
        open.as_ref().map(|open| open.id.clone())
    };
    if main_id(app) != active {
        commands.extend(focus_pane(app, false));
        commands.extend(app.flush_draft());
        remember_position(app);
        if let Some(open) = app.note.as_mut() {
            park(&mut app.shell, open);
        }
        app.note = active.as_deref().and_then(|id| make_open(app, id));
        app.sync_viewport();
        restore_position(app);
        if app.note.is_some() {
            app.notice = None;
        }
    }
    // The split pane never shows the main pane's note, or one that is gone.
    let listed = |app: &App, id: &String| app.notes.iter().any(|note| note.id == *id);
    let keeps = app.shell.split.as_ref().is_some_and(|id| Some(id) != active.as_ref() && listed(app, id));
    if !keeps && app.shell.split.is_some() {
        // With the keyboard in the main pane, `other` is the split's editor.
        commands.extend(focus_pane(app, false));
        if let Some(mut open) = app.shell.other.take() {
            remember(&mut app.shell, &open);
            park(&mut app.shell, &mut open);
        }
        app.shell.split = None;
    }
    match app.shell.split.clone() {
        Some(id) => {
            let shown = if app.shell.in_split { &app.note } else { &app.shell.other };
            if shown.as_ref().is_none_or(|open| open.id != id) {
                commands.extend(focus_pane(app, false));
                if let Some(mut open) = app.shell.other.take() {
                    remember(&mut app.shell, &open);
                    park(&mut app.shell, &mut open);
                }
                let mut open = make_open(app, &id);
                if let (Some(open), Some(at)) = (&mut open, app.shell.positions.get(&id)) {
                    open.editor.set_selection(Selection { anchor: at.anchor, head: at.head });
                    open.editor.set_scroll_line(at.scroll_top);
                }
                app.shell.other = open;
            }
        }
        None => app.shell.other = None,
    }
    // The rail follows the active tab's kind.
    match app.shell.workspace.active.as_deref().map(workspace::tab_kind) {
        Some(TabKind::Graph) => app.shell.view = View::Graph,
        Some(TabKind::Note) if app.shell.view == View::Graph => app.shell.view = View::Notes,
        _ => {}
    }
    prune_histories(app);
    if take_focus && app.note.is_some() {
        app.set_focus(NOTE);
    } else if app.note.is_none() && (app.focus == NOTE || app.focus == FIND) {
        app.focus = if app.layout().explorer.is_some() { EXPLORER } else { NOTE };
    }
    commands
}

/// Replaces the workspace and brings the panes in line.
pub fn set_workspace(app: &mut App, next: Workspace, take_focus: bool) -> Vec<Command> {
    app.shell.workspace = next;
    reconcile(app, take_focus)
}

/// Opens a note in the main pane, as a tab (`navigate` in `NoteScreen.svelte`).
pub fn open(app: &mut App, id: &str) -> Vec<Command> {
    let next = workspace::open_note(&app.shell.workspace, id);
    let mut commands = set_workspace(app, next, true);
    if app.shell.in_split && app.shell.workspace.active.as_deref() == Some(id) {
        commands.extend(focus_pane(app, false));
        app.set_focus(NOTE);
    }
    commands
}

/// `App::show` is about to put a note in the main pane: the keyboard goes there and the note
/// it replaces is remembered. (The caller has saved it.)
pub fn before_show(app: &mut App) {
    if app.shell.in_split {
        std::mem::swap(&mut app.note, &mut app.shell.other);
        app.shell.in_split = false;
    }
    remember_position(app);
    if let Some(open) = app.note.as_mut() {
        park(&mut app.shell, open);
    }
}

/// `App::show` has put a note in the main pane: it becomes the active tab.
pub fn after_show(app: &mut App) {
    let Some(id) = app.note.as_ref().map(|open| open.id.clone()) else { return };
    app.shell.workspace = workspace::open_note(&app.shell.workspace, &id);
    restore_position(app);
    if app.shell.split.as_deref() == Some(id.as_str()) {
        app.shell.split = None;
        app.shell.other = None;
    }
    if app.shell.view == View::Graph {
        app.shell.view = View::Notes;
    }
}

// --- tabs --------------------------------------------------------------------------------------

/// A tab's label: the note's title, or what the tab is.
pub fn tab_title(app: &App, id: &str) -> String {
    match workspace::tab_kind(id) {
        TabKind::Graph => "graph".to_owned(),
        TabKind::Hnote => crate::hnotes::title(app, workspace::tab_entity_id(id)),
        TabKind::Note => {
            let open = [&app.note, &app.shell.other].into_iter().flatten().find(|open| open.id == id);
            let title = match open {
                Some(open) => Some(open.title.as_str()),
                None => app.notes.iter().find(|note| note.id == id).map(|note| note.title.as_str()),
            };
            match title {
                Some("") | None => "untitled".to_owned(),
                Some(title) => title.to_owned(),
            }
        }
    }
}

pub fn close_tab(app: &mut App, id: &str) -> Vec<Command> {
    let next = workspace::close_note(&app.shell.workspace, id);
    let focus = app.focus == NOTE || app.focus == FIND;
    set_workspace(app, next, focus)
}

pub fn travel(app: &mut App, direction: Direction) -> Vec<Command> {
    let next = workspace::travel_note(&app.shell.workspace, direction);
    set_workspace(app, next, true)
}

/// Ctrl-Tab: the next (or previous) tab, around the ends.
pub fn cycle(app: &mut App, by: isize) -> Vec<Command> {
    let tabs = &app.shell.workspace.tabs;
    if tabs.is_empty() {
        return Vec::new();
    }
    let count = tabs.len() as isize;
    let at = app.shell.workspace.active.as_ref().and_then(|id| tabs.iter().position(|tab| tab == id));
    let at = at.map_or(0, |at| at as isize);
    let id = tabs[(at + by).rem_euclid(count) as usize].clone();
    open(app, &id)
}

/// Moves a tab one place left or right in the strip (the keyboard's tab drag, W4).
pub fn move_tab(app: &mut App, id: &str, by: isize) -> Vec<Command> {
    let tabs = &app.shell.workspace.tabs;
    let Some(at) = tabs.iter().position(|tab| tab == id) else { return Vec::new() };
    let target = at as isize + by;
    if target < 0 || target >= tabs.len() as isize {
        return Vec::new();
    }
    let target = tabs[target as usize].clone();
    let side = if by < 0 { Side::Before } else { Side::After };
    app.shell.workspace = workspace::reorder_tab(&app.shell.workspace, id, &target, side);
    Vec::new()
}

/// A tab dropped onto the editor: it opens in the split pane (`splitFromTab`).
pub fn split_tab(app: &mut App, id: &str) -> Vec<Command> {
    if workspace::tab_kind(id) != TabKind::Note {
        return Vec::new();
    }
    let (next, split) = workspace::split_from_tab(&app.shell.workspace, id, app.shell.split.as_deref());
    set_split(app, split, Some(next))
}

/// Shows `split` in the second pane (or closes it), optionally with a new workspace.
pub fn set_split(app: &mut App, split: Option<String>, workspace: Option<Workspace>) -> Vec<Command> {
    let mut commands = focus_pane(app, false);
    if app.shell.split != split
        && let Some(mut open) = app.shell.other.take()
    {
        remember(&mut app.shell, &open);
        park(&mut app.shell, &mut open);
    }
    app.shell.split = split;
    if let Some(next) = workspace {
        app.shell.workspace = next;
    }
    commands.extend(reconcile(app, false));
    commands
}

/// The note menu's "split right": the first other note opens beside this one; again closes it.
pub fn toggle_split(app: &mut App) -> Vec<Command> {
    if app.shell.split.is_some() {
        return set_split(app, None, None);
    }
    let active = app.shell.workspace.active.clone();
    let first = app.notes.iter().find(|note| Some(&note.id) != active.as_ref()).map(|note| note.id.clone());
    match first {
        Some(id) if app.notes.len() >= 2 => set_split(app, Some(id), None),
        _ => Vec::new(),
    }
}

// --- views -------------------------------------------------------------------------------------

/// The ribbon (`app.setActiveView`).
pub fn set_view(app: &mut App, view: View) -> Vec<Command> {
    match view {
        View::Notes | View::Hnotes => {
            app.shell.view = view;
            app.explorer.hidden = false;
            app.set_focus(EXPLORER);
            Vec::new()
        }
        // There is no graph sidebar: the rail's graph is the graph tab.
        View::Graph => {
            let next = workspace::open_note(&app.shell.workspace, workspace::GRAPH_TAB);
            let commands = set_workspace(app, next, false);
            app.shell.view = View::Graph;
            commands
        }
        // There is no settings screen any more (v2 V1): the button opens settings.toml.
        View::Settings => vec![Command::EditSettings],
    }
}

/// The view the ribbon marks.
pub fn current_view(app: &App) -> View {
    app.shell.view
}

// --- popups ------------------------------------------------------------------------------------

pub fn open_popup(app: &mut App, popup: Popup) {
    if app.shell.popup.is_none() {
        app.shell.return_focus = Some(app.focus);
    }
    let menu = matches!(popup, Popup::Menu(_));
    app.shell.popup = Some(popup);
    app.set_focus(POPUP);
    // Rows do not move under an open menu (`hold` in `NotesList.svelte`).
    if menu && !app.explorer.hold {
        app.explorer.hold = true;
        screens::explorer::rebuild(app, None, false);
    }
}

pub fn close_popup(app: &mut App) {
    if app.shell.popup.take().is_none() {
        return;
    }
    if app.explorer.hold {
        app.explorer.hold = false;
        screens::explorer::rebuild(app, None, false);
    }
    let back = app.shell.return_focus.take().unwrap_or(EXPLORER);
    for screen in [back, NOTE, EXPLORER] {
        app.set_focus(screen);
        if app.focus != POPUP {
            return;
        }
    }
    app.focus = NOTE;
}

/// Whether an answer from the index thread changes what is on screen.
pub fn wants_index(app: &App) -> bool {
    matches!(app.shell.popup, Some(Popup::Switcher(_)))
}

// --- sizes -------------------------------------------------------------------------------------

/// Sets the explorer's width in columns and keeps it (`twozero.notes.filesWidth`, in pixels).
pub fn set_explorer_width(app: &mut App, columns: u16) -> Vec<Command> {
    let columns = columns.clamp(EXPLORER_MIN, EXPLORER_MAX);
    if app.layout().explorer.is_some_and(|area| area.width == columns) {
        return Vec::new();
    }
    app.shell.explorer_width = Some(columns);
    app.sync_viewport();
    vec![Command::SaveSetting {
        key: keys::NOTES_FILES_WIDTH,
        value: Value::from((columns * COLUMN_PX).to_string()),
    }]
}

pub fn set_split_percent(app: &mut App, percent: u16) {
    app.shell.split_percent = Some(percent.clamp(SPLIT_MIN, SPLIT_MAX));
    app.sync_viewport();
}

/// Ctrl-Shift-←/→: the explorer's edge while the list has the keyboard, the split's otherwise.
pub fn resize(app: &mut App, by: i16) -> Vec<Command> {
    if app.focus == EXPLORER {
        let Some(area) = app.layout().explorer else { return Vec::new() };
        return set_explorer_width(app, area.width.saturating_add_signed(by * 2));
    }
    if app.shell.split.is_some() {
        // The border moves with the arrow: right gives the main pane more.
        let percent = app.shell.split_percent.unwrap_or(50);
        set_split_percent(app, percent.saturating_add_signed(-by * 5));
    }
    Vec::new()
}

// --- row actions (X7, X8) ------------------------------------------------------------------------

pub fn bookmark(id: &str, on: bool) -> Vec<Command> {
    vec![Command::Store(StoreRequest::Bookmark { id: id.to_owned(), on })]
}

/// Moves a note to the trash. Its tab closes first, which saves it.
pub fn trash(app: &mut App, id: &str) -> Vec<Command> {
    let mut commands = Vec::new();
    if app.shell.split.as_deref() == Some(id) {
        commands.extend(set_split(app, None, None));
    }
    if app.shell.workspace.tabs.iter().any(|tab| tab == id) {
        commands.extend(close_tab(app, id));
    }
    commands.push(Command::Store(StoreRequest::Trash { id: id.to_owned() }));
    commands
}
