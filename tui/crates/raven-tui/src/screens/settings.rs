//! The settings screen (C1), with its server section: the server address (C2) and the API
//! token (C3) — `shared/ui/src/features/settings/SettingsScreen.svelte`, same rows, same words.
//! The connections section (C4, C5) is phase 9's (`crate::connections`), refine phase 10's.
//!
//! It covers the whole terminal while it is open: a section list on the left with the sync
//! pill under it (as on the desktop), the section on the right. Tab and the arrows move between
//! the fields and buttons, Enter presses, Esc goes back. A field is edited at its end; coming
//! to it selects its text, so typing replaces it.
//!
//! Unlike the desktop, saving the server needs no restart: the sync worker is told the new
//! address and a sync starts at once.
//!
//! The token is held here only to be sent to the token store. It is drawn as bullets.

use crossterm::event::{MouseButton, MouseEvent, MouseEventKind};
use ratatui::Frame;
use ratatui::layout::{Position, Rect};
use ratatui::style::{Modifier, Style};
use raven_core::refine::ModelStatus;
use raven_net::{is_production_url, parse_server_url};
use raven_store::Secret;
use raven_store::settings::keys;
use unicode_width::UnicodeWidthStr;

use super::{EXPLORER, SETTINGS, ScreenId, ScreenSpec, footer};
use crate::app::App;
use crate::event::{Command, SyncRequest};
use crate::keymap::Context;
use crate::refine_worker::RefineRequest;

pub const SCREEN: ScreenSpec =
    ScreenSpec { id: SETTINGS, context: Some(Context::Settings), render, mouse, text };

pub const HINT: &str = "esc back · tab next · enter select";
pub const TOKEN_SAVED: &str = "api token saved — it is sent with every sync from now on.";
pub const TOKEN_CLEARED: &str = "api token cleared — syncs are sent without one.";
/// A dev run holds dev and test notes (`IS_DEV=true`, the dev database).
pub const NOT_IN_DEV: &str = "this is a dev run (IS_DEV): it does not sync with the production server.";
/// Added to the answer of a test that left the typed token out.
pub const TOKEN_NOT_SENT: &str =
    "the api token was not sent: it only goes to the server in use. save this address, then test again.";
const SERVER_PLACEHOLDER: &str = "https://api.example.com";
const TOKEN_PLACEHOLDER: &str = "no token";
/// What the token field reads when the environment supplies the token (it is never shown).
const TOKEN_FROM_ENV: &str = "set by RAVEN_API_TOKEN";
const REFINE_KEY_PLACEHOLDER: &str = "sk-ant-…";
pub const REFINE_KEY_FROM_ENV: &str = "using the key in ANTHROPIC_API_KEY for this run; it is not stored";
/// The sections, as the list on the left names them.
const SECTIONS: [&str; 3] = ["server", "connections", "refine"];
/// The sections' places in [`SECTIONS`].
const CONNECTIONS: usize = 1;
const REFINE: usize = 2;
/// A field is at most this wide.
const FIELD_CELLS: u16 = 60;
/// Rows above the section list: the pane's title and a blank line.
const ASIDE_HEADER_ROWS: u16 = 2;

/// Everything that can hold the focus, in Tab order.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Item {
    Server,
    Test,
    UseDefault,
    SaveServer,
    Token,
    Clear,
    SaveToken,
    /// Connections (C4, C5): Google's "connect" or "disconnect", and "try again" after the
    /// list could not be loaded.
    Connect,
    Disconnect,
    RetryConnections,
    /// Refine (R3): the Anthropic key field, "save" and "remove key".
    RefineKey,
    SaveKey,
    RemoveKey,
}

const ORDER: [Item; 13] = [
    Item::Server,
    Item::Test,
    Item::UseDefault,
    Item::SaveServer,
    Item::Token,
    Item::Clear,
    Item::SaveToken,
    Item::Connect,
    Item::Disconnect,
    Item::RetryConnections,
    Item::RefineKey,
    Item::SaveKey,
    Item::RemoveKey,
];

impl Item {
    fn is_field(self) -> bool {
        matches!(self, Self::Server | Self::Token | Self::RefineKey)
    }

    /// The section of the screen the control is in.
    fn section(self) -> usize {
        match self {
            Self::Connect | Self::Disconnect | Self::RetryConnections => CONNECTIONS,
            Self::RefineKey | Self::SaveKey | Self::RemoveKey => REFINE,
            _ => 0,
        }
    }
}

/// A sentence under a setting: what a button press came to.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Note {
    pub text: String,
    pub error: bool,
}

pub struct State {
    pub focus: Item,
    /// The server field's text.
    server: String,
    /// The token field's text. Never drawn, never logged.
    token: String,
    /// The Anthropic key field's text. Never drawn, never logged; it goes to the key file when
    /// saved and is gone from here.
    refine_key: String,
    /// The focused field's text is selected whole: typing replaces it.
    selected: bool,
    /// "test connection" is waiting for its answer.
    pub testing: bool,
    /// The test in flight went to an address that is not the one in use, without the token.
    token_withheld: bool,
    pub server_note: Option<Note>,
    pub token_note: Option<Note>,
    /// The first row of the section that is shown (a short terminal scrolls to the focus).
    scroll: u16,
    /// The screen that had the focus when settings opened.
    return_to: ScreenId,
}

impl Default for State {
    fn default() -> Self {
        Self {
            focus: Item::Server,
            server: String::new(),
            token: String::new(),
            refine_key: String::new(),
            selected: false,
            testing: false,
            token_withheld: false,
            server_note: None,
            token_note: None,
            scroll: 0,
            return_to: EXPLORER,
        }
    }
}

impl State {
    pub fn server_field(&self) -> &str {
        &self.server
    }

    /// How many characters the token field holds (what it shows as bullets).
    pub fn token_chars(&self) -> usize {
        self.token.chars().count()
    }

    fn field_mut(&mut self) -> Option<&mut String> {
        match self.focus {
            Item::Server => Some(&mut self.server),
            Item::Token => Some(&mut self.token),
            Item::RefineKey => Some(&mut self.refine_key),
            _ => None,
        }
    }

    /// The token does not outlive the screen that edits it.
    pub fn forget(&mut self) {
        self.token.clear();
        self.refine_key.clear();
    }

    /// How many characters the Anthropic key field holds (what it shows as bullets).
    pub fn refine_key_chars(&self) -> usize {
        self.refine_key.chars().count()
    }

    fn focus_on(&mut self, item: Item) {
        self.focus = item;
        self.selected = match item {
            Item::Server => !self.server.is_empty(),
            Item::Token => !self.token.is_empty(),
            Item::RefineKey => !self.refine_key.is_empty(),
            _ => false,
        };
    }
}

/// Whether a control can be used now — the desktop's `disabled` attributes, plus the token
/// controls when `RAVEN_API_TOKEN` supplies the token.
pub fn enabled(app: &App, item: Item) -> bool {
    let sync = &app.sync;
    match item {
        Item::Server | Item::SaveServer => !sync.pinned,
        Item::UseDefault => !sync.pinned && sync.server != sync.default_server,
        Item::Test => !app.settings.testing,
        Item::Token | Item::SaveToken => !sync.token_from_env,
        Item::Clear => !sync.token_from_env && !sync.token.is_empty(),
        // `RefineKeySetting.svelte`: the field and "save" until a key works, "remove key" once
        // one is stored. A key from the environment is neither edited nor removed here.
        Item::Connect => app.connections.google().is_none(),
        Item::Disconnect => app.connections.google().is_some(),
        Item::RetryConnections => app.connections.error.is_some(),
        Item::RefineKey | Item::SaveKey | Item::RemoveKey if app.refine.key_from_env => false,
        Item::RefineKey => {
            matches!(app.refine.manager.model(), ModelStatus::Missing | ModelStatus::Error { .. })
        }
        Item::SaveKey => {
            matches!(app.refine.manager.model(), ModelStatus::Missing | ModelStatus::Error { .. })
                && !app.settings.refine_key.trim().is_empty()
        }
        Item::RemoveKey => {
            matches!(app.refine.manager.model(), ModelStatus::Ready | ModelStatus::Error { .. })
        }
    }
}

fn label(app: &App, item: Item) -> &'static str {
    match item {
        Item::Test if app.settings.testing => "testing…",
        Item::Test => "test connection",
        Item::UseDefault => "use default",
        Item::SaveServer => "save",
        Item::Clear => "clear",
        Item::SaveToken => "save token",
        Item::SaveKey if matches!(app.refine.manager.model(), ModelStatus::Installing { .. }) => "checking…",
        Item::SaveKey => "save",
        Item::RemoveKey => "remove key",
        Item::Connect => "connect",
        Item::Disconnect => "disconnect",
        Item::RetryConnections => crate::screens::explorer::TRY_AGAIN,
        Item::Server | Item::Token | Item::RefineKey => "",
    }
}

// --- opening, moving, pressing ---------------------------------------------------------------

pub fn open(app: &mut App) -> Vec<Command> {
    if app.full_screen == Some(SETTINGS) {
        return Vec::new();
    }
    let token = if app.sync.token_from_env { String::new() } else { app.sync.token.expose().to_owned() };
    app.settings = State { server: app.sync.server.clone(), token, return_to: app.focus, ..State::default() };
    let first = ORDER.into_iter().find(|item| enabled(app, *item)).unwrap_or(Item::Test);
    app.settings.focus_on(first);
    app.full_screen = Some(SETTINGS);
    app.focus = SETTINGS;
    // `useConnections` mounts with the screen: the list is asked for each time it opens.
    crate::connections::refetch(app)
}

pub fn close(app: &mut App) -> Vec<Command> {
    if app.full_screen != Some(SETTINGS) {
        return Vec::new();
    }
    app.full_screen = None;
    app.settings.forget();
    app.focus = EXPLORER;
    let back = app.settings.return_to;
    app.set_focus(back);
    if app.focus == EXPLORER && app.layout().explorer.is_none() {
        app.set_focus(super::NOTE);
    }
    app.sync_viewport();
    Vec::new()
}

/// Moves the focus to the next control that can be used (`by` is 1 or -1), wrapping.
pub fn step(app: &mut App, by: isize) -> Vec<Command> {
    let count = ORDER.len() as isize;
    let from = ORDER.iter().position(|item| *item == app.settings.focus).unwrap_or(0) as isize;
    for distance in 1..=count {
        let item = ORDER[(from + by * distance).rem_euclid(count) as usize];
        if enabled(app, item) {
            app.settings.focus_on(item);
            break;
        }
    }
    Vec::new()
}

/// Enter: presses the focused button; in a field, its section's main button.
pub fn activate(app: &mut App) -> Vec<Command> {
    let item = app.settings.focus;
    if !enabled(app, item) {
        return Vec::new();
    }
    app.settings.selected = false;
    match item {
        Item::Server | Item::SaveServer => {
            let typed = app.settings.server.clone();
            save_server(app, Some(&typed))
        }
        Item::UseDefault => save_server(app, None),
        Item::Test => test(app),
        Item::Token | Item::SaveToken => {
            let token = Secret::new(&app.settings.token);
            app.sync.save_token(token)
        }
        Item::Clear => app.sync.save_token(Secret::default()),
        // The key leaves the field for the key file; it never comes back to the screen.
        Item::RefineKey | Item::SaveKey => {
            let key = Secret::new(std::mem::take(&mut app.settings.refine_key));
            crate::refine::save_key(key)
        }
        Item::RemoveKey => vec![Command::Refine(RefineRequest::RemoveKey)],
        Item::Connect => crate::connections::connect_google(app),
        Item::Disconnect => crate::connections::disconnect(app),
        Item::RetryConnections => crate::connections::refetch(app),
    }
}

/// Backspace: the selected text goes as a whole, otherwise the last character.
pub fn erase(app: &mut App) -> Vec<Command> {
    let state = &mut app.settings;
    let selected = std::mem::take(&mut state.selected);
    if let Some(field) = state.field_mut() {
        if selected {
            field.clear();
        } else {
            field.pop();
        }
    }
    Vec::new()
}

/// Typed or pasted text goes into the focused field.
fn text(app: &mut App, text: &str) -> Vec<Command> {
    if !enabled(app, app.settings.focus) {
        return Vec::new();
    }
    let typed: String = text.chars().filter(|c| !c.is_control()).collect();
    let state = &mut app.settings;
    if typed.is_empty() || !state.focus.is_field() {
        return Vec::new();
    }
    let selected = std::mem::take(&mut state.selected);
    if let Some(field) = state.field_mut() {
        if selected {
            field.clear();
        }
        field.push_str(&typed);
    }
    Vec::new()
}

fn server_error(app: &mut App, text: &str) -> Vec<Command> {
    app.settings.server_note = Some(Note { text: text.to_owned(), error: true });
    Vec::new()
}

/// The typed address as an origin, or why it cannot be used.
fn typed_server(app: &App, typed: &str) -> Result<String, &'static str> {
    let url = parse_server_url(typed)?;
    if app.sync.dev && is_production_url(&url) { Err(NOT_IN_DEV) } else { Ok(url) }
}

/// `saveServer`: `None` goes back to the default. Saving the default removes the setting.
fn save_server(app: &mut App, typed: Option<&str>) -> Vec<Command> {
    let default = app.sync.default_server.clone();
    let url = match typed {
        None => default.clone(),
        Some(typed) => match typed_server(app, typed) {
            Ok(url) => url,
            Err(message) => return server_error(app, message),
        },
    };
    let setting = if url == default {
        Command::RemoveSetting { key: keys::SERVER }
    } else {
        Command::SaveSetting { key: keys::SERVER, value: url.clone().into() }
    };
    app.settings.server.clone_from(&url);
    app.settings.server_note =
        Some(Note { text: format!("server saved — notes now sync with {url}."), error: false });
    let mut commands = vec![setting];
    commands.extend(app.sync.set_server(&url));
    commands
}

/// `testServer`: the address as typed, saved or not. The token as typed goes with it only to
/// the server in use — unlike the desktop, which sends it to whatever address is in the field.
/// An address that is only typed is asked without it, and the answer says so.
fn test(app: &mut App) -> Vec<Command> {
    let server = if app.sync.pinned {
        app.sync.server.clone()
    } else {
        match typed_server(app, &app.settings.server) {
            Ok(url) => url,
            Err(message) => return server_error(app, message),
        }
    };
    let mut token =
        if app.sync.token_from_env { app.sync.token.clone() } else { Secret::new(&app.settings.token) };
    let in_use = parse_server_url(&app.sync.server).is_ok_and(|in_use| in_use == server);
    app.settings.token_withheld = !in_use && !token.is_empty();
    if !in_use {
        token = Secret::default();
    }
    app.settings.testing = true;
    app.settings.server_note = None;
    vec![Command::Sync(SyncRequest::Test { server, token })]
}

/// The answer to "test connection".
pub fn tested(app: &mut App, mut text: String, error: bool) {
    app.settings.testing = false;
    if std::mem::take(&mut app.settings.token_withheld) {
        text = format!("{text} {TOKEN_NOT_SENT}");
    }
    app.settings.server_note = Some(Note { text, error });
}

/// The token store's answer; `app.sync.token` already holds what is stored now.
pub fn token_saved(app: &mut App, result: Result<(), String>) {
    let note = match result {
        Ok(()) => {
            let stored = !app.sync.token.is_empty();
            if app.full_screen == Some(SETTINGS) {
                app.settings.token = app.sync.token.expose().to_owned();
                if app.settings.focus == Item::Token {
                    app.settings.selected = stored;
                }
            }
            Note { text: (if stored { TOKEN_SAVED } else { TOKEN_CLEARED }).to_owned(), error: false }
        }
        Err(error) => Note { text: format!("the api token was not stored: {error}"), error: true },
    };
    app.settings.token_note = Some(note);
    // "clear" may have had the focus and is disabled now.
    if !enabled(app, app.settings.focus) {
        step(app, 1);
    }
}

// --- layout ----------------------------------------------------------------------------------

enum Row {
    Blank,
    Title(&'static str),
    Section(&'static str),
    Name(&'static str),
    Quiet(String),
    Field(Item),
    Buttons(&'static [Item]),
    Note(String, bool),
}

fn rows(app: &App, width: u16) -> Vec<Row> {
    let width = usize::from(width).max(1);
    let sync = &app.sync;
    let quiet =
        |rows: &mut Vec<Row>, text: &str| rows.extend(footer::wrap(text, width).into_iter().map(Row::Quiet));
    let note = |rows: &mut Vec<Row>, note: &Option<Note>| {
        if let Some(note) = note {
            rows.extend(footer::wrap(&note.text, width).into_iter().map(|line| Row::Note(line, note.error)));
        }
    };
    let mut rows = vec![
        Row::Title("settings"),
        Row::Blank,
        Row::Section("server"),
        Row::Blank,
        Row::Name("raven server"),
    ];
    if sync.pinned {
        quiet(&mut rows, "notes sync with this address. this run is pinned to it (RAVEN_TEST_API_URL).");
    } else {
        let about = format!(
            "notes sync with this address. the default is {}; a change applies to this device.",
            sync.default_server
        );
        quiet(&mut rows, &about);
    }
    rows.push(Row::Field(Item::Server));
    quiet(&mut rows, &format!("now using {}", sync.server));
    rows.push(Row::Buttons(&[Item::Test, Item::UseDefault, Item::SaveServer]));
    note(&mut rows, &app.settings.server_note);
    rows.push(Row::Blank);
    rows.push(Row::Name("api token"));
    quiet(
        &mut rows,
        "the server's RAVEN_API_TOKEN, sent with every sync and file transfer. leave empty for a server \
         without one; the same token goes on each device.",
    );
    rows.push(Row::Field(Item::Token));
    let stored = if sync.token_from_env {
        "using the token in RAVEN_API_TOKEN for this run; it is not stored"
    } else if sync.token.is_empty() {
        "no token stored on this device"
    } else {
        "a token is stored on this device"
    };
    quiet(&mut rows, stored);
    rows.push(Row::Buttons(&[Item::Clear, Item::SaveToken]));
    note(&mut rows, &app.settings.token_note);

    // Connections (C4, C5): `SettingsScreen.svelte`'s connections section, same rows, same words.
    rows.extend([Row::Blank, Row::Section("connections"), Row::Blank, Row::Name("google")]);
    quiet(&mut rows, "calendar + tasks sync");
    let google = app.connections.google();
    rows.push(Row::Buttons(if google.is_some() { &[Item::Disconnect] } else { &[Item::Connect] }));
    if app.connections.waiting() {
        rows.extend(
            footer::wrap(crate::connections::WAITING, width).into_iter().map(|line| Row::Note(line, false)),
        );
    }
    if let Some(google) = google {
        let name = google.display_name.as_deref().unwrap_or("unknown account");
        let connected = format!("connected as {name}");
        let scopes = format!("scopes: {}", google.scopes.join(", "));
        for text in [connected, scopes] {
            rows.extend(footer::wrap(&text, width).into_iter().map(|line| Row::Note(line, false)));
        }
    }
    if let Some(error) = app.connections.error_text() {
        let text = if error.is_empty() { crate::connections::LOAD_FAILED.to_owned() } else { error };
        rows.extend(footer::wrap(&text, width).into_iter().map(|line| Row::Note(line, true)));
        rows.push(Row::Buttons(&[Item::RetryConnections]));
    }

    // Refine (R3): `RefineKeySetting.svelte`, same rows, same words.
    let name = app.refine.manager.name();
    rows.extend([Row::Blank, Row::Section("refine"), Row::Blank, Row::Name("anthropic api key")]);
    let about = format!(
        "✦ refine (alt-r in a note, or its menu) organizes a note (or just the highlighted text) into \
         headings and lists and fixes spelling and grammar with {name}. it needs an api key from \
         console.anthropic.com. the key stays on this device; the text you refine is sent to anthropic. a \
         refine costs a fraction of a cent."
    );
    quiet(&mut rows, &about);
    if app.refine.key_from_env {
        quiet(&mut rows, REFINE_KEY_FROM_ENV);
    } else {
        match app.refine.manager.model() {
            ModelStatus::Ready => rows.push(Row::Buttons(&[Item::RemoveKey])),
            ModelStatus::Checking => {}
            ModelStatus::Error { .. } => {
                rows.push(Row::Field(Item::RefineKey));
                rows.push(Row::Buttons(&[Item::SaveKey, Item::RemoveKey]));
            }
            ModelStatus::Missing | ModelStatus::Installing { .. } => {
                rows.push(Row::Field(Item::RefineKey));
                rows.push(Row::Buttons(&[Item::SaveKey]));
            }
        }
    }
    let (status, error) = crate::refine::status_line(app);
    rows.extend(footer::wrap(&status, width).into_iter().map(|line| Row::Note(line, error)));
    rows
}

/// The section list on the left (when there is room for one) and the section.
fn panes(app: &App, area: Rect) -> (Option<Rect>, Rect) {
    match app.layout().explorer {
        // The list ends where the explorer does: the screen covers the ribbon (phase 5) too.
        Some(explorer) if explorer.right() < area.width => {
            let aside = Rect { width: explorer.right(), ..area };
            (Some(aside), Rect { x: area.x + aside.width, width: area.width - aside.width, ..area })
        }
        _ => (None, area),
    }
}

/// The section's rows are drawn inside this: a margin either side, the hint on the last row.
fn body(main: Rect) -> Rect {
    let margin = 2.min(main.width / 2);
    Rect { x: main.x + margin, width: main.width - 2 * margin, height: main.height.saturating_sub(1), ..main }
}

/// Where each button of a row is: `(item, first column, cells)`.
fn buttons(app: &App, items: &[Item], x: u16) -> Vec<(Item, u16, u16)> {
    let mut at = x;
    items
        .iter()
        .map(|item| {
            let cells = label(app, *item).width() as u16 + 2;
            let placed = (*item, at, cells);
            at += cells + 1;
            placed
        })
        .collect()
}

fn field_cells(body: Rect) -> u16 {
    body.width.min(FIELD_CELLS)
}

fn render(app: &mut App, frame: &mut Frame, area: Rect) {
    let theme = app.theme.clone();
    let base = Style::new().fg(theme.text).bg(theme.bg);
    let quiet = base.fg(theme.muted);
    let (aside, main) = panes(app, area);
    frame.buffer_mut().set_style(main, base);

    if let Some(aside) = aside {
        let panel = Style::new().fg(theme.text).bg(theme.panel);
        let buffer = frame.buffer_mut();
        buffer.set_style(aside, panel);
        let width = usize::from(aside.width);
        buffer.set_stringn(
            aside.x + 1,
            aside.y,
            "settings",
            width - 1,
            panel.fg(theme.muted).add_modifier(Modifier::BOLD),
        );
        // The sections; the one holding the focus is marked.
        let current = app.settings.focus.section();
        for (index, name) in SECTIONS.into_iter().enumerate() {
            let row = Rect { y: aside.y + ASIDE_HEADER_ROWS + index as u16, height: 1, ..aside };
            if row.y >= aside.bottom() {
                break;
            }
            if index == current {
                buffer.set_style(row, panel.bg(theme.hover));
                buffer.set_stringn(row.x, row.y, "▎", 1, panel.bg(theme.hover).fg(theme.accent));
                let style = panel.bg(theme.hover).add_modifier(Modifier::BOLD);
                buffer.set_stringn(row.x + 2, row.y, name, width - 2, style);
            } else {
                buffer.set_stringn(row.x + 2, row.y, name, width - 2, panel.fg(theme.muted));
            }
        }
        let foot = footer::area(app, aside, ASIDE_HEADER_ROWS + SECTIONS.len() as u16);
        footer::render(app, frame, foot, false);
    }

    let body = body(main);
    if body.width < 8 || body.height == 0 {
        return;
    }
    // A refine control that went away under the focus (a key was saved: the field gives way
    // to "remove key") hands it to the one that took its place. While the key is being checked
    // there is none, and the focus waits.
    let focus = app.settings.focus;
    if focus.section() != 0
        && !enabled(app, focus)
        && let Some(item) =
            ORDER.into_iter().find(|item| item.section() == focus.section() && enabled(app, *item))
    {
        app.settings.focus_on(item);
    }
    let rows = rows(app, body.width);
    // A terminal too short for the section shows the part with the focus.
    let focus = app.settings.focus;
    let focus_row = rows
        .iter()
        .position(|row| match row {
            Row::Field(item) => *item == focus,
            Row::Buttons(items) => items.contains(&focus),
            _ => false,
        })
        .unwrap_or(0) as u16;
    let last = (rows.len() as u16).saturating_sub(body.height);
    let mut scroll = app.settings.scroll.min(last);
    // What follows the focus in its section (its buttons, the sentence under them) comes along
    // too — the page is longer since phase 9's connections.
    let section_end = rows
        .iter()
        .enumerate()
        .skip(usize::from(focus_row) + 1)
        .find(|(_, row)| matches!(row, Row::Section(_)))
        .map_or(rows.len() as u16, |(at, _)| at as u16)
        .saturating_sub(1);
    // At most the two rows after the control (a field's buttons and the sentence under them).
    let wanted = section_end.min(focus_row + 2).max(focus_row + 1);
    if wanted + 1 > scroll + body.height {
        scroll = (wanted + 1 - body.height).min(last);
    }
    // The setting's name and description come along when there is room above.
    if focus_row < scroll + 1 {
        scroll = focus_row.saturating_sub(4);
    }
    app.settings.scroll = scroll;

    let width = usize::from(body.width);
    let mut caret = None;
    for (index, row) in rows.iter().enumerate().skip(usize::from(scroll)).take(usize::from(body.height)) {
        let y = body.y + index as u16 - scroll;
        let buffer = frame.buffer_mut();
        match row {
            Row::Blank => {}
            Row::Title(text) => {
                buffer.set_stringn(body.x, y, text, width, base.add_modifier(Modifier::BOLD));
            }
            Row::Section(text) => {
                buffer.set_stringn(
                    body.x,
                    y,
                    text,
                    width,
                    base.fg(theme.accent).add_modifier(Modifier::BOLD),
                );
            }
            Row::Name(text) => {
                buffer.set_stringn(body.x, y, text, width, base);
            }
            Row::Quiet(text) => {
                buffer.set_stringn(body.x, y, text, width, quiet);
            }
            Row::Note(text, error) => {
                let style = if *error { base.fg(theme.danger) } else { base };
                buffer.set_stringn(body.x, y, text, width, style);
            }
            Row::Field(item) => {
                let cells = field_cells(body);
                let inner = usize::from(cells.saturating_sub(2));
                let (shown, placeholder) = match item {
                    Item::Token if app.sync.token_from_env => (String::new(), TOKEN_FROM_ENV),
                    Item::Token => ("•".repeat(app.settings.token_chars()), TOKEN_PLACEHOLDER),
                    Item::RefineKey => ("•".repeat(app.settings.refine_key_chars()), REFINE_KEY_PLACEHOLDER),
                    _ => (app.settings.server.clone(), SERVER_PLACEHOLDER),
                };
                let able = enabled(app, *item);
                let focused = focus == *item && able;
                let field = Style::new().fg(if able { theme.text } else { theme.muted }).bg(theme.panel);
                buffer.set_style(Rect { x: body.x, y, width: cells, height: 1 }, field);
                if shown.is_empty() {
                    buffer.set_stringn(body.x + 1, y, placeholder, inner, field.fg(theme.muted));
                } else {
                    // The end of the text is what is being typed: keep it in view.
                    let mut tail = shown;
                    while tail.width() > inner && !tail.is_empty() {
                        tail.remove(0);
                    }
                    let style =
                        if focused && app.settings.selected { field.bg(theme.selection) } else { field };
                    buffer.set_stringn(body.x + 1, y, &tail, inner, style);
                    if focused {
                        caret = Some((body.x + 1 + tail.width().min(inner) as u16, y));
                    }
                }
                if focused && caret.is_none() {
                    caret = Some((body.x + 1, y));
                }
            }
            Row::Buttons(items) => {
                for (item, x, cells) in buttons(app, items, body.x) {
                    if x + cells > body.right() {
                        break;
                    }
                    let able = enabled(app, item);
                    let cta =
                        matches!(item, Item::SaveServer | Item::SaveToken | Item::SaveKey | Item::Connect);
                    let style = if !able {
                        quiet.bg(theme.panel).add_modifier(Modifier::DIM)
                    } else if focus == item {
                        Style::new().fg(theme.bg).bg(theme.accent).add_modifier(Modifier::BOLD)
                    } else if cta {
                        base.fg(theme.accent).bg(theme.hover)
                    } else {
                        base.bg(theme.hover)
                    };
                    buffer.set_stringn(x, y, format!(" {} ", label(app, item)), usize::from(cells), style);
                }
            }
        }
    }
    let hint = Rect { y: main.bottom() - 1, height: 1, ..main };
    frame.buffer_mut().set_stringn(body.x, hint.y, HINT, width, quiet);
    if let Some(at) = caret {
        frame.set_cursor_position(at);
    }
}

/// The control under a press, if any.
fn hit(app: &App, at: Position, body: Rect) -> Option<Item> {
    if !body.contains(at) {
        return None;
    }
    let rows = rows(app, body.width);
    let index = usize::from(at.y - body.y + app.settings.scroll);
    match rows.get(index)? {
        Row::Field(item) => (at.x < body.x + field_cells(body)).then_some(*item),
        Row::Buttons(items) => buttons(app, items, body.x)
            .into_iter()
            .find(|(_, x, cells)| at.x >= *x && at.x < x + cells)
            .map(|(item, ..)| item),
        _ => None,
    }
}

fn mouse(app: &mut App, event: MouseEvent, area: Rect) -> Vec<Command> {
    if event.kind != MouseEventKind::Down(MouseButton::Left) {
        return Vec::new();
    }
    let at = Position::new(event.column, event.row);
    let (aside, main) = panes(app, area);
    if let Some(aside) = aside
        && aside.contains(at)
    {
        let foot = footer::area(app, aside, ASIDE_HEADER_ROWS + SECTIONS.len() as u16);
        if foot.contains(at) {
            return footer::click(app, at, foot, false);
        }
        // A section's name: the focus goes to its first control that can be used.
        let section = usize::from(at.y.saturating_sub(aside.y + ASIDE_HEADER_ROWS));
        if at.y >= aside.y + ASIDE_HEADER_ROWS
            && section < SECTIONS.len()
            && let Some(item) =
                ORDER.into_iter().find(|item| item.section() == section && enabled(app, *item))
        {
            app.settings.focus_on(item);
        }
        return Vec::new();
    }
    // The hint row is the way back for the pointer.
    if at.y + 1 == main.bottom() {
        return close(app);
    }
    match hit(app, at, body(main)) {
        Some(item) if enabled(app, item) => {
            app.settings.focus_on(item);
            if item.is_field() {
                // A press puts the caret at the end; the text is no longer replaced by typing.
                app.settings.selected = false;
                Vec::new()
            } else {
                activate(app)
            }
        }
        _ => Vec::new(),
    }
}
