//! The page shell (v2 V3): one page has the screen at a time, on a back stack instead of tabs
//! (plan v2 §1). The list is the root; Enter on a note pushes the editor, `M` the graph, Enter
//! on an hnote its pages, Enter on an embed the attachment viewer. `q` / `Esc` (the editor:
//! `Esc` until V5 makes it modal) go back. The stack is at most list → graph → note → viewer.
//!
//! Every page has the same two bottom rows: the status row (mode, position, hints) and the
//! command row (`:` and `/`, messages — the toasts of v1 are its messages now, [`toast`]).
//! Over a page there can be one popup: ⌥Space search ([`palette`]) or the page's keys
//! ([`help`]).
//!
//! `App::note` is the editor page's note. It exists while the editor page is on the stack; going
//! back saves it, remembers where it was left (W10) and parks its undo history (per note, for
//! this run), so opening it again carries on.

pub mod help;
pub mod layout;
pub mod overlay;
pub mod palette;
pub mod row;
pub mod toast;

use std::collections::BTreeMap;
use std::sync::Arc;

use raven_core::Note;
use raven_core::editor::{Selection, UndoHistory};
use raven_store::State as Saved;
use raven_store::state::keys;
use serde_json::{Value, json};

use crate::app::App;
use crate::event::{Command, StoreEvent, StoreRequest};
use crate::keymap::Chord;
use crate::screens::note::Open;
use crate::screens::{self, ATTACH_VIEWER, GRAPH, HNOTE, LIST, NOTE, POPUP, ScreenId};

pub use palette::Palette;
pub use toast::{Toast, ToastKind};

/// A page of the stack.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Page {
    /// The note list (the root): notes, hnotes, trash.
    List,
    /// The note in `App::note`.
    Editor,
    /// The graph, view only.
    Graph,
    /// The pages of a handwritten note, by id.
    Hnote(String),
    /// The attachment viewer (`App::attach.viewer`).
    Viewer,
}

impl Page {
    /// The screen that draws the page and takes its keys.
    pub const fn screen(&self) -> ScreenId {
        match self {
            Page::List => LIST,
            Page::Editor => NOTE,
            Page::Graph => GRAPH,
            Page::Hnote(_) => HNOTE,
            Page::Viewer => ATTACH_VIEWER,
        }
    }

    /// The page's name, as `?` and the back link say it.
    pub const fn name(&self) -> &'static str {
        match self {
            Page::List => "notes",
            Page::Editor => "editor",
            Page::Graph => "graph",
            Page::Hnote(_) => "hnote",
            Page::Viewer => "viewer",
        }
    }
}

/// The wall clock, for the list's times. The app's own clock is monotonic; this says where its
/// zero is and how local time differs from UTC.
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

    /// Now, in Unix milliseconds, at the app's time `now`.
    pub fn wall(&self, now: u64) -> i64 {
        self.wall_base + now as i64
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

pub enum Popup {
    /// ⌥Space search (S4): notes and hnotes.
    Spotlight(Palette),
    /// The page's keys (`?`); `scroll` is its first shown line, `page` the page it lists.
    Help { scroll: usize, page: ScreenId },
    /// `K` in the editor (v2 V5): the note the link under the cursor leads to.
    Peek { title: String, lines: Vec<String>, scroll: usize },
}

/// What a normal-mode key is waiting on: a count (`5`), the first key of a sequence (`g`).
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct Pending {
    pub count: Option<usize>,
    pub key: Option<Chord>,
}

impl Pending {
    /// What the status row shows of it, as vim's `showcmd`.
    pub fn shown(&self) -> String {
        let mut out = self.count.map(|count| count.to_string()).unwrap_or_default();
        if let Some(Chord { code: crossterm::event::KeyCode::Char(c), .. }) = self.key {
            out.push(c);
        }
        out
    }
}

/// A question on the command row, answered with `y` (anything else is no).
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Confirm {
    /// `dd` in `:trash`: delete the note forever.
    DeleteForever { id: String, title: String },
    /// `:q!` / `ZQ` with more than one change to undo.
    Discard { steps: usize },
}

impl Confirm {
    pub fn question(&self) -> String {
        match self {
            Confirm::DeleteForever { title, .. } => format!("delete “{title}” forever? y/n"),
            Confirm::Discard { steps } => format!("undo {steps} changes and go back? y/n"),
        }
    }
}

pub struct State {
    /// The pages, root first. Never empty: the list is always at the bottom.
    pub stack: Vec<Page>,
    /// The notes in the trash (X8, `:trash`).
    pub trash: Arc<Vec<Note>>,
    pub popup: Option<Popup>,
    /// Where the keyboard goes back to when the popup closes.
    return_focus: Option<ScreenId>,
    /// The command row's messages (v1's toasts); the newest is shown.
    pub toasts: Vec<Toast>,
    pub positions: BTreeMap<String, Position>,
    positions_dirty: bool,
    /// The undo history of each note that left the editor during this run: opening it again
    /// carries on with its undo and redo. Never written to disk (V5 adds undo files).
    pub histories: BTreeMap<String, UndoHistory>,
    pub clock: Clock,
    /// The note list could not be read (S7): the list says so, Enter tries again.
    pub load_error: Option<String>,
    /// The command row while `:` or `/` is typed, and its history.
    pub row: row::State,
    /// A count or the first key of a sequence, on the list.
    pub pending: Pending,
    /// A `y/n` question on the command row.
    pub confirm: Option<Confirm>,
    /// Editors that left the page while their last save was still on its way to the store:
    /// their text is kept as a conflict copy if the note is deleted (a pull) before it lands.
    pub leaving: Vec<Open>,
    /// Conflict copies of left notes still to come back from the store: they are listed, not
    /// opened.
    pub quiet_copies: usize,
}

impl Default for State {
    fn default() -> Self {
        Self {
            stack: vec![Page::List],
            trash: Arc::default(),
            popup: None,
            return_focus: None,
            toasts: Vec::new(),
            positions: BTreeMap::new(),
            positions_dirty: false,
            histories: BTreeMap::new(),
            clock: Clock::default(),
            load_error: None,
            row: row::State::default(),
            pending: Pending::default(),
            confirm: None,
            leaving: Vec::new(),
            quiet_copies: 0,
        }
    }
}

// --- launch ----------------------------------------------------------------------------------

/// Takes what `state.json` holds for the shell: where each note was left. (The graph's
/// settings are `[graph]` in settings.toml since V7.)
pub fn restore(app: &mut App, settings: &Saved) {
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

// --- the stack -------------------------------------------------------------------------------

/// The page on top.
pub fn top(app: &App) -> &Page {
    app.shell.stack.last().unwrap_or(&Page::List)
}

/// The attachment viewer is the page on top.
pub fn viewer_open(app: &App) -> bool {
    *top(app) == Page::Viewer
}

/// Whether `page` is anywhere on the stack.
pub fn has(app: &App, page: &Page) -> bool {
    app.shell.stack.contains(page)
}

/// The keyboard goes to the page on top.
fn focus_top(app: &mut App) {
    app.focus = top(app).screen();
}

/// Puts `page` on top of the stack and gives it the keyboard. The same page twice in a row is
/// one page.
pub fn push(app: &mut App, page: Page) {
    if *top(app) == Page::List && page != Page::List {
        // The list keeps its order while a page is over it (v1 X9 "held order").
        crate::screens::list::hold(app, true);
    }
    if *top(app) != page {
        app.shell.stack.push(page);
    }
    app.shell.pending = Pending::default();
    focus_top(app);
}

/// Takes the page on top off the stack (never the list) and says goodbye to what it showed.
fn pop(app: &mut App) -> Vec<Command> {
    if app.shell.stack.len() <= 1 {
        return Vec::new();
    }
    let page = app.shell.stack.pop().unwrap_or(Page::List);
    let commands = match page {
        Page::Editor => close_note(app),
        Page::Hnote(_) => {
            app.hnotes.pane = None;
            Vec::new()
        }
        Page::Viewer => {
            app.attach.viewer = None;
            app.attach.dialog = None;
            Vec::new()
        }
        Page::Graph | Page::List => Vec::new(),
    };
    app.shell.pending = Pending::default();
    commands
}

/// Back: the page on top goes, the one under it has the keyboard again.
pub fn back(app: &mut App) -> Vec<Command> {
    let commands = pop(app);
    focus_top(app);
    commands
}

/// Makes room for a page that replaces the one on top (a choice of ⌥Space search on any page
/// but the list, or a note opened from the viewer / an hnote): the top page goes unless it is
/// the list or the editor (whose note is swapped in place).
pub fn replace_top(app: &mut App) -> Vec<Command> {
    match top(app) {
        Page::List | Page::Editor => Vec::new(),
        _ => pop(app),
    }
}

// --- the editor page -------------------------------------------------------------------------

/// A fresh editor for a listed note, in its mode and where it was left.
fn make_open(app: &mut App, id: &str) -> Option<Open> {
    let note = app.notes.iter().find(|note| note.id == id)?;
    let mut open = Open::new(note);
    open.editor.set_mode(app.modes.get(id).copied().unwrap_or_default());
    open.editor.set_explicit_undo(true);
    // Undo carries on where the note was left, when its text is still what it was then.
    if let Some(history) = app.shell.histories.remove(id) {
        open.editor.adopt_history(history);
    }
    Some(open)
}

/// A note leaves the editor: its undo history is kept for when it is opened again.
/// A note with nothing to undo copies nothing (copying its text on every open measurably
/// fragmented the heap: the 5 000-note memory budget read ~89 MB instead of ~64 MB).
pub fn park(shell: &mut State, open: &mut Open) {
    if open.editor.has_history() {
        shell.histories.insert(open.id.clone(), open.editor.take_history());
    } else if !shell.histories.is_empty() {
        shell.histories.remove(&open.id);
    }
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

/// Notes where the editor's note is (W10), before it is left.
pub fn remember_position(app: &mut App) {
    if let Some(open) = app.note.take() {
        remember(&mut app.shell, &open);
        app.note = Some(open);
    }
}

/// Puts the editor's note back where it was left. The pane's size must be known first.
pub fn restore_position(app: &mut App) {
    let Some(open) = &mut app.note else { return };
    if let Some(at) = app.shell.positions.get(&open.id) {
        open.editor.set_selection(Selection { anchor: at.anchor, head: at.head });
        open.editor.set_scroll_line(at.scroll_top);
    }
}

/// The editor's note is saved, remembered and closed.
fn close_note(app: &mut App) -> Vec<Command> {
    crate::vim_editor::park(app);
    let commands = app.flush_draft();
    remember_position(app);
    if let Some(mut open) = app.note.take() {
        park(&mut app.shell, &mut open);
        // A save still on its way: the editor waits for its answer (`leaving`).
        if open.in_flight.is_some() {
            app.shell.leaving.push(open);
        }
    }
    commands
}

/// The editor page is on top, with the keyboard (its note is in `App::note`).
fn show_editor(app: &mut App) {
    match top(app) {
        Page::Editor => {}
        Page::Hnote(_) | Page::Viewer => {
            let _ = pop(app);
            if *top(app) != Page::Editor {
                push(app, Page::Editor);
            }
        }
        Page::List | Page::Graph => push(app, Page::Editor),
    }
    app.set_focus(NOTE);
}

/// Opens a note in the editor page (Enter on the list, a link followed, search, the graph).
/// The note it replaces is saved first.
pub fn open(app: &mut App, id: &str) -> Vec<Command> {
    if app.note.as_ref().is_some_and(|open| open.id == id) {
        show_editor(app);
        return Vec::new();
    }
    if !app.notes.iter().any(|note| note.id == id) {
        return Vec::new();
    }
    // From one note to another inside the editor: a jump (`Ctrl-O` comes back), and `Ctrl-^`.
    if *top(app) == Page::Editor {
        crate::vim_editor::leaving_for(app, id);
    }
    let mut commands = close_note(app);
    app.note = make_open(app, id);
    show_editor(app);
    app.sync_viewport();
    restore_position(app);
    app.notice = None;
    commands.extend(editor_opened(app));
    commands
}

/// A note is in the editor: the vim engine takes it, its undo file is asked for when this run
/// has no history of it, and the clipboard is read for `p` (v2 V5).
fn editor_opened(app: &mut App) -> Vec<Command> {
    crate::vim_editor::adopt(app);
    let Some(open) = &app.note else { return Vec::new() };
    let mut commands = vec![Command::RefreshClipboard];
    if !open.editor.has_history() {
        commands.push(Command::Store(StoreRequest::LoadUndo { id: open.id.clone() }));
    }
    commands
}

/// `App::show` is about to put a note the store has just made in the editor: the note it
/// replaces is remembered. (The caller has saved it.)
pub fn before_show(app: &mut App) {
    crate::vim_editor::park(app);
    remember_position(app);
    if let Some(open) = app.note.as_mut() {
        park(&mut app.shell, open);
    }
}

/// `App::show` has put a note in the editor: the editor page is on top.
pub fn after_show(app: &mut App) -> Vec<Command> {
    show_editor(app);
    restore_position(app);
    editor_opened(app)
}

/// Moves a note to the trash. The editor closes first when it is that note (which saves it).
pub fn trash(app: &mut App, id: &str) -> Vec<Command> {
    let mut commands = Vec::new();
    if app.note.as_ref().is_some_and(|open| open.id == id) {
        while has(app, &Page::Editor) {
            commands.extend(back(app));
        }
    }
    crate::vim_editor::forget(app, id);
    commands.push(Command::Store(StoreRequest::Trash { id: id.to_owned() }));
    commands
}

// --- the hooks `app.rs` calls ------------------------------------------------------------------

/// The end of every `App::update`: expired messages go, the keyboard is on a page that is
/// shown, and where notes were left is written.
pub fn after_update(app: &mut App, commands: &mut Vec<Command>) {
    // A popup has the keyboard or it is closed: a command that took the focus elsewhere ends it.
    if app.shell.popup.is_some() && app.focus != POPUP {
        let focus = app.focus;
        close_popup(app);
        app.focus = focus;
    }
    // The editor page without a note (it left the store) goes.
    if *top(app) == Page::Editor && app.note.is_none() {
        let _ = pop(app);
        focus_top(app);
    }
    let now = app.now;
    let before = app.shell.toasts.len();
    app.shell.toasts.retain(|toast| toast.until > now);
    if app.shell.toasts.len() != before {
        app.request_draw();
    }
    if app.quitting {
        remember_position(app);
    }
    if std::mem::take(&mut app.shell.positions_dirty) {
        let value = positions_setting(&app.shell.positions);
        let at = commands.iter().position(|command| *command == Command::Quit).unwrap_or(commands.len());
        commands.insert(at, Command::SaveSetting { key: keys::NOTES_POSITIONS, value });
    }
}

/// When the shell next needs a tick: the first message to expire.
pub fn next_deadline(app: &App) -> Option<u64> {
    app.shell.toasts.iter().map(|toast| toast.until).min()
}

/// A store event, before the app handles it: a list that cannot be read becomes the list's
/// error, any other failure a message. Returns a left editor whose note is gone before its last
/// save landed: its text must be kept as a copy (`App::on_store`).
pub fn store_event(app: &mut App, event: &StoreEvent) -> Option<Open> {
    match event {
        StoreEvent::Failed(error) => {
            if app.loaded {
                toast::error(app, error);
            } else {
                app.shell.load_error = Some(error.clone());
            }
        }
        StoreEvent::Notes(_) => app.shell.load_error = None,
        StoreEvent::Saved { id, seq } => {
            app.shell
                .leaving
                .retain(|open| !(open.id == *id && open.in_flight.is_some_and(|(sent, _)| sent == *seq)));
        }
        // A left note's save failed while the note is still there: it is said; a deletion that
        // caused it has made the copy already (`notes_changed`).
        StoreEvent::SaveFailed { id, seq, error } => {
            let at = app
                .shell
                .leaving
                .iter()
                .position(|open| open.id == *id && open.in_flight.is_some_and(|(sent, _)| sent == *seq));
            if let Some(at) = at {
                let open = app.shell.leaving.remove(at);
                let gone =
                    error.contains("no longer exists") || !app.notes.iter().any(|note| note.id == open.id);
                if !gone {
                    toast::error(app, &format!("could not save {}: {error}", open.title));
                }
                return gone.then_some(open);
            }
        }
        _ => {}
    }
    None
}

/// The trash changed.
pub fn set_trash(app: &mut App, notes: Arc<Vec<Note>>) {
    app.shell.trash = notes;
    screens::list::rebuild(app, None, false);
}

/// A new note list has been taken: positions of notes that are gone are forgotten, and a left
/// note deleted before its last save landed keeps that text as a conflict copy (P11).
pub fn notes_changed(app: &mut App) -> Vec<Command> {
    let mut commands = Vec::new();
    let (gone, kept): (Vec<Open>, Vec<Open>) = std::mem::take(&mut app.shell.leaving)
        .into_iter()
        .partition(|open| !app.notes.iter().any(|note| note.id == open.id));
    app.shell.leaving = kept;
    for open in gone {
        let text = open.editor.text();
        if !text.is_empty() {
            app.shell.quiet_copies += 1;
            commands.push(Command::Store(StoreRequest::KeepCopy {
                title: open.title.clone(),
                content: text.into(),
            }));
        }
    }
    let gone: Vec<String> = app
        .shell
        .positions
        .keys()
        .filter(|id| !app.notes.iter().any(|note| note.id == **id))
        .cloned()
        .collect();
    // A note in the trash keeps its place for when it comes back.
    let trashed = |id: &str| app.shell.trash.iter().any(|note| note.id == id);
    let gone: Vec<String> = gone.into_iter().filter(|id| !trashed(id)).collect();
    for id in gone {
        app.shell.positions_dirty |= app.shell.positions.remove(&id).is_some();
    }
    commands
}

// --- popups ------------------------------------------------------------------------------------

pub fn open_popup(app: &mut App, popup: Popup) {
    if app.shell.popup.is_none() {
        app.shell.return_focus = Some(app.focus);
    }
    app.shell.popup = Some(popup);
    app.focus = POPUP;
}

pub fn close_popup(app: &mut App) {
    if app.shell.popup.take().is_none() {
        return;
    }
    let back = app.shell.return_focus.take().unwrap_or_else(|| top(app).screen());
    app.set_focus(back);
    if app.focus == POPUP {
        focus_top(app);
    }
}
