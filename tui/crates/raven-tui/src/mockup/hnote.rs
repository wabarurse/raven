//! Section 3: previewing a handwritten note. The pages are sample PNGs in the gallery's blob
//! dir, drawn through the app's own picture path (`attach::State::picture_of` → the files thread
//! → ratatui-image): real pixels on kitty / iTerm2 / sixel terminals, half blocks elsewhere —
//! except variant G, which draws the ink as braille dots, four times the half blocks' detail.

use std::collections::HashMap;
use std::rc::Rc;
use std::sync::Arc;

use crossterm::event::{KeyCode, KeyEvent, KeyEventKind, KeyModifiers};
use image::GrayImage;
use image::imageops::FilterType;
use ratatui::Frame;
use ratatui::buffer::Buffer;
use ratatui::layout::Rect;
use ratatui::style::{Modifier, Style};
use ratatui::widgets::{Block, Borders, Clear, Widget};
use ratatui_image::sliced::{SignedPosition, SlicedImage};

use super::sample::{self, HNOTES, PAGE_SIZE};
use super::{Section, Variant};
use crate::app::App;
use crate::attach::worker::{Graphics, PictureKey, ZOOM_ONE};
use crate::event::Command;
use crate::shell::toast;

pub const SECTION: Section = Section {
    key: '3',
    name: "hnote preview",
    variants: &[
        Variant {
            name: "inline, full pane width",
            idea: "the note pane shows the pages one under another at the pane's full width (no 820 px cap)",
            keys: "j k scroll · ^d ^u / pgdn pgup next / previous page · gg G · enter: page viewer · tab: next note",
        },
        Variant {
            name: "full-screen page viewer",
            idea: "one page fills the terminal; flip pages, zoom in until the handwriting is legible, pan around",
            keys: "l h / → ← / n p flip · + - zoom · 0 fit · when zoomed: hjkl pan · tab: next note",
        },
        Variant {
            name: "split: list + large page",
            idea: "handwritten notes listed on the left, the selected one's page large on the right",
            keys: "j k pick a note · n p / pgdn pgup flip pages · enter: page viewer",
        },
        Variant {
            name: "thumbnail strip + large page",
            idea: "every page as a thumbnail along the bottom, the chosen one large above it",
            keys: "h l / ← → pick a page · enter: page viewer · tab: next note",
        },
        Variant {
            name: "open externally",
            idea: "no picture in the terminal at all: a page list, and o opens the page in Preview.app (macOS open)",
            keys: "j k pick a page · o / enter: open in preview (the gallery only records the command)",
        },
        Variant {
            name: "quick-look popup",
            idea: "today's narrow inline preview, plus space for a near-full-screen popup over the note, like Finder",
            keys: "space: quick look on/off · ← → flip inside it · j k scroll the inline view · esc closes",
        },
        Variant {
            name: "braille ink",
            idea: "the ink drawn as braille dots (2×4 per cell, any terminal): 4× the detail of half blocks in apple terminal",
            keys: "j k scroll · pgdn pgup pages · + - zoom · 0 fit · hjkl pan when zoomed · tab: next note",
        },
    ],
};

const INLINE: usize = 0;
const VIEWER: usize = 1;
const SPLIT: usize = 2;
const STRIP: usize = 3;
const EXTERNAL: usize = 4;
const QUICK: usize = 5;
const BRAILLE: usize = 6;

/// The widest a page is drawn today (`max-width: 820px`), in cells at 10 px a cell.
const TODAY_COLUMNS: u16 = 82;
/// The whole page, unzoomed.
const FIT: (u32, (u16, u16)) = (ZOOM_ONE, (500, 500));
const LIST_WIDTH: u16 = 34;
const ZOOM_STEP: u32 = 15_000;
const ZOOM_MAX: u32 = 80_000;

type BrailleKey = (usize, u16, u16, u32, (u16, u16));

pub struct State {
    hnote: usize,
    page: usize,
    scroll: u16,
    zoom: u32,
    centre: (u16, u16),
    viewer: bool,
    quick: bool,
    /// E: the `open` commands the gallery recorded instead of running.
    pub opened: Vec<String>,
    pages: Rc<Vec<GrayImage>>,
    blobs: std::path::PathBuf,
    braille: HashMap<BrailleKey, Rc<Vec<String>>>,
}

impl State {
    pub fn new(pages: Vec<GrayImage>, blobs: std::path::PathBuf) -> Self {
        Self {
            hnote: 0,
            page: 0,
            scroll: 0,
            zoom: ZOOM_ONE,
            centre: (500, 500),
            viewer: false,
            quick: false,
            opened: Vec::new(),
            pages: Rc::new(pages),
            blobs,
            braille: HashMap::new(),
        }
    }

    pub fn reset(&mut self) {
        self.hnote = 0;
        self.page = 0;
        self.scroll = 0;
        self.zoom = ZOOM_ONE;
        self.centre = (500, 500);
        self.viewer = false;
        self.quick = false;
    }

    fn pages(&self) -> &'static [usize] {
        HNOTES[self.hnote].pages
    }

    fn flip(&mut self, by: isize) {
        let count = self.pages().len() as isize;
        self.page = (self.page as isize + by).clamp(0, count - 1) as usize;
        self.zoom = ZOOM_ONE;
        self.centre = (500, 500);
    }

    fn next_note(&mut self, by: isize) {
        let count = HNOTES.len() as isize;
        self.hnote = (self.hnote as isize + by).rem_euclid(count) as usize;
        self.page = 0;
        self.scroll = 0;
        self.zoom = ZOOM_ONE;
        self.centre = (500, 500);
    }

    fn zoom_by(&mut self, step: i64) {
        self.zoom = (i64::from(self.zoom) + step).clamp(i64::from(ZOOM_ONE), i64::from(ZOOM_MAX)) as u32;
        if self.zoom == ZOOM_ONE {
            self.centre = (500, 500);
        }
    }

    fn pan(&mut self, dx: i32, dy: i32) {
        if self.zoom == ZOOM_ONE {
            return;
        }
        let step = (250 * ZOOM_ONE / self.zoom) as i32;
        let half = (500 * ZOOM_ONE / self.zoom) as i32;
        let clamp = |v: i32| v.clamp(half, 1000 - half) as u16;
        self.centre = (clamp(self.centre.0 as i32 + dx * step), clamp(self.centre.1 as i32 + dy * step));
    }
}

fn src(page: usize) -> Arc<str> {
    format!("{}{}", crate::hnotes::PREVIEW_SOURCE, sample::page_rel(page)).into()
}

/// Rows a page takes at `cols` columns, for the terminal's cell shape.
fn page_rows(app: &App, cols: u16) -> u16 {
    let (cell_w, cell_h) = app.attach.cell;
    let (w, h) = PAGE_SIZE;
    ((u32::from(cols) * u32::from(cell_w.max(1)) * h) / (w * u32::from(cell_h.max(1)))).max(1) as u16
}

fn braille_rows(cols: u16) -> u16 {
    let (w, h) = PAGE_SIZE;
    ((u32::from(cols) * 2 * h / w).div_ceil(4)).max(1) as u16
}

/// One key: `None` hands it to the app.
pub fn on_key(
    st: &mut State,
    variant: usize,
    app: &mut App,
    key: KeyEvent,
    _now: u64,
    pending_g: &mut bool,
) -> Option<Vec<Command>> {
    if key.kind == KeyEventKind::Release {
        return None;
    }
    if key.modifiers.intersects(KeyModifiers::ALT) {
        return None;
    }
    let ctrl = key.modifiers.contains(KeyModifiers::CONTROL);
    let c = match key.code {
        KeyCode::Char(c) if !ctrl => Some(c),
        _ => None,
    };
    let was_g = std::mem::take(pending_g);
    if ctrl {
        return match key.code {
            KeyCode::Char('d') => {
                st.flip(1);
                st.scroll = 0;
                Some(Vec::new())
            }
            KeyCode::Char('u') => {
                st.flip(-1);
                st.scroll = 0;
                Some(Vec::new())
            }
            _ => None,
        };
    }
    // The page viewer, wherever it was opened from.
    if st.viewer || variant == VIEWER {
        if key.code == KeyCode::Esc && st.viewer {
            st.viewer = false;
            st.zoom = ZOOM_ONE;
            return Some(Vec::new());
        }
        if st.zoom > ZOOM_ONE {
            match c {
                Some('h') => st.pan(-1, 0),
                Some('l') => st.pan(1, 0),
                Some('k') => st.pan(0, -1),
                Some('j') => st.pan(0, 1),
                _ => return viewer_key(st, key, c),
            }
            return Some(Vec::new());
        }
        return viewer_key(st, key, c);
    }
    if st.quick {
        match (key.code, c) {
            (KeyCode::Esc, _) | (_, Some(' ')) => st.quick = false,
            (KeyCode::Right, _) | (_, Some('l' | 'n')) => st.flip(1),
            (KeyCode::Left, _) | (_, Some('h' | 'p')) => st.flip(-1),
            _ => {}
        }
        return Some(Vec::new());
    }
    match (variant, key.code, c) {
        (_, KeyCode::Tab, _) => st.next_note(1),
        (_, KeyCode::BackTab, _) => st.next_note(-1),
        (SPLIT, _, Some('j')) | (SPLIT, KeyCode::Down, _) => st.next_note(1),
        (SPLIT, _, Some('k')) | (SPLIT, KeyCode::Up, _) => st.next_note(-1),
        (SPLIT, _, Some('n' | 'l')) | (SPLIT, KeyCode::PageDown | KeyCode::Right, _) => st.flip(1),
        (SPLIT, _, Some('p' | 'h')) | (SPLIT, KeyCode::PageUp | KeyCode::Left, _) => st.flip(-1),
        (STRIP, _, Some('l' | 'n')) | (STRIP, KeyCode::Right | KeyCode::PageDown, _) => st.flip(1),
        (STRIP, _, Some('h' | 'p')) | (STRIP, KeyCode::Left | KeyCode::PageUp, _) => st.flip(-1),
        (EXTERNAL, _, Some('j')) | (EXTERNAL, KeyCode::Down, _) => st.flip(1),
        (EXTERNAL, _, Some('k')) | (EXTERNAL, KeyCode::Up, _) => st.flip(-1),
        (EXTERNAL, KeyCode::Enter, _) | (EXTERNAL, _, Some('o')) => {
            let page = st.pages()[st.page];
            let path = st.blobs.join(sample::page_rel(page));
            let line = format!("open {}", path.display());
            toast::info(app, "recorded: open … (the gallery opens nothing)");
            st.opened.push(line);
        }
        (QUICK, _, Some(' ')) => st.quick = true,
        (BRAILLE, _, Some('+' | '=')) => st.zoom_by(i64::from(ZOOM_STEP)),
        (BRAILLE, _, Some('-')) => st.zoom_by(-i64::from(ZOOM_STEP)),
        (BRAILLE, _, Some('0')) => st.zoom_by(-i64::from(ZOOM_MAX)),
        (BRAILLE, _, Some('h')) if st.zoom > ZOOM_ONE => st.pan(-1, 0),
        (BRAILLE, _, Some('l')) if st.zoom > ZOOM_ONE => st.pan(1, 0),
        (BRAILLE, _, Some('k')) if st.zoom > ZOOM_ONE => st.pan(0, -1),
        (BRAILLE, _, Some('j')) if st.zoom > ZOOM_ONE => st.pan(0, 1),
        (INLINE | QUICK | BRAILLE, _, Some('j')) | (INLINE | QUICK | BRAILLE, KeyCode::Down, _) => {
            st.scroll = st.scroll.saturating_add(2)
        }
        (INLINE | QUICK | BRAILLE, _, Some('k')) | (INLINE | QUICK | BRAILLE, KeyCode::Up, _) => {
            st.scroll = st.scroll.saturating_sub(2)
        }
        (INLINE | QUICK | BRAILLE, KeyCode::PageDown, _) => {
            st.flip(1);
            st.scroll = u16::MAX;
        }
        (INLINE | QUICK | BRAILLE, KeyCode::PageUp, _) => {
            st.flip(-1);
            st.scroll = u16::MAX;
        }
        (INLINE | QUICK | BRAILLE, _, Some('g')) if was_g => {
            st.page = 0;
            st.scroll = 0;
        }
        (INLINE | QUICK | BRAILLE, _, Some('g')) => *pending_g = true,
        (INLINE | QUICK | BRAILLE, _, Some('G')) => {
            st.page = st.pages().len() - 1;
            st.scroll = u16::MAX;
        }
        (INLINE | SPLIT | STRIP, KeyCode::Enter, _) => st.viewer = true,
        _ => return None,
    }
    Some(Vec::new())
}

fn viewer_key(st: &mut State, key: KeyEvent, c: Option<char>) -> Option<Vec<Command>> {
    match (key.code, c) {
        (KeyCode::Right | KeyCode::PageDown, _) | (_, Some('l' | 'n' | ' ')) => st.flip(1),
        (KeyCode::Left | KeyCode::PageUp, _) | (_, Some('h' | 'p')) => st.flip(-1),
        (_, Some('+' | '=')) => st.zoom_by(i64::from(ZOOM_STEP)),
        (_, Some('-')) => st.zoom_by(-i64::from(ZOOM_STEP)),
        (_, Some('0')) => st.zoom_by(-i64::from(ZOOM_MAX)),
        (KeyCode::Tab, _) => st.next_note(1),
        (KeyCode::BackTab, _) => st.next_note(-1),
        _ => return None,
    }
    Some(Vec::new())
}

// --- drawing -----------------------------------------------------------------------------------

fn say(buffer: &mut Buffer, area: Rect, text: &str, style: Style) {
    if area.height > 0 && area.width > 0 {
        buffer.set_stringn(area.x, area.y, text, area.width as usize, style);
    }
}

/// Draws page `page` fitted into `area` (centred), through the app's picture path; `skip` rows of
/// it are above the area. Returns the size it takes.
fn picture(
    app: &mut App,
    page: usize,
    area: Rect,
    (zoom, centre): (u32, (u16, u16)),
    skip: u16,
    buffer: &mut Buffer,
    fit_rows: u16,
) -> (u16, u16) {
    let quiet = Style::new().fg(app.theme.muted).bg(app.theme.bg);
    if area.width == 0 || area.height == 0 {
        return (0, 0);
    }
    let key = PictureKey {
        src: src(page),
        cols: area.width,
        rows: fit_rows.max(1),
        zoom,
        centre,
        graphics: app.attach.graphics,
        cell: app.attach.cell,
    };
    match app.attach.picture_of(&key).cloned() {
        Some(Ok(shown)) => {
            let (w, h) = shown.size;
            let x = area.x + area.width.saturating_sub(w) / 2;
            let target =
                Rect { x, width: w.min(area.width), height: h.saturating_sub(skip).min(area.height), ..area };
            SlicedImage::new(&shown.rows, SignedPosition { x: 0, y: -(skip as i16) }).render(target, buffer);
            (w, h)
        }
        Some(Err(why)) => {
            say(buffer, area, &why, quiet);
            (area.width, 1)
        }
        None => {
            say(buffer, area, "drawing the page…", quiet);
            (area.width, fit_rows)
        }
    }
}

/// The ink of a page as braille rows fitted into `cols` × `rows`.
fn braille(st: &mut State, page: usize, cols: u16, rows: u16) -> Rc<Vec<String>> {
    let key = (page, cols, rows, st.zoom, st.centre);
    if let Some(found) = st.braille.get(&key) {
        return found.clone();
    }
    let image = &st.pages[page % st.pages.len()];
    let (w, h) = image.dimensions();
    let part = |full: u32| ((u64::from(full) * u64::from(ZOOM_ONE) / u64::from(st.zoom)) as u32).max(1);
    let (pw, ph) = (part(w), part(h));
    let origin = |full: u32, part: u32, centre: u16| {
        ((u64::from(full) * u64::from(centre.min(1000)) / 1000).saturating_sub(u64::from(part / 2)) as u32)
            .min(full - part)
    };
    let crop =
        image::imageops::crop_imm(image, origin(w, pw, st.centre.0), origin(h, ph, st.centre.1), pw, ph)
            .to_image();
    let scale = (f64::from(cols) * 2.0 / f64::from(pw)).min(f64::from(rows) * 4.0 / f64::from(ph));
    let (tw, th) = (((f64::from(pw) * scale) as u32).max(2), ((f64::from(ph) * scale) as u32).max(4));
    let small = image::imageops::resize(&crop, tw, th, FilterType::Triangle);
    let dots = [[0x01u32, 0x08], [0x02, 0x10], [0x04, 0x20], [0x40, 0x80]];
    let mut lines = Vec::new();
    for cy in 0..th.div_ceil(4) {
        let mut line = String::new();
        for cx in 0..tw.div_ceil(2) {
            let mut bits = 0;
            for (dy, row) in dots.iter().enumerate() {
                for (dx, bit) in row.iter().enumerate() {
                    let (x, y) = (cx * 2 + dx as u32, cy * 4 + dy as u32);
                    if x < tw && y < th && small.get_pixel(x, y).0[0] < 205 {
                        bits |= bit;
                    }
                }
            }
            line.push(char::from_u32(0x2800 + bits).unwrap_or(' '));
        }
        lines.push(line);
    }
    let lines = Rc::new(lines);
    st.braille.insert(key, lines.clone());
    lines
}

/// Blanks `area` (symbols too) in `colour`.
fn fill(frame: &mut Frame, area: Rect, colour: ratatui::style::Color) {
    frame.render_widget(Clear, area);
    frame.render_widget(Block::new().style(Style::new().bg(colour)), area);
}

fn paper(app: &App) -> Style {
    Style::new().fg(app.theme.rgb((0x1d, 0x24, 0x33))).bg(app.theme.rgb((0xfb, 0xfa, 0xf6)))
}

/// Draws the variant over the app. `body` is the whole area under the gallery's header.
pub fn draw(st: &mut State, variant: usize, app: &mut App, frame: &mut Frame) {
    let body = frame.area();
    let layout = app.layout();
    let pane = layout.note;
    if st.viewer || variant == VIEWER {
        viewer(st, app, frame, body);
        return;
    }
    match variant {
        INLINE => inline(st, app, frame, pane, false, false),
        QUICK => {
            inline(st, app, frame, pane, true, false);
            if st.quick {
                quick(st, app, frame, body);
            }
        }
        BRAILLE => inline(st, app, frame, pane, false, true),
        SPLIT => {
            let left = layout.explorer.map_or(pane.x, |explorer| explorer.x);
            let area = Rect { x: left, width: pane.right() - left, ..pane };
            split(st, app, frame, area);
        }
        STRIP => strip(st, app, frame, pane),
        EXTERNAL => external(st, app, frame, pane),
        _ => {}
    }
}

fn header(app: &App, buffer: &mut Buffer, area: Rect, title: &str, right: &str) {
    let theme = &app.theme;
    buffer.set_style(Rect { height: 1, ..area }, Style::new().bg(theme.bg));
    say(
        buffer,
        Rect { x: area.x + 2, width: area.width.saturating_sub(4), height: 1, ..area },
        &format!("✎ {title}"),
        Style::new().fg(theme.text).bg(theme.bg).add_modifier(Modifier::BOLD),
    );
    let width = unicode_width::UnicodeWidthStr::width(right) as u16;
    if area.width > width + 4 {
        buffer.set_string(area.right() - width - 2, area.y, right, Style::new().fg(theme.muted).bg(theme.bg));
    }
}

/// Pages one under another. `today` keeps the 820 px cap; `ink` draws braille.
fn inline(st: &mut State, app: &mut App, frame: &mut Frame, area: Rect, today: bool, ink: bool) {
    let theme = app.theme.clone();
    fill(frame, area, theme.bg);
    if area.height < 4 || area.width < 8 {
        return;
    }
    let hnote = &HNOTES[st.hnote];
    let zoom = if ink && st.zoom > ZOOM_ONE { format!(" · {}%", st.zoom / 100) } else { String::new() };
    let right = format!("{} pages · edited {}{zoom}", hnote.pages.len(), hnote.edited);
    header(app, frame.buffer_mut(), area, hnote.title, &right);
    let column = Rect { x: area.x + 2, y: area.y + 2, width: area.width - 4, height: area.height - 2 };
    let cols = if today { column.width.min(TODAY_COLUMNS) } else { column.width };
    let rows_of = |app: &App| if ink { braille_rows(cols) } else { page_rows(app, cols) };
    let block = rows_of(app) + 2;
    let total = block * hnote.pages.len() as u16;
    // Jumps (page keys) land on the page's top; scrolling stays inside the column.
    if st.scroll == u16::MAX {
        st.scroll = block * st.page as u16;
    }
    st.scroll = st.scroll.min(total.saturating_sub(column.height));
    st.page = usize::from(st.scroll / block.max(1)).min(hnote.pages.len() - 1);
    let x = column.x + (column.width - cols) / 2;
    for (index, &page) in hnote.pages.iter().enumerate() {
        let top = block * index as u16;
        let rows = block - 2;
        let (start, end) = (top, top + rows);
        let (view_top, view_bottom) = (st.scroll, st.scroll + column.height);
        if end <= view_top || start >= view_bottom {
            continue;
        }
        let skip = view_top.saturating_sub(start);
        let y = column.y + start.saturating_sub(view_top);
        let visible = (end.min(view_bottom) - start.max(view_top)).min(column.bottom() - y);
        let target = Rect { x, y, width: cols, height: visible };
        if ink {
            let lines = braille(st, page, cols, rows);
            let style = paper(app);
            let width = lines.first().map_or(0, |line| line.chars().count()) as u16;
            let lx = x + cols.saturating_sub(width) / 2;
            for (row, line) in lines.iter().enumerate().skip(usize::from(skip)).take(usize::from(visible)) {
                let y = target.y + (row as u16 - skip);
                frame.buffer_mut().set_string(lx, y, line, style);
            }
        } else {
            picture(app, page, target, FIT, skip, frame.buffer_mut(), rows);
        }
        let caption_y = y + visible;
        if end < view_bottom && caption_y < column.bottom() {
            let caption = format!("page {} of {}", index + 1, hnote.pages.len());
            let style = Style::new().fg(theme.muted).bg(theme.bg);
            frame.buffer_mut().set_string(
                x + cols.saturating_sub(caption.len() as u16) / 2,
                caption_y,
                caption,
                style,
            );
        }
    }
}

fn viewer(st: &mut State, app: &mut App, frame: &mut Frame, area: Rect) {
    let theme = app.theme.clone();
    fill(frame, area, theme.bg);
    if area.height < 4 {
        return;
    }
    let hnote = &HNOTES[st.hnote];
    let page = hnote.pages[st.page];
    let at = if st.zoom > ZOOM_ONE {
        format!(" · at {}% {}%", st.centre.0 / 10, st.centre.1 / 10)
    } else {
        String::new()
    };
    let right = format!("page {}/{} · {}%{at}", st.page + 1, hnote.pages.len(), st.zoom / 100);
    header(app, frame.buffer_mut(), area, hnote.title, &right);
    let inner =
        Rect { x: area.x + 1, y: area.y + 1, width: area.width.saturating_sub(2), height: area.height - 2 };
    picture(app, page, inner, (st.zoom, st.centre), 0, frame.buffer_mut(), inner.height);
    let hint = if st.zoom > ZOOM_ONE {
        "hjkl pan · + - zoom · 0 fit · ← → page · esc back"
    } else {
        "← → / h l page · + zoom in · tab next note · esc back"
    };
    say(
        frame.buffer_mut(),
        Rect { x: area.x + 2, y: area.bottom() - 1, width: area.width.saturating_sub(4), height: 1 },
        hint,
        Style::new().fg(theme.muted).bg(theme.bg),
    );
}

fn quick(st: &mut State, app: &mut App, frame: &mut Frame, body: Rect) {
    let theme = app.theme.clone();
    let (w, h) = ((body.width as u32 * 9 / 10) as u16, (body.height as u32 * 9 / 10) as u16);
    let popup =
        Rect { x: body.x + (body.width - w) / 2, y: body.y + (body.height - h) / 2, width: w, height: h };
    let hnote = &HNOTES[st.hnote];
    frame.render_widget(Clear, popup);
    frame.render_widget(
        Block::new()
            .borders(Borders::ALL)
            .border_style(Style::new().fg(theme.accent).bg(theme.panel))
            .style(Style::new().bg(theme.panel))
            .title(format!(
                " quick look · {} · page {}/{} · space closes ",
                hnote.title,
                st.page + 1,
                hnote.pages.len()
            )),
        popup,
    );
    let inner = Rect {
        x: popup.x + 1,
        y: popup.y + 1,
        width: popup.width.saturating_sub(2),
        height: popup.height.saturating_sub(2),
    };
    picture(app, hnote.pages[st.page], inner, FIT, 0, frame.buffer_mut(), inner.height);
}

fn split(st: &mut State, app: &mut App, frame: &mut Frame, area: Rect) {
    let theme = app.theme.clone();
    fill(frame, area, theme.bg);
    let list = Rect { width: LIST_WIDTH.min(area.width / 2), ..area };
    fill(frame, list, theme.panel);
    let buffer = frame.buffer_mut();
    say(
        buffer,
        Rect { x: list.x + 2, y: list.y, width: list.width.saturating_sub(3), height: 1 },
        "handwritten",
        Style::new().fg(theme.muted).bg(theme.panel),
    );
    for (index, hnote) in HNOTES.iter().enumerate() {
        let y = list.y + 2 + index as u16 * 2;
        if y + 1 >= list.bottom() {
            break;
        }
        let selected = index == st.hnote;
        let bg = if selected { theme.hover } else { theme.panel };
        buffer.set_style(Rect { y, height: 2, ..list }, Style::new().bg(bg));
        if selected {
            buffer.set_string(list.x, y, "▎", Style::new().fg(theme.accent).bg(bg));
        }
        say(
            buffer,
            Rect { x: list.x + 2, y, width: list.width.saturating_sub(3), height: 1 },
            hnote.title,
            Style::new().fg(theme.text).bg(bg),
        );
        let meta = format!("{} · {} pages", hnote.edited, hnote.pages.len());
        say(
            buffer,
            Rect { x: list.x + 2, y: y + 1, width: list.width.saturating_sub(3), height: 1 },
            &meta,
            Style::new().fg(theme.muted).bg(bg),
        );
    }
    let right = Rect { x: list.right() + 1, width: area.width.saturating_sub(list.width + 2), ..area };
    if right.width < 8 || right.height < 3 {
        return;
    }
    let hnote = &HNOTES[st.hnote];
    let label = format!("page {}/{}", st.page + 1, hnote.pages.len());
    header(app, frame.buffer_mut(), right, hnote.title, &label);
    let page_area = Rect { y: right.y + 1, height: right.height - 1, ..right };
    picture(app, hnote.pages[st.page], page_area, FIT, 0, frame.buffer_mut(), page_area.height);
}

fn strip(st: &mut State, app: &mut App, frame: &mut Frame, area: Rect) {
    let theme = app.theme.clone();
    fill(frame, area, theme.bg);
    if area.height < 10 {
        return;
    }
    let hnote = &HNOTES[st.hnote];
    header(
        app,
        frame.buffer_mut(),
        area,
        hnote.title,
        &format!("page {}/{}", st.page + 1, hnote.pages.len()),
    );
    let strip_rows = (area.height / 4).clamp(6, 12);
    let large = Rect { y: area.y + 1, height: area.height - strip_rows - 2, ..area };
    picture(app, hnote.pages[st.page], large, FIT, 0, frame.buffer_mut(), large.height);
    let strip = Rect { y: area.bottom() - strip_rows, height: strip_rows, ..area };
    fill(frame, strip, theme.panel);
    let thumb_rows = strip_rows - 2;
    let thumb_cols = (thumb_rows * 2).max(4);
    for (index, &page) in hnote.pages.iter().enumerate() {
        let x = strip.x + 2 + index as u16 * (thumb_cols + 3);
        if x + thumb_cols + 2 > strip.right() {
            break;
        }
        let frame_area = Rect { x, y: strip.y, width: thumb_cols + 2, height: strip_rows };
        let colour = if index == st.page { theme.accent } else { theme.border };
        frame.render_widget(
            Block::new().borders(Borders::ALL).border_style(Style::new().fg(colour).bg(theme.panel)),
            frame_area,
        );
        let inner = Rect { x: x + 1, y: strip.y + 1, width: thumb_cols, height: thumb_rows };
        picture(app, page, inner, FIT, 0, frame.buffer_mut(), thumb_rows);
    }
}

fn external(st: &mut State, app: &mut App, frame: &mut Frame, area: Rect) {
    let theme = app.theme.clone();
    fill(frame, area, theme.bg);
    if area.height < 6 {
        return;
    }
    let hnote = &HNOTES[st.hnote];
    header(app, frame.buffer_mut(), area, hnote.title, &format!("{} pages", hnote.pages.len()));
    let buffer = frame.buffer_mut();
    for (index, &page) in hnote.pages.iter().enumerate() {
        let y = area.y + 2 + index as u16;
        if y >= area.bottom() {
            break;
        }
        let selected = index == st.page;
        let style = if selected {
            Style::new().fg(theme.text).bg(theme.hover)
        } else {
            Style::new().fg(theme.text).bg(theme.bg)
        };
        let text = format!(
            "  page {} · {}×{} png · {}",
            index + 1,
            PAGE_SIZE.0,
            PAGE_SIZE.1,
            sample::page_rel(page)
        );
        buffer.set_style(Rect { x: area.x + 2, y, width: area.width.saturating_sub(4), height: 1 }, style);
        say(buffer, Rect { x: area.x + 2, y, width: area.width.saturating_sub(20), height: 1 }, &text, style);
        if selected && area.width > 30 {
            buffer.set_string(
                area.right() - 22,
                y,
                "o  open in preview ↗",
                Style::new().fg(theme.accent).bg(theme.hover),
            );
        }
    }
    let mut y = area.y + 3 + hnote.pages.len() as u16;
    let lines = [
        "the page opens in the system's image viewer (macos: open → preview.app), where",
        "pinch, zoom and full screen come for free. nothing is drawn in the terminal.",
        "",
        "recorded instead of run (the gallery never opens anything):",
    ];
    for line in lines {
        if y >= area.bottom() {
            return;
        }
        say(
            buffer,
            Rect { x: area.x + 2, y, width: area.width.saturating_sub(4), height: 1 },
            line,
            Style::new().fg(theme.muted).bg(theme.bg),
        );
        y += 1;
    }
    for line in st.opened.iter().rev().take(6) {
        if y >= area.bottom() {
            return;
        }
        say(
            buffer,
            Rect { x: area.x + 4, y, width: area.width.saturating_sub(6), height: 1 },
            &format!("$ {line}"),
            Style::new().fg(theme.code).bg(theme.panel),
        );
        y += 1;
    }
}

/// Whether pictures can be shown here at all (the gallery's header says so).
pub fn graphics_label(app: &App) -> &'static str {
    match app.attach.graphics {
        Graphics::Off => "images off",
        Graphics::Halfblocks => "half blocks",
        Graphics::Kitty => "kitty pixels",
        Graphics::Iterm2 => "iterm2 pixels",
        Graphics::Sixel => "sixel pixels",
    }
}
