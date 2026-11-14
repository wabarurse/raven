//! Popup menus (S8): the sort menu (X4), a row's actions (X7, X8), the note options menu (W7),
//! a tab's menu and the split pane's note picker. One list widget; each menu is built from the
//! app's state when it opens and again after a switch that keeps it open.

use ratatui::Frame;
use ratatui::layout::Rect;
use ratatui::style::{Modifier, Style};
use ratatui::widgets::{Block, Borders, Clear};
use raven_core::editor::{Mode, TableMenu};
use unicode_width::UnicodeWidthStr;

use super::{Popup, close_popup, help, open_popup};
use crate::app::App;
use crate::commands;
use crate::event::{Command, StoreRequest};
use crate::screens::explorer::Sort;
use crate::screens::{self, fit};

/// Which menu it is, so it can be built again.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum MenuKind {
    Sort,
    /// A row of the explorer.
    Row {
        id: String,
        trashed: bool,
    },
    /// The options of the focused pane's note.
    Note,
    Tab {
        id: String,
    },
    /// The notes the split pane can show.
    SplitPicker,
    /// A note's node on the graph (G15): the desktop's native menu with "copy link".
    GraphNode,
    /// A cell of a table in the note (E14): rows, columns, alignment.
    Table(TableMenu),
    /// The handwritten list's sort menu (phase 9).
    HnoteSort,
    /// A row of the handwritten list (phase 9).
    HnoteRow {
        id: String,
    },
    /// The options of the handwritten note in the main pane: its page full-screen or in the
    /// system's viewer.
    Hnote,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Act {
    None,
    /// A command from the registry. An id nobody has registered leaves the item disabled —
    /// the phase that owns it adds the command and the item works.
    Command(&'static str),
    Sort(Sort),
    Bookmark {
        id: String,
        on: bool,
    },
    Trash(String),
    Restore(String),
    DeleteForever(String),
    Mode(Mode),
    Split,
    CloseTab(String),
    MoveTab(String, isize),
    SplitTab(String),
    SplitNote(String),
    /// An entry of a cell's menu.
    Table(TableMenu, usize),
    HnoteSort(Sort),
    HnoteBookmark {
        id: String,
        on: bool,
    },
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum ItemKind {
    Action,
    /// A section label.
    Heading,
    Separator,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Item {
    pub kind: ItemKind,
    pub label: String,
    /// The shortcut, as the key map has it.
    pub hint: String,
    /// A switch or a choice: whether it is on.
    pub check: Option<bool>,
    pub enabled: bool,
    pub danger: bool,
    /// A switch that leaves the menu open (`OptionSwitch` without `closes`).
    pub keep_open: bool,
    pub act: Act,
}

impl Item {
    fn new(label: &str, act: Act) -> Self {
        Self {
            kind: ItemKind::Action,
            label: label.to_owned(),
            hint: String::new(),
            check: None,
            enabled: true,
            danger: false,
            keep_open: false,
            act,
        }
    }
    fn heading(label: &str) -> Self {
        Self { kind: ItemKind::Heading, enabled: false, ..Self::new(label, Act::None) }
    }
    fn separator() -> Self {
        Self { kind: ItemKind::Separator, enabled: false, ..Self::new("", Act::None) }
    }
    /// An item that runs a registered command, with its key; disabled when nobody registered it.
    fn command(label: &str, id: &'static str) -> Self {
        let mut item = Self::new(label, Act::Command(id));
        item.enabled = commands::find(id).is_some();
        item.hint = help::key_of(id).unwrap_or_default();
        item
    }
    fn checked(mut self, on: bool) -> Self {
        self.check = Some(on);
        self
    }
    fn enabled_if(mut self, on: bool) -> Self {
        self.enabled &= on;
        self
    }
    fn danger(mut self) -> Self {
        self.danger = true;
        self
    }
    fn keep_open(mut self) -> Self {
        self.keep_open = true;
        self
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Menu {
    pub kind: MenuKind,
    pub items: Vec<Item>,
    pub selected: usize,
    /// The cell the menu hangs from (its top-left corner, moved to fit the screen).
    pub at: (u16, u16),
}

/// The sort menu's labels (`LibraryHeader.svelte`).
pub const SORTS: [(Sort, &str); 3] = [
    (Sort::Updated, "modified time (new to old)"),
    (Sort::Created, "created time (new to old)"),
    (Sort::Title, "file name (a to z)"),
];

fn items(app: &App, kind: &MenuKind) -> Vec<Item> {
    match kind {
        MenuKind::Sort => SORTS
            .iter()
            .map(|&(sort, label)| Item::new(label, Act::Sort(sort)).checked(app.sort == sort))
            .collect(),
        MenuKind::Row { id, trashed: true } => vec![
            Item::new("restore", Act::Restore(id.clone())),
            Item::new("delete forever", Act::DeleteForever(id.clone())).danger(),
        ],
        MenuKind::Row { id, trashed: false } => {
            let on = app.notes.iter().any(|note| note.id == *id && note.is_bookmarked);
            vec![
                Item::new(
                    if on { "remove bookmark" } else { "bookmark" },
                    Act::Bookmark { id: id.clone(), on: !on },
                ),
                Item::separator(),
                Item::new("move to trash", Act::Trash(id.clone())).danger(),
            ]
        }
        MenuKind::Note => note_items(app),
        MenuKind::Hnote => vec![
            Item::command("preview page", "hnote.view"),
            Item::command("open page externally", "hnote.open"),
            Item::separator(),
            Item::command("link...", "hnote.link"),
            Item::command("retry page", "hnote.retry"),
        ],
        MenuKind::GraphNode => vec![Item::command("copy link", "graph.copy_link")],
        MenuKind::Table(menu) => menu
            .items
            .iter()
            .enumerate()
            .map(|(index, &(label, enabled))| {
                Item::new(label, Act::Table(menu.clone(), index)).enabled_if(enabled)
            })
            .collect(),
        MenuKind::HnoteSort => SORTS
            .iter()
            .map(|&(sort, label)| Item::new(label, Act::HnoteSort(sort)).checked(app.hnotes.sort == sort))
            .collect(),
        MenuKind::HnoteRow { id } => {
            let on = app.hnotes.find(id).is_some_and(|hnote| hnote.is_pinned);
            vec![Item::new(
                if on { "remove bookmark" } else { "bookmark" },
                Act::HnoteBookmark { id: id.clone(), on: !on },
            )]
        }
        MenuKind::Tab { id } => {
            let tabs = &app.shell.workspace.tabs;
            let at = tabs.iter().position(|tab| tab == id);
            let is_note = raven_core::workspace::tab_kind(id) == raven_core::workspace::TabKind::Note;
            vec![
                Item::new("close", Act::CloseTab(id.clone())),
                Item::separator(),
                Item::new("move left", Act::MoveTab(id.clone(), -1)).enabled_if(at.is_some_and(|at| at > 0)),
                Item::new("move right", Act::MoveTab(id.clone(), 1))
                    .enabled_if(at.is_some_and(|at| at + 1 < tabs.len())),
                Item::new("split right", Act::SplitTab(id.clone()))
                    .enabled_if(is_note && tabs.len() >= 2 && app.shell.split.as_deref() != Some(id)),
            ]
        }
        MenuKind::SplitPicker => {
            let active = app.shell.workspace.active.as_deref();
            app.notes
                .iter()
                .filter(|note| Some(note.id.as_str()) != active)
                .take(super::palette::LIMIT)
                .map(|note| {
                    let title = if note.title.is_empty() { "untitled" } else { note.title.as_str() };
                    Item::new(title, Act::SplitNote(note.id.clone()))
                        .checked(app.shell.split.as_deref() == Some(note.id.as_str()))
                })
                .collect()
        }
    }
}

/// The note options menu (W7), in the desktop's order and words.
fn note_items(app: &App) -> Vec<Item> {
    let Some(open) = &app.note else { return Vec::new() };
    let mode = open.editor.mode();
    let reading = mode == Mode::Reading;
    let public = app.notes.iter().any(|note| note.id == open.id && note.is_public);
    let mut items = vec![Item::heading("view")];
    for (choice, label) in [(Mode::Live, "live"), (Mode::Source, "source"), (Mode::Reading, "reading")] {
        items.push(Item::new(label, Act::Mode(choice)).checked(mode == choice).keep_open());
    }
    items.push(Item::command("formatting toolbar", "editor.toggle_toolbar").checked(app.toolbar).keep_open());
    if !app.shell.in_split {
        let split = Item::new("split right", Act::Split)
            .checked(app.shell.split.is_some())
            .enabled_if(app.notes.len() >= 2);
        items.push(split);
    }
    items.push(Item::heading("insert"));
    items.push(Item::command("attach files…", "note.attach").enabled_if(!reading));
    items.push(Item::command("reuse attachment…", "note.reuse_attachment").enabled_if(!reading));
    items.push(Item::command("refine note or selection", "note.refine"));
    items.push(Item::heading("share"));
    items.push(Item::command("public link", "note.toggle_public").checked(public).keep_open());
    items.push(Item::command("open in browser", "note.open_in_browser").enabled_if(public));
    // A terminal addition (P1): the same address on the clipboard.
    items.push(Item::command("copy link", "note.copy_link").enabled_if(public));
    items.push(Item::command("export pdf…", "note.export_pdf"));
    items.push(Item::heading("go"));
    items.push(Item::command("quick switcher", "switcher.open"));
    items.push(Item::command("local graph", "graph.local"));
    items
}

fn first_enabled(items: &[Item]) -> usize {
    items.iter().position(|item| item.enabled).unwrap_or(0)
}

pub fn open(app: &mut App, kind: MenuKind, at: (u16, u16)) {
    let items = items(app, &kind);
    if items.is_empty() {
        return;
    }
    // A menu of choices opens on the one in force.
    let selected = items
        .iter()
        .position(|item| {
            item.enabled
                && item.check == Some(true)
                && matches!(kind, MenuKind::Sort | MenuKind::SplitPicker | MenuKind::HnoteSort)
        })
        .unwrap_or_else(|| first_enabled(&items));
    open_popup(app, Popup::Menu(Menu { kind, items, selected, at }));
}

/// Builds the open menu's items again from the app's state (a switch's answer arrived), keeping
/// the highlighted row.
pub fn refresh(app: &mut App) {
    let Some(Popup::Menu(menu)) = &app.shell.popup else { return };
    let items = items(app, &menu.kind);
    if let Some(menu) = menu_mut(app)
        && !items.is_empty()
    {
        menu.selected = menu.selected.min(items.len() - 1);
        menu.items = items;
    }
}

fn menu_mut(app: &mut App) -> Option<&mut Menu> {
    match &mut app.shell.popup {
        Some(Popup::Menu(menu)) => Some(menu),
        _ => None,
    }
}

/// Moves to the next item that can be chosen, around the ends.
pub fn step(app: &mut App, by: isize) {
    let Some(menu) = menu_mut(app) else { return };
    let count = menu.items.len() as isize;
    let mut at = menu.selected as isize;
    for _ in 0..count {
        at = (at + by).rem_euclid(count);
        if menu.items[at as usize].enabled {
            menu.selected = at as usize;
            return;
        }
    }
}

/// Chooses the highlighted item.
pub fn activate(app: &mut App) -> Vec<Command> {
    let Some(menu) = menu_mut(app) else { return Vec::new() };
    let Some(item) = menu.items.get(menu.selected).filter(|item| item.enabled).cloned() else {
        return Vec::new();
    };
    let (kind, at, selected) = (menu.kind.clone(), menu.at, menu.selected);
    close_popup(app);
    let commands = run(app, item.act);
    if item.keep_open {
        let items = items(app, &kind);
        if !items.is_empty() {
            let selected = selected.min(items.len() - 1);
            open_popup(app, Popup::Menu(Menu { kind, items, selected, at }));
        }
    }
    commands
}

fn run(app: &mut App, act: Act) -> Vec<Command> {
    match act {
        Act::None => Vec::new(),
        Act::Command(id) => app.run_command(id),
        Act::Sort(sort) => screens::explorer::set_sort(app, sort),
        Act::Bookmark { id, on } => super::bookmark(&id, on),
        Act::Trash(id) => super::trash(app, &id),
        Act::Restore(id) => vec![Command::Store(StoreRequest::Restore { id })],
        Act::DeleteForever(id) => vec![Command::Store(StoreRequest::DeleteForever { id })],
        Act::Mode(mode) => screens::note::set_mode(app, mode),
        Act::Split => super::toggle_split(app),
        Act::CloseTab(id) => super::close_tab(app, &id),
        Act::MoveTab(id, by) => super::move_tab(app, &id, by),
        Act::SplitTab(id) => super::split_tab(app, &id),
        Act::SplitNote(id) => super::set_split(app, Some(id), None),
        Act::Table(menu, item) => screens::note::table_menu(app, &menu, item),
        Act::HnoteSort(sort) => crate::hnotes::set_sort(app, sort),
        Act::HnoteBookmark { id, on } => crate::hnotes::bookmark(&id, on),
    }
}

// --- drawing -------------------------------------------------------------------------------------

/// The menu's box on a screen: wide enough for its longest row, moved to stay on screen.
pub fn area(menu: &Menu, screen: Rect) -> Rect {
    let widest = menu
        .items
        .iter()
        .map(|item| item.label.width() + if item.hint.is_empty() { 0 } else { item.hint.width() + 3 })
        .max()
        .unwrap_or(0);
    let width = ((widest + 6) as u16).max(16).min(screen.width);
    let height = (menu.items.len() as u16 + 2).min(screen.height);
    let x = menu.at.0.min(screen.right().saturating_sub(width)).max(screen.x);
    let y = menu.at.1.min(screen.bottom().saturating_sub(height)).max(screen.y);
    Rect { x, y, width, height }
}

/// The first item shown: the list scrolls when the screen is shorter than the menu.
fn first_shown(menu: &Menu, area: Rect) -> usize {
    let rows = usize::from(area.height.saturating_sub(2)).max(1);
    (menu.selected + 1).saturating_sub(rows)
}

pub fn render(app: &App, frame: &mut Frame, screen: Rect) {
    let Some(Popup::Menu(menu)) = &app.shell.popup else { return };
    let theme = &app.theme;
    let area = area(menu, screen);
    if area.width < 8 || area.height < 3 {
        return;
    }
    let base = Style::new().fg(theme.text).bg(theme.panel);
    frame.render_widget(Clear, area);
    frame.render_widget(
        Block::new().borders(Borders::ALL).border_style(base.fg(theme.muted)).style(base),
        area,
    );
    let inner = Rect { x: area.x + 1, y: area.y + 1, width: area.width - 2, height: area.height - 2 };
    let width = usize::from(inner.width);
    let buffer = frame.buffer_mut();
    let first = first_shown(menu, area);
    for (index, item) in menu.items.iter().enumerate().skip(first).take(usize::from(inner.height)) {
        let y = inner.y + (index - first) as u16;
        match item.kind {
            ItemKind::Separator => {
                buffer.set_string(inner.x, y, "─".repeat(width), base.fg(theme.border));
            }
            ItemKind::Heading => {
                buffer.set_string(
                    inner.x + 1,
                    y,
                    fit(&item.label, width.saturating_sub(2)),
                    base.fg(theme.muted),
                );
            }
            ItemKind::Action => {
                let mut style = if index == menu.selected { base.bg(theme.hover) } else { base };
                if item.danger {
                    style = style.fg(theme.danger);
                }
                if !item.enabled {
                    style = style.fg(theme.muted).add_modifier(Modifier::DIM);
                }
                buffer.set_style(Rect { y, height: 1, ..inner }, style);
                if item.check == Some(true) {
                    buffer.set_string(inner.x + 1, y, "✓", style);
                }
                let room = width.saturating_sub(4 + item.hint.width() + usize::from(!item.hint.is_empty()));
                buffer.set_string(inner.x + 3, y, fit(&item.label, room), style);
                if !item.hint.is_empty() && width > item.hint.width() + 4 {
                    let x = inner.right() - 1 - item.hint.width() as u16;
                    buffer.set_string(x, y, &item.hint, style.fg(theme.muted));
                }
            }
        }
    }
}

/// A press on the screen while a menu is open: an item is chosen, anywhere else closes it.
pub fn click(app: &mut App, screen: Rect, column: u16, row: u16) -> Vec<Command> {
    let Some(menu) = menu_mut(app) else { return Vec::new() };
    let area = area(menu, screen);
    let inside = area.contains((column, row).into());
    let on_row =
        inside && row > area.y && row + 1 < area.bottom() && column > area.x && column + 1 < area.right();
    if !inside {
        close_popup(app);
        return Vec::new();
    }
    if !on_row {
        return Vec::new();
    }
    let index = first_shown(menu, area) + usize::from(row - area.y - 1);
    if menu.items.get(index).is_some_and(|item| item.enabled) {
        menu.selected = index;
        return activate(app);
    }
    Vec::new()
}
