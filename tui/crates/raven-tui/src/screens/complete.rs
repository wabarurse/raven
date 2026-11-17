//! The `[[` completion popup (K2, `wikiLinkExtension.ts`): the notes, headings and blocks a
//! link can name, and "create new note" at the end. The editor core says what the options are
//! (`Editor::completions`); this file keeps the list that is open, moves in it and draws it
//! under the caret.
//!
//! It opens while typing after `[[`, as CodeMirror's `activateOnTyping` does, follows the query
//! and closes when the caret leaves it, on Esc, and when the pane loses the focus.

use ratatui::Frame;
use ratatui::layout::Rect;
use ratatui::style::{Modifier, Style};
use raven_core::Note;
use raven_core::editor::{Choice, Completion, Completions, Selection};
use unicode_width::UnicodeWidthStr;

use super::{NOTE, fit};
use crate::app::App;
use crate::event::{Command, StoreRequest};

/// Rows of the list shown at once.
const ROWS: usize = 8;
const MIN_WIDTH: u16 = 24;
const MAX_WIDTH: u16 = 56;
pub const CREATE_FAILED: &str = "could not create this note. please retry.";

/// The list while it is open.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Popup {
    /// Where the `[[` starts, in chars of the note.
    pub from: usize,
    query: String,
    pub options: Vec<Completion>,
    pub selected: usize,
    /// The first option drawn.
    top: usize,
    /// Where the list was drawn last, for the pointer.
    area: Rect,
}

impl Popup {
    fn new(found: Completions) -> Self {
        Self {
            from: found.from,
            query: found.query,
            options: found.options,
            selected: 0,
            top: 0,
            area: Rect::default(),
        }
    }

    fn select(&mut self, at: usize) {
        self.selected = at.min(self.options.len().saturating_sub(1));
        if self.selected < self.top {
            self.top = self.selected;
        } else if self.selected >= self.top + ROWS {
            self.top = self.selected + 1 - ROWS;
        }
    }

    pub fn labels(&self) -> Vec<&str> {
        self.options.iter().map(|option| option.label.as_str()).collect()
    }
}

/// The editor took an action: the list follows what is now before the caret. `typed` is a
/// character typed or erased — only those open the list.
pub fn after_edit(app: &mut App, typed: bool) {
    let Some(open) = &mut app.note else { return };
    if !typed && open.completion.is_none() {
        return;
    }
    let found = open.editor.completions().filter(|found| !found.options.is_empty());
    open.completion = match (found, open.completion.take()) {
        (Some(found), Some(old)) if old.from == found.from => {
            // The same link: the choice stays on the option it was on when that is still listed.
            let kept = old.options.get(old.selected).and_then(|was| {
                found.options.iter().position(|option| option == was).filter(|_| old.query == found.query)
            });
            let mut popup = Popup::new(found);
            popup.select(kept.unwrap_or(0));
            Some(popup)
        }
        (Some(found), _) if typed => Some(Popup::new(found)),
        _ => None,
    };
}

/// After every event: the list does not outlive the pane's focus (the editor's `blur`).
pub fn settle(app: &mut App) {
    if app.focus != NOTE
        && let Some(open) = &mut app.note
    {
        open.completion = None;
    }
}

pub fn is_open(app: &App) -> bool {
    app.focus == NOTE && app.note.as_ref().is_some_and(|open| open.completion.is_some())
}

pub fn step(app: &mut App, by: isize) -> Vec<Command> {
    if let Some(popup) = app.note.as_mut().and_then(|open| open.completion.as_mut()) {
        let last = popup.options.len().saturating_sub(1);
        // The arrows go round, as CodeMirror's do; a page stops at the ends.
        let next = match by {
            1 if popup.selected == last => 0,
            -1 if popup.selected == 0 => last,
            _ => popup.selected.saturating_add_signed(by).min(last),
        };
        popup.select(next);
    }
    Vec::new()
}

pub fn page(app: &mut App, down: bool) -> Vec<Command> {
    step(app, if down { ROWS as isize } else { -(ROWS as isize) })
}

pub fn close(app: &mut App) -> Vec<Command> {
    if let Some(open) = &mut app.note {
        open.completion = None;
    }
    Vec::new()
}

/// Enter, or a click on an option.
pub fn accept(app: &mut App) -> Vec<Command> {
    let now = app.now;
    let Some(open) = &mut app.note else { return Vec::new() };
    let Some(popup) = open.completion.take() else { return Vec::new() };
    let Some(option) = popup.options.get(popup.selected) else { return Vec::new() };
    match &option.choice {
        Choice::Link(target) => {
            open.editor.complete(popup.from, target, now);
            open.dirty_at = Some(now);
            Vec::new()
        }
        // The note is made first; the link goes in when the store has answered ([`created`]).
        Choice::Create(title) => vec![Command::Store(StoreRequest::CreateForLink {
            title: title.clone(),
            source: open.id.clone(),
            revision: open.editor.revision(),
            from: popup.from,
            head: open.editor.selection().head,
        })],
    }
}

/// The note asked for by "create new note" exists. The link is written only if the text and the
/// caret are as they were when it was asked for (`view.state.doc !== doc || !selection.eq(…)`).
pub fn created(app: &mut App, note: &Note, source: &str, revision: u64, (from, head): (usize, usize)) {
    let now = app.now;
    if let Some(open) = &mut app.note
        && open.id == source
        && open.editor.revision() == revision
        && open.editor.selection() == Selection::caret(head)
    {
        open.editor.complete(from, &note.title, now);
        open.dirty_at = Some(now);
    }
}

/// A press at a cell of the note pane: `Some` when the list took it.
pub fn click(app: &mut App, column: u16, row: u16) -> Option<Vec<Command>> {
    let popup = app.note.as_mut()?.completion.as_mut()?;
    let area = popup.area;
    if !area.contains((column, row).into()) {
        // A press elsewhere closes the list and does what it does without it.
        close(app);
        return None;
    }
    let at = popup.top + usize::from(row - area.y);
    if at >= popup.options.len() {
        return Some(Vec::new());
    }
    popup.select(at);
    Some(accept(app))
}

/// The wheel over the open list scrolls it. `None` when the pointer is elsewhere.
pub fn wheel(app: &mut App, column: u16, row: u16, down: bool) -> Option<Vec<Command>> {
    let popup = app.note.as_ref()?.completion.as_ref()?;
    popup.area.contains((column, row).into()).then(|| step(app, if down { 1 } else { -1 }))
}

/// Draws the list under the caret at `cursor` (cells of the terminal), inside `text`; above the
/// caret when there is no room below.
pub fn render(app: &mut App, frame: &mut Frame, text: Rect, cursor: (u16, u16)) {
    let theme = app.theme.clone();
    let Some(popup) = app.note.as_mut().and_then(|open| open.completion.as_mut()) else { return };
    let rows = popup.options.len().min(ROWS) as u16;
    let detail_width = |option: &Completion| option.detail.as_ref().map_or(0, |detail| detail.width() + 2);
    let widest = popup.options.iter().map(|option| option.label.width() + detail_width(option)).max();
    let width = (widest.unwrap_or(0) as u16 + 2).clamp(MIN_WIDTH, MAX_WIDTH).min(text.width);
    if rows == 0 || width < 4 {
        popup.area = Rect::default();
        return;
    }
    // CodeMirror puts the list at the start of what it completes.
    let typed = (popup.query.width() + 2) as u16;
    let x = cursor.0.saturating_sub(typed).max(text.x).min(text.right().saturating_sub(width));
    let below = text.bottom().saturating_sub(cursor.1 + 1);
    let y =
        if below >= rows || cursor.1.saturating_sub(text.y) < rows { cursor.1 + 1 } else { cursor.1 - rows };
    let area = Rect { x, y, width, height: rows.min(text.bottom().saturating_sub(y)) };
    popup.area = area;
    let base = Style::new().fg(theme.text).bg(theme.panel);
    let buffer = frame.buffer_mut();
    for (line, option) in popup.options.iter().enumerate().skip(popup.top).take(usize::from(area.height)) {
        let y = area.y + (line - popup.top) as u16;
        let selected = line == popup.selected;
        let style = if selected { base.bg(theme.selection).add_modifier(Modifier::BOLD) } else { base };
        buffer.set_style(Rect { y, height: 1, ..area }, style);
        buffer.set_stringn(area.x, y, " ".repeat(usize::from(width)), usize::from(width), style);
        let inner = usize::from(width) - 2;
        let detail = option.detail.as_deref().unwrap_or("");
        let label_room = inner.saturating_sub(if detail.is_empty() { 0 } else { detail.width() + 2 });
        buffer.set_stringn(area.x + 1, y, fit(&option.label, label_room), label_room, style);
        if !detail.is_empty() && inner > detail.width() + 2 {
            let at = area.x + 1 + (inner - detail.width()) as u16;
            let quiet = style.fg(theme.muted).remove_modifier(Modifier::BOLD).add_modifier(Modifier::ITALIC);
            buffer.set_stringn(at, y, detail, detail.width(), quiet);
        }
    }
}
