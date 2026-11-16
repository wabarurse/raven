//! The share settings of a note (owner 2026-11-16: "make public, open in browser if public and
//! export as pdf, a lock if the note is private and a globe if it is public"). The desktop's
//! note menu has a "share" section with exactly these: the "public link" switch, "open in
//! browser" (only for a public note) and "export pdf…" (`NoteScreen.svelte`); here they are a
//! small popup, opened with `S` on the editor and on a note row of the list, or `:share`.
//!
//! As on the desktop, a note is private until the switch is turned on, and the switch is the
//! only thing that publishes: nothing else in the app sets `is_public`. Turning it on or off is
//! the same one step (`updateNote(id, { is_public })`, no dialog — the desktop has none), so
//! unpublishing is exactly as reachable as publishing. The flag is a local write like any edit
//! and reaches the server with the next push (`POST /api/sync/push`, the note's `isPublic`, the
//! api token as the bearer — the very call the desktop's push makes); only then does the
//! server's `/share/note/{id}` page answer. "copy link" (`:link`) is a terminal addition and
//! not in the popup: the desktop's note menu has none.

use ratatui::Frame;
use ratatui::layout::Rect;
use ratatui::style::{Modifier, Style};
use ratatui::widgets::{Block, Borders, Clear};
use raven_core::share_links::{self, LINK_COPIED, ToastKind};
use unicode_width::UnicodeWidthStr;

use crate::app::App;
use crate::event::{Command, StoreRequest};
use crate::screens::fit;
use crate::shell::{self, Popup, toast};

/// Said instead of copying the link of a note that has not been published (the desktop has no
/// "copy link" for a note; the words follow its `NOTE_NOT_PUBLIC`).
pub const COPY_NOT_PUBLIC: &str = "this note is private. make it public to copy its link.";
/// The mark of a note that is public or not: a lock or a globe (`raven_core::icons`, Nerd Font
/// symbols or ASCII). Drawn in the editor's header only (owner 2026-11-16: "dont show the icons on
/// the list of notes, it should only show in the note editor page"): not on list rows, not in the
/// popup or toasts, which say it in words.
pub fn mark(public: bool) -> &'static str {
    raven_core::icons::share(public)
}

/// The share popup: the note it is for, and the item the keyboard is on.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Menu {
    pub id: String,
    pub selected: usize,
}

/// What the popup offers, in order, for a note public or not.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Item {
    MakePublic,
    MakePrivate,
    OpenInBrowser,
    ExportPdf,
}

impl Item {
    pub const fn label(self) -> &'static str {
        match self {
            Item::MakePublic => "make public",
            Item::MakePrivate => "make private",
            Item::OpenInBrowser => "open in browser",
            Item::ExportPdf => "export as pdf…",
        }
    }

    /// The letter that runs it straight away.
    pub const fn key(self) -> char {
        match self {
            Item::MakePublic | Item::MakePrivate => 'p',
            Item::OpenInBrowser => 'o',
            Item::ExportPdf => 'e',
        }
    }
}

/// The items for a note: "open in browser" only when it is public, as the desktop disables it.
pub fn items(public: bool) -> Vec<Item> {
    if public {
        vec![Item::MakePrivate, Item::OpenInBrowser, Item::ExportPdf]
    } else {
        vec![Item::MakePublic, Item::ExportPdf]
    }
}

fn is_public(app: &App, id: &str) -> bool {
    app.notes.iter().any(|note| note.id == id && note.is_public)
}

/// The note `S` is about: the open note on the editor page, the selected note row on the list.
fn target(app: &App) -> Option<String> {
    match shell::top(app) {
        shell::Page::Editor => app.note.as_ref().map(|open| open.id.clone()),
        shell::Page::List if app.list.mode == crate::screens::list::ListMode::Notes => {
            crate::screens::list::note_at(app, app.list.selected).map(|note| note.id.clone())
        }
        _ => None,
    }
}

/// `S` / `:share`: the share settings of the note in front.
pub fn open_menu(app: &mut App) -> Vec<Command> {
    let Some(id) = target(app) else {
        toast::info(app, "share settings are for a note: open one, or pick a note row");
        return Vec::new();
    };
    shell::open_popup(app, Popup::Share(Menu { id, selected: 0 }));
    Vec::new()
}

fn menu(app: &App) -> Option<&Menu> {
    match &app.shell.popup {
        Some(Popup::Share(menu)) => Some(menu),
        _ => None,
    }
}

/// `j` / `k` / arrows in the popup.
pub fn step(app: &mut App, by: isize) {
    let Some(id) = menu(app).map(|menu| menu.id.clone()) else { return };
    let count = items(is_public(app, &id)).len();
    if let Some(Popup::Share(menu)) = &mut app.shell.popup {
        menu.selected = (menu.selected as isize + by).clamp(0, count as isize - 1) as usize;
    }
}

/// Enter in the popup: the item under the keyboard.
pub fn accept(app: &mut App) -> Vec<Command> {
    let Some(menu) = menu(app).cloned() else { return Vec::new() };
    let list = items(is_public(app, &menu.id));
    match list.get(menu.selected.min(list.len() - 1)) {
        Some(item) => run(app, &menu.id, *item),
        None => Vec::new(),
    }
}

/// A letter typed in the popup: `p` public / private, `o` open (when public), `e` export, `q`
/// or `S` close.
pub fn typed(app: &mut App, text: &str) -> Vec<Command> {
    let Some(menu) = menu(app).cloned() else { return Vec::new() };
    match text {
        "j" => step(app, 1),
        "k" => step(app, -1),
        "q" | "S" => shell::close_popup(app),
        _ => {
            let item = items(is_public(app, &menu.id)).into_iter().find(|item| text.starts_with(item.key()));
            if let Some(item) = item {
                return run(app, &menu.id, item);
            }
        }
    }
    Vec::new()
}

/// Runs an item for note `id`. The switch keeps the popup open (it says the new state, as the
/// desktop's switch keeps its menu open); the others close it.
pub fn run(app: &mut App, id: &str, item: Item) -> Vec<Command> {
    match item {
        Item::MakePublic | Item::MakePrivate => {
            let commands = set_public(app, id, item == Item::MakePublic);
            if let Some(Popup::Share(menu)) = &mut app.shell.popup {
                menu.selected = 0;
            }
            commands
        }
        Item::OpenInBrowser => {
            shell::close_popup(app);
            open_note_in_browser(app, id)
        }
        Item::ExportPdf => {
            shell::close_popup(app);
            export_note(app, id)
        }
    }
}

/// The "public link" switch for note `id`: on or off, one local write that the next push
/// carries (`kickPush`).
pub fn set_public(app: &mut App, id: &str, on: bool) -> Vec<Command> {
    if is_public(app, id) == on {
        toast::info(app, if on { "the note is public already" } else { "the note is private already" });
        return Vec::new();
    }
    app.sync.local_write(app.now);
    toast::success(app, if on { "the note is public" } else { "the note is private" });
    vec![Command::Store(StoreRequest::SetPublic { id: id.to_owned(), on })]
}

/// "export as pdf…": the note opens in the editor if it is not open already (the export prompt
/// is the editor's), then the path prompt as `:export` shows it.
fn export_note(app: &mut App, id: &str) -> Vec<Command> {
    let mut commands = Vec::new();
    if app.note.as_ref().is_none_or(|open| open.id != id) {
        commands.extend(app.open_note(id));
    }
    commands.extend(crate::export::open_prompt(app));
    commands
}

/// The note with the keyboard, as the store last listed it: its id and whether it is public.
fn focused(app: &App) -> Option<(String, bool)> {
    let open = app.note.as_ref()?;
    Some((open.id.clone(), is_public(app, &open.id)))
}

/// The "public link" switch of the open note: publishes a private note, unpublishes a public one.
pub fn toggle_public(app: &mut App) -> Vec<Command> {
    let Some((id, public)) = focused(app) else { return Vec::new() };
    // `kickPush`: the flag is a local write that the next push carries to the server.
    app.sync.local_write(app.now);
    vec![Command::Store(StoreRequest::SetPublic { id, on: !public })]
}

fn say(app: &mut App, said: Option<share_links::Toast>) {
    if let Some(said) = said {
        match said.kind {
            ToastKind::Error => toast::error(app, said.message),
            _ => toast::success(app, said.message),
        }
    }
}

/// "open in browser": the note's read-only page on the server in use, after the draft is
/// saved (`flush().then(() => openNoteLink(note))`). A private note gets the explanation.
pub fn open_in_browser(app: &mut App) -> Vec<Command> {
    let Some((id, _)) = focused(app) else { return Vec::new() };
    open_note_in_browser(app, &id)
}

fn open_note_in_browser(app: &mut App, id: &str) -> Vec<Command> {
    let public = is_public(app, id);
    let mut commands =
        if app.note.as_ref().is_some_and(|open| open.id == id) { app.flush_draft() } else { Vec::new() };
    let base = app.sync.server.clone();
    let mut opened = None;
    let said = share_links::open_note_link(id, public, &base, |url| {
        // Without a server there is no page to open.
        if base.is_empty() {
            return Err(());
        }
        opened = Some(url.to_owned());
        Ok(())
    });
    say(app, said);
    commands.extend(opened.map(Command::OpenUrl));
    commands
}

/// "copy link" (`:link`): the same address on the clipboard.
pub fn copy_link(app: &mut App) -> Vec<Command> {
    let Some((id, public)) = focused(app) else { return Vec::new() };
    if !public {
        toast::error(app, COPY_NOT_PUBLIC);
        return Vec::new();
    }
    let base = app.sync.server.clone();
    if base.is_empty() {
        toast::error(app, share_links::LINK_COPY_FAILED);
        return Vec::new();
    }
    toast::success(app, LINK_COPIED);
    vec![Command::Copy(share_links::share_note_url(&id, &base))]
}

// --- the popup on screen -----------------------------------------------------------------------

const WIDTH: u16 = 44;
const HINT: &str = "j/k move · ⏎ choose · p o e · esc close";

/// Where the popup goes on `screen`: centred, as tall as its items.
pub fn area(screen: Rect, rows: u16) -> Rect {
    let width = WIDTH.min(screen.width);
    let height = (rows + 5).min(screen.height);
    Rect {
        x: screen.x + (screen.width - width) / 2,
        y: screen.y + screen.height.saturating_sub(height) / 3,
        width,
        height,
    }
}

pub fn render(app: &App, frame: &mut Frame, screen: Rect) {
    let Some(menu) = menu(app) else { return };
    let theme = &app.theme;
    let public = is_public(app, &menu.id);
    let list = items(public);
    let area = area(screen, list.len() as u16);
    if area.width < 20 || area.height < 5 {
        return;
    }
    let base = Style::new().fg(theme.text).bg(theme.panel);
    let muted = base.fg(theme.muted);
    frame.render_widget(Clear, area);
    let title =
        app.notes.iter().find(|note| note.id == menu.id).map(|note| note.title.as_str()).unwrap_or("");
    let title = if title.is_empty() { "untitled" } else { title };
    let block = Block::new()
        .borders(Borders::ALL)
        .border_style(muted)
        .title(format!(" share · {} ", fit(title, usize::from(area.width).saturating_sub(14))))
        .title_style(muted)
        .style(base);
    frame.render_widget(block, area);
    let width = usize::from(area.width - 4);
    let buffer = frame.buffer_mut();
    let state =
        if public { "public · anyone with the link can read it" } else { "private · only your devices" };
    buffer.set_string(area.x + 2, area.y + 1, fit(state, width), base);
    for (index, item) in list.iter().enumerate() {
        let y = area.y + 2 + index as u16;
        let selected = index == menu.selected.min(list.len() - 1);
        let style = if selected { base.bg(theme.hover).add_modifier(Modifier::BOLD) } else { base };
        buffer.set_style(Rect { x: area.x + 1, y, width: area.width - 2, height: 1 }, style);
        let line = format!("{}  {}", item.key(), item.label());
        buffer.set_string(area.x + 2, y, fit(&line, width), style);
        if selected {
            buffer.set_string(area.x + 1, y, crate::screens::list::SELECTED_MARK, style.fg(theme.accent));
        }
    }
    let hint = fit(HINT, width);
    buffer.set_string(
        area.x + 2 + (width - hint.width().min(width)) as u16 / 2,
        area.bottom() - 2,
        &hint,
        muted,
    );
}

/// A press inside the popup: on an item, that item; outside it closes (`shell::overlay`).
pub fn click(app: &mut App, screen: Rect, column: u16, row: u16) -> Vec<Command> {
    let Some(menu) = menu(app).cloned() else { return Vec::new() };
    let list = items(is_public(app, &menu.id));
    let area = area(screen, list.len() as u16);
    if column < area.x || column >= area.right() || row < area.y || row >= area.bottom() {
        shell::close_popup(app);
        return Vec::new();
    }
    match row.checked_sub(area.y + 2).map(usize::from).and_then(|index| list.get(index).copied()) {
        Some(item) => run(app, &menu.id, item),
        None => Vec::new(),
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::screens::note::Open;
    use crate::theme::Theme;
    use raven_core::Note;
    use raven_core::share_links::NOTE_NOT_PUBLIC;
    use std::sync::Arc;

    fn app(public: bool) -> App {
        let mut app = App::new(Theme::truecolor(), (100, 30));
        let note = Note {
            id: "n1".into(),
            title: "Shared subject".into(),
            content: "body".into(),
            is_bookmarked: false,
            is_public: public,
            created_at: String::new(),
            updated_at: String::new(),
        };
        app.notes = Arc::new(vec![note.clone()]);
        app.note = Some(Open::new(&note));
        app.sync.server = "http://127.0.0.1:9".into();
        app
    }

    #[test]
    fn the_switch_flips_the_flag_both_ways_and_does_nothing_else() {
        let mut private = app(false);
        assert_eq!(
            toggle_public(&mut private),
            vec![Command::Store(StoreRequest::SetPublic { id: "n1".into(), on: true })]
        );
        let mut public = app(true);
        assert_eq!(
            toggle_public(&mut public),
            vec![Command::Store(StoreRequest::SetPublic { id: "n1".into(), on: false })]
        );
    }

    #[test]
    fn a_private_note_is_neither_opened_nor_copied() {
        let mut app = app(false);
        assert!(open_in_browser(&mut app).is_empty());
        assert_eq!(app.shell.toasts.last().map(|t| t.text.as_str()), Some(NOTE_NOT_PUBLIC));
        assert!(copy_link(&mut app).is_empty());
        assert_eq!(app.shell.toasts.last().map(|t| t.text.as_str()), Some(COPY_NOT_PUBLIC));
    }

    #[test]
    fn a_public_note_opens_and_copies_its_page_on_the_server_in_use() {
        let mut app = app(true);
        assert_eq!(
            open_in_browser(&mut app),
            vec![Command::OpenUrl("http://127.0.0.1:9/share/note/n1".into())]
        );
        assert_eq!(copy_link(&mut app), vec![Command::Copy("http://127.0.0.1:9/share/note/n1".into())]);
        assert_eq!(app.shell.toasts.last().map(|t| t.text.as_str()), Some(LINK_COPIED));
    }
}
