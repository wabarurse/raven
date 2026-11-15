//! The page's keys (`?`, `:help`; v2 §1): the keys of the page on top and of the rows every
//! page shares, read from the key map so they cannot go stale; on the list, the `:` commands
//! too (from `commands::ex`).

use crossterm::event::KeyCode;
use ratatui::Frame;
use ratatui::layout::Rect;
use ratatui::style::{Modifier, Style};
use ratatui::widgets::{Block, Borders, Clear};
use raven_core::editor::Action;
use unicode_width::UnicodeWidthStr;

use super::Popup;
use crate::app::App;
use crate::commands;
use crate::keymap::{self, Chord, Context, Legacy, Target};
use crate::screens::{self, ScreenId, fit};

const HINTS: &str = "j/k or ↑↓ to scroll   esc, q or ? to close";

fn page_name(page: ScreenId) -> &'static str {
    match page {
        screens::LIST => "list",
        screens::NOTE => "editor",
        screens::GRAPH => "graph",
        screens::HNOTE => "hnote",
        _ => "viewer",
    }
}
const WIDTH: u16 = 76;
/// The column the descriptions start in.
const KEYS_WIDTH: usize = 30;

/// A chord as the overlay and the menus print it: `ctrl-k`, `alt-←`, `shift-tab`.
pub fn chord_label(chord: Chord) -> String {
    let mut out = String::new();
    if chord.ctrl {
        out.push_str("ctrl-");
    }
    if chord.alt {
        out.push_str("alt-");
    }
    if chord.shift {
        out.push_str("shift-");
    }
    match chord.code {
        KeyCode::Char(' ') => out.push_str("space"),
        // What Apple Terminal sends for ⌥Space with "Use Option as Meta key" off.
        KeyCode::Char('\u{a0}') => out.push_str("u+00a0 (⌥space, meta off)"),
        KeyCode::Char(c) => out.push(c),
        KeyCode::Left => out.push('←'),
        KeyCode::Right => out.push('→'),
        KeyCode::Up => out.push('↑'),
        KeyCode::Down => out.push('↓'),
        KeyCode::Enter => out.push_str("enter"),
        KeyCode::Esc => out.push_str("esc"),
        KeyCode::Tab => out.push_str("tab"),
        KeyCode::BackTab => out.push_str("shift-tab"),
        KeyCode::Backspace => out.push_str("backspace"),
        KeyCode::Delete => out.push_str("delete"),
        KeyCode::Home => out.push_str("home"),
        KeyCode::End => out.push_str("end"),
        KeyCode::PageUp => out.push_str("pgup"),
        KeyCode::PageDown => out.push_str("pgdn"),
        KeyCode::F(n) => out.push_str(&format!("f{n}")),
        other => out.push_str(&format!("{other:?}").to_lowercase()),
    }
    out
}

/// The first key of a command, for a menu's hint.
pub fn key_of(command: &str) -> Option<String> {
    keymap::bindings()
        .find(|row| matches!(&row.target, Target::Command(id) if *id == command))
        .map(|row| chord_label(row.chord))
}

/// What an editing key does, for the ones that are not plain motion or typing.
fn describe(action: &Action) -> Option<String> {
    Some(match action {
        Action::Format(format) => format!("format: {}", format!("{format:?}").to_lowercase()),
        Action::Undo => "undo".to_owned(),
        Action::Redo => "redo".to_owned(),
        Action::Copy => "copy".to_owned(),
        Action::Cut => "cut".to_owned(),
        Action::SelectAll => "select the whole note".to_owned(),
        Action::ToggleTask => "toggle a task checkbox".to_owned(),
        Action::Indent => "nest a list item".to_owned(),
        Action::Outdent => "un-nest a list item".to_owned(),
        _ => return None,
    })
}

/// The sections a page lists, its own first.
fn sections(page: ScreenId) -> Vec<(Context, &'static str)> {
    let mut out = match page {
        screens::LIST => vec![(Context::List, "list (normal mode)")],
        screens::NOTE => vec![
            (Context::Editor, "editor (vim): insert and visual chords"),
            (Context::Title, "note title"),
            (Context::Completion, "link completion"),
            (Context::Find, "find in note"),
            (Context::Refine, "refine bar"),
            (Context::Prompt, "export path"),
            (Context::Dialog, "attachment dialogs"),
        ],
        screens::GRAPH => vec![(Context::Graph, "graph (view only)")],
        screens::HNOTE => vec![(Context::Hnote, "hnote pages")],
        _ => vec![(Context::Viewer, "attachment viewer")],
    };
    out.extend([
        (Context::Global, "every page"),
        (Context::Popup, "search popup"),
        (Context::CommandRow, "command row"),
    ]);
    out
}

/// One line of the overlay: a section heading, or keys and what they do.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Line {
    Heading(&'static str),
    Keys { keys: String, does: String },
    Blank,
}

/// The keys of `page`, by where they apply. Rows that do the same thing share a line.
pub fn lines(page: ScreenId) -> Vec<Line> {
    let mut out = Vec::new();
    for (context, title) in sections(page) {
        let mut rows: Vec<(String, String)> = Vec::new();
        for row in keymap::bindings().filter(|row| row.context == context) {
            let does = match &row.target {
                Target::Command(id) => commands::find(id).map(|command| command.title.to_owned()),
                Target::Edit(action) => describe(action),
            };
            let Some(does) = does else { continue };
            let mut keys = match row.after {
                Some(first) => format!("{}{}", chord_label(first), chord_label(row.chord)),
                None => chord_label(row.chord),
            };
            match row.legacy {
                Legacy::Chord(chord) => keys = format!("{keys} ({})", chord_label(chord)),
                Legacy::Unreachable => keys.push(KITTY_ONLY),
                Legacy::Auto => {}
            }
            match rows.iter_mut().find(|(_, other)| *other == does) {
                Some((joined, _)) => {
                    joined.push_str(", ");
                    joined.push_str(&keys);
                }
                None => rows.push((keys, does)),
            }
        }
        if rows.is_empty() {
            continue;
        }
        if !out.is_empty() {
            out.push(Line::Blank);
        }
        out.push(Line::Heading(title));
        out.extend(rows.into_iter().map(|(keys, does)| Line::Keys { keys, does }));
        if context == Context::List {
            out.push(Line::Blank);
            out.push(Line::Heading("commands (:)"));
            out.extend(
                crate::commands::ex::all()
                    .map(|spec| Line::Keys { keys: format!(":{}", spec.name), does: spec.title.to_owned() }),
            );
            out.push(Line::Keys { keys: ":{n}".to_owned(), does: "row n".to_owned() });
        }
        if context == Context::Editor {
            for (heading, keys) in VIM_KEYS {
                out.push(Line::Blank);
                out.push(Line::Heading(heading));
                out.extend(
                    keys.iter().map(|(keys, does)| Line::Keys {
                        keys: (*keys).to_owned(),
                        does: (*does).to_owned(),
                    }),
                );
            }
            out.push(Line::Blank);
            out.push(Line::Heading("commands (:)"));
            out.extend(
                crate::commands::ex::all()
                    .map(|spec| Line::Keys { keys: format!(":{}", spec.name), does: spec.title.to_owned() }),
            );
            out.push(Line::Blank);
            out.push(Line::Heading("terminal keys"));
            out.extend(
                TERMINAL_KEYS
                    .iter()
                    .map(|(keys, does)| Line::Keys { keys: (*keys).to_owned(), does: (*does).to_owned() }),
            );
        }
    }
    out
}

/// The vim keys of the editor page (v2 §1.3): the engine parses them, so they are listed here
/// rather than generated from rows.
const VIM_KEYS: &[(&str, &[(&str, &str)])] = &[
    (
        "raven commands (shift+key)",
        &[
            ("R", "refine the note (visual: the selection)"),
            ("K", "peek at the linked note"),
            ("Q  -", "back to the page the editor came from"),
            ("gR", "vim's replace mode"),
            ("gd  ⏎", "follow the link (⏎ on an embed opens it)"),
            ("gr", "notes linking here"),
            ("gx", "open the web address"),
            ("ctrl-l", "tick the task box"),
            ("ctrl-^", "the previous note"),
        ],
    ),
    (
        "undo",
        &[
            ("u  ctrl-z", "undo (one command, one insert, one refine)"),
            ("ctrl-r  ctrl-y (insert)", "redo"),
            (":q!  ZQ", "back, undoing this visit's changes"),
        ],
    ),
    (
        "vim",
        &[
            ("i a I A o O", "insert"),
            ("v V ctrl-v", "visual: char, line, block"),
            ("h j k l w b e", "move; counts work"),
            ("gj gk", "by screen row"),
            ("d c y > < p", "operators, with motions and text objects"),
            ("il al i* ic", "markdown objects: link, emphasis, code"),
            (". q{a} @{a}", "repeat, record, play"),
            ("/ ? n N * #", "search"),
            ("m{a} '{a}", "marks"),
            ("ctrl-o ctrl-i", "jump back / forward, across notes"),
            ("za zo zc zR zM", "folds"),
            (": ZZ", "commands; back"),
        ],
    ),
];

/// Marks a key only a terminal speaking the kitty keyboard protocol can send.
const KITTY_ONLY: char = '†';

/// What differs between terminals (plan §1 "Keys"). Apple Terminal sends Ctrl-Shift-Z as the
/// same byte as Ctrl-Z and keeps every ⌘ chord for itself.
const TERMINAL_KEYS: [(&str, &str); 3] = [
    ("†", "only with the kitty keyboard protocol"),
    ("⌘-key", "as ctrl-key where the terminal passes it"),
    ("ctrl-y", "redo in every terminal, apple's included"),
];

pub fn area(screen: Rect) -> Rect {
    let width = WIDTH.min(screen.width.saturating_sub(4)).max(screen.width.min(20));
    let height = screen.height.saturating_sub(2).max(screen.height.min(5));
    Rect {
        x: screen.x + (screen.width - width) / 2,
        y: screen.y + (screen.height - height) / 2,
        width,
        height,
    }
}

/// Scrolls the overlay, stopping at its last line.
pub fn scroll(app: &mut App, by: isize) {
    let rows = usize::from(area(Rect::new(0, 0, app.size.0, app.size.1)).height.saturating_sub(3));
    let page = match &app.shell.popup {
        Some(Popup::Help { page, .. }) => *page,
        _ => return,
    };
    let last = lines(page).len().saturating_sub(rows);
    if let Some(Popup::Help { scroll, .. }) = &mut app.shell.popup {
        *scroll = (*scroll as isize + by).clamp(0, last as isize) as usize;
    }
}

pub fn render(app: &App, frame: &mut Frame, screen: Rect) {
    let Some(Popup::Help { scroll, page }) = &app.shell.popup else { return };
    let theme = &app.theme;
    let area = area(screen);
    if area.width < 16 || area.height < 4 {
        return;
    }
    let base = Style::new().fg(theme.text).bg(theme.panel);
    let muted = base.fg(theme.muted);
    frame.render_widget(Clear, area);
    let block = Block::new()
        .borders(Borders::ALL)
        .border_style(base.fg(theme.muted))
        .title(format!(" keys · {} ", page_name(*page)))
        .title_style(muted)
        .style(base);
    frame.render_widget(block, area);
    let width = usize::from(area.width - 4);
    let rows = usize::from(area.height - 3);
    let buffer = frame.buffer_mut();
    let keys_width = KEYS_WIDTH.min(width / 2);
    for (row, line) in lines(*page).iter().skip(*scroll).take(rows).enumerate() {
        let y = area.y + 1 + row as u16;
        match line {
            Line::Blank => {}
            Line::Heading(title) => {
                buffer.set_string(area.x + 2, y, fit(title, width), muted.add_modifier(Modifier::BOLD));
            }
            Line::Keys { keys, does } => {
                buffer.set_string(area.x + 2, y, fit(keys, keys_width), base.fg(theme.accent));
                let x = area.x + 2 + (keys.width().min(keys_width) + 2).max(keys_width + 2) as u16;
                let room = width.saturating_sub(keys_width + 2);
                buffer.set_string(x, y, fit(does, room), base);
            }
        }
    }
    buffer.set_string(area.x + 2, area.bottom() - 2, fit(HINTS, width), muted);
}
