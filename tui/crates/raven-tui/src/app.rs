//! The app: all of its state, and the two functions the runtime calls.
//!
//! `update` takes an event and returns commands; it does no IO and reads no clock (the time
//! comes in with the event), so a test can drive the whole app with scripted events. `view`
//! draws the state. Screens, commands and keys are looked up in their registries
//! (`screens`, `commands`, `keymap`) — this file does not know any of them by name except the
//! two it needs to place.

use std::collections::HashMap;
use std::sync::Arc;

use crossterm::event::{KeyCode, KeyEvent, KeyEventKind, KeyModifiers, MouseEvent, MouseEventKind};
use ratatui::Frame;
use ratatui::layout::{Position, Rect};
use raven_core::Note;
use raven_core::editor::{Action, Mode};
use raven_core::knowledge::{NoteIndex, SearchHit};

use crate::commands;
use crate::event::{Command, Event, StoreEvent, StoreRequest};
use crate::index_worker::{Asked, IndexEvent, IndexRequest};
use crate::keymap::{self, Context, Mode as KeyMode, Resolved, Target};
use crate::screens::list;
use crate::screens::note::Open;
use crate::screens::{self, COMMAND_ROW, LIST, NOTE, PAGE_HEADER, STATUS_ROW, ScreenId};
use crate::shell::{self, Page};
use crate::sync::{self, Setup, SyncState};
use crate::theme::Theme;
use crate::{attach, export, refine};

/// W12: the text is saved this long after the last change (`AUTOSAVE_MS` in `noteDraft.svelte.ts`).
pub const AUTOSAVE_MS: u64 = 800;
/// Said under the copy that keeps the unsaved text of a note deleted elsewhere. The cause comes
/// first: the status bar cuts a long sentence short.
pub const DELETED_ELSEWHERE: &str = "deleted on another device: your unsaved text is kept in this copy";

pub struct App {
    /// The lock of the open note between raven-tui apps (`notelock`).
    pub note_lock: crate::notelock::State,
    pub theme: Theme,
    pub size: (u16, u16),
    /// The time of the event being handled, in milliseconds on any monotonic clock.
    pub now: u64,
    /// The store's latest snapshot of the notes.
    pub notes: Arc<Vec<Note>>,
    /// The first snapshot has arrived (so an empty list really is empty).
    pub loaded: bool,
    /// The list page (v2 §1.2).
    pub list: list::State,
    /// The editor page's note; `None` while the editor is not on the page stack.
    pub note: Option<Open>,
    /// The view mode of every note that is not in live preview (W6, `twozero.notes.modes`).
    pub modes: HashMap<String, Mode>,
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
    /// The next frame is drawn on a cleared screen (the runtime clears it): something was
    /// written outside ratatui (the text-sizing question).
    pub clear_screen: bool,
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
    /// Sync as the UI sees it: the pill's status, the timers, the server and token in use.
    pub sync: SyncState,
    /// The note's title while it is being edited (E13).
    pub title: screens::title::State,
    /// Sync starts once the store has answered: the launch configuration waits here until then.
    pending_sync: Option<Setup>,
    /// The page shell (v2 V3): the page stack, the popup, the command row, messages.
    pub shell: shell::State,
    /// ✦ refine (phase 10): the queue of refines and whether the OpenAI key is set up.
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
    /// The editor page's vim engine (v2 V5): registers, macros, marks, jumps.
    pub vim: crate::vim_editor::State,
}

/// Text a sync pull changed underneath an open, clean note goes in as one undo step: the part
/// that differs is replaced, so the cursor keeps its place around it (v2 §1.3).
fn pulled(open: &mut Open, text: &str) {
    use raven_core::vim::{Buffer, Edit, Group, Transaction};
    let text = raven_core::editor::normalize_newlines(text);
    let old: Vec<char> = open.editor.text().chars().collect();
    let new: Vec<char> = text.chars().collect();
    let prefix = old.iter().zip(&new).take_while(|(a, b)| a == b).count();
    let suffix =
        old[prefix..].iter().rev().zip(new[prefix..].iter().rev()).take_while(|(a, b)| a == b).count();
    let insert: String = new[prefix..new.len() - suffix].iter().collect();
    let head = open.editor.selection().head;
    Buffer::apply(
        &mut open.editor,
        Transaction {
            edits: vec![Edit::new(prefix, old.len() - suffix - prefix, insert)],
            group: Group::New,
            cursor: head,
        },
    );
    let len = open.editor.len_chars();
    let removed = old.len() - suffix - prefix;
    let added = new.len() - suffix - prefix;
    let head = if head <= prefix {
        head
    } else if head >= prefix + removed {
        head - removed + added
    } else {
        prefix
    };
    open.editor.set_selection(raven_core::editor::Selection::caret(head.min(len)));
    // The store has this text already.
    open.saved_revision = open.editor.revision();
}

/// The longest note title the terminal's title shows, in characters (a tab has little room).
pub const TITLE_CHARS: usize = 60;

/// A title for the terminal's title bar: one line, control characters gone, at most
/// [`TITLE_CHARS`] characters (cut at a word where it can, with `…`).
pub fn shorten_title(title: &str) -> String {
    let clean: String = title.chars().map(|c| if c.is_control() { ' ' } else { c }).collect();
    let clean = clean.split_whitespace().collect::<Vec<_>>().join(" ");
    if clean.chars().count() <= TITLE_CHARS {
        return clean;
    }
    let cut: String = clean.chars().take(TITLE_CHARS - 1).collect();
    let cut = match cut.rfind(' ') {
        Some(at) if at > TITLE_CHARS / 2 => cut[..at].to_owned(),
        _ => cut,
    };
    format!("{}\u{2026}", cut.trim_end())
}

/// A note held by another raven-tui: its text goes back to the store's, nothing waits to be
/// saved (`notelock`).
pub(crate) fn put_back(open: &mut Open, text: &str) {
    if open.editor.text() != raven_core::editor::normalize_newlines(text) {
        pulled(open, text);
    }
    open.dirty_at = None;
    open.in_flight = None;
    open.saved_revision = open.editor.revision();
}

/// Where each screen goes for a terminal size (v2 §1): the page on top, the two rows.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Layout {
    /// The whole page, above the status row.
    pub page: Rect,
    /// The editor page's header (`‹ notes`, the title), when the editor is on top.
    pub header: Option<Rect>,
    /// Where the page's screen draws: the page, under the header if there is one.
    pub note: Rect,
    /// The screen of the page on top.
    pub content: ScreenId,
    /// The status row, with the rule above it when there is room.
    pub status_row: Option<Rect>,
    pub command_row: Option<Rect>,
}

impl Layout {
    pub fn regions(&self) -> impl Iterator<Item = (ScreenId, Rect)> {
        [
            self.header.map(|area| (PAGE_HEADER, area)),
            Some((self.content, self.note)),
            self.status_row.map(|area| (STATUS_ROW, area)),
            self.command_row.map(|area| (COMMAND_ROW, area)),
        ]
        .into_iter()
        .flatten()
    }
}

impl App {
    pub fn new(theme: Theme, size: (u16, u16)) -> Self {
        Self {
            note_lock: crate::notelock::State::default(),
            theme,
            size,
            now: 0,
            notes: Arc::new(Vec::new()),
            loaded: false,
            list: list::State::default(),
            note: None,
            modes: HashMap::new(),
            index: Arc::default(),
            index_generation: 0,
            search: Asked::default(),
            quick_switch: Asked::default(),
            focus: LIST,
            notice: None,
            fatal: None,
            quitting: false,
            clear_screen: false,
            needs_draw: true,
            drew_before: true,
            next_seq: 0,
            pointer_owner: None,
            select_when_listed: None,
            orphan: None,
            sync: SyncState::default(),
            title: screens::title::State::default(),
            pending_sync: None,
            shell: shell::State::default(),
            refine: refine::State::default(),
            export: export::State::default(),
            graph: crate::graph::State::default(),
            attach: attach::State::default(),
            hnotes: crate::hnotes::State::default(),
            links: crate::links::State::default(),
            vim: crate::vim_editor::State::default(),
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
        // Every page, the attachment viewer too (V6), has the shared status and command rows.
        let layout = self.layout();
        for (id, area) in layout.regions() {
            (screens::find(id).render)(self, frame, area);
        }
        shell::overlay::render(self, frame, layout.page);
        attach::dialog::render(self, frame, area);
        // A 256-colour terminal gets no RGB, whatever drew it (S11).
        self.theme.fit(frame.buffer_mut());
        self.needs_draw = false;
    }

    /// The terminal's title (S10): the page's subject, then the app's.
    pub fn window_title(&self) -> String {
        // Owner 2026-11-16: "the terminal tab name should be raven . <note name>": the note's
        // title on its pages (the editor, an attachment of it in the viewer, a handwritten
        // note), "raven" alone everywhere else.
        let note_title = || {
            self.note
                .as_ref()
                .map(|open| if open.title.is_empty() { "untitled".to_owned() } else { open.title.clone() })
        };
        let subject = match shell::top(self) {
            Page::List | Page::Graph => None,
            Page::Editor => note_title(),
            Page::Hnote(id) => Some(crate::hnotes::title(self, id)),
            Page::Viewer => {
                note_title().or_else(|| self.attach.viewer.as_ref().map(|viewer| viewer.name.clone()))
            }
        };
        match subject {
            Some(subject) => format!("raven \u{b7} {}", shorten_title(&subject)),
            None => "raven".to_owned(),
        }
    }

    /// The vim mode the keyboard is in: the engine's on the editor page, Normal elsewhere.
    pub fn mode(&self) -> KeyMode {
        if *shell::top(self) == Page::Editor {
            crate::vim_editor::key_mode(crate::vim_editor::mode(self))
        } else if shell::viewer_open(self)
            && self.attach.viewer.as_ref().is_some_and(|viewer| viewer.anchor.is_some())
        {
            // Lines selected in a PDF's text layer (V6).
            KeyMode::Visual
        } else {
            KeyMode::Normal
        }
    }

    /// The count typed before a list key (`5j`), taken once.
    pub fn take_count(&mut self) -> Option<usize> {
        self.shell.pending.count.take()
    }

    /// Selects the note `id` in the list once a snapshot holding it arrives.
    pub(crate) fn select_when_listed(&mut self, id: &str) {
        self.select_when_listed = Some(id.to_owned());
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
    pub(crate) fn nothing_changed(&mut self) {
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
            crate::notelock::deadline(self),
        ]
        .into_iter()
        .flatten()
        .min()
    }

    fn autosave_deadline(&self) -> Option<u64> {
        self.note.as_ref().and_then(|open| open.dirty_at).map(|at| at + AUTOSAVE_MS)
    }

    // --- the note list -----------------------------------------------------------------------

    /// The rows of the list page.
    pub fn list_len(&self) -> usize {
        self.list.rows.len()
    }

    /// The note on row `index` of the list (notes or trash).
    pub fn listed(&self, index: usize) -> Option<&Note> {
        list::note_at(self, index)
    }

    /// Takes the store's new list and asks the index thread for its index.
    fn set_notes(&mut self, notes: Arc<Vec<Note>>) -> Vec<Command> {
        self.index_generation += 1;
        let request = IndexRequest::Notes { generation: self.index_generation, notes: notes.clone() };
        let created = self.select_when_listed.take();
        let kept = list::selected_id(self);
        self.notes = notes;
        self.loaded = true;
        // The list follows the selection to its new row; a snapshot that moves nothing
        // leaves a list the wheel has scrolled where it is.
        let to_notes = created.is_some() && self.list.mode == list::ListMode::Trash;
        if to_notes {
            list::set_mode(self, list::ListMode::Notes);
        }
        list::rebuild(self, created.as_deref().or(kept.as_deref()), created.is_some());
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
                        // One undo step, so `u` takes the pull back (v2 V5).
                        pulled(open, &note.content);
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
                    // The editor page goes with its note (`shell::after_update`).
                }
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
                    // An open note reads it: its links (K1) and its backlink count (K9); so does
                    // the list (each row's tags).
                    shown = self.note.is_some() || *shell::top(self) == Page::List;
                }
            }
            IndexEvent::Found { generation, index, hits } => {
                self.search.accept(generation, index, hits);
            }
            IndexEvent::Switched { generation, index, positions } => {
                self.quick_switch.accept(generation, index, positions);
            }
        }
        // A frame is owed only when something on screen reads the answer: the list's `/`
        // search does, and so do the list's tags and an open note (K9, the backlink count).
        let answered = list::search_answered(self);
        if !answered && !shown {
            self.nothing_changed();
        }
        Vec::new()
    }

    // --- the open note -----------------------------------------------------------------------

    pub fn set_focus(&mut self, screen: ScreenId) {
        let reachable = match screen {
            NOTE => self.note.is_some(),
            LIST => *shell::top(self) == Page::List,
            _ => screens::find(screen).context.is_some(),
        };
        if reachable {
            self.focus = screen;
        }
    }

    /// Opens a note in the editor page (pushed over the list or the graph), saving the one it
    /// replaces.
    pub fn open_note(&mut self, id: &str) -> Vec<Command> {
        shell::open(self, id)
    }

    /// Puts a note the store has just made in the editor page. The caller has saved the one it
    /// replaces.
    pub(crate) fn show(&mut self, mut open: Open) -> Vec<Command> {
        shell::before_show(self);
        open.editor.set_mode(self.modes.get(&open.id).copied().unwrap_or_default());
        self.note = Some(open);
        self.notice = None;
        self.set_focus(NOTE);
        self.sync_viewport();
        shell::after_show(self)
    }

    /// Applies an edit or motion to the open note.
    pub fn edit(&mut self, action: Action) -> Vec<Command> {
        let now = self.now;
        if self.note.is_none() {
            return Vec::new();
        }
        // An edit is an undo step of its own, or part of the insert session (v2 V5).
        let group = action.edits().then(|| self.vim.engine.host_group());
        let Some(open) = self.note.as_mut() else { return Vec::new() };
        let typed = matches!(action, Action::Insert(_) | Action::Backspace);
        if let Some(group) = group {
            open.editor.begin_group(match group {
                raven_core::vim::Group::New => raven_core::editor::Grouping::New,
                raven_core::vim::Group::Join => raven_core::editor::Grouping::Join,
            });
        }
        let outcome = open.editor.apply(action, now);
        if group.is_some() {
            open.editor.end_group();
        }
        if outcome.changed {
            open.dirty_at = Some(now);
        }
        // The `[[` completion list follows what was typed (K2).
        screens::complete::after_edit(self, typed);
        let mut commands: Vec<Command> = outcome.clipboard.map(Command::Copy).into_iter().collect();
        if let Some(follow) = outcome.follow {
            commands.extend(screens::note::follow(self, follow));
        }
        // K7 (a pasted Linear issue's title from the server's Linear connection) is gone with
        // the connections (v2 V1); the link itself is still written as `[label](url)` (K6).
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
        let mut commands =
            vec![Command::Store(StoreRequest::Save { id: open.id.clone(), content, seq: self.next_seq })];
        // The undo file goes with the text (v2 V5, `~/.raven/undo/<id>`).
        if let Some(bytes) = open.editor.history_file() {
            commands
                .push(Command::Store(StoreRequest::SaveUndo { id: open.id.clone(), bytes: bytes.into() }));
        }
        commands
    }

    /// The editor wraps to the pane it is drawn in; keep it told before keys are applied.
    pub fn sync_viewport(&mut self) {
        let text = screens::note::areas(self.layout().note, screens::note::chrome(self)).text;
        if let Some(open) = &mut self.note
            && text.width >= 2
            && text.height >= 1
        {
            open.editor.set_viewport(text.width, text.height);
            // Room under the text (owner 2026-11-16: "when editing the note at the bottom of
            // the page, i need more room at the bottom"): the view scrolls past the end until
            // the last line is about halfway up, and `scrolloff` rows stay under the cursor.
            open.editor.set_scroll_past_end(true);
            if open.editor.scrolloff() != self.vim.scrolloff {
                open.editor.set_scrolloff(self.vim.scrolloff);
            }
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
            // The clipboard's text: Ctrl-V's answer, or what the unnamed register reads (v2 V5).
            Event::Clipboard(text) => {
                let wanted = std::mem::take(&mut self.vim.paste_wanted);
                self.vim.clipboard_read(text.clone());
                match text {
                    Some(text) if wanted && self.focus == NOTE => (screens::find(NOTE).text)(self, &text),
                    _ => {
                        self.nothing_changed();
                        Vec::new()
                    }
                }
            }
            Event::Resize(width, height) => {
                self.size = (width, height);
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
            Event::CopyFailed => {
                self.shell.toasts.clear();
                crate::shell::toast::error(self, crate::clipboard::COPY_FAILED);
                Vec::new()
            }
            Event::Refine(event) => refine::on_event(self, event),
            Event::Export(event) => export::on_event(self, event),
            Event::Files(event) => attach::on_event(self, event),
            Event::Remote(event) => crate::remote::on_event(self, event),
            Event::FocusGained => {
                // Text copied in another app is what `p` puts next.
                let mut commands = crate::remote::focus_gained(self);
                commands.push(Command::RefreshClipboard);
                commands
            }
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
        crate::headings::after_update(self);
        crate::remote::after_update(self, &mut commands);
        crate::vim_editor::after_update(self, &mut commands);
        crate::notelock::after_update(self, &mut commands);
        commands
    }

    fn on_key(&mut self, key: KeyEvent) -> Vec<Command> {
        if key.kind == KeyEventKind::Release {
            self.nothing_changed();
            return Vec::new();
        }
        // A `y/n` question takes the next key: `y` is yes, anything else no.
        if let Some(confirm) = self.shell.confirm.take() {
            let yes = matches!(key.code, KeyCode::Char('y' | 'Y'))
                && !key.modifiers.contains(KeyModifiers::CONTROL);
            return if yes { list::confirmed(self, confirm) } else { Vec::new() };
        }
        // A key typed after a message clears it, as vim's command line does.
        self.shell.toasts.clear();
        // The editor page is vim (v2 V5): its keys go to the engine.
        if let Some(commands) = crate::vim_editor::on_key(self, key) {
            return commands;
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
        let mode = self.mode();
        // Normal mode reads a count first (`5j`, `12G`); `0` only once one has begun.
        let chord = keymap::Chord::from_event(key);
        if matches!(own, Context::List | Context::Viewer | Context::Hnote)
            && self.shell.pending.key.is_none()
            && !chord.ctrl
            && !chord.alt
            && let KeyCode::Char(digit @ '0'..='9') = chord.code
            && (digit != '0' || self.shell.pending.count.is_some())
        {
            let count = self.shell.pending.count.unwrap_or(0);
            let next = count.saturating_mul(10).saturating_add(digit as usize - '0' as usize);
            self.shell.pending.count = Some(next.min(99_999));
            return Vec::new();
        }
        let pending = self.shell.pending.key.take();
        match keymap::resolve_in(&contexts, mode, pending, key) {
            Resolved::Row(binding) => {
                let commands = match &binding.target {
                    Target::Command(id) => self.run_command(id),
                    Target::Edit(action) => self.edit(action.clone()),
                };
                self.shell.pending.count = None;
                return commands;
            }
            Resolved::Pending(first) => {
                self.shell.pending.key = Some(first);
                return Vec::new();
            }
            Resolved::None
                if pending.is_some() || matches!(own, Context::List | Context::Viewer | Context::Hnote) =>
            {
                // A broken sequence, or a key the list has no use for: forget the count.
                if pending.is_none() && self.shell.pending.count.is_none() {
                    self.nothing_changed();
                }
                self.shell.pending = shell::Pending::default();
                return Vec::new();
            }
            Resolved::None => {}
        }
        // Not a chord: a printable key is text for the focused screen.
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
        if shell::viewer_open(self) {
            if mouse.kind == MouseEventKind::Moved {
                self.nothing_changed();
                return Vec::new();
            }
            let area = Rect::new(0, 0, self.size.0, self.size.1);
            return (screens::find(screens::ATTACH_VIEWER).mouse)(self, mouse, area);
        }
        // A dialog of attachments is modal.
        if mouse.kind != MouseEventKind::Moved
            && let Some(commands) = attach::dialog::mouse(self, mouse)
        {
            return commands;
        }
        // A popup takes every press while it is open.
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
        if let Some(open) = shell::store_event(self, &event) {
            self.shell.quiet_copies += 1;
            let content = open.editor.text().into();
            return vec![Command::Store(StoreRequest::KeepCopy { title: open.title, content })];
        }
        match event {
            StoreEvent::Trashed(notes) if self.loaded && *notes == *self.shell.trash => {
                self.nothing_changed()
            }
            StoreEvent::Trashed(notes) => shell::set_trash(self, notes),
            StoreEvent::Notes(notes) => {
                // A list read again because another connection wrote (`store_worker`) that is
                // the list already shown changes nothing: no frame, no index request.
                if self.loaded && self.pending_sync.is_none() && *notes == *self.notes {
                    self.nothing_changed();
                    return Vec::new();
                }
                let mut commands = self.set_notes(notes);
                if let Some(setup) = self.pending_sync.take() {
                    let now = self.now;
                    commands.extend(self.sync.start(setup, now));
                }
                return commands;
            }
            StoreEvent::Created(note) => {
                self.select_when_listed = Some(note.id.clone());
                let commands = self.show(Open::new(&note));
                // `A`: a new note is typed into at once (v2 §1.2).
                if std::mem::take(&mut self.vim.insert_new) {
                    crate::vim_editor::insert_if_empty(self);
                }
                self.sync.local_write(self.now);
                return commands;
            }
            // The copy of a note left before its save landed: listed, not opened.
            StoreEvent::Kept(note) if self.shell.quiet_copies > 0 => {
                self.shell.quiet_copies -= 1;
                self.select_when_listed = Some(note.id.clone());
                shell::toast::info(self, DELETED_ELSEWHERE);
                self.sync.local_write(self.now);
            }
            StoreEvent::Kept(note) => {
                let mut commands = self.flush_draft();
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
                commands.extend(self.show(open));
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
            // The undo file of the note just opened (v2 V5): taken when it fits the text.
            StoreEvent::Undo { id, bytes } => {
                if let Some(open) = &mut self.note
                    && open.id == id
                    && !open.editor.has_history()
                    && let Some(bytes) = bytes
                    && let Some(history) =
                        raven_core::editor::UndoHistory::from_file(&bytes, &open.editor.text())
                    && open.editor.adopt_history(history)
                {
                    open.opened_depth = open.editor.history_depth().0;
                }
                self.nothing_changed();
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
                // `kickPush`: the write reaches the server 1.5 s after the last one.
                self.sync.local_write(self.now);
            }
            StoreEvent::SaveFailed { id, seq, error } => {
                if let Some(open) = &mut self.note
                    && open.id == id
                {
                    if open.in_flight.is_some_and(|(sent, _)| sent == seq) {
                        // The text stays pending: the next change, or quitting, sends it again.
                        open.in_flight = None;
                    }
                    self.notice = Some(format!("could not save: {error}"));
                }
            }
            // A toast, or the explorer's error view when the list never arrived: `shell::store_event`.
            StoreEvent::Failed(_) => {}
            // Another raven-tui wrote: a note of its waits to be pushed by whichever app syncs.
            StoreEvent::Kicked => {
                if self.sync.follower {
                    self.nothing_changed();
                } else {
                    self.sync.local_write(self.now);
                }
            }
            StoreEvent::Fatal(error) => {
                self.fatal = Some(error);
                self.quitting = true;
                return vec![Command::Quit];
            }
        }
        Vec::new()
    }
}

#[cfg(test)]
mod title_tests {
    #[test]
    fn the_window_title_is_one_clean_line_of_sixty_characters_at_most() {
        assert_eq!(super::shorten_title("plan\tb\n\x1b]2;x"), "plan b ]2;x");
        let long = "word ".repeat(30);
        let short = super::shorten_title(&long);
        assert!(short.chars().count() <= super::TITLE_CHARS && short.ends_with('\u{2026}'), "{short}");
        assert!(!short.contains("wo\u{2026}"), "cut at a word: {short}");
    }
}
