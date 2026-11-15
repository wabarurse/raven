//! The inline title (E13, `shared/ui/src/lib/editor/inlineTitle.ts`): the row above the note's
//! text is a field. It is never part of the markdown. Leaving it — Enter, ↓, Tab, a click
//! elsewhere, opening another note — renames the note (`rename` of `NoteEditor.svelte`), which
//! rewrites the links to it (K4) inside the store's `update_note`. Esc puts the old title back.
//!
//! The note pane draws the field; as a screen it holds the focus and its keys.

use ratatui::Frame;
use ratatui::layout::Rect;
use ratatui::style::{Modifier, Style};
use unicode_width::{UnicodeWidthChar, UnicodeWidthStr};

use super::{NOTE, ScreenId, ScreenSpec, fit, no_mouse};
use crate::app::App;
use crate::event::{Command, StoreRequest};
use crate::keymap::Context;

/// The title field of the note pane while it is being edited.
pub const TITLE: ScreenId = ScreenId("title");

pub const SCREEN: ScreenSpec =
    ScreenSpec { id: TITLE, context: Some(Context::Title), render: no_render, mouse: no_mouse, text };

/// The desktop input's placeholder.
pub const PLACEHOLDER: &str = "note title";
pub const RENAME_FAILED: &str = "could not rename this note. please retry.";

/// The field while it has the focus.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Draft {
    /// The note being renamed; it may no longer be the open one when the field is left.
    pub id: String,
    pub text: String,
    /// The caret, in chars.
    pub caret: usize,
    /// The whole text is selected: the next character typed replaces it.
    pub selected: bool,
    /// The field's own undo and redo (an `<input>`'s): text and caret before each step.
    pub undo: Vec<(String, usize)>,
    pub redo: Vec<(String, usize)>,
    /// The kind of the last edit: a run of typing (or of erasing) is one undo step.
    pub last_edit: Option<Key>,
}

impl Draft {
    /// Called before an edit of `kind`: opens a new undo step unless it continues the last one.
    fn step(&mut self, kind: Key) {
        if self.last_edit != Some(kind) {
            self.undo.push((self.text.clone(), self.caret));
        }
        self.redo.clear();
        self.last_edit = Some(kind);
    }
}

#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct State {
    pub draft: Option<Draft>,
}

fn no_render(_: &mut App, _: &mut Frame, _: Rect) {}

fn byte_of(text: &str, chars: usize) -> usize {
    text.char_indices().nth(chars).map_or(text.len(), |(at, _)| at)
}

/// Starts editing the open note's title: the whole of it selected, or the caret at `caret`.
fn begin(app: &mut App, caret: Option<usize>) -> Vec<Command> {
    let Some(open) = &app.note else { return Vec::new() };
    let text = open.title.clone();
    let len = text.chars().count();
    app.title.draft = Some(Draft {
        id: open.id.clone(),
        caret: caret.map_or(len, |at| at.min(len)),
        selected: caret.is_none() && len > 0,
        text,
        undo: Vec::new(),
        redo: Vec::new(),
        last_edit: None,
    });
    app.set_focus(TITLE);
    Vec::new()
}

/// Alt-R, or ↑ from the first row of the text.
pub fn rename(app: &mut App) -> Vec<Command> {
    begin(app, None)
}

/// A press on the title row: the caret goes under the pointer.
pub fn click(app: &mut App, column: u16, area: Rect) -> Vec<Command> {
    let Some(open) = &app.note else { return Vec::new() };
    let mut cells = usize::from(column.saturating_sub(area.x));
    let mut caret = 0;
    for c in open.title.chars() {
        let width = c.width().unwrap_or(0);
        if cells < width.div_ceil(2).max(1) {
            break;
        }
        cells = cells.saturating_sub(width);
        caret += 1;
    }
    begin(app, Some(caret))
}

/// Enter, ↓ and Tab: back to the text. The rename itself happens in [`settle`].
pub fn commit(app: &mut App) -> Vec<Command> {
    app.set_focus(NOTE);
    crate::vim_editor::insert_if_empty(app);
    Vec::new()
}

/// Esc: the title stays as it was.
pub fn cancel(app: &mut App) -> Vec<Command> {
    app.title.draft = None;
    app.set_focus(NOTE);
    Vec::new()
}

/// The field lost the focus (the input's `blur`): the note is renamed if the title changed.
/// Called after every event, so it does not matter how the focus left.
pub fn settle(app: &mut App) -> Vec<Command> {
    if app.focus == TITLE && app.note.is_some() {
        return Vec::new();
    }
    let Some(draft) = app.title.draft.take() else { return Vec::new() };
    if app.focus == TITLE {
        // The note went away underneath the field.
        app.focus = crate::shell::top(app).screen();
    }
    let Some(current) = app.notes.iter().find(|note| note.id == draft.id) else { return Vec::new() };
    if draft.text == current.title {
        return Vec::new();
    }
    // The text is saved first, so the links the rename rewrites in this note are found in what
    // was typed (`draft.flush().then(updateNote)`).
    let mut commands = if app.note.as_ref().is_some_and(|open| open.id == draft.id) {
        app.flush_draft()
    } else {
        Vec::new()
    };
    commands.push(Command::Store(StoreRequest::Rename { id: draft.id, title: draft.text }));
    commands
}

/// The keys that edit the field.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Key {
    Left,
    Right,
    Home,
    End,
    Backspace,
    Delete,
    SelectAll,
    /// Typing (only as an undo step's kind).
    Type,
    Undo,
    Redo,
}

pub fn key(app: &mut App, key: Key) -> Vec<Command> {
    let Some(draft) = &mut app.title.draft else { return Vec::new() };
    let len = draft.text.chars().count();
    if matches!(key, Key::Undo | Key::Redo) {
        let (from, to) = if key == Key::Undo {
            (&mut draft.undo, &mut draft.redo)
        } else {
            (&mut draft.redo, &mut draft.undo)
        };
        if let Some((text, caret)) = from.pop() {
            to.push((std::mem::replace(&mut draft.text, text), draft.caret));
            draft.caret = caret;
            draft.selected = false;
        }
        draft.last_edit = None;
        return Vec::new();
    }
    let edits = matches!(key, Key::Backspace | Key::Delete)
        && (draft.selected
            || (key == Key::Backspace && draft.caret > 0)
            || (key == Key::Delete && draft.caret < len));
    if edits {
        draft.step(if draft.selected { Key::SelectAll } else { key });
    } else {
        draft.last_edit = None;
    }
    let was_selected = std::mem::take(&mut draft.selected);
    match key {
        Key::Type | Key::Undo | Key::Redo => {}
        Key::Left => draft.caret = if was_selected { 0 } else { draft.caret.saturating_sub(1) },
        Key::Right => draft.caret = if was_selected { len } else { (draft.caret + 1).min(len) },
        Key::Home => draft.caret = 0,
        Key::End => draft.caret = len,
        Key::SelectAll => {
            draft.selected = len > 0;
            draft.caret = len;
        }
        Key::Backspace | Key::Delete if was_selected => {
            draft.text.clear();
            draft.caret = 0;
        }
        Key::Backspace => {
            if draft.caret > 0 {
                draft.caret -= 1;
                let at = byte_of(&draft.text, draft.caret);
                draft.text.remove(at);
            }
        }
        Key::Delete => {
            if draft.caret < len {
                let at = byte_of(&draft.text, draft.caret);
                draft.text.remove(at);
            }
        }
    }
    Vec::new()
}

/// Typed or pasted text goes in at the caret; a title is one line.
fn text(app: &mut App, text: &str) -> Vec<Command> {
    let Some(draft) = &mut app.title.draft else { return Vec::new() };
    let typed: String = text.chars().filter(|c| !c.is_control()).collect();
    if typed.is_empty() {
        return Vec::new();
    }
    // A paste, or typing over the selected title, is a step of its own.
    if draft.selected || typed.chars().count() > 1 {
        draft.last_edit = None;
    }
    draft.step(Key::Type);
    if typed.chars().count() > 1 {
        draft.last_edit = None;
    }
    if std::mem::take(&mut draft.selected) {
        draft.text.clear();
        draft.caret = 0;
    }
    let at = byte_of(&draft.text, draft.caret);
    draft.text.insert_str(at, &typed);
    draft.caret += typed.chars().count();
    Vec::new()
}

/// Draws the title row: the stored title, or the field while it is being edited.
pub fn render(app: &App, frame: &mut Frame, area: Rect) {
    let Some(open) = &app.note else { return };
    if area.height == 0 || area.width == 0 {
        return;
    }
    let theme = &app.theme;
    let base = Style::new().fg(theme.text).bg(theme.bg).add_modifier(Modifier::BOLD);
    let width = usize::from(area.width);
    let buffer = frame.buffer_mut();
    buffer.set_style(Rect { height: 1, ..area }, base);
    let Some(draft) = app.title.draft.as_ref().filter(|draft| draft.id == open.id && app.focus == TITLE)
    else {
        let shown = if open.title.is_empty() { "untitled" } else { open.title.as_str() };
        buffer.set_stringn(area.x, area.y, fit(shown, width), width, base);
        return;
    };
    if draft.text.is_empty() {
        buffer.set_stringn(area.x, area.y, PLACEHOLDER, width, base.fg(theme.muted));
        frame.set_cursor_position((area.x, area.y));
        return;
    }
    // Keep the caret in view: drop characters from the left until it fits.
    let before: String = draft.text.chars().take(draft.caret).collect();
    let mut skip = 0;
    let mut caret_cells = before.width();
    let mut chars = draft.text.chars();
    while caret_cells >= width {
        let Some(c) = chars.next() else { break };
        caret_cells -= c.width().unwrap_or(0);
        skip += 1;
    }
    let shown: String = draft.text.chars().skip(skip).collect();
    let style = if draft.selected { base.bg(theme.selection) } else { base };
    buffer.set_stringn(area.x, area.y, &shown, width, style);
    frame.set_cursor_position((area.x + caret_cells as u16, area.y));
}
