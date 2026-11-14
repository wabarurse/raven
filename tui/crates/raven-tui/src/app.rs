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
use raven_core::knowledge::{NoteIndex, SearchHit};

use crate::commands;
use crate::event::{Command, Event, StoreEvent, StoreRequest};
use crate::index_worker::{Asked, IndexEvent, IndexRequest};
use crate::keymap::{self, Context, Target};
use crate::screens::explorer::{self, Sort};
use crate::screens::note::Open;
use crate::screens::{self, EXPLORER, NOTE, STATUS_BAR, ScreenId};
use crate::shell;
use crate::sync::{self, Setup, SyncState};
use crate::theme::Theme;
use crate::{attach, export, refine};

/// W12: the text is saved this long after the last change (`AUTOSAVE_MS` in `noteDraft.svelte.ts`).
pub const AUTOSAVE_MS: u64 = 800;
/// Said under the copy that keeps the unsaved text of a note deleted elsewhere. The cause comes
/// first: the status bar cuts a long sentence short.
pub const DELETED_ELSEWHERE: &str = "deleted on another device: your unsaved text is kept in this copy";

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
    pub explorer: explorer::State,
    pub note: Option<Open>,
    /// The view mode of every note that is not in live preview (W6, `twozero.notes.modes`).
    pub modes: HashMap<String, Mode>,
    /// The formatting toolbar is shown (W8). Off at launch, as on the desktop.
    pub toolbar: bool,
    /// The knowledge index of the note list (links, backlinks, headings, embeds), made on the
    /// index thread. It follows `notes` one event behind: `index.snapshot()` is the list it
    /// was made from. Empty until the first answer.
    pub index: Arc<NoteIndex>,
    /// Counts the lists sent to the index thread, so an index of an older list is dropped.
    index_generation: u64,
    /// The search section's hits for the last query asked ([`App::ask_search`]), best first.
    pub search: Asked<Vec<SearchHit>>,
    /// The quick switcher's notes for the last query asked ([`App::ask_quick_switch`]), as
    /// positions in the answer's index.
    pub quick_switch: Asked<Vec<usize>>,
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
    /// The editor of a note that left the store with unsaved text in it, until the copy that
    /// keeps the text exists and it opens again on that.
    orphan: Option<Open>,
    /// The same for the pane without the keyboard, and whether it was the split pane.
    orphan_other: Option<(Open, bool)>,
    /// Sync as the UI sees it: the pill's status, the timers, the server and token in use.
    pub sync: SyncState,
    pub settings: screens::settings::State,
    /// The note's title while it is being edited (E13).
    pub title: screens::title::State,
    /// A screen that covers the whole terminal while it is open (settings); the panes
    /// underneath are neither drawn nor given the pointer.
    pub full_screen: Option<ScreenId>,
    /// Sync starts once the store has answered: the launch configuration waits here until then.
    pending_sync: Option<Setup>,
    /// The workspace shell (phase 5): tabs, the split pane, popups, toasts, pane sizes.
    pub shell: shell::State,
    /// ✦ refine (phase 10): the queue of refines and whether the Anthropic key is set up.
    pub refine: refine::State,
    /// "export pdf…" (phase 10): the path prompt and the export under way.
    pub export: export::State,
    /// The graph tab (phase 7): settings, saved views, the layout last published, the view.
    pub graph: crate::graph::State,
    /// Attachments and images (phase 8): the files, the pictures, the dialogs, the viewer.
    pub attach: attach::State,
    /// Handwritten notes (phase 9): the list, the open note's pages, their previews.
    pub hnotes: crate::hnotes::State,
    /// The links of `/api/links` and the link picker (phase 9).
    pub links: crate::links::State,
    /// The connected apps of settings and the wait for Google (phase 9).
    pub connections: crate::connections::State,
}

/// Where each screen goes for a terminal size.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Layout {
    pub explorer: Option<Rect>,
    pub note: Rect,
    pub status_bar: Rect,
    /// Rows of the explorer's footer (the sync pill wraps when the pane is narrow).
    pub explorer_footer: u16,
    /// The ribbon (S2), when the terminal is wide enough for it.
    pub ribbon: Option<Rect>,
    /// The tab strip (W1), above the panes.
    pub tabs: Option<Rect>,
    /// The pane that does not have the keyboard, while the split is open (W5). `note` is
    /// always the pane that has it.
    pub other: Option<Rect>,
    /// The split pane's header row.
    pub split_bar: Option<Rect>,
    /// The border between the two panes.
    pub divider: Option<Rect>,
    /// What fills `note`: the note screen, or the stand-in for a tab that is not a note.
    pub content: ScreenId,
    /// What fills `other`: the pane without the keyboard, or the graph when it is the main
    /// pane's tab and the keyboard is in the split pane.
    pub other_content: ScreenId,
}

impl Layout {
    pub fn regions(&self) -> impl Iterator<Item = (ScreenId, Rect)> {
        [
            self.explorer.map(|area| (EXPLORER, area)),
            Some((self.content, self.note)),
            Some((STATUS_BAR, self.status_bar)),
            self.ribbon.map(|area| (screens::RIBBON, area)),
            self.tabs.map(|area| (screens::TABS, area)),
            self.other.map(|area| (self.other_content, area)),
            self.split_bar.map(|area| (screens::SPLIT_BAR, area)),
            self.divider.map(|area| (screens::DIVIDER, area)),
        ]
        .into_iter()
        .flatten()
    }

    /// How many notes the list shows at once.
    pub fn explorer_rows(&self) -> usize {
        self.explorer.map_or(0, |area| {
            usize::from(area.height.saturating_sub(explorer::HEADER_ROWS + self.explorer_footer))
        })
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
            explorer: explorer::State::default(),
            note: None,
            modes: HashMap::new(),
            toolbar: false,
            index: Arc::default(),
            index_generation: 0,
            search: Asked::default(),
            quick_switch: Asked::default(),
            focus: EXPLORER,
            notice: None,
            fatal: None,
            quitting: false,
            needs_draw: true,
            drew_before: true,
            next_seq: 0,
            pointer_owner: None,
            select_when_listed: None,
            orphan: None,
            orphan_other: None,
            sync: SyncState::default(),
            settings: screens::settings::State::default(),
            title: screens::title::State::default(),
            full_screen: None,
            pending_sync: None,
            shell: shell::State::default(),
            refine: refine::State::default(),
            export: export::State::default(),
            graph: crate::graph::State::default(),
            attach: attach::State::default(),
            hnotes: crate::hnotes::State::default(),
            links: crate::links::State::default(),
            connections: crate::connections::State::default(),
        }
    }

    /// What to ask for at launch.
    pub fn init(&self) -> Vec<Command> {
        vec![Command::Store(StoreRequest::Load)]
    }

    /// Turns sync on with what the runtime found at launch. The first run starts as soon as
    /// the store has answered (so the sync thread never opens a database still being created).
    pub fn start_sync(&mut self, setup: Setup) -> Vec<Command> {
        if self.loaded {
            let now = self.now;
            return self.sync.start(setup, now);
        }
        self.pending_sync = Some(setup);
        Vec::new()
    }

    // --- layout and drawing ------------------------------------------------------------------

    pub fn layout(&self) -> Layout {
        shell::layout::compute(self)
    }

    /// Draws the app. Takes `&mut self` only for the caches behind the editor's wrapped rows.
    pub fn view(&mut self, frame: &mut Frame) {
        let area = frame.area();
        self.size = (area.width, area.height);
        if let Some(id) = self.full_screen {
            (screens::find(id).render)(self, frame, area);
        } else {
            let layout = self.layout();
            self.explorer.reveal(layout.explorer_rows(), self.list_len());
            for (id, area) in layout.regions() {
                (screens::find(id).render)(self, frame, area);
            }
            shell::overlay::render(self, frame, area);
            attach::dialog::render(self, frame, area);
        }
        // A 256-colour terminal gets no RGB, whatever drew it (S11).
        self.theme.fit(frame.buffer_mut());
        self.needs_draw = false;
    }

    /// The terminal's title (S10): the active tab's name, then the app's.
    pub fn window_title(&self) -> String {
        match self.shell.workspace.active.as_deref() {
            Some(id) => format!("{} — raven", shell::tab_title(self, id)),
            None => "raven".to_owned(),
        }
    }

    /// Whether anything changed since the last frame. Nothing is drawn while this is false.
    pub fn needs_draw(&self) -> bool {
        self.needs_draw
    }

    /// Something outside an event's own handling changed the screen (a toast came or went).
    pub(crate) fn request_draw(&mut self) {
        self.needs_draw = true;
    }

    /// The event being handled changed nothing on screen.
    fn nothing_changed(&mut self) {
        self.needs_draw = self.drew_before;
    }

    /// When the app next needs a [`Event::Tick`], if nothing else happens first.
    pub fn next_deadline(&self) -> Option<u64> {
        [
            self.autosave_deadline(),
            self.sync.next_deadline(),
            shell::next_deadline(self),
            refine::next_deadline(self),
            crate::remote::next_deadline(self),
        ]
        .into_iter()
        .flatten()
        .min()
    }

    fn autosave_deadline(&self) -> Option<u64> {
        self.note.as_ref().and_then(|open| open.dirty_at).map(|at| at + AUTOSAVE_MS)
    }

    // --- the note list -----------------------------------------------------------------------

    /// The rows of the list: notes, and the headings of their date groups.
    pub fn list_len(&self) -> usize {
        self.explorer.rows.len()
    }

    /// The note on row `index` of the list; `None` on a heading.
    pub fn listed(&self, index: usize) -> Option<&Note> {
        explorer::note_at(self, index)
    }

    /// Takes the store's new list and asks the index thread for its index.
    fn set_notes(&mut self, notes: Arc<Vec<Note>>) -> Vec<Command> {
        self.index_generation += 1;
        let request = IndexRequest::Notes { generation: self.index_generation, notes: notes.clone() };
        let created = self.select_when_listed.take();
        let kept = (self.explorer.section != explorer::Section::Trash)
            .then(|| self.listed(self.explorer.selected).map(|note| note.id.clone()))
            .flatten();
        self.notes = notes;
        self.loaded = true;
        // The list follows the selection to its new row; a snapshot that moves nothing
        // leaves a list the wheel has scrolled where it is.
        explorer::rebuild(self, created.as_deref().or(kept.as_deref()), created.is_some());
        // The open note follows its stored title; it closes if it is gone from the store.
        let mut replaced = false;
        let mut commands = Vec::new();
        if let Some(open) = &mut self.note {
            match self.notes.iter().find(|note| note.id == open.id) {
                Some(note) => {
                    open.title.clone_from(&note.title);
                    // Text that changed underneath (a pull) is taken only when nothing typed
                    // here is waiting to be saved: local edits are never overwritten.
                    let settled = open.dirty_at.is_none() && open.in_flight.is_none() && !open.is_unsaved();
                    if settled && open.editor.text() != note.content {
                        let mode = open.editor.mode();
                        *open = Open::new(note);
                        open.editor.set_mode(mode);
                        replaced = true;
                    }
                }
                None => {
                    // Gone while text typed here was still on its way to the store (a deletion
                    // pulled inside the autosave delay): that text is in no live note, so it is
                    // kept as a conflict copy, the way a push keeps an edit that lost to a
                    // deletion. Nothing but a pull removes a note today; a command that deletes
                    // the open note must close it first, or it gets a copy too.
                    let unsaved = open.dirty_at.is_some() || open.in_flight.is_some() || open.is_unsaved();
                    let text = open.editor.text();
                    let closed = self.note.take();
                    if unsaved && !text.is_empty() {
                        let title = closed.as_ref().map(|open| open.title.clone()).unwrap_or_default();
                        commands.push(Command::Store(StoreRequest::KeepCopy { title, content: text.into() }));
                        self.orphan = closed;
                    }
                    if self.focus == NOTE
                        || self.focus == screens::FIND
                        || self.focus == screens::title::TITLE
                    {
                        self.focus = EXPLORER;
                    }
                }
            }
        }
        // The pane without the keyboard (P11): it has no autosave timer — leaving it saved it —
        // but that save can still be on its way when the deletion lands. Its text is kept the
        // same way; the copy comes back into the pane it was typed in.
        let gone = |open: &Open| !self.notes.iter().any(|note| note.id == open.id);
        if let Some(other) = self.shell.other.as_ref().filter(|open| gone(open)) {
            let unsaved = other.dirty_at.is_some() || other.in_flight.is_some() || other.is_unsaved();
            let text = other.editor.text();
            if unsaved && !text.is_empty() {
                let title = other.title.clone();
                commands.push(Command::Store(StoreRequest::KeepCopy { title, content: text.into() }));
                let was_split = !self.shell.in_split;
                self.orphan_other = self.shell.other.take().map(|open| (open, was_split));
            }
        }
        if replaced {
            self.sync_viewport();
        }
        commands.extend(shell::notes_changed(self));
        commands.push(Command::Index(request));
        commands
    }

    // --- the knowledge index -----------------------------------------------------------------

    /// Asks the index thread to search the notes (X3). The hits arrive in [`App::search`]; an
    /// answer to an earlier query is dropped, so typing never shows results for a shorter query
    /// after those for a longer one.
    pub fn ask_search(&mut self, query: &str) -> Vec<Command> {
        let generation = self.search.ask();
        vec![Command::Index(IndexRequest::Search { generation, query: query.to_owned() })]
    }

    /// Asks the index thread for the quick switcher's notes (W11); see [`App::ask_search`].
    pub fn ask_quick_switch(&mut self, query: &str) -> Vec<Command> {
        let generation = self.quick_switch.ask();
        vec![Command::Index(IndexRequest::QuickSwitch { generation, query: query.to_owned() })]
    }

    fn on_index(&mut self, event: IndexEvent) -> Vec<Command> {
        let mut shown = false;
        match event {
            IndexEvent::Indexed { generation, index, .. } => {
                if generation == self.index_generation {
                    self.index = index;
                    // An open note reads it: its links (K1) and its backlink count (K9).
                    shown = self.note.is_some();
                }
            }
            IndexEvent::Found { generation, index, hits } => {
                self.search.accept(generation, index, hits);
            }
            IndexEvent::Switched { generation, index, positions } => {
                self.quick_switch.accept(generation, index, positions);
            }
        }
        // A frame is owed only when something on screen reads the answer: the quick switcher
        // does, and so does an open note (K9, the backlink count).
        let answered = shell::palette::index_answered(self);
        if !answered && !shown {
            self.nothing_changed();
        }
        Vec::new()
    }

    // --- the open note -----------------------------------------------------------------------

    pub fn set_focus(&mut self, screen: ScreenId) {
        let reachable = match screen {
            NOTE => self.note.is_some(),
            EXPLORER => self.layout().explorer.is_some(),
            _ => screens::find(screen).context.is_some(),
        };
        if reachable {
            // Going to a pane leaves the screen that covers it (a new note from settings).
            if self.full_screen.is_some_and(|open| open != screen) {
                self.full_screen = None;
                self.settings.forget();
            }
            self.focus = screen;
        }
    }

    /// Opens a note in the main pane, as a tab (W1), saving the one it replaces.
    pub fn open_note(&mut self, id: &str) -> Vec<Command> {
        shell::open(self, id)
    }

    /// Puts a note the store has just made in the main pane. The caller has saved the one it
    /// replaces.
    pub(crate) fn show(&mut self, mut open: Open) {
        shell::before_show(self);
        open.editor.set_mode(self.modes.get(&open.id).copied().unwrap_or_default());
        self.note = Some(open);
        self.notice = None;
        self.set_focus(NOTE);
        self.sync_viewport();
        shell::after_show(self);
    }

    /// Applies an edit or motion to the open note.
    pub fn edit(&mut self, action: Action) -> Vec<Command> {
        let now = self.now;
        // The note pane's own keys come first (↑ on the first row goes to the title).
        if let Some(commands) = screens::note::intercept(self, &action) {
            return commands;
        }
        let Some(open) = self.note.as_mut() else { return Vec::new() };
        let typed = matches!(action, Action::Insert(_) | Action::Backspace);
        let outcome = open.editor.apply(action, now);
        if outcome.changed {
            open.dirty_at = Some(now);
        }
        // The `[[` completion list follows what was typed (K2).
        screens::complete::after_edit(self, typed);
        let mut commands: Vec<Command> = outcome.clipboard.map(Command::Copy).into_iter().collect();
        if let Some(follow) = outcome.follow {
            commands.extend(screens::note::follow(self, follow));
        }
        commands.extend(screens::note::pasted(self, outcome.pasted));
        commands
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
        let mut commands = match event {
            Event::Key(key) => self.on_key(key),
            Event::Mouse(mouse) => self.on_mouse(mouse),
            // M2: a paste that is nothing but paths of attachable files attaches them.
            Event::Paste(text) => match attach::paste(self, &text) {
                Some(commands) => commands,
                None => (screens::find(self.focus).text)(self, &text),
            },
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
                let autosave = self.autosave_deadline().is_some_and(|deadline| now >= deadline);
                let mut commands = if autosave { self.flush_draft() } else { Vec::new() };
                let (changed, sync) = self.sync.tick(now);
                commands.extend(sync);
                if !autosave && !changed {
                    self.nothing_changed();
                }
                commands
            }
            Event::Store(event) => self.on_store(event),
            Event::Sync(event) => {
                let mut commands = attach::on_sync(self, &event);
                commands.extend(sync::on_event(self, event));
                commands
            }
            Event::Index(event) => self.on_index(event),
            Event::Graph(event) => {
                // A frame of a graph that is not on screen is no reason to draw.
                if !crate::graph::on_event(self, event) {
                    self.nothing_changed();
                }
                Vec::new()
            }
            Event::Notice(message) => {
                self.notice = Some(message);
                Vec::new()
            }
            Event::Refine(event) => refine::on_event(self, event),
            Event::Export(event) => export::on_event(self, event),
            Event::Files(event) => attach::on_event(self, event),
            Event::Remote(event) => crate::remote::on_event(self, event),
            Event::FocusGained => crate::remote::focus_gained(self),
            Event::Terminate => self.quit(),
        };
        refine::after_update(self, &mut commands);
        export::after_update(self);
        // Leaving the title field renames the note, however the focus left it (E13).
        commands.extend(screens::title::settle(self));
        screens::complete::settle(self);
        shell::after_update(self, &mut commands);
        crate::graph::after_update(self, &mut commands);
        screens::note::index_changed(self);
        attach::after_update(self, &mut commands);
        crate::remote::after_update(self, &mut commands);
        commands
    }

    fn on_key(&mut self, key: KeyEvent) -> Vec<Command> {
        if key.kind == KeyEventKind::Release {
            self.nothing_changed();
            return Vec::new();
        }
        let focused = screens::find(self.focus);
        // An open completion list takes its keys before the editor does (K2); then the refine
        // bar's keys, while the note with the keyboard has one.
        let own = focused.context.unwrap_or(Context::Global);
        let mut contexts = Vec::with_capacity(4);
        if screens::complete::is_open(self) {
            contexts.push(Context::Completion);
        }
        contexts.extend(refine::key_context(self));
        contexts.extend([own, Context::Global]);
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
        if let Some(id) = self.full_screen {
            if mouse.kind == MouseEventKind::Moved {
                self.nothing_changed();
                return Vec::new();
            }
            let area = Rect::new(0, 0, self.size.0, self.size.1);
            return (screens::find(id).mouse)(self, mouse, area);
        }
        // A dialog of attachments is modal.
        if mouse.kind != MouseEventKind::Moved
            && let Some(commands) = attach::dialog::mouse(self, mouse)
        {
            return commands;
        }
        // A popup takes every press while it is open, and the pane borders drag.
        if mouse.kind != MouseEventKind::Moved
            && let Some(commands) = shell::overlay::mouse(self, mouse)
        {
            return commands;
        }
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
                // Only the graph answers to a pointer that just moves: the node under it is lit.
                if !crate::graph::screen::hover(self, mouse) {
                    self.nothing_changed();
                }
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
        shell::store_event(self, &event);
        match event {
            StoreEvent::Trashed(notes) => shell::set_trash(self, notes),
            StoreEvent::Notes(notes) => {
                let mut commands = self.set_notes(notes);
                if let Some(setup) = self.pending_sync.take() {
                    let now = self.now;
                    commands.extend(self.sync.start(setup, now));
                }
                return commands;
            }
            StoreEvent::Created(note) => {
                self.select_when_listed = Some(note.id.clone());
                self.show(Open::new(&note));
                self.sync.local_write(self.now);
            }
            StoreEvent::Kept(note)
                if self
                    .orphan_other
                    .as_ref()
                    .is_some_and(|(open, split)| *split && open.editor.text() == note.content) =>
            {
                // Typed in the split pane: the copy opens there, as the editor was (caret, mode,
                // undo); the main pane and the keyboard stay where they are.
                let Some((mut open, _)) = self.orphan_other.take() else { return Vec::new() };
                open.id.clone_from(&note.id);
                open.title.clone_from(&note.title);
                open.saved_revision = open.editor.revision();
                open.dirty_at = None;
                open.in_flight = None;
                // Set straight in: the store's list with the copy comes after this answer, and
                // the split is kept by the shell once the copy is listed.
                open.editor.set_index(self.index.clone(), &note.id);
                self.shell.split = Some(note.id.clone());
                self.shell.other = Some(open);
                self.sync_viewport();
                shell::toast::info(self, DELETED_ELSEWHERE);
                self.sync.local_write(self.now);
                return Vec::new();
            }
            StoreEvent::Kept(note) => {
                let commands = self.flush_draft();
                // The main pane's note, when the keyboard was in the split pane.
                if self.orphan.is_none()
                    && let Some((open, false)) = self.orphan_other.take()
                {
                    self.orphan = Some(open);
                }
                // The editor that held the text opens again as it was (caret, mode, undo), now
                // on the copy, so typing carries on where it stopped.
                let held = self.orphan.take().filter(|open| open.editor.text() == note.content);
                let mut open = held.unwrap_or_else(|| Open::new(&note));
                let mode = open.editor.mode();
                open.id.clone_from(&note.id);
                open.title.clone_from(&note.title);
                open.saved_revision = open.editor.revision();
                open.dirty_at = None;
                open.in_flight = None;
                self.select_when_listed = Some(note.id.clone());
                self.show(open);
                if let Some(open) = &mut self.note {
                    open.editor.set_mode(mode);
                }
                self.notice = Some(DELETED_ELSEWHERE.to_owned());
                self.sync.local_write(self.now);
                return commands;
            }
            StoreEvent::CreatedForLink { note, source, revision, from, head } => {
                screens::complete::created(self, &note, &source, revision, (from, head));
                self.sync.local_write(self.now);
            }
            // The rename and the notes it rewrote go to the server like any other write.
            StoreEvent::Renamed => self.sync.local_write(self.now),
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
                // `kickPush`: the write reaches the server 1.5 s after the last one.
                self.sync.local_write(self.now);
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
            // A toast, or the explorer's error view when the list never arrived: `shell::store_event`.
            StoreEvent::Failed(_) => {}
            StoreEvent::Fatal(error) => {
                self.fatal = Some(error);
                self.quitting = true;
                return vec![Command::Quit];
            }
        }
        Vec::new()
    }
}
