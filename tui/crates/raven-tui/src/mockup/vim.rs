//! Section 1: vim navigation throughout the app. Each variant is a different model, and each
//! drives the REAL app: a vim key becomes the desktop key (or command) the app already has, fed
//! through `App::update`, so what moves is the real editor, explorer, popups and graph.

use crossterm::cursor::SetCursorStyle;
use crossterm::event::{
    KeyCode, KeyEvent, KeyEventKind, KeyModifiers, MouseButton, MouseEvent, MouseEventKind,
};
use ratatui::Frame;
use ratatui::layout::Rect;
use ratatui::style::{Color, Modifier, Style};
use ratatui::widgets::{Block, Borders, Clear};

use super::{Section, Variant};
use crate::app::App;
use crate::event::{Command, Event};
use crate::screens::{self, EXPLORER, GRAPH, HNOTE, NOTE};
use crate::shell::{Popup, toast};

pub const SECTION: Section = Section {
    key: '1',
    name: "vim",
    variants: &[
        Variant {
            name: "full modal editor",
            idea: "normal / insert / visual / : in the note, mode in the status line, block vs bar cursor; vim keys in every list",
            keys: "i a o insert · esc normal · hjkl w b 0 $ gg G · x dd yy p u ^r · v V · / find · :w :q :e :graph · - explorer",
        },
        Variant {
            name: "vim keys outside the editor",
            idea: "typing stays modeless; explorer, menus, popups, graph and handwriting get hjkl gg G /, esc leaves the note",
            keys: "in note: type as today, esc → explorer · explorer: j k gg G ^d ^u l/enter open · / search · o new · i back into note",
        },
        Variant {
            name: "modal + space leader",
            idea: "A's modal editor plus a space-prefixed which-key popup for everything that has a chord today",
            keys: "esc then space: f find · / search · e explorer · g graph · b… tabs · w… window · r refine · s settings · ? keys",
        },
        Variant {
            name: "ctrl-w panes",
            idea: "B, plus ctrl-w h/j/k/l between explorer, note and split; the desktop's ctrl-w (close tab) moves to ctrl-w c",
            keys: "ctrl-w h ← · ctrl-w l → · ctrl-w w cycle · ctrl-w v split · ctrl-w c close tab · ctrl-w o only · ctrl-w < >",
        },
        Variant {
            name: "desktop ↔ vim toggle",
            idea: "a setting: desktop keys by default, one switch turns on A's vim model; the status line says which is on",
            keys: "ctrl-t switches desktop keys ↔ vim keys (the real one would live in settings → editor) · then as A",
        },
        Variant {
            name: "hint jump",
            idea: "vimium-style: f labels every row, tab and ribbon button with a letter; type it to go there, no pointer needed",
            keys: "esc out of the note, then f · type the label · esc cancels · j k gg G in lists as B",
        },
        Variant {
            name: "minimal: j/k where safe",
            idea: "the least invasive: j k gg G only where nothing is typed (explorer, menus, graph); ctrl-n / ctrl-p in search popups",
            keys: "explorer + menus: j k gg G · popups with a search field: ctrl-n ctrl-p · the note is untouched",
        },
    ],
};

const MODAL: usize = 0;
const LEADER: usize = 2;
const PANES: usize = 3;
const TOGGLE: usize = 4;
const HINTS: usize = 5;
const MINIMAL: usize = 6;

/// How long a prefix (g, d, ctrl-w, the leader) waits for its second key.
const PREFIX_MS: u64 = 2500;

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Mode {
    Normal,
    Insert,
    Visual { line: bool },
    Command(String),
}

#[derive(Clone, Debug, PartialEq, Eq)]
enum Pending {
    G,
    Op(char),
    Window,
    Leader(String),
}

pub struct Hint {
    label: String,
    at: (u16, u16),
}

pub struct State {
    pub mode: Mode,
    pending: Option<(Pending, u64)>,
    linewise: bool,
    /// Variant E: whether vim keys are on.
    vim_on: bool,
    hints: Option<(Vec<Hint>, String)>,
    told_ctrl_w: bool,
    last_focus: Option<screens::ScreenId>,
    shape: Option<Shape>,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Shape {
    Default,
    Block,
    Bar,
}

impl Default for State {
    fn default() -> Self {
        Self {
            mode: Mode::Normal,
            pending: None,
            linewise: false,
            vim_on: false,
            hints: None,
            told_ctrl_w: false,
            last_focus: None,
            shape: None,
        }
    }
}

impl State {
    pub fn reset(&mut self) {
        let shape = self.shape;
        *self = Self { shape, ..Self::default() };
    }

    pub fn deadline(&self) -> Option<u64> {
        self.pending.as_ref().map(|(_, at)| at + PREFIX_MS)
    }

    /// The prefix ran out: forget it.
    pub fn tick(&mut self, now: u64) -> bool {
        if self.pending.as_ref().is_some_and(|(_, at)| now >= at + PREFIX_MS) {
            self.pending = None;
            return true;
        }
        false
    }
}

/// Where the keyboard is, as far as vim keys care.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum Place {
    Editor,
    Explorer,
    Graph,
    Hnote,
    /// A popup without a text field: a menu, the key overlay.
    Menu,
    /// A popup with a search field: the quick switcher, the spotlight, the link picker.
    Search,
    /// Anything else that takes text (find bar, title, settings, prompts) or that we leave alone.
    Other,
}

fn place(app: &App) -> Place {
    if app.full_screen.is_some() {
        return Place::Other;
    }
    if let Some(popup) = &app.shell.popup {
        return match popup {
            Popup::Menu(_) | Popup::Help { .. } => Place::Menu,
            _ => Place::Search,
        };
    }
    match app.focus {
        NOTE if !screens::complete::is_open(app) => Place::Editor,
        EXPLORER => Place::Explorer,
        GRAPH => Place::Graph,
        HNOTE => Place::Hnote,
        _ => Place::Other,
    }
}

// --- keys --------------------------------------------------------------------------------------

fn key(code: KeyCode) -> KeyEvent {
    KeyEvent::new(code, KeyModifiers::NONE)
}
fn shift(code: KeyCode) -> KeyEvent {
    KeyEvent::new(code, KeyModifiers::SHIFT)
}
fn ctrl(c: char) -> KeyEvent {
    KeyEvent::new(KeyCode::Char(c), KeyModifiers::CONTROL)
}
fn alt(code: KeyCode) -> KeyEvent {
    KeyEvent::new(code, KeyModifiers::ALT)
}
fn with(code: KeyCode, modifiers: KeyModifiers) -> KeyEvent {
    KeyEvent::new(code, modifiers)
}

use KeyCode::{
    BackTab, Backspace, Delete, Down, End, Enter, Esc, Home, Left, PageDown, PageUp, Right, Tab, Up,
};

fn feed(app: &mut App, keys: &[KeyEvent], now: u64) -> Vec<Command> {
    keys.iter().flat_map(|key| app.update(Event::Key(*key), now)).collect()
}

/// Runs a command the way a key would, the update's after-steps included.
pub fn run(app: &mut App, id: &str, now: u64) -> Vec<Command> {
    let mut commands = app.run_command(id);
    commands.extend(app.update(Event::Tick, now));
    app.request_draw();
    commands
}

/// What a key is when only its character matters (shift folded in).
fn plain(key: &KeyEvent) -> Option<char> {
    match key.code {
        KeyCode::Char(c) if !key.modifiers.intersects(KeyModifiers::CONTROL | KeyModifiers::ALT) => Some(c),
        _ => None,
    }
}

fn is_ctrl(key: &KeyEvent, c: char) -> bool {
    key.code == KeyCode::Char(c) && key.modifiers.contains(KeyModifiers::CONTROL)
}

/// One key for the vim section. `clipboard` is the gallery's own (nothing reaches the system's).
pub fn on_key(
    st: &mut State,
    variant: usize,
    app: &mut App,
    event: KeyEvent,
    now: u64,
    clipboard: Option<&str>,
) -> Vec<Command> {
    if event.kind == KeyEventKind::Release {
        return Vec::new();
    }
    // Arriving in the note from elsewhere starts in normal mode (modal variants).
    if app.focus == NOTE && st.last_focus != Some(NOTE) && !matches!(st.mode, Mode::Command(_)) {
        st.mode = Mode::Normal;
    }
    let commands = dispatch(st, variant, app, event, now, clipboard);
    st.last_focus = Some(app.focus);
    app.request_draw();
    commands
}

fn modal(st: &State, variant: usize) -> bool {
    matches!(variant, MODAL | LEADER) || (variant == TOGGLE && st.vim_on)
}

fn dispatch(
    st: &mut State,
    variant: usize,
    app: &mut App,
    event: KeyEvent,
    now: u64,
    clipboard: Option<&str>,
) -> Vec<Command> {
    if variant == TOGGLE && is_ctrl(&event, 't') {
        st.vim_on = !st.vim_on;
        st.mode = Mode::Normal;
        let text =
            if st.vim_on { "keys: vim (settings → editor → key bindings)" } else { "keys: desktop" };
        toast::info(app, text);
        return Vec::new();
    }
    if variant == TOGGLE && !st.vim_on {
        return feed(app, &[event], now);
    }
    // Hint labels on screen take the next keys.
    if let Some((hints, typed)) = st.hints.as_mut() {
        if event.code == Esc {
            st.hints = None;
            return Vec::new();
        }
        if let Some(c) = plain(&event) {
            typed.push(c);
            let matching: Vec<&Hint> =
                hints.iter().filter(|hint| hint.label.starts_with(typed.as_str())).collect();
            match matching.as_slice() {
                [] => st.hints = None,
                [hint] if hint.label == *typed => {
                    let at = hint.at;
                    st.hints = None;
                    return click(app, at, now);
                }
                _ => {}
            }
            return Vec::new();
        }
        st.hints = None;
    }
    // A prefix waiting for its second key.
    if let Some((pending, _)) = st.pending.take() {
        return second_key(st, variant, app, pending, event, now, clipboard);
    }
    if variant == PANES && is_ctrl(&event, 'w') {
        st.pending = Some((Pending::Window, now));
        if !st.told_ctrl_w {
            st.told_ctrl_w = true;
            toast::info(app, "ctrl-w is the pane prefix now · close tab: ctrl-w c (or :q)");
        }
        return Vec::new();
    }
    let place = place(app);
    if variant == MINIMAL {
        return minimal(app, place, event, now);
    }
    match place {
        Place::Editor if modal(st, variant) => editor_modal(st, variant, app, event, now, clipboard),
        Place::Editor => {
            // Modeless editor: Esc leaves the note when nothing else wants it.
            if event.code == Esc && event.modifiers.is_empty() && app.layout().explorer.is_some() {
                app.set_focus(EXPLORER);
                return Vec::new();
            }
            feed(app, &[event], now)
        }
        Place::Search => search_popup(app, event, now),
        Place::Menu => menu(st, variant, app, event, now),
        Place::Explorer | Place::Graph | Place::Hnote => nav(st, variant, app, place, event, now),
        Place::Other => feed(app, &[event], now),
    }
}

fn minimal(app: &mut App, place: Place, event: KeyEvent, now: u64) -> Vec<Command> {
    let c = plain(&event);
    match place {
        Place::Search if is_ctrl(&event, 'n') => feed(app, &[key(Down)], now),
        Place::Search if is_ctrl(&event, 'p') => feed(app, &[key(Up)], now),
        Place::Explorer | Place::Menu | Place::Hnote => match c {
            Some('j') => feed(app, &[key(Down)], now),
            Some('k') => feed(app, &[key(Up)], now),
            Some('g') => feed(app, &[key(if place == Place::Menu { PageUp } else { Home })], now),
            Some('G') => feed(app, &[key(if place == Place::Menu { PageDown } else { End })], now),
            _ => feed(app, &[event], now),
        },
        _ => feed(app, &[event], now),
    }
}

fn search_popup(app: &mut App, event: KeyEvent, now: u64) -> Vec<Command> {
    if is_ctrl(&event, 'j') || is_ctrl(&event, 'n') {
        return feed(app, &[key(Down)], now);
    }
    if is_ctrl(&event, 'k') || is_ctrl(&event, 'p') {
        return feed(app, &[key(Up)], now);
    }
    feed(app, &[event], now)
}

fn menu(st: &mut State, variant: usize, app: &mut App, event: KeyEvent, now: u64) -> Vec<Command> {
    match plain(&event) {
        Some('j') => feed(app, &[key(Down)], now),
        Some('k') => feed(app, &[key(Up)], now),
        Some('l') => feed(app, &[key(Enter)], now),
        Some('h' | 'q') => feed(app, &[key(Esc)], now),
        Some('g') => {
            st.pending = Some((Pending::G, now));
            Vec::new()
        }
        Some('G') => feed(app, &[key(PageDown), key(PageDown), key(PageDown)], now),
        Some(' ') if variant == LEADER => leader_open(st, now),
        _ => feed(app, &[event], now),
    }
}

/// The explorer, the graph and the handwritten pane.
fn nav(
    st: &mut State,
    variant: usize,
    app: &mut App,
    place: Place,
    event: KeyEvent,
    now: u64,
) -> Vec<Command> {
    if is_ctrl(&event, 'd') {
        return feed(app, &[key(PageDown)], now);
    }
    if is_ctrl(&event, 'u') {
        return feed(app, &[key(PageUp)], now);
    }
    let Some(c) = plain(&event) else { return feed(app, &[event], now) };
    if c == ' ' && variant == LEADER {
        return leader_open(st, now);
    }
    if c == 'f' && variant == HINTS {
        st.hints = Some((hints(app), String::new()));
        return Vec::new();
    }
    if c == 'g' {
        st.pending = Some((Pending::G, now));
        return Vec::new();
    }
    match (place, c) {
        (Place::Explorer, 'j') => feed(app, &[key(Down)], now),
        (Place::Explorer, 'k') => feed(app, &[key(Up)], now),
        (Place::Explorer, 'G') => feed(app, &[key(End)], now),
        (Place::Explorer, 'l') => feed(app, &[key(Enter)], now),
        (Place::Explorer, 'o') => feed(app, &[key(KeyCode::Char('+'))], now),
        (Place::Explorer, '/') => feed(app, &[ctrl('k')], now),
        (Place::Explorer, 'i') => {
            app.set_focus(NOTE);
            st.mode = if modal(st, variant) { Mode::Normal } else { Mode::Insert };
            Vec::new()
        }
        (Place::Graph, 'G') => feed(app, &[key(KeyCode::Char('0'))], now),
        (Place::Graph, 'n') => feed(app, &[key(Tab)], now),
        (Place::Graph, 'N') => feed(app, &[key(BackTab)], now),
        (Place::Graph, 'H') => feed(app, &[shift(Left)], now),
        (Place::Graph, 'L') => feed(app, &[shift(Right)], now),
        (Place::Graph, 'K') => feed(app, &[shift(Up)], now),
        (Place::Graph, 'J') => feed(app, &[shift(Down)], now),
        (Place::Hnote, 'G') => feed(app, &[key(End)], now),
        _ => feed(app, &[event], now),
    }
}

fn second_key(
    st: &mut State,
    variant: usize,
    app: &mut App,
    pending: Pending,
    event: KeyEvent,
    now: u64,
    clipboard: Option<&str>,
) -> Vec<Command> {
    let c = plain(&event);
    match pending {
        Pending::G => match (place(app), c) {
            (Place::Editor, Some('g')) => match st.mode {
                Mode::Visual { .. } => {
                    feed(app, &[with(Home, KeyModifiers::CONTROL | KeyModifiers::SHIFT)], now)
                }
                _ => feed(app, &[with(Home, KeyModifiers::CONTROL)], now),
            },
            (Place::Editor, Some('d' | 'x')) => feed(app, &[alt(Enter)], now),
            (Place::Explorer | Place::Hnote, Some('g')) => feed(app, &[key(Home)], now),
            (Place::Graph, Some('g')) => feed(app, &[key(KeyCode::Char('0'))], now),
            (Place::Menu, Some('g')) => feed(app, &[key(PageUp), key(PageUp), key(PageUp)], now),
            (_, Some('t')) => run(app, "tab.next", now),
            (_, Some('T')) => run(app, "tab.previous", now),
            _ => Vec::new(),
        },
        Pending::Op(op) => {
            let line = [key(Home), shift(End), shift(Right)];
            let word = [with(Right, KeyModifiers::SHIFT | KeyModifiers::ALT)];
            let (select, linewise): (&[KeyEvent], bool) = match c {
                Some(same) if same == op => (&line, true),
                Some('w' | 'e') => (&word, false),
                Some('$') => (&[shift(End)], false),
                Some('0') => (&[shift(Home)], false),
                _ => return Vec::new(),
            };
            let mut commands = feed(app, select, now);
            match op {
                'y' => {
                    commands.extend(feed(app, &[ctrl('c'), key(Left)], now));
                    st.linewise = linewise;
                }
                'd' => {
                    commands.extend(feed(app, &[ctrl('x')], now));
                    st.linewise = linewise;
                }
                _ => {
                    commands.extend(feed(app, &[ctrl('x')], now));
                    st.linewise = false;
                    st.mode = Mode::Insert;
                }
            }
            let _ = clipboard;
            commands
        }
        Pending::Window => window(app, event, now),
        Pending::Leader(path) => leader_key(st, variant, app, path, event, now),
    }
}

/// Ctrl-w and its second key (variant D).
fn window(app: &mut App, event: KeyEvent, now: u64) -> Vec<Command> {
    let c = plain(&event).or(if is_ctrl(&event, 'w') { Some('w') } else { None });
    match c {
        Some('h') => {
            if app.layout().explorer.is_none() {
                let mut commands = run(app, "explorer.toggle", now);
                app.set_focus(EXPLORER);
                commands.extend(app.update(Event::Tick, now));
                return commands;
            }
            if app.shell.in_split {
                return run(app, "app.focus_next", now);
            }
            app.set_focus(EXPLORER);
            Vec::new()
        }
        Some('l') => {
            if app.focus == EXPLORER {
                app.set_focus(NOTE);
                return Vec::new();
            }
            if app.shell.split.is_some() && !app.shell.in_split {
                return run(app, "app.focus_next", now);
            }
            toast::info(app, "no pane to the right · ctrl-w v splits");
            Vec::new()
        }
        Some('j' | 'k') => {
            toast::info(app, "panes sit side by side: ctrl-w h / l");
            Vec::new()
        }
        Some('w') => run(app, "app.focus_next", now),
        Some('v' | 's') => run(app, "split.toggle", now),
        Some('c' | 'q') => run(app, "tab.close", now),
        Some('o') => {
            let mut commands = Vec::new();
            if app.shell.split.is_some() {
                commands.extend(run(app, "split.close", now));
            }
            if app.layout().explorer.is_some() {
                commands.extend(run(app, "explorer.toggle", now));
            }
            app.set_focus(NOTE);
            commands
        }
        Some('<') => run(app, "border.left", now),
        Some('>') => run(app, "border.right", now),
        _ => Vec::new(),
    }
}

// --- the leader (variant C) --------------------------------------------------------------------

/// A row of the which-key popup: its key, its label, and a command id or a group.
pub const LEADER_ROOT: &[(char, &str, &str)] = &[
    ('f', "find note", "switcher.open"),
    ('/', "search everything", "spotlight.toggle"),
    ('e', "explorer", "explorer.toggle"),
    ('n', "new note", "note.new"),
    ('g', "graph", "view.graph"),
    ('h', "handwritten", "view.handwritten"),
    ('b', "+tabs", "b"),
    ('w', "+window", "w"),
    ('r', "refine", "note.refine"),
    ('x', "export pdf", "note.export_pdf"),
    ('m', "note menu", "note.menu"),
    ('s', "settings", "settings.open"),
    ('?', "all keys", "help.open"),
    ('q', "quit", "app.quit"),
];
pub const LEADER_TABS: &[(char, &str, &str)] = &[
    ('n', "next tab", "tab.next"),
    ('p', "previous tab", "tab.previous"),
    ('d', "close tab", "tab.close"),
    ('l', "move right", "tab.move_right"),
    ('h', "move left", "tab.move_left"),
];
pub const LEADER_WINDOW: &[(char, &str, &str)] = &[
    ('v', "split right", "split.toggle"),
    ('w', "other pane", "app.focus_next"),
    ('q', "close split", "split.close"),
    ('<', "narrower", "border.left"),
    ('>', "wider", "border.right"),
];

fn leader_rows(path: &str) -> &'static [(char, &'static str, &'static str)] {
    match path {
        "b" => LEADER_TABS,
        "w" => LEADER_WINDOW,
        _ => LEADER_ROOT,
    }
}

fn leader_open(st: &mut State, now: u64) -> Vec<Command> {
    st.pending = Some((Pending::Leader(String::new()), now));
    Vec::new()
}

fn leader_key(
    st: &mut State,
    _variant: usize,
    app: &mut App,
    path: String,
    event: KeyEvent,
    now: u64,
) -> Vec<Command> {
    let Some(c) = plain(&event) else { return Vec::new() };
    let Some(&(_, _, target)) = leader_rows(&path).iter().find(|(k, _, _)| *k == c) else {
        return Vec::new();
    };
    if target.len() == 1 {
        st.pending = Some((Pending::Leader(target.to_owned()), now));
        return Vec::new();
    }
    run(app, target, now)
}

// --- the modal editor (A, C, E) ----------------------------------------------------------------

fn editor_modal(
    st: &mut State,
    variant: usize,
    app: &mut App,
    event: KeyEvent,
    now: u64,
    clipboard: Option<&str>,
) -> Vec<Command> {
    match st.mode.clone() {
        Mode::Insert => {
            if event.code == Esc && event.modifiers.is_empty() {
                st.mode = Mode::Normal;
                // Vim steps back one character when leaving insert mode.
                return feed(app, &[key(Left)], now);
            }
            feed(app, &[event], now)
        }
        Mode::Command(mut line) => {
            match event.code {
                Esc => st.mode = Mode::Normal,
                Backspace if line.is_empty() => st.mode = Mode::Normal,
                Backspace => {
                    line.pop();
                    st.mode = Mode::Command(line);
                }
                Enter => {
                    st.mode = Mode::Normal;
                    return ex(app, line.trim(), now);
                }
                KeyCode::Char(c) => {
                    line.push(c);
                    st.mode = Mode::Command(line);
                }
                _ => {}
            }
            Vec::new()
        }
        Mode::Visual { line } => visual(st, app, line, event, now),
        Mode::Normal => normal(st, variant, app, event, now, clipboard),
    }
}

fn normal(
    st: &mut State,
    variant: usize,
    app: &mut App,
    event: KeyEvent,
    now: u64,
    clipboard: Option<&str>,
) -> Vec<Command> {
    if is_ctrl(&event, 'd') {
        return feed(app, &[key(PageDown)], now);
    }
    if is_ctrl(&event, 'u') {
        return feed(app, &[key(PageUp)], now);
    }
    if is_ctrl(&event, 'r') {
        return feed(app, &[ctrl('y')], now);
    }
    let Some(c) = plain(&event) else {
        // Arrows, Enter, F-keys and every desktop chord (ctrl-o, alt-r, F2 …) work as today.
        return match event.code {
            Enter if event.modifiers.is_empty() => feed(app, &[key(Down)], now),
            _ => feed(app, &[event], now),
        };
    };
    let go = |app: &mut App, keys: &[KeyEvent]| feed(app, keys, now);
    match c {
        'h' => go(app, &[key(Left)]),
        'l' => go(app, &[key(Right)]),
        'j' => go(app, &[key(Down)]),
        'k' => go(app, &[key(Up)]),
        'w' | 'e' => go(app, &[alt(Right)]),
        'b' => go(app, &[alt(Left)]),
        '0' | '^' => go(app, &[key(Home)]),
        '$' => go(app, &[key(End)]),
        'G' => go(app, &[with(End, KeyModifiers::CONTROL)]),
        'g' => {
            st.pending = Some((Pending::G, now));
            Vec::new()
        }
        'i' => {
            st.mode = Mode::Insert;
            Vec::new()
        }
        'a' => {
            st.mode = Mode::Insert;
            go(app, &[key(Right)])
        }
        'I' => {
            st.mode = Mode::Insert;
            go(app, &[key(Home)])
        }
        'A' => {
            st.mode = Mode::Insert;
            go(app, &[key(End)])
        }
        'o' => {
            st.mode = Mode::Insert;
            go(app, &[key(End), key(Enter)])
        }
        'O' => {
            st.mode = Mode::Insert;
            go(app, &[key(Home), key(Enter), key(Up)])
        }
        'x' => go(app, &[key(Delete)]),
        'X' => go(app, &[key(Backspace)]),
        'D' => go(app, &[shift(End), ctrl('x')]),
        'C' => {
            st.mode = Mode::Insert;
            go(app, &[shift(End), ctrl('x')])
        }
        'd' | 'y' | 'c' => {
            st.pending = Some((Pending::Op(c), now));
            Vec::new()
        }
        'p' | 'P' => {
            let Some(text) = clipboard.map(str::to_owned) else {
                toast::info(app, "nothing yanked yet");
                return Vec::new();
            };
            let mut commands = if st.linewise {
                if c == 'p' { go(app, &[key(Down), key(Home)]) } else { go(app, &[key(Home)]) }
            } else if c == 'p' {
                go(app, &[key(Right)])
            } else {
                Vec::new()
            };
            commands.extend(app.update(Event::Paste(text), now));
            if st.linewise {
                commands.extend(go(app, &[key(Up)]));
            }
            commands
        }
        'u' => go(app, &[ctrl('z')]),
        'v' => {
            st.mode = Mode::Visual { line: false };
            Vec::new()
        }
        'V' => {
            st.mode = Mode::Visual { line: true };
            go(app, &[key(Home), shift(End)])
        }
        '/' => go(app, &[ctrl('f')]),
        ':' => {
            st.mode = Mode::Command(String::new());
            Vec::new()
        }
        '-' => {
            if app.layout().explorer.is_none() {
                let mut commands = run(app, "explorer.toggle", now);
                app.set_focus(EXPLORER);
                commands.extend(app.update(Event::Tick, now));
                return commands;
            }
            app.set_focus(EXPLORER);
            Vec::new()
        }
        '>' => go(app, &[key(Tab)]),
        '<' => go(app, &[key(BackTab)]),
        ' ' if variant == LEADER => leader_open(st, now),
        ' ' => go(app, &[key(Right)]),
        _ => Vec::new(),
    }
}

fn visual(st: &mut State, app: &mut App, line: bool, event: KeyEvent, now: u64) -> Vec<Command> {
    let s = KeyModifiers::SHIFT;
    let go = |app: &mut App, keys: &[KeyEvent]| feed(app, keys, now);
    if event.code == Esc {
        st.mode = Mode::Normal;
        return go(app, &[key(Left)]);
    }
    let Some(c) = plain(&event) else { return feed(app, &[event], now) };
    match c {
        'h' => go(app, &[shift(Left)]),
        'l' => go(app, &[shift(Right)]),
        'j' if line => go(app, &[shift(Down), shift(End)]),
        'k' if line => go(app, &[shift(Up), shift(Home)]),
        'j' => go(app, &[shift(Down)]),
        'k' => go(app, &[shift(Up)]),
        'w' | 'e' => go(app, &[with(Right, s | KeyModifiers::ALT)]),
        'b' => go(app, &[with(Left, s | KeyModifiers::ALT)]),
        '0' => go(app, &[shift(Home)]),
        '$' => go(app, &[shift(End)]),
        'G' => go(app, &[with(End, s | KeyModifiers::CONTROL)]),
        'g' => {
            st.pending = Some((Pending::G, now));
            Vec::new()
        }
        'y' => {
            st.mode = Mode::Normal;
            st.linewise = line;
            go(app, &[ctrl('c'), key(Left)])
        }
        'd' | 'x' => {
            st.mode = Mode::Normal;
            st.linewise = line;
            go(app, &[ctrl('x')])
        }
        'c' => {
            st.mode = Mode::Insert;
            go(app, &[ctrl('x')])
        }
        '>' => go(app, &[key(Tab)]),
        '<' => go(app, &[key(BackTab)]),
        'v' | 'V' => {
            st.mode = Mode::Normal;
            go(app, &[key(Left)])
        }
        _ => Vec::new(),
    }
}

/// The `:` line.
fn ex(app: &mut App, line: &str, now: u64) -> Vec<Command> {
    let (name, rest) = line.split_once(' ').map_or((line, ""), |(name, rest)| (name, rest.trim()));
    match name {
        "" => Vec::new(),
        "w" => {
            let commands = app.flush_draft();
            toast::success(app, "saved");
            commands
        }
        "q" | "bd" | "close" => run(app, "tab.close", now),
        "wq" | "x" => {
            let mut commands = app.flush_draft();
            commands.extend(run(app, "tab.close", now));
            commands
        }
        "qa" | "qa!" | "q!" | "quit" => app.quit(),
        "e" | "o" | "find" => {
            let mut commands = run(app, "switcher.open", now);
            if !rest.is_empty() {
                commands.extend(app.update(Event::Paste(rest.to_owned()), now));
            }
            commands
        }
        "graph" | "g" => run(app, "view.graph", now),
        "notes" => run(app, "view.notes", now),
        "hn" | "handwritten" => run(app, "view.handwritten", now),
        "sp" | "vs" | "split" | "vsplit" => run(app, "split.toggle", now),
        "new" | "enew" => run(app, "note.new", now),
        "help" | "h" => run(app, "help.open", now),
        "set" => run(app, "settings.open", now),
        "bn" | "tabn" => run(app, "tab.next", now),
        "bp" | "tabp" => run(app, "tab.previous", now),
        _ => {
            toast::error(app, &format!("not an editor command: {line}"));
            Vec::new()
        }
    }
}

// --- hints (variant F) -------------------------------------------------------------------------

const LABELS: &str = "asdghjklqwertyuiopzxcvbnm";

fn hints(app: &App) -> Vec<Hint> {
    let layout = app.layout();
    let mut at = Vec::new();
    if let Some(ribbon) = layout.ribbon {
        for index in 0..screens::ribbon::GLYPHS.len() as u16 {
            let y = ribbon.y + 1 + index * 2;
            if y < ribbon.bottom() {
                at.push((ribbon.x + 1, y));
            }
        }
    }
    if let Some(tabs) = layout.tabs {
        for cell in screens::tabs::cells(app, tabs) {
            at.push((cell.x + 1, tabs.y));
        }
    }
    if let Some(explorer) = layout.explorer {
        let rows = layout.explorer_rows().min(app.list_len().saturating_sub(app.explorer.offset));
        for row in 0..rows as u16 {
            at.push((explorer.x + 1, explorer.y + screens::explorer::HEADER_ROWS + row));
        }
    }
    let letters: Vec<char> = LABELS.chars().collect();
    let two = at.len() > letters.len();
    at.into_iter()
        .enumerate()
        .map(|(index, at)| {
            let label = if two {
                format!(
                    "{}{}",
                    letters[index / letters.len() % letters.len()],
                    letters[index % letters.len()]
                )
            } else {
                letters[index].to_string()
            };
            Hint { label, at }
        })
        .collect()
}

fn click(app: &mut App, (column, row): (u16, u16), now: u64) -> Vec<Command> {
    let event = |kind| MouseEvent { kind, column, row, modifiers: KeyModifiers::NONE };
    let mut commands = app.update(Event::Mouse(event(MouseEventKind::Down(MouseButton::Left))), now);
    commands.extend(app.update(Event::Mouse(event(MouseEventKind::Up(MouseButton::Left))), now));
    commands
}

// --- drawing -----------------------------------------------------------------------------------

/// What the status line says about the keys, and in which colour.
fn pill(st: &State, variant: usize, app: &App) -> Option<(String, Color)> {
    let theme = &app.theme;
    let green = theme.rgb((0x4a, 0xa8, 0x6a));
    let orange = theme.rgb((0xd9, 0x8a, 0x3a));
    if let Some((pending, _)) = &st.pending {
        let text = match pending {
            Pending::G => " g… ".to_owned(),
            Pending::Op(op) => format!(" {op}… "),
            Pending::Window => " ^W… ".to_owned(),
            Pending::Leader(path) => format!(" SPC {path}… "),
        };
        return Some((text, orange));
    }
    if st.hints.is_some() {
        return Some((" HINT ".to_owned(), orange));
    }
    if variant == TOGGLE && !st.vim_on {
        return Some((" DESKTOP KEYS · ctrl-t: vim ".to_owned(), theme.muted));
    }
    let in_note = app.focus == NOTE && app.full_screen.is_none();
    if modal(st, variant) && in_note {
        return Some(match &st.mode {
            Mode::Normal => (" NORMAL ".to_owned(), theme.accent),
            Mode::Insert => (" INSERT ".to_owned(), green),
            Mode::Visual { line: false } => (" VISUAL ".to_owned(), orange),
            Mode::Visual { line: true } => (" V-LINE ".to_owned(), orange),
            Mode::Command(_) => (" COMMAND ".to_owned(), theme.accent),
        });
    }
    if variant == MINIMAL {
        return None;
    }
    let label = match place(app) {
        Place::Editor => " EDIT ".to_owned(),
        Place::Explorer => " NAV · explorer ".to_owned(),
        Place::Graph => " NAV · graph ".to_owned(),
        Place::Hnote => " NAV · handwritten ".to_owned(),
        Place::Menu => " NAV · menu ".to_owned(),
        Place::Search => " SEARCH · ^j ^k ".to_owned(),
        Place::Other => return None,
    };
    let colour = if label.contains("EDIT") { green } else { theme.accent };
    Some((label, colour))
}

/// The cursor shape the variant wants.
pub fn shape(st: &State, variant: usize, app: &App) -> Shape {
    if !modal(st, variant) || app.focus != NOTE {
        return Shape::Default;
    }
    match st.mode {
        Mode::Insert => Shape::Bar,
        _ => Shape::Block,
    }
}

/// Writes the cursor shape when it changes (DECSCUSR). Terminals that do not know it ignore it.
pub fn apply_shape(st: &mut State, shape: Shape) {
    if st.shape == Some(shape) {
        return;
    }
    st.shape = Some(shape);
    let style = match shape {
        Shape::Default => SetCursorStyle::DefaultUserShape,
        Shape::Block => SetCursorStyle::SteadyBlock,
        Shape::Bar => SetCursorStyle::SteadyBar,
    };
    let _ = crossterm::execute!(std::io::stdout(), style);
}

/// Draws the status pill, the `:` line, the which-key popup and the hint labels over the app.
pub fn draw(st: &State, variant: usize, app: &mut App, frame: &mut Frame) {
    let theme = app.theme.clone();
    let layout = app.layout();
    let status = layout.status_bar;
    let area = frame.area();
    let buffer = frame.buffer_mut();
    if status.width > 0 && status.height > 0 {
        if let Mode::Command(line) = &st.mode
            && modal(st, variant)
            && app.focus == NOTE
        {
            buffer.set_style(status, Style::new().bg(theme.bg));
            buffer.set_stringn(
                status.x,
                status.y,
                format!(":{line}█"),
                status.width as usize,
                Style::new().fg(theme.text).bg(theme.bg),
            );
        } else if let Some((text, colour)) = pill(st, variant, app) {
            let style = Style::new().fg(theme.bg).bg(colour).add_modifier(Modifier::BOLD);
            buffer.set_stringn(status.x, status.y, &text, status.width as usize, style);
        }
    }
    if let Some((hints, typed)) = &st.hints {
        for hint in hints.iter().filter(|hint| hint.label.starts_with(typed.as_str())) {
            let style =
                Style::new().fg(theme.bg).bg(theme.rgb((0xf2, 0xc9, 0x4c))).add_modifier(Modifier::BOLD);
            if hint.at.0 < area.right() && hint.at.1 < area.bottom() {
                buffer.set_stringn(hint.at.0, hint.at.1, &hint.label, 2, style);
            }
        }
    }
    let which = match &st.pending {
        Some((Pending::Leader(path), _)) => Some((format!("space {path}"), leader_rows(path))),
        Some((Pending::Window, _)) => Some(("ctrl-w".to_owned(), WINDOW_ROWS)),
        _ => None,
    };
    if let Some((title, rows)) = which {
        which_key(frame, area, &title, rows, &theme);
    }
}

const WINDOW_ROWS: &[(char, &str, &str)] = &[
    ('h', "pane left", ""),
    ('l', "pane right", ""),
    ('w', "next pane", ""),
    ('v', "split right", ""),
    ('c', "close tab", ""),
    ('o', "only this note", ""),
    ('<', "narrower", ""),
    ('>', "wider", ""),
];

fn which_key(
    frame: &mut Frame,
    area: Rect,
    title: &str,
    rows: &[(char, &str, &str)],
    theme: &crate::theme::Theme,
) {
    let column_width = 22u16;
    let columns = ((area.width.saturating_sub(4)) / column_width).clamp(1, 4);
    let lines = (rows.len() as u16).div_ceil(columns);
    let width = (columns * column_width + 2).min(area.width);
    let height = (lines + 2).min(area.height);
    let popup = Rect {
        x: area.right().saturating_sub(width + 1),
        y: area.bottom().saturating_sub(height + 1),
        width,
        height,
    };
    frame.render_widget(Clear, popup);
    frame.render_widget(
        Block::new()
            .borders(Borders::ALL)
            .border_style(Style::new().fg(theme.accent).bg(theme.panel))
            .style(Style::new().bg(theme.panel))
            .title(format!(" {title} ")),
        popup,
    );
    let buffer = frame.buffer_mut();
    for (index, (key, label, target)) in rows.iter().enumerate() {
        let (col, line) = (index as u16 / lines, index as u16 % lines);
        let (x, y) = (popup.x + 1 + col * column_width, popup.y + 1 + line);
        if y >= popup.bottom() - 1 || x >= popup.right() - 1 {
            continue;
        }
        buffer.set_string(
            x + 1,
            y,
            key.to_string(),
            Style::new().fg(theme.accent).bg(theme.panel).add_modifier(Modifier::BOLD),
        );
        let group = target.len() == 1;
        let style = if group {
            Style::new().fg(theme.accent).bg(theme.panel)
        } else {
            Style::new().fg(theme.text).bg(theme.panel)
        };
        buffer.set_stringn(x + 3, y, label, (column_width - 4) as usize, style);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn every_variant_has_a_name_an_idea_and_keys() {
        assert_eq!(SECTION.variants.len(), 7);
        for variant in SECTION.variants {
            assert!(!variant.name.is_empty() && !variant.idea.is_empty() && !variant.keys.is_empty());
        }
    }

    #[test]
    fn hint_labels_never_use_f() {
        assert!(!LABELS.contains('f'));
    }
}
