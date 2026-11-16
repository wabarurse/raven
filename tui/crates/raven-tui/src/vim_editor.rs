//! The editor page's vim layer (v2 plan §1.3, §2, phase V5): the engine of `raven_core::vim`
//! drives the note's [`Editor`](raven_core::editor::Editor).
//!
//! Every key the editor page gets comes here first ([`on_key`]). A few are the page's own (the
//! rows of `keymap/editor.rs`: the insert-mode formatting chords, Ctrl-Shift-Z, the `[[`
//! list's keys); everything else is a vim key and goes to the engine, which edits the editor
//! through `vim::Buffer` (one history: vim's undo steps are the editor's), and hands back what
//! only the page can do (`R` refine, `K` peek, `Q` back, `gd`, `gr`, `gx`, folds, `:w`, …).
//!
//! Insert mode types through the editor core rather than the engine, so lists continue on
//! Enter, Tab nests and moves between table cells, and `[[` opens its completion as before
//! (v1 E6, E10, K2); the engine is told what was typed ([`Vim::host_typed`]) so `.` repeats it,
//! and joins those edits to the insert session's undo step ([`Vim::host_group`]).
//!
//! The engine keeps one cursor; the editor's selection follows it ([`sync_editor`]), and a
//! selection changed outside the engine (a click, a refine, a followed link) moves it back
//! ([`after_update`]). Registers, macros, the last search and `.` are shared by every note, as
//! in vim; marks and the jump list are kept per note while another one is open, and a second
//! jump list across notes makes `Ctrl-O` / `Ctrl-I` walk back to the notes left (§1).

use std::collections::HashMap;
use std::sync::{Arc, Mutex};

use crossterm::event::{KeyCode, KeyEvent, KeyModifiers};
use raven_core::editor::{Action, Follow, Grouping, LinkKind, Mode as ViewMode, Selection};
use raven_core::vim::{self, AppKey, Clipboard, Effect, ExCommand, Key, ModeView, NoteState, Vim};

use crate::app::App;
use crate::event::Command;
use crate::keymap::{self, Context, Mode as KeyMode, Resolved, Target};
use crate::screens::{self, NOTE};
use crate::shell::{self, Page, toast};

/// The unnamed register is the system clipboard (`clipboard=unnamedplus`). The app reads the
/// clipboard on its own thread, so the engine sees the last text known: what raven copied, or
/// what the clipboard held when the editor was opened or the terminal got the focus back.
#[derive(Default)]
struct Clip {
    text: Option<String>,
    /// Copies the engine made since the app last looked: they go to the system clipboard.
    outgoing: Vec<String>,
}

struct SharedClip(Arc<Mutex<Clip>>);

impl Clipboard for SharedClip {
    fn get(&mut self) -> Option<String> {
        self.0.lock().ok().and_then(|clip| clip.text.clone())
    }
    fn set(&mut self, text: &str) {
        if let Ok(mut clip) = self.0.lock() {
            clip.text = Some(text.to_owned());
            clip.outgoing.push(text.to_owned());
        }
    }
}

/// Lines one notch of the wheel scrolls: vim's `mousescroll=ver:3`, i.e. `3 Ctrl-E` / `3 Ctrl-Y`.
pub const WHEEL_LINES: usize = 3;

pub struct State {
    pub engine: Vim,
    clip: Arc<Mutex<Clip>>,
    /// The marks and jumps of each note left during this run.
    notes: HashMap<String, NoteState>,
    /// Notes left by following links, `:e`, search: `(note id, offset)`, oldest first.
    jumps: Vec<(String, usize)>,
    jump_at: usize,
    /// The note before this one (`Ctrl-^`).
    pub alternate: Option<String>,
    /// A walk of the jump list is opening a note: it records no jump.
    walking: bool,
    /// The editor's revision and selection as this module last left them: anything else was
    /// changed outside the engine.
    last: Option<(String, u64, Selection)>,
    /// Where a mouse press landed (a drag selects from there).
    press: Option<usize>,
    /// The paste the user asked for (Ctrl-V) waits for the clipboard's answer.
    pub paste_wanted: bool,
    /// Insert mode's Ctrl-R was typed: the next key names a register (the engine's).
    register_next: bool,
    /// `A` asked for a new note: it opens in Insert mode.
    pub insert_new: bool,
    /// `:set nu` / `:set rnu` (defaults: `[display] line_numbers`).
    pub numbers: bool,
    pub relative: bool,
    /// `:set scrolloff=N` (`so`): rows kept between the cursor and the top / bottom of the
    /// editor area; [`SCROLLOFF`] by default.
    pub scrolloff: u16,
    /// The view was scrolled (Ctrl-E, Ctrl-Y, `zt`, the wheel, …) and left the cursor here
    /// (`(revision, offset)`): until it moves or the text changes, it is kept in view without
    /// the `scrolloff` margins.
    pub scrolled: Option<(u64, usize)>,
    /// The last key yanked (copied without changing the text): "copied" is said.
    yanked: bool,
    /// The last screen-row step (`j` / `k` / ↓ / ↑): where it left the cursor and the cell it
    /// aims for, so a run of steps keeps its column across short rows.
    display_goal: Option<(usize, usize)>,
}

/// The default `scrolloff` (owner 2026-11-16: room under the line being typed).
pub const SCROLLOFF: u16 = 5;

impl Default for State {
    fn default() -> Self {
        let clip = Arc::new(Mutex::new(Clip::default()));
        let mut engine = Vim::new(Box::new(SharedClip(clip.clone())));
        engine.options.scrolloff = usize::from(SCROLLOFF);
        Self {
            engine,
            clip,
            notes: HashMap::new(),
            jumps: Vec::new(),
            jump_at: 0,
            alternate: None,
            walking: false,
            last: None,
            press: None,
            paste_wanted: false,
            register_next: false,
            display_goal: None,
            insert_new: false,
            numbers: false,
            relative: false,
            scrolloff: SCROLLOFF,
            scrolled: None,
            yanked: false,
        }
    }
}

impl State {
    /// The system clipboard's text, as the clipboard thread read it.
    pub fn clipboard_read(&mut self, text: Option<String>) {
        if let (Some(text), Ok(mut clip)) = (text, self.clip.lock()) {
            clip.text = Some(raven_core::editor::normalize_newlines(&text));
        }
    }

    fn has_copies(&self) -> bool {
        self.clip.lock().is_ok_and(|clip| !clip.outgoing.is_empty())
    }

    fn take_copies(&mut self) -> Vec<String> {
        self.clip.lock().map(|mut clip| std::mem::take(&mut clip.outgoing)).unwrap_or_default()
    }
}

// --- what the rest of the app asks --------------------------------------------------------------

/// Whether the vim engine has the keyboard: the editor page on top with its note and the focus.
pub fn active(app: &App) -> bool {
    app.focus == NOTE && app.note.is_some() && *shell::top(app) == Page::Editor
}

/// The engine's mode while the editor page has the keyboard; Normal elsewhere.
pub fn mode(app: &App) -> ModeView {
    if active(app) { app.vim.engine.mode() } else { ModeView::Normal }
}

/// The key table's mode for a vim mode.
pub fn key_mode(mode: ModeView) -> KeyMode {
    match mode {
        ModeView::Insert | ModeView::Replace => KeyMode::Insert,
        ModeView::Visual | ModeView::VisualLine | ModeView::VisualBlock => KeyMode::Visual,
        _ => KeyMode::Normal,
    }
}

/// What the status row says for a mode.
pub fn label(mode: ModeView) -> &'static str {
    match mode {
        ModeView::Normal | ModeView::OperatorPending => "NORMAL",
        ModeView::Insert => "INSERT",
        ModeView::Replace => "REPLACE",
        ModeView::Visual => "VISUAL",
        ModeView::VisualLine => "V-LINE",
        ModeView::VisualBlock => "V-BLOCK",
        ModeView::CmdLine(':') => "COMMAND",
        ModeView::CmdLine(_) => "SEARCH",
    }
}

/// The terminal cursor's shape (§2): block in Normal and Visual, bar in Insert, underline in
/// Replace. Apple Terminal ignores the request and keeps its block.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum CursorShape {
    Block,
    Bar,
    Underline,
}

impl CursorShape {
    /// DECSCUSR: steady block, steady bar, steady underline.
    pub const fn sequence(self) -> &'static str {
        match self {
            CursorShape::Block => "\x1b[2 q",
            CursorShape::Bar => "\x1b[6 q",
            CursorShape::Underline => "\x1b[4 q",
        }
    }
}

pub fn cursor_shape(app: &App) -> CursorShape {
    match mode(app) {
        ModeView::Insert => CursorShape::Bar,
        ModeView::Replace | ModeView::OperatorPending => CursorShape::Underline,
        ModeView::CmdLine(_) => CursorShape::Bar,
        _ => CursorShape::Block,
    }
}

/// The `:` / `/` line the engine is reading, for the command row.
pub fn cmdline(app: &App) -> Option<(char, String)> {
    if !active(app) {
        return None;
    }
    app.vim.engine.cmdline().map(|(kind, text)| (kind, text.to_owned()))
}

/// What the status row shows after the mode: keys of a command still being typed, recording.
pub fn showcmd(app: &App) -> String {
    let engine = &app.vim.engine;
    let mut out: String = engine.pending_keys().iter().map(|key| key.to_string()).collect();
    if let Some(register) = engine.recording() {
        if !out.is_empty() {
            out.push_str("  ");
        }
        out.push_str(&format!("recording @{register}"));
    }
    out
}

// --- notes coming and going ---------------------------------------------------------------------

/// A note is put in the editor: its marks and jumps come back, the cursor goes where the editor
/// has its caret, Normal mode. Called by the shell for every editor it makes.
pub fn adopt(app: &mut App) {
    let Some(open) = app.note.as_mut() else { return };
    open.editor.set_explicit_undo(true);
    open.editor.set_cell_editing(false);
    if open.editor.mode() == ViewMode::Reading {
        open.editor.set_mode(ViewMode::Live);
    }
    open.opened_depth = open.editor.history_depth().0;
    let state = app.vim.notes.remove(&open.id).unwrap_or_default();
    let head = open.editor.selection().head;
    app.vim.engine.set_note_state(&open.editor, state, head);
    app.vim.last = None;
    app.vim.press = None;
    app.vim.register_next = false;
    sync_editor(app);
}

/// A note leaves the editor: Insert or Visual mode ends, its marks and jumps are kept.
pub fn park(app: &mut App) {
    let Some(open) = app.note.as_mut() else { return };
    let state = app.vim.engine.take_note_state(&mut open.editor);
    open.editor.set_cursor_at(None);
    let id = open.id.clone();
    app.vim.notes.insert(id, state);
    app.vim.last = None;
}

/// The editor goes from one note to another while it is the page on top (a link, `:e`,
/// search): the note left is a jump, and the alternate note.
pub fn leaving_for(app: &mut App, next: &str) {
    let Some(open) = app.note.as_ref() else { return };
    if open.id == next {
        return;
    }
    app.vim.alternate = Some(open.id.clone());
    if app.vim.walking {
        return;
    }
    let here = (open.id.clone(), app.vim.engine.cursor_offset(&open.editor));
    let vim = &mut app.vim;
    vim.jumps.truncate(vim.jump_at);
    vim.jumps.retain(|(id, _)| *id != here.0);
    vim.jumps.push(here);
    if vim.jumps.len() > 100 {
        vim.jumps.remove(0);
    }
    vim.jump_at = vim.jumps.len();
}

/// A note is gone for good: forget its marks.
pub fn forget(app: &mut App, id: &str) {
    app.vim.notes.remove(id);
    app.vim.jumps.retain(|(other, _)| other != id);
    app.vim.jump_at = app.vim.jump_at.min(app.vim.jumps.len());
}

// --- keeping the editor and the engine together -------------------------------------------------

/// The editor's selection and drawn cursor follow the engine: a caret at the cursor, or the
/// Visual area.
pub fn sync_editor(app: &mut App) {
    let Some(open) = app.note.as_mut() else { return };
    let engine = &app.vim.engine;
    let editor = &mut open.editor;
    let cursor = engine.cursor_offset(editor);
    // After a scroll of the view the cursor was carried into it: kept there without the
    // `scrolloff` margins until it moves or the text changes, so a picture taller than the
    // margins allow does not pull the view back.
    let held = app.vim.scrolled == Some((editor.revision(), cursor));
    if !held {
        app.vim.scrolled = None;
    }
    editor.hold_scrolloff(held);
    let (selection, drawn) = match engine.visual() {
        Some((anchor, at, mode)) => {
            let rope = editor.rope();
            let start = |line: usize| rope.line_to_char(line.min(rope.len_lines() - 1));
            let end = |line: usize| {
                let line = line.min(rope.len_lines() - 1);
                let slice = rope.line(line);
                let len = slice.len_chars();
                start(line) + if len > 0 && slice.char(len - 1) == '\n' { len - 1 } else { len }
            };
            let offset = |p: vim::Pos| (start(p.line) + p.col).min(end(p.line));
            let (a, c) = (offset(anchor), offset(at));
            let selection = match mode {
                ModeView::VisualLine => {
                    let (lo, hi) = (anchor.line.min(at.line), anchor.line.max(at.line));
                    if at.line >= anchor.line {
                        Selection { anchor: start(lo), head: end(hi) }
                    } else {
                        Selection { anchor: end(hi), head: start(lo) }
                    }
                }
                // The char under the cursor is in the selection; the block cursor covers it.
                _ if c >= a => Selection { anchor: a, head: c },
                _ => Selection { anchor: (a + 1).min(end(anchor.line)), head: c },
            };
            (selection, Some(cursor))
        }
        // In Insert mode a selection the editor core made (a format chord's placeholder) stays
        // until the next key replaces it.
        None if engine.mode() == ModeView::Insert
            && !editor.selection().is_empty()
            && editor.selection().head == cursor =>
        {
            (editor.selection(), None)
        }
        None => (Selection::caret(cursor), None),
    };
    editor.set_cursor_at(drawn);
    if editor.selection() != selection {
        editor.set_selection(selection);
    }
    editor.keep_cursor_visible();
    editor.hold_scrolloff(false);
    app.vim.last = Some((open.id.clone(), open.editor.revision(), open.editor.selection()));
}

/// The text of the Visual area, as vim's `y` would take it (charwise and linewise).
pub fn visual_text(app: &App) -> Option<String> {
    let open = app.note.as_ref()?;
    let selection = visual_selection(app)?;
    Some(open.editor.rope().slice(selection.from()..selection.to()).to_string())
}

/// The inclusive Visual area in chars, for what acts on the selection (refine, a format chord).
fn visual_selection(app: &App) -> Option<Selection> {
    let open = app.note.as_ref()?;
    let (anchor, at, mode) = app.vim.engine.visual()?;
    let rope = open.editor.rope();
    let start = |line: usize| rope.line_to_char(line);
    let end = |line: usize| {
        let slice = rope.line(line);
        let len = slice.len_chars();
        start(line) + if len > 0 && slice.char(len - 1) == '\n' { len - 1 } else { len }
    };
    let offset = |p: vim::Pos| (start(p.line) + p.col).min(end(p.line));
    Some(match mode {
        ModeView::VisualLine => {
            Selection { anchor: start(anchor.line.min(at.line)), head: end(anchor.line.max(at.line)) }
        }
        _ => {
            let (a, c) = (offset(anchor), offset(at));
            let (lo, hi) = (a.min(c), a.max(c));
            let line = rope.char_to_line(hi);
            Selection { anchor: lo, head: (hi + 1).min(end(line)) }
        }
    })
}

/// Called after every event: a selection the engine did not make (a click, a refine landing, a
/// link followed to a heading, the position a note was left at) moves the engine's cursor; the
/// end of Insert mode re-aligns a table the cursor was typing in (§2).
pub fn after_update(app: &mut App, commands: &mut Vec<Command>) {
    let copies = app.vim.take_copies();
    // A yank says so (owner 2026-11-16: "i also cant copy the text"); a delete fills the
    // clipboard too (`clipboard=unnamedplus`) but says nothing.
    if std::mem::take(&mut app.vim.yanked) && !copies.is_empty() {
        toast::success(app, COPIED);
    }
    commands.extend(copies.into_iter().map(Command::Copy));
    let Some(open) = app.note.as_mut() else { return };
    let seen = (open.id.clone(), open.editor.revision(), open.editor.selection());
    if app.vim.last.as_ref() != Some(&seen) {
        let head = open.editor.selection().head;
        if app.vim.last.as_ref().is_some_and(|(id, revision, _)| *id == seen.0 && *revision != seen.1) {
            // Text changed underneath (a refine, a pull, a table operation): the cursor stays
            // where the editor put it.
            app.vim.engine.sync_cursor(&open.editor, head);
        } else {
            app.vim.engine.cursor_moved(&open.editor, head);
        }
        if app.vim.engine.visual().is_some() {
            let _ = app.vim.engine.feed(&mut open.editor, Key::Esc);
        }
        sync_editor(app);
    }
}

// --- keys ---------------------------------------------------------------------------------------

/// The engine's name for a key press; `None` for one it has no use for.
pub fn to_vim_key(key: KeyEvent) -> Option<Key> {
    let ctrl = key.modifiers.intersects(KeyModifiers::CONTROL | KeyModifiers::SUPER);
    Some(match key.code {
        KeyCode::Char(c) if ctrl => Key::Ctrl(c.to_ascii_lowercase()).normalize(),
        KeyCode::Char(c) => Key::Char(c),
        KeyCode::Esc => Key::Esc,
        KeyCode::Enter => Key::Enter,
        KeyCode::Backspace if ctrl => Key::Ctrl('w'),
        KeyCode::Backspace => Key::Backspace,
        KeyCode::Delete => Key::Delete,
        KeyCode::Tab if key.modifiers.contains(KeyModifiers::SHIFT) => Key::ShiftTab,
        KeyCode::Tab => Key::Tab,
        KeyCode::BackTab => Key::ShiftTab,
        KeyCode::Up => Key::Up,
        KeyCode::Down => Key::Down,
        KeyCode::Left => Key::Left,
        KeyCode::Right => Key::Right,
        KeyCode::Home => Key::Home,
        KeyCode::End => Key::End,
        KeyCode::PageUp => Key::PageUp,
        KeyCode::PageDown => Key::PageDown,
        _ => return None,
    })
}

/// macOS text-field keys (owner 2026-11-16: "option delete doesnt work", "opt arrow keys also
/// dont work"), as terminals send them — captured from Ghostty 1.4 with the owner's config:
/// Option+Delete is `CSI 127;3u` with the kitty keyboard protocol on (`ESC DEL` without),
/// Option+← / → `ESC b` / `ESC f`, Cmd+Delete `^U`; kitty and WezTerm send Option+← / → as
/// `CSI 1;3D` / `CSI 1;3C`, Ctrl+← / → as `CSI 1;5D` / `CSI 1;5C`, and Cmd+Delete with the
/// protocol on as `CSI 127;9u`. In Insert mode and on the `:` / search line: delete the word
/// before the cursor (vim's Ctrl-W), a word left / right (vim's `<C-Left>` / `<C-Right>`, landing
/// as macOS does), delete to the start of the line (Ctrl-U). In Normal / Visual mode the word
/// keys are `b` / `w`. `None`: not one of them.
pub fn text_field_key(key: KeyEvent, typing: bool) -> Option<Key> {
    let alt = key.modifiers.contains(KeyModifiers::ALT);
    let ctrl = key.modifiers.contains(KeyModifiers::CONTROL);
    let cmd = key.modifiers.contains(KeyModifiers::SUPER);
    let word = |left: bool| match (typing, left) {
        (true, true) => Key::WordLeft,
        (true, false) => Key::WordRight,
        (false, true) => Key::Char('b'),
        (false, false) => Key::Char('w'),
    };
    match key.code {
        KeyCode::Backspace if cmd && typing => Some(Key::Ctrl('u')),
        KeyCode::Backspace if alt && typing => Some(Key::Ctrl('w')),
        KeyCode::Left if alt || ctrl => Some(word(true)),
        KeyCode::Right if alt || ctrl => Some(word(false)),
        KeyCode::Char('b') if alt && !ctrl && !cmd => Some(word(true)),
        KeyCode::Char('f') if alt && !ctrl && !cmd => Some(word(false)),
        _ => None,
    }
}

/// Said when a yank or Cmd+C put text on the clipboard.
pub const COPIED: &str = "copied";
/// Said on Cmd+C with nothing selected.
pub const SELECT_FIRST: &str = "select text first: drag over it (or v / V), then cmd-c";

/// Cmd+C / Cmd+X as a Mac user means them (Ghostty hands them over as `CSI 99;9u` /
/// `CSI 120;9u` when it has no selection of its own, which it never has while raven takes the
/// mouse): the Visual area — what a drag selected — is yanked (cut) to the clipboard.
fn cmd_copy(app: &mut App, cut: bool) -> Vec<Command> {
    if app.vim.engine.visual().is_none() {
        toast::info(app, SELECT_FIRST);
        return Vec::new();
    }
    feed(app, Key::Char(if cut { 'd' } else { 'y' }))
}

/// A key press on the editor page. `None` when the engine does not have the keyboard.
pub fn on_key(app: &mut App, key: KeyEvent) -> Option<Vec<Command>> {
    if !active(app) {
        return None;
    }
    let mode = app.vim.engine.mode();
    if key.modifiers.contains(KeyModifiers::SUPER)
        && !key.modifiers.contains(KeyModifiers::CONTROL)
        && matches!(key.code, KeyCode::Char('c' | 'x'))
        && !matches!(mode, ModeView::CmdLine(_))
    {
        return Some(cmd_copy(app, key.code == KeyCode::Char('x')));
    }
    // The `:` line: Tab completes, everything else is the engine's.
    if let ModeView::CmdLine(kind) = mode {
        if kind == ':' && matches!(key.code, KeyCode::Tab) {
            complete_cmdline(app);
            return Some(Vec::new());
        }
        let commands = match text_field_key(key, true).or_else(|| to_vim_key(key)) {
            Some(k) => feed(app, k),
            None => Vec::new(),
        };
        return Some(commands);
    }
    let pending = !app.vim.engine.pending_keys().is_empty();
    let mut contexts = Vec::with_capacity(4);
    let insert = matches!(mode, ModeView::Insert | ModeView::Replace);
    if insert && screens::complete::is_open(app) {
        contexts.push(Context::Completion);
    }
    if mode == ModeView::Normal && !pending {
        contexts.extend(crate::refine::key_context(app));
    }
    contexts.extend([Context::Editor, Context::Global]);
    if !pending && let Resolved::Row(row) = keymap::resolve_in(&contexts, key_mode(mode), None, key) {
        let target = row.target.clone();
        let context = row.context;
        return Some(run_row(app, &target, context));
    }
    // Ctrl-Home / Ctrl-End (⌘↑ / ⌘↓ on the desktop): the first / last line, as `gg` / `G$`.
    if !pending
        && key.modifiers.intersects(KeyModifiers::CONTROL | KeyModifiers::SUPER)
        && matches!(key.code, KeyCode::Home | KeyCode::End)
    {
        let keys: &[Key] = match (key.code, insert) {
            (KeyCode::Home, false) => &[Key::Char('g'), Key::Char('g')],
            (KeyCode::End, false) => &[Key::Char('G'), Key::Char('$')],
            (KeyCode::Home, true) => &[Key::Ctrl('o'), Key::Char('g'), Key::Char('g')],
            _ => &[Key::Ctrl('o'), Key::Char('G'), Key::End],
        };
        let mut commands = Vec::new();
        for &k in keys {
            commands.extend(feed(app, k));
        }
        return Some(commands);
    }
    // Option+Delete, Option+← / →, Cmd+Delete (see `text_field_key`). `ESC b` / `ESC f` are
    // what Ghostty, iTerm2 and Apple Terminal send for Option+← / →, so a fast `Esc` `b` is
    // taken as that too (it lands on the same word, and Insert mode stays on).
    let typing = matches!(mode, ModeView::Insert | ModeView::Replace);
    if let Some(k) = text_field_key(key, typing) {
        // Cmd+Delete sent as itself (kitty's `CSI 127;9u`): the whole line before the cursor,
        // as macOS does — vim's Ctrl-U again until the line start (it takes what was typed,
        // then up to the indent, then the rest). `^U` (Ghostty, iTerm2) is plain Ctrl-U.
        if typing && key.code == KeyCode::Backspace && key.modifiers.contains(KeyModifiers::SUPER) {
            let mut commands = Vec::new();
            for _ in 0..3 {
                let Some(open) = app.note.as_ref() else { break };
                let at = app.vim.engine.cursor_offset(&open.editor);
                let rope = open.editor.rope();
                if at == rope.line_to_char(rope.char_to_line(at)) {
                    break;
                }
                commands.extend(insert_key(app, Key::Ctrl('u')));
            }
            return Some(commands);
        }
        return Some(match mode {
            ModeView::Insert => insert_key(app, k),
            ModeView::Normal if !pending => normal_key(app, k),
            _ => feed(app, k),
        });
    }
    // A fast `Esc` `j` from a legacy terminal reads as Alt-j: Esc, then the key (§1.6).
    if key.modifiers.contains(KeyModifiers::ALT)
        && let KeyCode::Char(c) = key.code
    {
        let mut commands = feed(app, Key::Esc);
        let plain = KeyEvent::new(KeyCode::Char(c), key.modifiers - KeyModifiers::ALT);
        commands.extend(on_key(app, plain).unwrap_or_default());
        return Some(commands);
    }
    let Some(k) = to_vim_key(key) else {
        app.nothing_changed();
        return Some(Vec::new());
    };
    Some(match mode {
        ModeView::Insert => insert_key(app, k),
        ModeView::Normal if !pending => normal_key(app, k),
        ModeView::Normal | ModeView::OperatorPending if pending => pending_key(app, k),
        ModeView::Visual | ModeView::VisualLine | ModeView::VisualBlock => visual_key(app, k),
        _ => feed(app, k),
    })
}

/// Visual mode: `j` / `k` / ↓ / ↑ and `gj` / `gk` extend by screen row, as in Normal mode.
fn visual_key(app: &mut App, key: Key) -> Vec<Command> {
    let pending = app.vim.engine.pending_keys();
    let g = pending == [Key::Char('g')];
    if (pending.is_empty() || g)
        && let Some(down) = row_step(app, key, g)
    {
        app.vim.engine.clear_pending();
        return display_move(app, down);
    }
    feed(app, key)
}

/// Whether `key` (after a `g` when `after_g`) is a step by screen row, and its direction:
/// `j` / `k` / ↓ / ↑ (`gj` / `gk`). Not while a macro records, so it replays the keys as typed.
fn row_step(app: &App, key: Key, after_g: bool) -> Option<bool> {
    if app.vim.engine.recording().is_some() {
        return None;
    }
    match key {
        Key::Char('j') => Some(true),
        Key::Char('k') => Some(false),
        Key::Down if !after_g => Some(true),
        Key::Up if !after_g => Some(false),
        _ => None,
    }
}

/// One screen row down or up (owner 2026-11-16: "navigation doesnt work in paragraph, it just
/// jumps to the end of a paragraph"): a paragraph is one source line wrapped over many rows,
/// and `j` / `k` / ↓ / ↑ go through it a row at a time, as `gj` / `gk` and most editors do
/// (Obsidian's vim mode too), keeping the column. Rows are the drawn ones (live preview's
/// hidden markup, wide characters, tables, folds). A count (`5j`) or an operator (`dj`) stays
/// on source lines: the engine has those.
fn display_move(app: &mut App, down: bool) -> Vec<Command> {
    let Some(open) = app.note.as_mut() else { return Vec::new() };
    let at = app.vim.engine.cursor_offset(&open.editor);
    let goal = app.vim.display_goal.filter(|(left, _)| *left == at).map(|(_, goal)| goal);
    let Some((target, goal)) = open.editor.display_step(at, down, goal) else {
        app.nothing_changed();
        return Vec::new();
    };
    let rope = open.editor.rope();
    let (from_line, to_line) = (rope.char_to_line(at), rope.char_to_line(target));
    app.vim.engine.cursor_moved(&open.editor, target);
    sync_editor(app);
    // Into another line: laid out again now the cursor is in it (its markup shown), so land on
    // the row the step meant, its first going down, its last going up.
    if from_line != to_line
        && let Some(open) = app.note.as_mut()
    {
        let landed = open.editor.line_edge_offset(to_line, !down, goal);
        if landed != app.vim.engine.cursor_offset(&open.editor) {
            app.vim.engine.cursor_moved(&open.editor, landed);
            sync_editor(app);
        }
    }
    if let Some(open) = app.note.as_ref() {
        app.vim.display_goal = Some((app.vim.engine.cursor_offset(&open.editor), goal));
    }
    Vec::new()
}

/// A row of the key table: a command, or an edit of the editor core (a format chord) made as a
/// host edit — on the Visual area when there is one.
fn run_row(app: &mut App, target: &Target, context: Context) -> Vec<Command> {
    match target {
        Target::Command(id) => {
            let completion = context == Context::Completion;
            if completion {
                // A `[[` choice is part of the insert session.
                begin_host(app);
            }
            let commands = app.run_command(id);
            if completion {
                end_host(app);
            }
            commands
        }
        Target::Edit(action) => {
            if let Some(selection) = visual_selection(app) {
                if let Some(open) = app.note.as_mut() {
                    open.editor.set_selection(selection);
                }
                let commands = app.edit(action.clone());
                leave_visual_after_host(app);
                return commands;
            }
            caret_to_cursor(app);
            app.edit(action.clone())
        }
    }
}

fn begin_host(app: &mut App) {
    let group = match app.vim.engine.host_group() {
        vim::Group::New => Grouping::New,
        vim::Group::Join => Grouping::Join,
    };
    if let Some(open) = app.note.as_mut() {
        open.editor.begin_group(group);
    }
}

fn end_host(app: &mut App) {
    let Some(open) = app.note.as_mut() else { return };
    open.editor.end_group();
    let head = open.editor.selection().head;
    app.vim.engine.sync_cursor(&open.editor, head);
    sync_editor(app);
}

/// The editor's caret goes to the engine's cursor before the editor core acts.
fn caret_to_cursor(app: &mut App) {
    let Some(open) = app.note.as_mut() else { return };
    let at = app.vim.engine.cursor_offset(&open.editor);
    let selection = open.editor.selection();
    let placeholder =
        app.vim.engine.mode() == ModeView::Insert && !selection.is_empty() && selection.head == at;
    if selection != Selection::caret(at) && !placeholder {
        open.editor.set_selection(Selection::caret(at));
    }
}

fn leave_visual_after_host(app: &mut App) {
    let Some(open) = app.note.as_mut() else { return };
    if app.vim.engine.visual().is_some() {
        let head = open.editor.selection().from();
        let _ = app.vim.engine.feed(&mut open.editor, Key::Esc);
        app.vim.engine.cursor_moved(&open.editor, head);
    }
    sync_editor(app);
}

/// An edit of the editor core for a key typed in Insert mode, told to the engine as typed.
fn host_edit(app: &mut App, action: Action, typed: &[Key]) -> Vec<Command> {
    caret_to_cursor(app);
    let commands = app.edit(action);
    app.vim.engine.host_typed(typed);
    commands
}

/// Insert mode: text, Enter, Backspace, Tab go through the editor core (lists, pairs, tables,
/// `[[`); the rest (Esc, Ctrl-W, Ctrl-R, Ctrl-O, arrows, Ctrl-Z / Ctrl-Y) is the engine's.
fn insert_key(app: &mut App, key: Key) -> Vec<Command> {
    if std::mem::take(&mut app.vim.register_next) {
        return feed(app, key);
    }
    match key {
        Key::Ctrl('r') => {
            app.vim.register_next = true;
            feed(app, key)
        }
        Key::Char(c) if !c.is_control() => host_edit(app, Action::Insert(c), &[key]),
        Key::Backspace => host_edit(app, Action::Backspace, &[key]),
        Key::Delete => host_edit(app, Action::Delete, &[key]),
        Key::Enter => host_edit(app, Action::Newline, &[key]),
        Key::Tab | Key::ShiftTab => {
            let forward = key == Key::Tab;
            let Some(open) = app.note.as_mut() else { return Vec::new() };
            let at = app.vim.engine.cursor_offset(&open.editor);
            let line = open.editor.rope().char_to_line(at);
            if open.editor.in_table(line) {
                // Between the cells of a table's source (§2); Tab on the last cell adds a row.
                if let Some(next) = open.editor.table_cell_step(at, forward) {
                    open.editor.set_selection(Selection::caret(next));
                    app.vim.engine.cursor_moved(&open.editor, next);
                    sync_editor(app);
                } else if forward && let Some((end, columns)) = open.editor.table_end(line) {
                    let row = format!("\n|{}", "  |".repeat(columns));
                    begin_host(app);
                    let now = app.now;
                    if let Some(open) = app.note.as_mut() {
                        open.editor.replace_range(end, end, &row, now);
                        open.editor.set_selection(Selection::caret(end + 3));
                        open.dirty_at = Some(now);
                    }
                    end_host(app);
                    app.vim.engine.host_typed(&[key]);
                }
                return Vec::new();
            }
            host_edit(app, if forward { Action::Indent } else { Action::Outdent }, &[key])
        }
        Key::Esc => {
            let commands = feed(app, key);
            align_table_left(app);
            commands
        }
        // ↓ / ↑ by screen row through a wrapped paragraph (`display_move`).
        Key::Down | Key::Up if row_step(app, key, false).is_some() => display_move(app, key == Key::Down),
        _ => feed(app, key),
    }
}

/// Insert mode has ended with the cursor in a table: its columns are padded again, in the
/// insert session's undo step (vim-table-mode, §2).
fn align_table_left(app: &mut App) {
    let Some(open) = app.note.as_mut() else { return };
    if app.vim.engine.mode() != ModeView::Normal {
        return;
    }
    let at = app.vim.engine.cursor_offset(&open.editor);
    let line = open.editor.rope().char_to_line(at);
    let Some((from, to, text)) = open.editor.aligned_table_at(line) else { return };
    let column = at - open.editor.rope().line_to_char(line);
    // Joins the step the insert session made.
    open.editor.begin_group(Grouping::Join);
    let now = app.now;
    open.editor.replace_range(from, to, &text, now);
    open.editor.end_group();
    open.dirty_at = Some(now);
    let rope = open.editor.rope();
    let start = rope.line_to_char(line.min(rope.len_lines() - 1));
    let target = (start + column).min(rope.len_chars());
    app.vim.engine.sync_cursor(&open.editor, target);
    sync_editor(app);
}

/// Normal mode, a key that starts a command: the page's own keys first (§1.3), then the engine.
fn normal_key(app: &mut App, key: Key) -> Vec<Command> {
    match key {
        // `-` goes back, as `Q` (vim-vinegar habit).
        Key::Char('-') => shell::back(app),
        // Enter on a link follows it, on an embed opens the attachment; elsewhere vim's Enter.
        Key::Enter => match enter_here(app) {
            Some(commands) => commands,
            None => feed(app, key),
        },
        // An undo that takes a refine back closes its bar (the refine is one step).
        Key::Char('u') | Key::Ctrl('z') => {
            let mut commands = feed(app, key);
            commands.extend(crate::refine::after_undo(app));
            commands
        }
        // Space on a line with an embed or an attachment link: Quick Look (V6's seam; again
        // closes it); elsewhere vim's Space.
        Key::Char(' ') => match space_here(app) {
            Some(commands) => commands,
            None => feed(app, key),
        },
        // `?` is the page's keys (§1.3 "page"); vim's backward search stays on `?` after a `g`.
        Key::Char('?') => app.run_command("help.open"),
        // By screen row through a wrapped paragraph (`display_move`).
        Key::Char('j' | 'k') | Key::Down | Key::Up if row_step(app, key, false).is_some() => {
            display_move(app, matches!(key, Key::Char('j') | Key::Down))
        }
        Key::Ctrl('o') | Key::Tab => {
            let before = app.note.as_ref().map(|open| app.vim.engine.cursor_offset(&open.editor));
            let effects = feed_effects(app, key);
            let failed = effects.contains(&Effect::Bell);
            let mut commands = run_effects(app, effects);
            let after = app.note.as_ref().map(|open| app.vim.engine.cursor_offset(&open.editor));
            if failed && before == after {
                commands.extend(walk_jumps(app, key == Key::Ctrl('o')));
            }
            commands
        }
        _ => feed(app, key),
    }
}

/// Normal mode, the second key of a command: `gj` / `gk` move by screen row (§1.3).
fn pending_key(app: &mut App, key: Key) -> Vec<Command> {
    let g = app.vim.engine.pending_keys() == [Key::Char('g')];
    if g && let Some(down) = row_step(app, key, true) {
        app.vim.engine.clear_pending();
        return display_move(app, down);
    }
    feed(app, key)
}

/// Space in Normal mode on a line with an embed or an attachment link.
fn space_here(app: &mut App) -> Option<Vec<Command>> {
    let open = app.note.as_ref()?;
    let at = app.vim.engine.cursor_offset(&open.editor);
    let line = open.editor.rope().char_to_line(at);
    let text = open.editor.rope().line(line).to_string();
    crate::attach::quick_look_line(app, &text)
}

/// Enter in Normal mode on a link or an embed.
fn enter_here(app: &mut App) -> Option<Vec<Command>> {
    let open = app.note.as_ref()?;
    let at = app.vim.engine.cursor_offset(&open.editor);
    let line = open.editor.rope().char_to_line(at);
    let text = open.editor.rope().line(line).to_string();
    if let Some(commands) = crate::screens::note::enter_attachment(app, &text) {
        return Some(commands);
    }
    let open = app.note.as_ref()?;
    let link = open.editor.link_at(at)?;
    if link.kind == LinkKind::Embed {
        return Some(app.run_command("attachment.open"));
    }
    let follow = open.editor.follow(&link);
    Some(screens::note::follow(app, follow))
}

/// `Ctrl-O` / `Ctrl-I` past the ends of the note's own jump list: to the notes left (§1).
fn walk_jumps(app: &mut App, back: bool) -> Vec<Command> {
    let Some(open) = app.note.as_ref() else { return Vec::new() };
    let here = (open.id.clone(), app.vim.engine.cursor_offset(&open.editor));
    let vim = &mut app.vim;
    if back {
        if vim.jump_at == 0 {
            return Vec::new();
        }
        if vim.jump_at == vim.jumps.len() {
            vim.jumps.retain(|(id, _)| *id != here.0);
            vim.jumps.push(here);
            vim.jump_at = vim.jumps.len() - 1;
        }
        if vim.jump_at == 0 {
            return Vec::new();
        }
        vim.jump_at -= 1;
    } else {
        if vim.jump_at + 1 >= vim.jumps.len() {
            return Vec::new();
        }
        vim.jump_at += 1;
    }
    let (id, offset) = vim.jumps[vim.jump_at].clone();
    open_at(app, &id, Some(offset), true)
}

/// Opens note `id` in the editor at a char offset; `walking`: a step of the jump list.
fn open_at(app: &mut App, id: &str, offset: Option<usize>, walking: bool) -> Vec<Command> {
    app.vim.walking = walking;
    let commands = app.open_note(id);
    app.vim.walking = false;
    if let (Some(offset), Some(open)) = (offset, app.note.as_mut())
        && open.id == id
    {
        let at = offset.min(open.editor.len_chars());
        open.editor.jump(at);
        app.vim.engine.sync_cursor(&open.editor, at);
        sync_editor(app);
    }
    commands
}

// --- the engine ---------------------------------------------------------------------------------

/// One key for the engine, from a command (redo on Ctrl-Shift-Z).
pub fn feed_key(app: &mut App, key: Key) -> Vec<Command> {
    feed(app, key)
}

/// The engine is told where the page is (for `H M L`, `Ctrl-D`, `zz`), takes the key, and the
/// editor follows; then what it asked of the page is done.
fn feed(app: &mut App, key: Key) -> Vec<Command> {
    let effects = feed_effects(app, key);
    run_effects(app, effects)
}

fn feed_effects(app: &mut App, key: Key) -> Vec<Effect> {
    let Some(open) = app.note.as_mut() else { return Vec::new() };
    let (top, height) = open.editor.line_viewport();
    app.vim.engine.set_viewport(top, height);
    let revision = open.editor.revision();
    let pending = !app.vim.engine.pending_keys().is_empty();
    let effects = app.vim.engine.feed(&mut open.editor, key);
    // A copy that changed no text is a yank.
    if open.editor.revision() == revision && app.vim.has_copies() {
        app.vim.yanked = true;
    }
    // `j` / `k` step over a closed fold, as in vim: the fold stays closed.
    if !pending
        && matches!(key, Key::Char('j' | 'k') | Key::Down | Key::Up)
        && app.vim.engine.mode() == ModeView::Normal
        && !open.editor.folds().is_empty()
    {
        let at = app.vim.engine.cursor_offset(&open.editor);
        let forward = matches!(key, Key::Char('j') | Key::Down);
        let skipped = open.editor.skip_folds(at, forward);
        if skipped != at {
            let rope = open.editor.rope();
            let line = rope.char_to_line(skipped.min(rope.len_chars()));
            let target = if forward { rope.line_to_char(line) } else { skipped };
            app.vim.engine.cursor_moved(&open.editor, target);
        }
    }
    if open.editor.revision() != revision {
        open.dirty_at = Some(app.now);
    }
    // `zt`, `zz`, `zb`, Ctrl-E, Ctrl-Y moved the view.
    if follow_view(&mut app.vim.engine, &mut open.editor, top) {
        app.vim.scrolled = Some((open.editor.revision(), app.vim.engine.cursor_offset(&open.editor)));
    }
    sync_editor(app);
    // The `[[` list follows the cursor, and goes with Insert mode.
    if app.note.as_ref().is_some_and(|open| open.completion.is_some()) {
        if app.vim.engine.mode() == ModeView::Insert {
            screens::complete::after_edit(app, false);
        } else if let Some(open) = app.note.as_mut() {
            open.completion = None;
        }
    }
    effects
}

fn run_effects(app: &mut App, effects: Vec<Effect>) -> Vec<Command> {
    let mut commands = Vec::new();
    for effect in effects {
        match effect {
            Effect::Bell => {}
            Effect::Message(text) => {
                let error = text.starts_with('E') && text[1..].starts_with(|c: char| c.is_ascii_digit());
                if error { toast::error(app, &text) } else { toast::info(app, &text) }
            }
            Effect::Highlight(_) => {}
            Effect::Ex(command) => commands.extend(run_ex(app, &command)),
            Effect::App(key) => commands.extend(app_key(app, key)),
        }
    }
    commands
}

/// Effects the engine hands the page (§1.3 "raven commands", links, folds, `ZZ`).
fn app_key(app: &mut App, key: AppKey) -> Vec<Command> {
    match key {
        AppKey::Refine => {
            if let Some(selection) = visual_selection(app)
                && let Some(open) = app.note.as_mut()
            {
                open.editor.set_selection(selection);
            } else {
                caret_to_cursor(app);
            }
            let commands = app.run_command("note.refine");
            leave_visual_after_host(app);
            commands
        }
        AppKey::Peek => peek(app),
        AppKey::Back => shell::back(app),
        AppKey::FollowLink => {
            caret_to_cursor(app);
            match app.note.as_ref().and_then(|open| open.editor.follow_at_caret()) {
                Some(follow) => screens::note::follow(app, follow),
                None => {
                    toast::error(app, "no link under the cursor");
                    Vec::new()
                }
            }
        }
        AppKey::Backlinks => {
            let Some(id) = app.note.as_ref().map(|open| open.id.clone()) else { return Vec::new() };
            screens::list::show_backlinks(app, &id)
        }
        AppKey::OpenUrl => open_url(app),
        AppKey::ToggleTask => {
            caret_to_cursor(app);
            app.edit(Action::ToggleTask)
        }
        AppKey::AlternateNote => match app.vim.alternate.clone() {
            Some(id) if app.notes.iter().any(|note| note.id == id) => open_at(app, &id, None, false),
            _ => {
                toast::error(app, "no alternate note");
                Vec::new()
            }
        },
        AppKey::WriteQuit => {
            let mut commands = app.flush_draft();
            commands.extend(shell::back(app));
            commands
        }
        AppKey::QuitDiscard => quit_discard(app),
        AppKey::Fold(c) => {
            caret_to_cursor(app);
            use screens::note::Fold;
            let which = match c {
                'o' => Fold::Open,
                'c' => Fold::Here,
                'R' => Fold::OpenAll,
                'M' => Fold::All,
                // `za` / `zA`: toggle.
                _ => {
                    if let Some(open) = app.note.as_mut() {
                        let line = open.editor.rope().char_to_line(open.editor.selection().head);
                        open.editor.toggle_fold(line);
                    }
                    return Vec::new();
                }
            };
            screens::note::fold(app, which)
        }
        AppKey::Help => app.run_command("help.open"),
        AppKey::Share => app.run_command("note.share"),
    }
}

/// `gx`: the web address under the cursor, in the browser.
fn open_url(app: &mut App) -> Vec<Command> {
    caret_to_cursor(app);
    let Some(open) = app.note.as_ref() else { return Vec::new() };
    if let Some(Follow::External { url }) = open.editor.follow_at_caret() {
        return vec![Command::OpenUrl(url)];
    }
    let at = open.editor.selection().head;
    let rope = open.editor.rope();
    let line = rope.char_to_line(at);
    let text: Vec<char> = rope.line(line).chars().collect();
    let col = at - rope.line_to_char(line);
    let blank = |c: &char| c.is_whitespace() || matches!(c, '<' | '>' | '(' | ')' | '"' | '\'');
    let mut from = col.min(text.len());
    while from > 0 && !blank(&text[from - 1]) {
        from -= 1;
    }
    let mut to = col.min(text.len());
    while to < text.len() && !blank(&text[to]) {
        to += 1;
    }
    let word: String = text[from..to].iter().collect();
    let word = word.trim_end_matches(['.', ',', ';', ':']);
    if word.starts_with("http://") || word.starts_with("https://") {
        vec![Command::OpenUrl(word.to_owned())]
    } else {
        toast::error(app, "no web address under the cursor");
        Vec::new()
    }
}

/// `K`: a popup with the note the link under the cursor leads to (§1.3).
fn peek(app: &mut App) -> Vec<Command> {
    caret_to_cursor(app);
    let Some(open) = app.note.as_ref() else { return Vec::new() };
    let found = match open.editor.follow_at_caret() {
        Some(Follow::Note { id, .. }) => app.notes.iter().find(|note| note.id == id).cloned(),
        Some(Follow::Create { title }) => {
            toast::info(app, &format!("no note is called “{title}” yet: gd makes it"));
            return Vec::new();
        }
        Some(Follow::External { url }) => {
            toast::info(app, &url);
            return Vec::new();
        }
        _ => None,
    };
    let Some(note) = found else {
        toast::error(app, "no link under the cursor");
        return Vec::new();
    };
    let lines = note.content.lines().map(str::to_owned).collect();
    shell::open_popup(app, shell::Popup::Peek { title: note.title.clone(), lines, scroll: 0 });
    Vec::new()
}

/// `ZQ` / `:q!`: back, after undoing every change made since the note was opened — asked
/// first when that is more than one step (§1.3).
fn quit_discard(app: &mut App) -> Vec<Command> {
    let Some(open) = app.note.as_ref() else { return shell::back(app) };
    let steps = open.editor.history_depth().0.saturating_sub(open.opened_depth);
    if steps > 1 {
        app.shell.confirm = Some(shell::Confirm::Discard { steps });
        return Vec::new();
    }
    discard(app)
}

/// Undoes what was changed since the note was opened, then goes back.
pub fn discard(app: &mut App) -> Vec<Command> {
    if let Some(open) = app.note.as_mut() {
        let steps = open.editor.history_depth().0.saturating_sub(open.opened_depth);
        let mut changed = false;
        for _ in 0..steps {
            changed |= vim::Buffer::undo(&mut open.editor).is_some();
        }
        if changed {
            open.dirty_at = Some(app.now);
        }
    }
    let mut commands = app.flush_draft();
    commands.extend(shell::back(app));
    commands
}

// --- `:` ----------------------------------------------------------------------------------------

/// A `:` command the engine does not run itself goes to the command registry.
fn run_ex(app: &mut App, command: &ExCommand) -> Vec<Command> {
    if command.name.is_empty() {
        return Vec::new();
    }
    match crate::commands::ex::find(&command.name) {
        Some(spec) => (spec.run)(app, command.args.trim(), command.bang),
        None => {
            toast::error(app, &format!("not a command: {}", command.name));
            Vec::new()
        }
    }
}

/// Tab on the `:` line: a command name, a note title after `:e `, an option after `:set `, a
/// table operation after `:table `, a path after `:attach ` / `:export `.
fn complete_cmdline(app: &mut App) {
    let Some((_, typed)) = app.vim.engine.cmdline().map(|(kind, text)| (kind, text.to_owned())) else {
        return;
    };
    if let Some(done) = crate::commands::ex::complete_line(app, &typed) {
        app.vim.engine.set_cmdline_text(&done);
    }
}

// --- the mouse ----------------------------------------------------------------------------------

/// A press in the text (§1.3 "Mouse"): the cursor goes there (Insert mode stays; Visual mode
/// ends); a double press selects a word, a triple press the line, in Visual mode.
pub fn press(app: &mut App, count: u8) {
    let Some(open) = app.note.as_mut() else { return };
    let selection = open.editor.selection();
    let head = selection.head;
    match count {
        2 if !selection.is_empty() => {
            let (from, to) = (selection.from(), selection.to().saturating_sub(1).max(selection.from()));
            app.vim.engine.set_visual(&mut open.editor, from, to, ModeView::Visual);
        }
        3 => {
            let from = selection.from();
            app.vim.engine.set_visual(&mut open.editor, from, from, ModeView::VisualLine);
        }
        _ => {
            if app.vim.engine.visual().is_some() {
                let _ = app.vim.engine.feed(&mut open.editor, Key::Esc);
            }
            app.vim.engine.cursor_moved(&open.editor, head);
        }
    }
    app.vim.press = Some(head);
    sync_editor(app);
}

/// A drag: Visual mode from the press to the pointer.
pub fn drag(app: &mut App) {
    let Some(open) = app.note.as_mut() else { return };
    let selection = open.editor.selection();
    let anchor = app.vim.press.unwrap_or(selection.anchor);
    let head = selection.head;
    if head == anchor && app.vim.engine.visual().is_none() {
        return;
    }
    let cursor = if head > anchor { head - 1 } else { head };
    let mode = match app.vim.engine.visual() {
        Some((_, _, mode)) => mode,
        None => ModeView::Visual,
    };
    app.vim.engine.set_visual(&mut open.editor, anchor, cursor.max(anchor.min(cursor)), mode);
    sync_editor(app);
}

/// The view follows a scroll the engine made (its top line moved): the editor puts that line
/// at the top, and the cursor comes into the lines the editor really shows. The one way the
/// view of the editor page moves by lines — Ctrl-E / Ctrl-Y / Ctrl-D / `zt` … and the wheel —
/// so a line that is many rows (a picture under it) scrolls the same by key and by wheel.
fn follow_view(engine: &mut Vim, editor: &mut raven_core::editor::Editor, top: usize) -> bool {
    if engine.top() == top {
        return false;
    }
    editor.set_scroll_line(engine.top());
    // Into the lines the cursor may rest on: inside the `scrolloff` margins, as vim's Ctrl-E
    // carries the cursor with `scrolloff` set (else the next frame would scroll back).
    let (first, last) = editor.cursor_lines();
    engine.keep_cursor_in(editor, first, last);
    true
}

/// The wheel (owner 2026-11-16: it broke on notes with pictures): one notch is `3 Ctrl-E` /
/// `3 Ctrl-Y`, through the engine, in any mode — never a scroll of its own. It used to scroll
/// the editor by rows and then put the top back to the start of its line when it moved the
/// cursor, so inside a picture (one line, many rows) a notch went nowhere or jumped the whole
/// picture, and a cursor left on a picture's line with its text row out of sight pulled the
/// view back on the next key.
pub fn wheel(app: &mut App, down: bool) {
    let Some(open) = app.note.as_mut() else { return };
    let (top, height) = open.editor.line_viewport();
    app.vim.engine.set_viewport(top, height);
    let before = app.vim.engine.cursor_offset(&open.editor);
    app.vim.engine.scroll_lines(&mut open.editor, down, WHEEL_LINES);
    if follow_view(&mut app.vim.engine, &mut open.editor, top) {
        app.vim.scrolled = Some((open.editor.revision(), app.vim.engine.cursor_offset(&open.editor)));
    }
    let after = app.vim.engine.cursor_offset(&open.editor);
    // In Insert mode typing goes on where the cursor was carried, as a new insert.
    if after != before && app.vim.engine.mode() == ModeView::Insert {
        app.vim.engine.cursor_moved(&open.editor, after);
    }
    sync_editor(app);
}

/// `[display] line_numbers` of settings.toml: `off`, `absolute` or `relative`.
pub fn set_line_numbers(app: &mut App, value: &str) {
    app.vim.numbers = matches!(value, "absolute" | "relative");
    app.vim.relative = value == "relative";
}

/// Insert mode at the start of an empty note: a new note (`A`, §1.2), its title left with
/// Enter.
pub fn insert_if_empty(app: &mut App) {
    let Some(open) = app.note.as_mut() else { return };
    if !open.editor.text().is_empty() {
        return;
    }
    app.vim.engine.start_insert(&mut open.editor, 0);
    sync_editor(app);
}

/// Ctrl-V's answer or a bracketed paste arrived: in Insert mode it is typed text (one undo
/// step with the session); in Normal mode it goes in after the cursor, as `p` would, as its
/// own step.
pub fn paste(app: &mut App, text: &str) -> Vec<Command> {
    if app.vim.engine.mode() != ModeView::Insert {
        let Some(open) = app.note.as_mut() else { return Vec::new() };
        let at = app.vim.engine.cursor_offset(&open.editor);
        let line_len = {
            let rope = open.editor.rope();
            let line = rope.char_to_line(at);
            let start = rope.line_to_char(line);
            let slice = rope.line(line);
            let len = slice.len_chars();
            start + if len > 0 && slice.char(len - 1) == '\n' { len - 1 } else { len }
        };
        let after = (at + 1).min(line_len);
        open.editor.set_selection(Selection::caret(if at == line_len { at } else { after }));
    } else {
        caret_to_cursor(app);
    }
    let commands = app.edit(Action::Paste(text.to_owned()));
    if let Some(open) = app.note.as_ref() {
        let head = open.editor.selection().head;
        let end = if app.vim.engine.mode() == ModeView::Insert { head } else { head.saturating_sub(1) };
        app.vim.engine.sync_cursor(&open.editor, end);
    }
    sync_editor(app);
    commands
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn keys_reach_the_engine_by_their_vim_names() {
        let ev = |code, modifiers| KeyEvent::new(code, modifiers);
        assert_eq!(to_vim_key(ev(KeyCode::Char('r'), KeyModifiers::CONTROL)), Some(Key::Ctrl('r')));
        assert_eq!(to_vim_key(ev(KeyCode::Char('['), KeyModifiers::CONTROL)), Some(Key::Esc));
        assert_eq!(to_vim_key(ev(KeyCode::Char('R'), KeyModifiers::SHIFT)), Some(Key::Char('R')));
        assert_eq!(to_vim_key(ev(KeyCode::BackTab, KeyModifiers::SHIFT)), Some(Key::ShiftTab));
        assert_eq!(to_vim_key(ev(KeyCode::Char('z'), KeyModifiers::SUPER)), Some(Key::Ctrl('z')));
        assert_eq!(to_vim_key(ev(KeyCode::F(5), KeyModifiers::NONE)), None);
    }

    #[test]
    fn every_mode_has_a_label_and_a_cursor() {
        assert_eq!(label(ModeView::Insert), "INSERT");
        assert_eq!(label(ModeView::VisualLine), "V-LINE");
        assert_eq!(label(ModeView::CmdLine(':')), "COMMAND");
        assert_eq!(CursorShape::Bar.sequence(), "\x1b[6 q");
    }
}
