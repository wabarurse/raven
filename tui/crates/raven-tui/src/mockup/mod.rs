//! mockup-pick — a THROWAWAY design gallery, not a feature (owner's request of 2026-11-14:
//! vim navigation, full screen, handwritten preview). `raven-tui --mockup-pick` (or
//! `make tui-mockups`) runs the real app — real store, editor, explorer, popups, graph, picture
//! path, theme — on sample notes in a temp data dir, wrapped in a gallery: a three-row header
//! names the section and the variant, and every variant is live.
//!
//! Keys: ctrl-g opens the gallery bar (1 2 3 pick a section, A…H a variant, enter goes back in);
//! inside a variant the keys are the variant's own (third header row).
//!
//! Guards: a temp `RAVEN_USER_DATA_DIR` removed at exit; sync, remote, refine and export
//! commands are dropped, the server is pinned to a dead loopback port with the loopback guard
//! on; copy and paste stay inside the gallery; nothing is opened (opens are recorded).
//!
//! To delete: this directory, `pub mod mockup` in `lib.rs`, the `mockup_pick` flag in `cli.rs`
//! and its branch in `main.rs`, the `Lens` hook in `runtime.rs` (and `lens: None` in `main.rs`),
//! the hook lines in `shell/layout.rs` and `screens/note.rs`, `tests/pty/mockup.rs`,
//! `tui/scripts/mockup-shots.mjs`, and the
//! `tui-mockups` targets in the Makefile and package.json.

mod full;
mod hnote;
pub mod hooks;
pub mod sample;
mod vim;

use std::time::Instant;

use crossbeam_channel::Sender;
use crossterm::event::{KeyCode, KeyEvent, KeyEventKind, KeyModifiers, MouseEventKind};
use ratatui::backend::TestBackend;
use ratatui::layout::{Position, Rect};
use ratatui::style::{Modifier, Style};
use ratatui::{Frame, Terminal};
use raven_store::{DataDir, NoteWrite, RunEnv, Store};

use crate::app::App;
use crate::attach::worker::FilesRequest;
use crate::event::{Command, Event};
use crate::runtime::{self, Lens, NetConfig};
use crate::screens::NOTE;
use crate::theme::Theme;

/// Rows of the gallery's header above the app.
pub const HEADER_ROWS: u16 = 3;
/// Starts on a variant ("2B") with the gallery bar closed (tests, screenshots).
pub const START_ENV: &str = "RAVEN_TUI_MOCKUP";

pub struct Variant {
    pub name: &'static str,
    pub idea: &'static str,
    pub keys: &'static str,
}

pub struct Section {
    pub key: char,
    pub name: &'static str,
    pub variants: &'static [Variant],
}

pub const SECTIONS: [Section; 3] = [vim::SECTION, full::SECTION, hnote::SECTION];

fn letter(index: usize) -> char {
    (b'A' + index as u8) as char
}

/// Runs the gallery until it quits; the temp data dir goes with it.
pub fn run(started: Instant, var: impl Fn(&str) -> Option<String> + Copy) -> anyhow::Result<()> {
    let dir = std::env::temp_dir().join(format!("raven-tui-mockup-{}", std::process::id()));
    let _ = std::fs::remove_dir_all(&dir);
    let data = DataDir::resolve(&RunEnv { user_data_dir: Some(dir.clone()), is_dev: false })?;
    data.create()?;
    let result = seed(&data).and_then(|pages| {
        let gallery = Gallery::new(pages, data.blobs_dir(), var(START_ENV).as_deref());
        // Nothing prints with the desktop app or opens a browser from here.
        let guarded = |name: &str| match name {
            crate::export_worker::DESKTOP_BIN_ENV | crate::export_worker::OPENER_ENV => {
                Some("none".to_owned())
            }
            _ => var(name),
        };
        let dead = "http://127.0.0.1:9".to_owned();
        runtime::run(runtime::Config {
            data: data.clone(),
            theme: Theme::detect(var("COLORTERM").as_deref()),
            clipboard: crate::clipboard::Mode::Osc52,
            enhanced_keys: crate::terminal::speaks_kitty_keys(var),
            force_panic: false,
            stats_file: None,
            started,
            net: NetConfig {
                test_api_url: Some(dead.clone()),
                env_api_url: None,
                env_token: None,
                policy: raven_net::Policy::LoopbackOnly,
                test_anthropic_url: Some(dead),
                env_anthropic_key: None,
            },
            printer: crate::export_worker::Printer::from_env(guarded),
            graphics: crate::attach::probe::Env::read(var),
            images: var(crate::attach::probe::MODE_ENV),
            lens: Some(Box::new(gallery)),
        })
    });
    let _ = std::fs::remove_dir_all(&dir);
    result
}

/// The sample notes into the store, the sample pages into the blob dir. Returns the pages in grey.
fn seed(data: &DataDir) -> anyhow::Result<Vec<image::GrayImage>> {
    let mut store = Store::open(&data.db_path())?;
    // Created last-first, so the welcome note is the newest (top of the list).
    for (title, content) in sample::NOTES.iter().rev() {
        store.create_note(&NoteWrite { title: Some((*title).to_owned()), ..NoteWrite::content(*content) })?;
    }
    drop(store);
    let blobs = raven_store::BlobDir::new(data.blobs_dir());
    let mut pages = Vec::new();
    for index in 0..sample::PAGES.len() {
        let page = sample::page(index);
        let mut bytes = Vec::new();
        page.write_to(&mut std::io::Cursor::new(&mut bytes), image::ImageFormat::Png)?;
        blobs.write(&sample::page_rel(index), &bytes)?;
        pages.push(image::DynamicImage::ImageRgb8(page).to_luma8());
    }
    Ok(pages)
}

/// Something on the header a click selects.
#[derive(Clone, Copy)]
enum Hit {
    Section(usize),
    Variant(usize),
}

pub struct Gallery {
    section: usize,
    variant: usize,
    /// The gallery bar has the keyboard.
    bar: bool,
    offscreen: Terminal<TestBackend>,
    vim: vim::State,
    full: full::State,
    hnote: hnote::State,
    hnote_g: bool,
    clipboard: Option<String>,
    dirty: bool,
    opened: bool,
    now: u64,
    hits: Vec<(u16, u16, Hit)>,
}

impl Gallery {
    pub fn new(pages: Vec<image::GrayImage>, blobs: std::path::PathBuf, start: Option<&str>) -> Self {
        let mut gallery = Self {
            section: 0,
            variant: 0,
            bar: true,
            offscreen: Terminal::new(TestBackend::new(1, 1)).expect("an offscreen terminal"),
            vim: vim::State::default(),
            full: full::State::default(),
            hnote: hnote::State::new(pages, blobs),
            hnote_g: false,
            clipboard: None,
            dirty: true,
            opened: false,
            now: 0,
            hits: Vec::new(),
        };
        if let Some(start) = start {
            let mut chars = start.chars();
            if let Some(section) = chars.next().and_then(|c| c.to_digit(10)) {
                gallery.section = (section as usize).clamp(1, SECTIONS.len()) - 1;
            }
            if let Some(c) = chars.next() {
                let index = (c.to_ascii_uppercase() as u8).saturating_sub(b'A') as usize;
                gallery.variant = index.min(SECTIONS[gallery.section].variants.len() - 1);
            }
            gallery.bar = false;
        }
        gallery
    }

    fn hooks(&self) {
        hooks::set(if self.section == 1 {
            Some(full::chrome(&self.full, self.variant, self.now))
        } else {
            None
        });
    }

    fn select(&mut self, app: &mut App, section: usize, variant: usize) {
        self.section = section.min(SECTIONS.len() - 1);
        self.variant = variant.min(SECTIONS[self.section].variants.len() - 1);
        self.vim.reset();
        self.full.reset();
        self.hnote.reset();
        self.hooks();
        if self.section == 1 {
            full::enter(&mut self.full, self.variant, app, self.now);
        }
        if app.note.is_some() && app.shell.popup.is_none() {
            app.set_focus(NOTE);
        }
        app.request_draw();
        self.dirty = true;
    }

    /// Opens two sample notes as tabs once the store has listed them.
    fn open_samples(&mut self, app: &mut App) -> Vec<Command> {
        if self.opened || !app.loaded || app.notes.is_empty() {
            return Vec::new();
        }
        self.opened = true;
        let mut commands = Vec::new();
        for title in ["vim cheat sheet", "welcome to the mockups"] {
            let id = app.notes.iter().find(|note| note.title == title).map(|note| note.id.clone());
            if let Some(id) = id {
                commands.extend(app.open_note(&id));
            }
        }
        app.set_focus(NOTE);
        if self.section == 1 {
            full::enter(&mut self.full, self.variant, app, self.now);
        }
        commands
    }

    fn bar_key(&mut self, app: &mut App, key: KeyEvent) -> Vec<Command> {
        let count = SECTIONS[self.section].variants.len();
        match key.code {
            KeyCode::Char(c @ '1'..='3') => self.select(app, c as usize - '1' as usize, 0),
            KeyCode::Char('q') => return app.quit(),
            KeyCode::Char(c) if c.is_ascii_alphabetic() => {
                let index = (c.to_ascii_uppercase() as u8 - b'A') as usize;
                if index < count {
                    self.select(app, self.section, index);
                }
            }
            KeyCode::Right | KeyCode::Tab => self.select(app, self.section, (self.variant + 1) % count),
            KeyCode::Left | KeyCode::BackTab => {
                self.select(app, self.section, (self.variant + count - 1) % count)
            }
            KeyCode::Down => self.select(app, (self.section + 1) % SECTIONS.len(), 0),
            KeyCode::Up => self.select(app, (self.section + SECTIONS.len() - 1) % SECTIONS.len(), 0),
            KeyCode::Enter | KeyCode::Esc => self.bar = false,
            _ => {}
        }
        self.dirty = true;
        Vec::new()
    }

    fn key(&mut self, app: &mut App, key: KeyEvent, now: u64) -> Vec<Command> {
        if key.kind == KeyEventKind::Release {
            return Vec::new();
        }
        if key.code == KeyCode::Char('g') && key.modifiers.contains(KeyModifiers::CONTROL) {
            self.bar = !self.bar;
            self.dirty = true;
            return Vec::new();
        }
        if self.bar {
            return self.bar_key(app, key);
        }
        if key.code == KeyCode::Char('q') && key.modifiers.contains(KeyModifiers::CONTROL) {
            return app.update(Event::Key(key), now);
        }
        self.dirty = true;
        match self.section {
            0 => vim::on_key(&mut self.vim, self.variant, app, key, now, self.clipboard.as_deref()),
            1 => full::on_key(&mut self.full, self.variant, app, key, now)
                .unwrap_or_else(|| app.update(Event::Key(key), now)),
            _ => hnote::on_key(&mut self.hnote, self.variant, app, key, now, &mut self.hnote_g)
                .unwrap_or_else(|| app.update(Event::Key(key), now)),
        }
    }

    fn draw_header(&mut self, app: &App, frame: &mut Frame, area: Rect) {
        let theme = &app.theme;
        let panel = Style::new().fg(theme.text).bg(theme.panel);
        let muted = Style::new().fg(theme.muted).bg(theme.panel);
        let accent = Style::new().fg(theme.bg).bg(theme.accent).add_modifier(Modifier::BOLD);
        let buffer = frame.buffer_mut();
        buffer.set_style(area, panel);
        self.hits.clear();
        let mut x = area.x;
        let put = |buffer: &mut ratatui::buffer::Buffer, x: &mut u16, text: &str, style: Style| {
            let width = unicode_width::UnicodeWidthStr::width(text) as u16;
            if *x + width <= area.right() {
                buffer.set_string(*x, area.y, text, style);
            }
            let start = *x;
            *x += width;
            start
        };
        let label = if self.bar { " MOCKUP · gallery bar " } else { " MOCKUP " };
        put(buffer, &mut x, label, accent);
        put(buffer, &mut x, "  ", panel);
        for (index, section) in SECTIONS.iter().enumerate() {
            let text = format!(" {} {} ", section.key, section.name);
            let style = if index == self.section {
                panel.add_modifier(Modifier::BOLD | Modifier::UNDERLINED)
            } else {
                muted
            };
            let start = put(buffer, &mut x, &text, style);
            self.hits.push((start, x, Hit::Section(index)));
        }
        put(buffer, &mut x, "   ", panel);
        for index in 0..SECTIONS[self.section].variants.len() {
            let text = format!(" {} ", letter(index));
            let style = if index == self.variant { accent } else { panel };
            let start = put(buffer, &mut x, &text, style);
            self.hits.push((start, x, Hit::Variant(index)));
            put(buffer, &mut x, " ", panel);
        }
        let right = format!("{} · ctrl-g gallery · ctrl-q quit ", hnote::graphics_label(app));
        let width = unicode_width::UnicodeWidthStr::width(right.as_str()) as u16;
        if x + width + 2 <= area.right() {
            buffer.set_string(area.right() - width, area.y, &right, muted);
        }
        let variant = &SECTIONS[self.section].variants[self.variant];
        if area.height > 1 {
            let line = format!(" {} · {} — {}", letter(self.variant), variant.name, variant.idea);
            buffer.set_stringn(
                area.x,
                area.y + 1,
                &line,
                area.width as usize,
                panel.add_modifier(Modifier::BOLD),
            );
        }
        if area.height > 2 {
            let (line, style) = if self.bar {
                (
                    " gallery bar: 1 2 3 section · A–H variant · ← → next · enter / esc: back into the mockup · q quit".to_owned(),
                    Style::new().fg(theme.accent).bg(theme.panel),
                )
            } else {
                (format!(" keys: {}", variant.keys), muted)
            };
            buffer.set_stringn(area.x, area.y + 2, &line, area.width as usize, style);
        }
    }
}

impl Lens for Gallery {
    fn event(&mut self, app: &mut App, event: Event, now: u64) -> Vec<Command> {
        self.now = now;
        self.hooks();
        let mut commands = match event {
            Event::Resize(width, height) => {
                self.dirty = true;
                app.update(Event::Resize(width, height.saturating_sub(HEADER_ROWS)), now)
            }
            Event::Mouse(mut mouse) => {
                if mouse.row < HEADER_ROWS {
                    if matches!(mouse.kind, MouseEventKind::Down(_))
                        && mouse.row == 0
                        && let Some(&(_, _, hit)) =
                            self.hits.iter().find(|(from, to, _)| (*from..*to).contains(&mouse.column))
                    {
                        match hit {
                            Hit::Section(section) => self.select(app, section, 0),
                            Hit::Variant(variant) => self.select(app, self.section, variant),
                        }
                    }
                    Vec::new()
                } else {
                    mouse.row -= HEADER_ROWS;
                    app.update(Event::Mouse(mouse), now)
                }
            }
            Event::Key(key) => self.key(app, key, now),
            Event::Tick => {
                if self.vim.tick(now) | self.full.tick(now) {
                    self.dirty = true;
                    self.hooks();
                }
                app.update(Event::Tick, now)
            }
            other => app.update(other, now),
        };
        commands.extend(self.open_samples(app));
        commands
    }

    fn view(&mut self, app: &mut App, frame: &mut Frame) {
        self.hooks();
        let area = frame.area();
        let header = Rect { height: HEADER_ROWS.min(area.height), ..area };
        let body = Rect { y: area.y + header.height, height: area.height - header.height, ..area };
        if body.height > 0 && body.width > 0 {
            if self.offscreen.size().ok().map(|size| (size.width, size.height))
                != Some((body.width, body.height))
            {
                self.offscreen =
                    Terminal::new(TestBackend::new(body.width, body.height)).expect("an offscreen terminal");
            }
            let (section, variant) = (self.section, self.variant);
            let (vim_state, full_state, hnote_state) = (&self.vim, &self.full, &mut self.hnote);
            let _ = self.offscreen.draw(|inner| {
                app.view(inner);
                match section {
                    0 => vim::draw(vim_state, variant, app, inner),
                    1 => full::draw(full_state, variant, app, inner),
                    _ => hnote::draw(hnote_state, variant, app, inner),
                }
            });
            let backend = self.offscreen.backend();
            let shown = backend.buffer();
            let buffer = frame.buffer_mut();
            for y in 0..body.height {
                for x in 0..body.width {
                    buffer[(body.x + x, body.y + y)] = shown[(x, y)].clone();
                }
            }
            // Section 3's own screens own the cursor; the app's caret would sit under them.
            let covered = section == 2;
            if backend.cursor_visible() && !self.bar && !covered {
                let Position { x, y } = backend.cursor_position();
                frame.set_cursor_position((body.x + x, body.y + y));
            }
        }
        self.draw_header(app, frame, header);
        let shape = if self.section == 0 && !self.bar {
            vim::shape(&self.vim, self.variant, app)
        } else {
            vim::Shape::Default
        };
        vim::apply_shape(&mut self.vim, shape);
        app.theme.fit(frame.buffer_mut());
        self.dirty = false;
    }

    fn command(&mut self, command: Command, events: &Sender<Event>) -> Option<Command> {
        let notice = |text: String| drop(events.send(Event::Notice(text)));
        match command {
            // No network from the gallery.
            Command::Sync(_) | Command::Remote(_) | Command::SaveToken(_) => None,
            Command::Refine(_) => {
                notice("mockup: refine is off in the gallery".to_owned());
                None
            }
            Command::Export(_) => {
                notice("mockup: export is off in the gallery".to_owned());
                None
            }
            // Copy and paste stay inside the gallery.
            Command::Copy(text) => {
                self.clipboard = Some(text);
                None
            }
            Command::ReadClipboard => {
                let _ = events.send(Event::Clipboard(self.clipboard.clone()));
                None
            }
            Command::OpenUrl(url) => {
                notice(format!("mockup: would open {url}"));
                None
            }
            Command::Files(FilesRequest::Open { src }) => {
                notice(format!("mockup: would open {src} in the system viewer"));
                None
            }
            Command::Files(FilesRequest::AttachClipboard { .. } | FilesRequest::CopyImage { .. }) => None,
            other => Some(other),
        }
    }

    fn needs_draw(&self) -> bool {
        self.dirty
    }

    fn deadline(&self) -> Option<u64> {
        [self.vim.deadline(), self.full.deadline()].into_iter().flatten().min()
    }

    fn finish(&mut self) {
        vim::apply_shape(&mut self.vim, vim::Shape::Default);
        self.full.finish();
        hooks::set(None);
    }
}
