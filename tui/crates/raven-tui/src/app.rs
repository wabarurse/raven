//! The app: all of its state, and the two functions the runtime calls.
//!
//! `update` takes an event and returns commands; it does no IO and reads no clock (the time
//! comes in with the event), so a test can drive the whole app with scripted events. `view`
//! draws the state. Screens, commands and keys are looked up in their registries
//! (`screens`, `commands`, `keymap`) — this file does not know any of them by name except the
//! two it needs to place.

use std::collections::HashMap;
use std::sync::Arc;

use crossterm::event::{KeyCode, KeyEvent, KeyEventKind, MouseEvent, MouseEventKind};
use ratatui::Frame;
use ratatui::layout::{Position, Rect};
use raven_core::Note;
use raven_core::editor::{Action, Mode};

use crate::commands;
use crate::event::{Command, Event, StoreEvent, StoreRequest};
use crate::keymap::{self, Context, Target};
use crate::screens::explorer::{self, Sort};
use crate::screens::note::Open;
use crate::screens::{self, EXPLORER, NOTE, STATUS_BAR, ScreenId};
use crate::theme::Theme;

/// W12: the text is saved this long after the last change (`AUTOSAVE_MS` in `noteDraft.svelte.ts`).
pub const AUTOSAVE_MS: u64 = 800;
/// Below this width the explorer gives its columns to the note.
const MIN_WIDTH_WITH_EXPLORER: u16 = 48;

pub struct App {
    pub theme: Theme,
    pub size: (u16, u16),
    /// The time of the event being handled, in milliseconds on any monotonic clock.
    pub now: u64,
    /// The store's latest snapshot of the notes.
    pub notes: Arc<Vec<Note>>,
    /// The first snapshot has arrived (so an empty list really is empty).
    pub loaded: bool,
    pub sort: Sort,
    order: Vec<usize>,
    pub explorer: explorer::State,
    pub note: Option<Open>,
    /// The view mode of every note that is not in live preview (W6, `twozero.notes.modes`).
    pub modes: HashMap<String, Mode>,
    /// The formatting toolbar is shown (W8). Off at launch, as on the desktop.
    pub toolbar: bool,
    /// Backlinks of the open note; `None` until the knowledge index exists (phase 2).
    pub backlinks: Option<usize>,
    pub focus: ScreenId,
    /// A message for the status bar (a failed save).
    pub notice: Option<String>,
    /// Why the app cannot go on, shown after the terminal is restored.
    pub fatal: Option<String>,
    pub quitting: bool,
    needs_draw: bool,
    drew_before: bool,
    next_seq: u64,
    /// The screen a pointer press began in; drags and the release go to it.
    pointer_owner: Option<ScreenId>,
    /// A note to select in the list once the snapshot holding it arrives.
    select_when_listed: Option<String>,
}

/// Where each screen goes for a terminal size.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Layout {
    pub explorer: Option<Rect>,
    pub note: Rect,
    pub status_bar: Rect,
}

impl Layout {
    pub fn regions(&self) -> impl Iterator<Item = (ScreenId, Rect)> {
        [
            self.explorer.map(|area| (EXPLORER, area)),
            Some((NOTE, self.note)),
            Some((STATUS_BAR, self.status_bar)),
        ]
        .into_iter()
        .flatten()
    }

    /// How many notes the list shows at once.
    pub fn explorer_rows(&self) -> usize {
        self.explorer.map_or(0, |area| usize::from(area.height.saturating_sub(explorer::HEADER_ROWS)))
    }
}

impl App {
    pub fn new(theme: Theme, sort: Sort, size: (u16, u16)) -> Self {
        Self {
            theme,
            size,
            now: 0,
            notes: Arc::new(Vec::new()),
            loaded: false,
            sort,
            order: Vec::new(),
            explorer: explorer::State::default(),
            note: None,
            modes: HashMap::new(),
            toolbar: false,
            backlinks: None,
            focus: EXPLORER,
            notice: None,
            fatal: None,
            quitting: false,
            needs_draw: true,
            drew_before: true,
            next_seq: 0,
            pointer_owner: None,
            select_when_listed: None,
        }
    }

    /// What to ask for at launch.
    pub fn init(&self) -> Vec<Command> {
        vec![Command::Store(StoreRequest::Load)]
    }

    // --- layout and drawing ------------------------------------------------------------------

    pub fn layout(&self) -> Layout {
        let (width, height) = self.size;
        let explorer_width = if self.explorer.hidden || width < MIN_WIDTH_WITH_EXPLORER {
            0
        } else {
            (width / 4).clamp(20, 32)
        };
        let status_rows = 1.min(height);
        Layout {
            explorer: (explorer_width > 0).then(|| Rect::new(0, 0, explorer_width, height)),
            note: Rect::new(explorer_width, 0, width - explorer_width, height - status_rows),
            status_bar: Rect::new(explorer_width, height - status_rows, width - explorer_width, status_rows),
        }
    }

    /// Draws the app. Takes `&mut self` only for the caches behind the editor's wrapped rows.
    pub fn view(&mut self, frame: &mut Frame) {
        let area = frame.area();
        self.size = (area.width, area.height);
        let layout = self.layout();
        self.explorer.reveal(layout.explorer_rows(), self.order.len());
        for (id, area) in layout.regions() {
            (screens::find(id).render)(self, frame, area);
        }
        self.needs_draw = false;
    }

    /// Whether anything changed since the last frame. Nothing is drawn while this is false.
    pub fn needs_draw(&self) -> bool {
        self.needs_draw
    }

    /// The event being handled changed nothing on screen.
    fn nothing_changed(&mut self) {
        self.needs_draw = self.drew_before;
    }

    /// When the app next needs a [`Event::Tick`], if nothing else happens first.
    pub fn next_deadline(&self) -> Option<u64> {
        self.note.as_ref().and_then(|open| open.dirty_at).map(|at| at + AUTOSAVE_MS)
    }

    // --- the note list -----------------------------------------------------------------------

    pub fn list_len(&self) -> usize {
        self.order.len()
    }

    /// The note on row `index` of the list.
    pub fn listed(&self, index: usize) -> Option<&Note> {
        self.order.get(index).map(|&at| &self.notes[at])
    }

    fn set_notes(&mut self, notes: Arc<Vec<Note>>) {
        let created = self.select_when_listed.take();
        let is_new = created.is_some();
        let keep = created.or_else(|| self.listed(self.explorer.selected).map(|note| note.id.clone()));
        self.order = explorer::order(&notes, self.sort);
        self.notes = notes;
        self.loaded = true;
        if let Some(id) = keep
            && let Some(row) = self.order.iter().position(|&at| self.notes[at].id == id)
            && (is_new || row != self.explorer.selected)
        {
            // The list follows the selection to its new row; a snapshot that moves nothing
            // leaves a list the wheel has scrolled where it is.
            self.explorer.select(row);
        }
        self.explorer.step(0, self.order.len());
        // The open note follows its stored title; it closes if it is gone from the store.
        if let Some(open) = &mut self.note {
            match self.notes.iter().find(|note| note.id == open.id) {
                Some(note) => open.title.clone_from(&note.title),
                None => {
                    self.note = None;
                    self.focus = EXPLORER;
                }
            }
        }
    }

    // --- the open note -----------------------------------------------------------------------

    pub fn set_focus(&mut self, screen: ScreenId) {
        let reachable = match screen {
            NOTE => self.note.is_some(),
            EXPLORER => self.layout().explorer.is_some(),
            _ => screens::find(screen).context.is_some(),
        };
        if reachable {
            self.focus = screen;
        }
    }

    /// Opens a note from the list in the pane, saving the one it replaces.
    pub fn open_note(&mut self, id: &str) -> Vec<Command> {
        if self.note.as_ref().is_some_and(|open| open.id == id) {
            self.set_focus(NOTE);
            return Vec::new();
        }
        let Some(note) = self.notes.iter().find(|note| note.id == id) else { return Vec::new() };
        let open = Open::new(note);
        let commands = self.flush_draft();
        self.show(open);
        commands
    }

    fn show(&mut self, mut open: Open) {
        open.editor.set_mode(self.modes.get(&open.id).copied().unwrap_or_default());
        self.note = Some(open);
        self.notice = None;
        self.set_focus(NOTE);
        self.sync_viewport();
    }

    /// Applies an edit or motion to the open note.
    pub fn edit(&mut self, action: Action) -> Vec<Command> {
        let now = self.now;
        let Some(open) = self.note.as_mut() else { return Vec::new() };
        let outcome = open.editor.apply(action, now);
        if outcome.changed {
            open.dirty_at = Some(now);
        }
        outcome.clipboard.map(Command::Copy).into_iter().collect()
    }

    /// Sends the open note's text to the store if it has changes the store has not been sent.
    pub fn flush_draft(&mut self) -> Vec<Command> {
        let Some(open) = self.note.as_mut() else { return Vec::new() };
        open.dirty_at = None;
        if !open.is_unsaved() {
            return Vec::new();
        }
        self.next_seq += 1;
        open.in_flight = Some((self.next_seq, open.editor.revision()));
        let content: Arc<str> = open.editor.text().into();
        vec![Command::Store(StoreRequest::Save { id: open.id.clone(), content, seq: self.next_seq })]
    }

    /// The editor wraps to the pane it is drawn in; keep it told before keys are applied.
    pub fn sync_viewport(&mut self) {
        let text = screens::note::areas(self.layout().note, screens::note::chrome(self)).text;
        if let Some(open) = &mut self.note
            && text.width >= 2
            && text.height >= 1
        {
            open.editor.set_viewport(text.width, text.height);
        }
    }

    // --- events ------------------------------------------------------------------------------

    pub fn quit(&mut self) -> Vec<Command> {
        self.quitting = true;
        let mut commands = self.flush_draft();
        commands.push(Command::Quit);
        commands
    }

    pub fn run_command(&mut self, id: &str) -> Vec<Command> {
        match commands::find(id) {
            Some(command) => (command.run)(self),
            None => Vec::new(),
        }
    }

    /// Handles one event that happened at `now` (milliseconds, monotonic).
    pub fn update(&mut self, event: Event, now: u64) -> Vec<Command> {
        self.now = now;
        self.drew_before = self.needs_draw;
        self.needs_draw = true;
        match event {
            Event::Key(key) => self.on_key(key),
            Event::Mouse(mouse) => self.on_mouse(mouse),
            Event::Paste(text) => (screens::find(self.focus).text)(self, &text),
            Event::Clipboard(text) => match text {
                Some(text) if self.focus == NOTE => (screens::find(NOTE).text)(self, &text),
                _ => Vec::new(),
            },
            Event::Resize(width, height) => {
                self.size = (width, height);
                if self.layout().explorer.is_none() && self.focus == EXPLORER {
                    self.set_focus(NOTE);
                }
                self.sync_viewport();
                Vec::new()
            }
            Event::Tick => {
                if self.next_deadline().is_some_and(|deadline| now >= deadline) {
                    self.flush_draft()
                } else {
                    self.nothing_changed();
                    Vec::new()
                }
            }
            Event::Store(event) => self.on_store(event),
            Event::Notice(message) => {
                self.notice = Some(message);
                Vec::new()
            }
            Event::Terminate => self.quit(),
        }
    }

    fn on_key(&mut self, key: KeyEvent) -> Vec<Command> {
        if key.kind == KeyEventKind::Release {
            self.nothing_changed();
            return Vec::new();
        }
        let focused = screens::find(self.focus);
        let contexts = [focused.context.unwrap_or(Context::Global), Context::Global];
        if let Some(binding) = keymap::resolve(&contexts, key) {
            return match &binding.target {
                Target::Command(id) => self.run_command(id),
                Target::Edit(action) => self.edit(action.clone()),
            };
        }
        // Not a chord: a printable key is text for the focused screen.
        let chord = keymap::Chord::from_event(key);
        match chord.code {
            KeyCode::Char(c) if !chord.ctrl && !chord.alt => {
                let mut utf8 = [0u8; 4];
                (focused.text)(self, c.encode_utf8(&mut utf8))
            }
            _ => {
                self.nothing_changed();
                Vec::new()
            }
        }
    }

    fn on_mouse(&mut self, mouse: MouseEvent) -> Vec<Command> {
        let layout = self.layout();
        let at = Position::new(mouse.column, mouse.row);
        let under = layout.regions().find(|(_, area)| area.contains(at));
        let target = match mouse.kind {
            MouseEventKind::Down(_) => {
                self.pointer_owner = under.map(|(id, _)| id);
                under
            }
            MouseEventKind::Drag(_) => {
                self.pointer_owner.and_then(|id| layout.regions().find(|(other, _)| *other == id))
            }
            MouseEventKind::Up(_) => {
                self.pointer_owner.take().and_then(|id| layout.regions().find(|(other, _)| *other == id))
            }
            MouseEventKind::Moved => {
                self.nothing_changed();
                None
            }
            _ => under,
        };
        match target {
            Some((id, area)) => (screens::find(id).mouse)(self, mouse, area),
            None => Vec::new(),
        }
    }

    fn on_store(&mut self, event: StoreEvent) -> Vec<Command> {
        match event {
            StoreEvent::Notes(notes) => self.set_notes(notes),
            StoreEvent::Created(note) => {
                self.select_when_listed = Some(note.id.clone());
                self.show(Open::new(&note));
            }
            StoreEvent::Saved { id, seq } => {
                if let Some(open) = &mut self.note
                    && open.id == id
                    && let Some((sent, revision)) = open.in_flight
                    && sent == seq
                {
                    open.saved_revision = revision;
                    open.in_flight = None;
                    self.notice = None;
                }
            }
            StoreEvent::SaveFailed { id, seq, error } => {
                if let Some(open) = &mut self.note
                    && open.id == id
                    && open.in_flight.is_some_and(|(sent, _)| sent == seq)
                {
                    // The text stays pending: the next change, or quitting, sends it again.
                    open.in_flight = None;
                }
                self.notice = Some(format!("could not save: {error}"));
            }
            StoreEvent::Failed(error) => self.notice = Some(error),
            StoreEvent::Fatal(error) => {
                self.fatal = Some(error);
                self.quitting = true;
                return vec![Command::Quit];
            }
        }
        Vec::new()
    }
}
