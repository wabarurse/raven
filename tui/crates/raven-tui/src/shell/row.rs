//! The command row (v2 §1): `:` commands (parsed and run by `commands::ex`) with Tab completion
//! and history on ↑ / ↓, and `/` search as you type on the list. Messages (v1's toasts) and the
//! `y/n` questions are drawn on the same row by `screens::rows`.

use crate::app::App;
use crate::event::Command;
use crate::screens::{COMMAND_ROW, LIST, ScreenId};

/// The most `:` lines kept for ↑.
const HISTORY: usize = 50;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Kind {
    /// `:` — a command line.
    Command,
    /// `/` — the list's search; on the graph, its filter.
    Search,
}

impl Kind {
    pub const fn prompt(self) -> char {
        match self {
            Kind::Command => ':',
            Kind::Search => '/',
        }
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Input {
    pub kind: Kind,
    pub text: String,
    /// Where the keyboard goes when the row closes.
    back: ScreenId,
}

#[derive(Clone, Debug, Default)]
pub struct State {
    pub input: Option<Input>,
    /// Earlier `:` lines, oldest first.
    pub history: Vec<String>,
    /// The history line ↑ is on, while browsing.
    browsing: Option<usize>,
}

/// Opens the row for `kind` with the keyboard in it.
pub fn open(app: &mut App, kind: Kind) -> Vec<Command> {
    let back = if app.focus == COMMAND_ROW { LIST } else { app.focus };
    // Both start empty; `/` starts over, as vim's does, and the filter follows what is typed.
    app.shell.row.input = Some(Input { kind, text: String::new(), back });
    app.shell.row.browsing = None;
    app.shell.pending = Default::default();
    app.focus = COMMAND_ROW;
    if kind == Kind::Search {
        return search(app, back, "");
    }
    Vec::new()
}

/// `/` as typed so far, to the page it was opened on: the list's rows, the graph's dimming.
fn search(app: &mut App, page: ScreenId, text: &str) -> Vec<Command> {
    if page == crate::screens::GRAPH {
        crate::graph::set_filter(app, text)
    } else {
        crate::screens::list::set_filter(app, text)
    }
}

/// Opens the `:` row with `text` typed already (a right click on a table cell: `table `).
pub fn open_with(app: &mut App, kind: Kind, text: &str) -> Vec<Command> {
    let commands = open(app, kind);
    if let Some(input) = &mut app.shell.row.input {
        input.text = text.to_owned();
    }
    commands
}

/// The row closes and the keyboard goes back where it was.
fn close(app: &mut App) -> Option<Input> {
    let input = app.shell.row.input.take()?;
    app.set_focus(input.back);
    if app.focus == COMMAND_ROW {
        app.focus = crate::shell::top(app).screen();
    }
    Some(input)
}

/// What the row has typed in it changed.
fn changed(app: &mut App) -> Vec<Command> {
    match &app.shell.row.input {
        Some(Input { kind: Kind::Search, text, back }) => {
            let (text, back) = (text.clone(), *back);
            search(app, back, &text)
        }
        _ => Vec::new(),
    }
}

/// Typed or pasted text.
pub fn type_text(app: &mut App, text: &str) -> Vec<Command> {
    let Some(input) = &mut app.shell.row.input else { return Vec::new() };
    input.text.extend(text.chars().filter(|c| !c.is_control()));
    changed(app)
}

/// Backspace; on an empty row it closes it, as vim's does.
pub fn erase(app: &mut App) -> Vec<Command> {
    let Some(input) = &mut app.shell.row.input else { return Vec::new() };
    if input.text.pop().is_none() {
        return cancel(app);
    }
    changed(app)
}

/// Option+Delete / Ctrl-W: the word before the cursor (and the blanks after it), as vim's
/// command line takes it.
pub fn erase_word(app: &mut App) -> Vec<Command> {
    let Some(input) = &mut app.shell.row.input else { return Vec::new() };
    let mut t: Vec<char> = input.text.chars().collect();
    while t.last().is_some_and(|c| *c == ' ') {
        t.pop();
    }
    let word = t.last().is_some_and(|c| c.is_alphanumeric() || *c == '_');
    while t.last().is_some_and(|c| *c != ' ' && (c.is_alphanumeric() || *c == '_') == word) {
        t.pop();
    }
    input.text = t.into_iter().collect();
    changed(app)
}

/// Ctrl-U: the whole line goes.
pub fn clear(app: &mut App) -> Vec<Command> {
    let Some(input) = &mut app.shell.row.input else { return Vec::new() };
    input.text.clear();
    changed(app)
}

/// Esc: nothing runs; a search typed so far is dropped.
pub fn cancel(app: &mut App) -> Vec<Command> {
    match close(app) {
        Some(Input { kind: Kind::Search, back, .. }) => search(app, back, ""),
        _ => Vec::new(),
    }
}

/// Enter: a `:` line runs; a search stays as the list's filter.
pub fn accept(app: &mut App) -> Vec<Command> {
    let Some(input) = close(app) else { return Vec::new() };
    match input.kind {
        Kind::Search => {
            if input.back != crate::screens::GRAPH {
                crate::screens::list::commit_filter(app);
            }
            Vec::new()
        }
        Kind::Command => {
            let line = input.text.trim().to_owned();
            if line.is_empty() {
                return Vec::new();
            }
            let history = &mut app.shell.row.history;
            history.retain(|old| *old != line);
            history.push(line.clone());
            if history.len() > HISTORY {
                history.remove(0);
            }
            crate::commands::ex::run(app, &line)
        }
    }
}

/// ↑ / ↓ through earlier `:` lines.
pub fn browse(app: &mut App, older: bool) -> Vec<Command> {
    let row = &mut app.shell.row;
    let Some(input) = &mut row.input else { return Vec::new() };
    if input.kind != Kind::Command || row.history.is_empty() {
        return Vec::new();
    }
    let last = row.history.len() - 1;
    row.browsing = match (row.browsing, older) {
        (None, true) => Some(last),
        (None, false) => None,
        (Some(at), true) => Some(at.saturating_sub(1)),
        (Some(at), false) if at >= last => None,
        (Some(at), false) => Some(at + 1),
    };
    input.text = row.browsing.map(|at| row.history[at].clone()).unwrap_or_default();
    Vec::new()
}

/// Tab: the command name typed so far, completed (the first that starts with it).
pub fn complete(app: &mut App) -> Vec<Command> {
    let Some(input) = &mut app.shell.row.input else { return Vec::new() };
    if input.kind != Kind::Command {
        return Vec::new();
    }
    // `:table ` completes the cell's operations.
    if let Some(typed) = input.text.strip_prefix("table ") {
        let found =
            raven_core::editor::TABLE_MENU.iter().find(|label| label.starts_with(typed) && **label != typed);
        if let Some(label) = found {
            input.text = format!("table {label}");
        }
        return Vec::new();
    }
    if input.text.contains(' ') {
        return Vec::new();
    }
    if let Some(name) = crate::commands::ex::complete(&input.text) {
        input.text = name.to_owned();
    }
    Vec::new()
}
