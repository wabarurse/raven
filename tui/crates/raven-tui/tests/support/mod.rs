//! Drives the real `App` the way the runtime does, without a terminal or threads: events go in,
//! the commands that come out are carried out against a real store in a temp data dir, and the
//! clock only moves when a test moves it.

#![allow(dead_code)]

use std::sync::atomic::{AtomicI64, Ordering};

use crossterm::event::{KeyCode, KeyEvent, KeyModifiers, MouseButton, MouseEvent, MouseEventKind};
use ratatui::Terminal;
use ratatui::backend::TestBackend;
use ratatui::layout::Position;
use raven_store::{NoteWrite, Store};
use raven_testkit::{TempData, screen};
use raven_tui::screens::explorer::Sort;
use raven_tui::theme::Theme;
use raven_tui::{App, Command, Event, StoreRequest, store_worker};

/// A store clock that moves one second per call, so every write gets its own timestamp.
fn store_clock() -> i64 {
    static NOW: AtomicI64 = AtomicI64::new(1_763_000_000_000);
    NOW.fetch_add(1000, Ordering::Relaxed)
}

pub struct Harness {
    pub app: App,
    pub store: Store,
    pub data: TempData,
    /// The paused clock, in milliseconds.
    pub now: u64,
    /// Every request the app sent to the store, in order.
    pub sent: Vec<StoreRequest>,
    /// Every setting the app asked to keep, in order.
    pub settings: Vec<(&'static str, serde_json::Value)>,
    /// Every text the app put on the clipboard.
    pub copied: Vec<String>,
    /// What a clipboard read answers.
    pub clipboard: Option<String>,
    pub quit: bool,
    /// How many frames were drawn because the app asked for one.
    pub frames: usize,
    terminal: Terminal<TestBackend>,
}

impl Harness {
    /// The app at launch on an empty data dir.
    pub fn new(width: u16, height: u16) -> Self {
        Self::with_notes(width, height, &[])
    }

    /// The app at launch on a data dir that already holds these `(title, text)` notes.
    pub fn with_notes(width: u16, height: u16, notes: &[(&str, &str)]) -> Self {
        let data = TempData::new();
        let mut store = Store::open(&data.db_path()).expect("the store opens");
        store.set_clock(store_clock);
        for (title, text) in notes {
            let write = NoteWrite { title: Some((*title).to_owned()), ..NoteWrite::content(*text) };
            store.create_note(&write).expect("a note is created");
        }
        Self::launch(data, store, width, height)
    }

    /// Quits nothing and saves nothing: the same data dir, opened by a fresh app, as after a relaunch.
    pub fn relaunch(self) -> Self {
        let Self { data, store, app, .. } = self;
        drop(store);
        let (width, height) = app.size;
        let mut store = Store::open(&data.db_path()).expect("the store opens again");
        store.set_clock(store_clock);
        Self::launch(data, store, width, height)
    }

    fn launch(data: TempData, store: Store, width: u16, height: u16) -> Self {
        let app = App::new(Theme::truecolor(), Sort::default(), (width, height));
        let terminal = Terminal::new(TestBackend::new(width, height)).expect("a test terminal");
        let mut harness = Self {
            app,
            store,
            data,
            now: 0,
            sent: Vec::new(),
            settings: Vec::new(),
            copied: Vec::new(),
            clipboard: None,
            quit: false,
            frames: 0,
            terminal,
        };
        let init = harness.app.init();
        harness.carry_out(init);
        harness
    }

    /// Carries out commands the way the runtime does; the store's answers go straight back in.
    fn carry_out(&mut self, commands: Vec<Command>) {
        let mut queue: std::collections::VecDeque<Command> = commands.into();
        while let Some(command) = queue.pop_front() {
            match command {
                Command::Store(request) => {
                    self.sent.push(request.clone());
                    for event in store_worker::handle(&mut self.store, request) {
                        queue.extend(self.app.update(Event::Store(event), self.now));
                    }
                }
                Command::Copy(text) => self.copied.push(text),
                Command::ReadClipboard => {
                    let text = self.clipboard.clone();
                    queue.extend(self.app.update(Event::Clipboard(text), self.now));
                }
                Command::SaveSetting { key, value } => self.settings.push((key, value)),
                Command::Quit => self.quit = true,
            }
        }
    }

    pub fn event(&mut self, event: Event) {
        let commands = self.app.update(event, self.now);
        self.carry_out(commands);
    }

    pub fn key(&mut self, code: KeyCode) {
        self.chord(code, KeyModifiers::NONE);
    }

    pub fn chord(&mut self, code: KeyCode, modifiers: KeyModifiers) {
        self.event(Event::Key(KeyEvent::new(code, modifiers)));
    }

    pub fn ctrl(&mut self, c: char) {
        self.chord(KeyCode::Char(c), KeyModifiers::CONTROL);
    }

    /// Types text one key at a time, Enter for each line break.
    pub fn type_text(&mut self, text: &str) {
        for c in text.chars() {
            match c {
                '\n' => self.key(KeyCode::Enter),
                c if c.is_uppercase() => self.chord(KeyCode::Char(c), KeyModifiers::SHIFT),
                c => self.key(KeyCode::Char(c)),
            }
        }
    }

    pub fn paste(&mut self, text: &str) {
        self.event(Event::Paste(text.to_owned()));
    }

    pub fn mouse(&mut self, kind: MouseEventKind, column: u16, row: u16) {
        self.event(Event::Mouse(MouseEvent { kind, column, row, modifiers: KeyModifiers::NONE }));
    }

    pub fn click(&mut self, column: u16, row: u16) {
        self.mouse(MouseEventKind::Down(MouseButton::Left), column, row);
        self.mouse(MouseEventKind::Up(MouseButton::Left), column, row);
    }

    pub fn drag(&mut self, from: (u16, u16), to: (u16, u16)) {
        self.mouse(MouseEventKind::Down(MouseButton::Left), from.0, from.1);
        self.mouse(MouseEventKind::Drag(MouseButton::Left), to.0, to.1);
        self.mouse(MouseEventKind::Up(MouseButton::Left), to.0, to.1);
    }

    pub fn resize(&mut self, width: u16, height: u16) {
        self.terminal.backend_mut().resize(width, height);
        self.event(Event::Resize(width, height));
    }

    /// Moves the clock, delivering the tick the app asked for if its deadline falls inside.
    pub fn advance(&mut self, ms: u64) {
        let end = self.now + ms;
        while let Some(deadline) = self.app.next_deadline().filter(|&deadline| deadline <= end) {
            self.now = deadline.max(self.now);
            self.event(Event::Tick);
        }
        self.now = end;
    }

    /// Draws a frame if the app wants one, as the runtime does.
    pub fn settle(&mut self) {
        if self.app.needs_draw() {
            self.draw();
            self.frames += 1;
        }
    }

    /// Draws a frame whether or not the app asked for one.
    pub fn draw(&mut self) {
        let app = &mut self.app;
        self.terminal.draw(|frame| app.view(frame)).expect("a frame is drawn");
    }

    /// The screen as text.
    pub fn screen(&mut self) -> String {
        self.draw();
        screen::text(self.terminal.backend().buffer())
    }

    /// The screen as text, then where the cursor is, then every styled run.
    pub fn snapshot(&mut self) -> String {
        let text = self.screen();
        let cursor = match self.cursor() {
            Some(Position { x, y }) => format!("cursor: column {x}, row {y}"),
            None => "cursor: hidden".to_owned(),
        };
        let styles = screen::styles(self.terminal.backend().buffer(), self.app.theme.base());
        format!("{text}--\n{cursor}\n--\n{styles}")
    }

    /// Where the frame left the cursor, when it shows one.
    pub fn cursor(&mut self) -> Option<Position> {
        self.draw();
        let shown = self.terminal.backend().cursor_visible();
        shown.then(|| self.terminal.backend().cursor_position())
    }

    /// Opens the note titled `title` from the list with the keyboard.
    pub fn open(&mut self, title: &str) {
        let row = (0..self.app.list_len())
            .find(|&row| self.app.listed(row).is_some_and(|note| note.title == title))
            .unwrap_or_else(|| panic!("{title:?} is not in the list"));
        self.app.set_focus(raven_tui::screens::EXPLORER);
        self.key(KeyCode::Home);
        for _ in 0..row {
            self.key(KeyCode::Down);
        }
        self.key(KeyCode::Enter);
    }

    /// The open note's text as the editor has it.
    pub fn text(&self) -> String {
        self.app.note.as_ref().expect("a note is open").editor.text()
    }

    /// The titles in the list, top to bottom.
    pub fn titles(&self) -> Vec<String> {
        (0..self.app.list_len())
            .filter_map(|row| self.app.listed(row))
            .map(|note| note.title.clone())
            .collect()
    }

    /// The text of a note as the store has it.
    pub fn stored(&self, title: &str) -> Option<String> {
        let notes = self.store.list_notes().expect("the notes can be read");
        notes.into_iter().find(|note| note.title == title).map(|note| note.content)
    }

    pub fn alt(&mut self, c: char) {
        self.chord(KeyCode::Char(c), KeyModifiers::ALT);
    }

    /// The area the note's text is drawn in.
    pub fn text_area(&self) -> ratatui::layout::Rect {
        use raven_tui::screens::note;
        note::areas(self.app.layout().note, note::chrome(&self.app)).text
    }

    /// What each row of the editor shows, top to bottom (the desktop specs' `editorLines()`,
    /// by visual row).
    pub fn editor_rows(&mut self) -> Vec<String> {
        self.draw();
        let editor = &mut self.app.note.as_mut().expect("a note is open").editor;
        editor.view().rows.iter().map(|row| row.text()).collect()
    }

    /// The open note's selected text.
    pub fn selected(&self) -> Option<String> {
        self.app.note.as_ref().expect("a note is open").editor.selected_text()
    }

    /// The caret's offset in the open note.
    pub fn caret(&self) -> usize {
        self.app.note.as_ref().expect("a note is open").editor.selection().head
    }

    /// The cell where `needle` first appears on screen, as `(column, row)`.
    pub fn find(&mut self, needle: &str) -> Option<(u16, u16)> {
        self.draw();
        let buffer = self.terminal.backend().buffer();
        let area = buffer.area;
        for y in area.top()..area.bottom() {
            // The row's text with the column each byte of it is drawn at.
            let mut line = String::new();
            let mut columns = Vec::new();
            let mut skip = 0usize;
            for x in area.left()..area.right() {
                if skip > 0 {
                    skip -= 1;
                    continue;
                }
                let symbol = buffer[(x, y)].symbol();
                columns.extend(std::iter::repeat_n(x, symbol.len()));
                line.push_str(symbol);
                skip = ratatui::text::Span::raw(symbol).width().saturating_sub(1);
            }
            if let Some(byte) = line.find(needle) {
                return Some((columns[byte], y));
            }
        }
        None
    }

    /// As [`Self::find`], for something that must be there.
    pub fn cell_of(&mut self, needle: &str) -> (u16, u16) {
        match self.find(needle) {
            Some(cell) => cell,
            None => panic!("{needle:?} is not on screen:\n{}", self.screen()),
        }
    }

    /// How many times `needle` appears on screen.
    pub fn count(&mut self, needle: &str) -> usize {
        self.screen().matches(needle).count()
    }

    /// The style of a cell, as `fg on bg [modifiers]` would need: its colours and modifiers.
    pub fn style_at(&mut self, column: u16, row: u16) -> ratatui::style::Style {
        self.draw();
        self.terminal.backend().buffer()[(column, row)].style()
    }

    /// The screen as an HTML page, colours and attributes included — for evidence of a run
    /// that a person can look at (the snapshots hold the same information as text).
    pub fn html(&mut self) -> String {
        use ratatui::style::{Color, Modifier};
        use std::fmt::Write as _;
        self.draw();
        let buffer = self.terminal.backend().buffer();
        let css = |color: Option<Color>, fallback: &str| match color {
            Some(Color::Rgb(r, g, b)) => format!("#{r:02x}{g:02x}{b:02x}"),
            _ => fallback.to_owned(),
        };
        let cursor =
            self.terminal.backend().cursor_visible().then(|| self.terminal.backend().cursor_position());
        let mut out = String::from(
            "<!doctype html><meta charset=\"utf-8\"><body style=\"margin:0;background:#1e1e1e\">\
             <pre style=\"margin:12px;font:14px/1.25 Menlo,'SF Mono',monospace;color:#dadada\">",
        );
        let area = buffer.area;
        for y in area.top()..area.bottom() {
            let mut skip = 0usize;
            for x in area.left()..area.right() {
                if skip > 0 {
                    skip -= 1;
                    continue;
                }
                let cell = &buffer[(x, y)];
                let style = cell.style();
                let mut rules =
                    format!("color:{};background:{}", css(style.fg, "#dadada"), css(style.bg, "#1e1e1e"));
                for (flag, rule) in [
                    (Modifier::BOLD, "font-weight:bold"),
                    (Modifier::ITALIC, "font-style:italic"),
                    (Modifier::UNDERLINED, "text-decoration:underline"),
                    (Modifier::CROSSED_OUT, "text-decoration:line-through"),
                ] {
                    if style.add_modifier.contains(flag) {
                        let _ = write!(rules, ";{rule}");
                    }
                }
                if cursor.is_some_and(|at| (at.x, at.y) == (x, y)) {
                    rules.push_str(";outline:1px solid #dadada;outline-offset:-1px");
                }
                let symbol = cell.symbol();
                skip = ratatui::text::Span::raw(symbol).width().saturating_sub(1);
                let text = symbol.replace('&', "&amp;").replace('<', "&lt;");
                let _ = write!(out, "<span style=\"{rules}\">{text}</span>");
            }
            out.push('\n');
        }
        out.push_str("</pre>");
        out
    }

    pub fn saves(&self) -> Vec<&str> {
        self.sent
            .iter()
            .filter_map(|request| match request {
                StoreRequest::Save { content, .. } => Some(&**content),
                _ => None,
            })
            .collect()
    }
}
