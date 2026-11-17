//! The hnote viewer page (H2; v2 §1.5 "hnote" column, V6) — `HnotePane.svelte` and
//! `PagePreview.svelte`: a header (`‹ hnotes  title`, and `page 2 / 12` on the right), then the
//! pages in a vertical column like ravenh, each its preview PNG (the composite of paper, ruling
//! and ink; on its imported background when the preview is ink only) fitted to the width. View
//! only.
//!
//! A preview is a picture of `attach`: real pixels on kitty, Ghostty, iTerm2, WezTerm and sixel
//! terminals, half-blocks elsewhere (shrunk keeping the ink, `attach/ink.rs`, so writing stays
//! visible, if coarse), a card when images are off.
//!
//! Keys (§1.5): `j k` / `Ctrl-d Ctrl-u` scroll the column, `] [` / `{n}G` / `gg G` go by page,
//! `+ - 0 w` zoom (the column's width; `0` fits a whole page, `w` the width), `yy` copies the
//! page's picture, `Space` shows every page in Quick Look (arrow keys page through), `o` opens
//! the page in the default app, `F` shows the cached PNG in Finder, Enter / `p` the page in the
//! attachment viewer (zoom and pan past the width), `r` fetches it again, `q` / `Esc` back.

use crossterm::event::{KeyModifiers, MouseButton, MouseEvent, MouseEventKind};
use ratatui::Frame;
use ratatui::layout::{Position, Rect};
use ratatui::style::{Modifier, Style};
use ratatui::widgets::Block;
use raven_core::attachments::Kind;
use raven_net::remote::HnotePage;
use unicode_width::UnicodeWidthStr;

use super::Preview;
use crate::app::App;
use crate::attach::embed::draw_picture;
use crate::attach::worker::{FilesRequest, Info, PictureKey};
use crate::event::Command;
use crate::keymap::Context;
use crate::screens::{HNOTE, ScreenSpec, fit, no_text};

pub const SCREEN: ScreenSpec =
    ScreenSpec { id: HNOTE, context: Some(Context::Hnote), render, mouse, text: no_text };
pub const SELECT: &str = "select a handwritten note";
pub const SELECT_HINT: &str = "handwritten notes are written on your ipad and shown here.";
pub const NO_DRAWING: &str = "no drawing yet";
pub const NO_DRAWING_HINT: &str = "open this note on your ipad to add a drawing.";
pub const LOADING_PAGES: &str = "loading pages…";
pub const PAGES_FAILED: &str = "could not load pages.";
pub const INFINITE: &str = "infinite canvas";
/// The way back, on the header.
pub const BACK: &str = "‹ hnotes";
/// What a page is assumed to measure before its size is known (US Letter, as ravenh draws).
const LETTER: (u32, u32) = (612, 792);
const SCROLL_ROWS: u16 = 2;
const KEY_ZOOM: f64 = 1.25;
const MIN_ZOOM: f64 = 0.2;

/// How wide the column of pages is.
#[derive(Clone, Copy, Debug, Default, PartialEq)]
pub enum Zoom {
    /// The page's width (less a cell each side): what it opens at.
    #[default]
    Width,
    /// Each page as large as lets the whole of it show (`0`).
    Page,
    /// This share of the width (`+` / `-`), at most 1: wider is the attachment viewer's job.
    Scale(f64),
}

/// Something a press can land on.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Hit {
    TryAgain,
    Retry(String),
}

/// One page as the column lays it out.
#[derive(Clone, Debug, PartialEq, Eq)]
struct PageBlock {
    page: HnotePage,
    label: String,
    /// The first row of the block, in rows of the whole column.
    top: u16,
    /// Rows the picture (or the placeholder) takes, then one caption row, then one blank row.
    body: u16,
    state: Shown,
}

#[derive(Clone, Debug, PartialEq, Eq)]
enum Shown {
    NoPreview,
    Loading,
    Failed,
    Picture { src: std::sync::Arc<str>, cols: u16 },
}

/// The hnote page is the page on top.
pub fn is_drawn(app: &App) -> bool {
    app.layout().content == HNOTE
}

fn page_label(app: &App, id: &str, page: &HnotePage) -> String {
    if app.hnotes.find(id).is_some_and(raven_net::remote::Hnote::is_infinite) {
        INFINITE.to_owned()
    } else {
        format!("page {}", page.position + 1)
    }
}

/// The body of the page: under the header and its rule.
fn body_area(area: Rect) -> Rect {
    Rect { y: area.y + 2, height: area.height.saturating_sub(2), ..area }
}

/// The pages of the shown note as blocks of rows, for a column `width` cells wide and a view
/// `height` rows tall.
fn blocks(app: &mut App, id: &str, width: u16, height: u16) -> Vec<PageBlock> {
    let Some(Ok(pages)) = app.hnotes.pages.get(id).cloned() else { return Vec::new() };
    let cell = app.attach.cell;
    let zoom = app.hnotes.pane.as_ref().map(|pane| pane.zoom).unwrap_or_default();
    let full = width.saturating_sub(2).max(1);
    let mut top = 0u16;
    let mut out = Vec::new();
    for page in pages {
        let label = page_label(app, id, &page);
        let state = match super::page_source(app, id, &page) {
            None => Shown::NoPreview,
            Some(Preview::Loading) => Shown::Loading,
            Some(Preview::Failed(_)) => Shown::Failed,
            Some(Preview::Ready(src)) => Shown::Picture { src: src.into(), cols: full },
        };
        let size = |app: &mut App, src: &std::sync::Arc<str>| match app.attach.info_of(src) {
            Some(Ok(Info::Image { width, height })) => Some((*width, *height)),
            Some(Err(_)) => None,
            _ => Some(LETTER),
        };
        let (state, body) = match state {
            Shown::Picture { src, .. } => match size(app, &src) {
                None => (Shown::Picture { src, cols: full }, 2),
                Some((w, h)) => {
                    let rows_at = |cols: u16| {
                        let rows = u64::from(cols) * u64::from(cell.0) * u64::from(h)
                            / (u64::from(w.max(1)) * u64::from(cell.1.max(1))).max(1);
                        rows.clamp(1, 2000) as u16
                    };
                    let cols = match zoom {
                        Zoom::Width => full,
                        Zoom::Scale(scale) => {
                            ((f64::from(full) * scale).round() as u16).clamp(4.min(full), full)
                        }
                        // As wide as lets the page's height fit the view (less its caption).
                        Zoom::Page => {
                            let room = u64::from(height.saturating_sub(2).max(1)) * u64::from(cell.1);
                            let cols = room * u64::from(w) / (u64::from(h.max(1)) * u64::from(cell.0.max(1)));
                            (cols as u16).clamp(4.min(full), full)
                        }
                    };
                    (Shown::Picture { src, cols }, rows_at(cols))
                }
            },
            Shown::Failed => (Shown::Failed, 2),
            other => (other, 1),
        };
        out.push(PageBlock { page, label, top, body, state });
        top = top.saturating_add(body + 2);
    }
    out
}

/// The picture key a page's preview is drawn with.
fn key(app: &App, src: &std::sync::Arc<str>, cols: u16, rows: u16) -> PictureKey {
    app.attach.key(src.clone(), cols, rows)
}

fn shown_blocks(app: &mut App) -> Option<(String, Vec<PageBlock>)> {
    let id = super::shown_id(app)?;
    let body = body_area(app.layout().page);
    let blocks = blocks(app, &id, body.width, body.height);
    Some((id, blocks))
}

/// The page the keyboard acts on: the one at the top of the view.
fn focused_block(app: &mut App) -> Option<PageBlock> {
    let (_, blocks) = shown_blocks(app)?;
    let scroll = app.hnotes.pane.as_ref().map_or(0, |pane| pane.scroll);
    blocks.iter().rev().find(|block| block.top <= scroll).or(blocks.first()).cloned()
}

/// The status row's hints on this page (`screens/rows.rs`).
pub fn hints(app: &App) -> Vec<String> {
    let items: &[&str] = if app.attach.quick_look_open {
        &["␣ close quick look", "q back"]
    } else {
        &["j/k scroll", "]/[ page", "+/- zoom", "␣ ql", "⏎ view", "o open", "q back"]
    };
    items.iter().map(|item| (*item).to_owned()).collect()
}

fn render(app: &mut App, frame: &mut Frame, area: Rect) {
    let theme = app.theme.clone();
    let base = Style::new().fg(theme.text).bg(theme.bg);
    let quiet = base.fg(theme.muted);
    frame.render_widget(Block::new().style(base), area);
    if area.width < 4 || area.height < 3 {
        return;
    }
    let Some(id) = super::shown_id(app) else {
        let y = area.y + area.height / 3;
        let center = |text: &str| area.x + (area.width.saturating_sub(text.width() as u16)) / 2;
        let buffer = frame.buffer_mut();
        buffer.set_stringn(
            center(SELECT),
            y,
            SELECT,
            usize::from(area.width),
            base.add_modifier(Modifier::BOLD),
        );
        buffer.set_stringn(center(SELECT_HINT), y + 2, SELECT_HINT, usize::from(area.width), quiet);
        return;
    };
    let focused = app.focus == HNOTE;
    let mut hits: Vec<(Rect, Hit)> = Vec::new();
    let body = body_area(area);
    let center = |text: &str, within: Rect| within.x + within.width.saturating_sub(text.width() as u16) / 2;
    let mut right = String::new();
    match app.hnotes.pages.get(&id).cloned() {
        None => {
            frame.buffer_mut().set_string(body.x + 1, body.y + 1, LOADING_PAGES, quiet);
        }
        Some(Err(error)) => {
            let why = if error.token_rejected {
                "api token rejected · check settings".to_owned()
            } else {
                format!("{PAGES_FAILED} {}", error.message)
            };
            let buffer = frame.buffer_mut();
            buffer.set_stringn(
                body.x + 1,
                body.y + 1,
                &why,
                usize::from(body.width - 2),
                base.fg(theme.danger),
            );
            let again = format!("[ {} ]", "try again");
            buffer.set_string(body.x + 1, body.y + 3, &again, base.bg(theme.hover));
            hits.push((
                Rect { x: body.x + 1, y: body.y + 3, width: again.width() as u16, height: 1 },
                Hit::TryAgain,
            ));
        }
        Some(Ok(pages)) if pages.is_empty() => {
            let y = body.y + body.height / 3;
            let buffer = frame.buffer_mut();
            buffer.set_string(center(NO_DRAWING, body), y, NO_DRAWING, base.add_modifier(Modifier::BOLD));
            buffer.set_stringn(
                center(NO_DRAWING_HINT, body),
                y + 2,
                NO_DRAWING_HINT,
                usize::from(body.width),
                quiet,
            );
        }
        Some(Ok(pages)) => {
            let blocks = blocks(app, &id, body.width, body.height);
            let total = blocks.last().map_or(0, |block| block.top + block.body + 1);
            let scroll = {
                let pane = app.hnotes.pane.get_or_insert_with(Default::default);
                pane.scroll = pane.scroll.min(total.saturating_sub(body.height));
                pane.scroll
            };
            let top_index = blocks.iter().rposition(|block| block.top <= scroll).unwrap_or(0);
            let infinite = app.hnotes.find(&id).is_some_and(raven_net::remote::Hnote::is_infinite);
            right = if infinite {
                INFINITE.to_owned()
            } else {
                format!("page {} / {}", top_index + 1, pages.len())
            };
            for (index, block) in blocks.iter().enumerate() {
                let first = block.top;
                let end = block.top + block.body + 1;
                if end <= scroll || first >= scroll + body.height {
                    continue;
                }
                // Where row `r` of the block lands on screen, if it does.
                let at =
                    |r: u16| (first + r).checked_sub(scroll).filter(|y| *y < body.height).map(|y| body.y + y);
                let caption_style =
                    if focused && index == top_index { quiet.fg(theme.accent) } else { quiet };
                match &block.state {
                    Shown::NoPreview => {
                        if let Some(y) = at(0) {
                            let text = format!("{} — no preview yet", block.label);
                            frame.buffer_mut().set_string(center(&text, body), y, text, quiet);
                        }
                    }
                    Shown::Loading => {
                        if let Some(y) = at(0) {
                            let text = format!("{} — loading…", block.label);
                            frame.buffer_mut().set_string(center(&text, body), y, text, quiet);
                        }
                    }
                    Shown::Failed => failed(frame, &mut hits, block, body, &at, base, quiet, theme.hover),
                    Shown::Picture { src, cols } => {
                        let key = key(app, src, *cols, block.body);
                        let broken = matches!(app.attach.picture_of(&key), Some(Err(_)))
                            || matches!(app.attach.info.get(src), Some(Err(_)));
                        if broken {
                            failed(frame, &mut hits, block, body, &at, base, quiet, theme.hover);
                        } else {
                            let skip = scroll.saturating_sub(first).min(block.body);
                            let visible =
                                (first + block.body).saturating_sub(scroll.max(first)).min(body.height);
                            if visible > 0 {
                                let y = body.y + first.saturating_sub(scroll);
                                let x = body.x + body.width.saturating_sub(*cols) / 2;
                                let shown = Rect { x, y, width: *cols, height: visible };
                                draw_picture(&mut app.attach, &key, shown, skip, frame.buffer_mut(), quiet);
                            }
                        }
                    }
                }
                if let Some(y) = at(block.body) {
                    frame.buffer_mut().set_string(center(&block.label, body), y, &block.label, caption_style);
                }
            }
        }
    }
    // The header: the way back and the note's name; where in the column on the right.
    let title = super::title(app, &id);
    let buffer = frame.buffer_mut();
    buffer.set_string(area.x + 1, area.y, BACK, base.fg(theme.accent));
    let x = area.x + 3 + BACK.width() as u16;
    let room = usize::from(area.right().saturating_sub(x + right.width() as u16 + 2));
    buffer.set_stringn(x, area.y, fit(&title, room), room, base.add_modifier(Modifier::BOLD));
    if usize::from(area.width) > right.width() + 2 {
        buffer.set_string(area.right() - 1 - right.width() as u16, area.y, &right, quiet);
    }
    buffer.set_string(area.x, area.y + 1, "─".repeat(usize::from(area.width)), base.fg(theme.border));
    if let Some(pane) = &mut app.hnotes.pane {
        pane.hits = hits;
    }
}

#[allow(clippy::too_many_arguments)]
fn failed(
    frame: &mut Frame,
    hits: &mut Vec<(Rect, Hit)>,
    block: &PageBlock,
    body: Rect,
    at: &dyn Fn(u16) -> Option<u16>,
    base: Style,
    quiet: Style,
    hover: ratatui::style::Color,
) {
    let center = |text: &str| body.x + body.width.saturating_sub(text.width() as u16) / 2;
    if let Some(y) = at(0) {
        let text = format!("{} — preview could not load", block.label);
        frame.buffer_mut().set_string(center(&text), y, text, quiet);
    }
    if let Some(y) = at(1) {
        let button = format!("[ retry {} ]", block.label);
        let x = center(&button);
        frame.buffer_mut().set_string(x, y, &button, base.bg(hover));
        hits.push((
            Rect { x, y, width: button.width() as u16, height: 1 },
            Hit::Retry(block.page.id.clone()),
        ));
    }
}

// --- keys and the pointer ----------------------------------------------------------------------

/// Scrolls the column of pages by `rows` (negative is up).
pub fn scroll(app: &mut App, rows: i32) -> Vec<Command> {
    if let Some(pane) = &mut app.hnotes.pane {
        pane.scroll = pane.scroll.saturating_add_signed(rows.clamp(i16::MIN.into(), i16::MAX.into()) as i16);
    }
    Vec::new()
}

pub fn scroll_down(app: &mut App) -> Vec<Command> {
    scroll(app, i32::from(SCROLL_ROWS))
}

pub fn scroll_up(app: &mut App) -> Vec<Command> {
    scroll(app, -i32::from(SCROLL_ROWS))
}

/// `Ctrl-d` / `Ctrl-u`: half a screen.
pub fn half_screen(app: &mut App, down: bool) -> Vec<Command> {
    let rows = i32::from(body_area(app.layout().page).height / 2).max(1);
    scroll(app, if down { rows } else { -rows })
}

fn tops(app: &mut App) -> Vec<u16> {
    shown_blocks(app).map(|(_, blocks)| blocks.iter().map(|block| block.top).collect()).unwrap_or_default()
}

/// `]` / `[`, PageDown / PageUp: the next or previous page comes to the top.
pub fn page(app: &mut App, by: i32) -> Vec<Command> {
    let count = app.take_count().unwrap_or(1) as i32;
    let tops = tops(app);
    let Some(pane) = &mut app.hnotes.pane else { return Vec::new() };
    let now = tops.iter().rposition(|top| *top <= pane.scroll).unwrap_or(0) as i32;
    let to = (now + by * count).clamp(0, tops.len().saturating_sub(1) as i32) as usize;
    if let Some(top) = tops.get(to) {
        pane.scroll = *top;
    }
    Vec::new()
}

fn page_number(app: &mut App, number: usize) -> Vec<Command> {
    let tops = tops(app);
    if let (Some(pane), Some(top)) =
        (&mut app.hnotes.pane, tops.get(number.saturating_sub(1).min(tops.len().saturating_sub(1))))
    {
        pane.scroll = *top;
    }
    Vec::new()
}

/// `{n}G`: page n; `G`: the last page.
pub fn go(app: &mut App) -> Vec<Command> {
    match app.take_count() {
        Some(number) => page_number(app, number),
        None => end(app),
    }
}

/// `gg`, Home: the first page (`{n}gg`: page n).
pub fn home(app: &mut App) -> Vec<Command> {
    match app.take_count() {
        Some(number) => page_number(app, number),
        None => {
            if let Some(pane) = &mut app.hnotes.pane {
                pane.scroll = 0;
            }
            Vec::new()
        }
    }
}

pub fn end(app: &mut App) -> Vec<Command> {
    scroll(app, i32::from(i16::MAX))
}

/// Keeps the page at the top of the view at the top after the column's width changed.
fn rezoom(app: &mut App, zoom: Zoom) -> Vec<Command> {
    let before = tops(app);
    let Some(pane) = &mut app.hnotes.pane else { return Vec::new() };
    let index = before.iter().rposition(|top| *top <= pane.scroll).unwrap_or(0);
    pane.zoom = zoom;
    let after = tops(app);
    if let (Some(pane), Some(top)) = (&mut app.hnotes.pane, after.get(index)) {
        pane.scroll = *top;
    }
    Vec::new()
}

/// `+` / `-`: the column wider or narrower (at most the page's width).
pub fn zoom(app: &mut App, factor: f64) -> Vec<Command> {
    let now = match app.hnotes.pane.as_ref().map(|pane| pane.zoom) {
        Some(Zoom::Scale(scale)) => scale,
        _ => 1.0,
    };
    let scale = (now * factor).clamp(MIN_ZOOM, 1.0);
    rezoom(app, if scale >= 1.0 { Zoom::Width } else { Zoom::Scale(scale) })
}

pub fn zoom_in(app: &mut App) -> Vec<Command> {
    zoom(app, KEY_ZOOM)
}

pub fn zoom_out(app: &mut App) -> Vec<Command> {
    zoom(app, 1.0 / KEY_ZOOM)
}

pub fn fit_page(app: &mut App) -> Vec<Command> {
    rezoom(app, Zoom::Page)
}

pub fn fit_width(app: &mut App) -> Vec<Command> {
    rezoom(app, Zoom::Width)
}

/// `r`: the page at the top is fetched again, whatever became of it.
pub fn retry(app: &mut App) -> Vec<Command> {
    let (Some(id), Some(block)) = (super::shown_id(app), focused_block(app)) else { return Vec::new() };
    super::retry(app, &id, &block.page.id)
}

/// Enter: the page at the top in the attachment viewer (zoom, pan).
pub fn view(app: &mut App) -> Vec<Command> {
    let Some(block) = focused_block(app) else { return Vec::new() };
    match block.state {
        Shown::Picture { src, .. } => crate::attach::viewer::open(app, src, block.label, Kind::Image, None),
        _ => Vec::new(),
    }
}

/// The picture of the page at the top, as `FilesRequest`s want it.
fn focused_source(app: &mut App) -> Option<std::sync::Arc<str>> {
    match focused_block(app)?.state {
        Shown::Picture { src, .. } => Some(src),
        _ => None,
    }
}

/// `o`: the page at the top in the system's image viewer.
pub fn open_externally(app: &mut App) -> Vec<Command> {
    focused_source(app).map(|src| vec![Command::Files(FilesRequest::Open { src })]).unwrap_or_default()
}

/// `F`: the page's cached PNG in Finder.
pub fn reveal(app: &mut App) -> Vec<Command> {
    focused_source(app).map(|src| vec![Command::Files(FilesRequest::Reveal { src })]).unwrap_or_default()
}

/// `yy`: the page's picture on the clipboard.
pub fn copy_picture(app: &mut App) -> Vec<Command> {
    focused_source(app).map(|src| vec![Command::Files(FilesRequest::CopyImage { src })]).unwrap_or_default()
}

/// `Space`: every page in one Quick Look window, or closes it.
pub fn quick_look(app: &mut App) -> Vec<Command> {
    match super::shown_id(app) {
        Some(id) => super::quick_look(app, &id),
        None => Vec::new(),
    }
}

/// `q` / `Esc`: closes Quick Look first, then goes back.
pub fn back(app: &mut App) -> Vec<Command> {
    if app.attach.quick_look_open {
        return crate::attach::close_quick_look(app);
    }
    crate::shell::back(app)
}

fn mouse(app: &mut App, event: MouseEvent, area: Rect) -> Vec<Command> {
    let at = Position::new(event.column, event.row);
    let ctrl = event.modifiers.contains(KeyModifiers::CONTROL);
    match event.kind {
        MouseEventKind::ScrollDown if ctrl => zoom_out(app),
        MouseEventKind::ScrollUp if ctrl => zoom_in(app),
        MouseEventKind::ScrollDown => scroll(app, 3),
        MouseEventKind::ScrollUp => scroll(app, -3),
        MouseEventKind::Down(MouseButton::Left) => {
            if super::shown_id(app).is_some() {
                app.set_focus(HNOTE);
            }
            // `‹ hnotes` on the header goes back.
            if event.row == area.y && event.column <= area.x + 1 + BACK.width() as u16 {
                return back(app);
            }
            let hit = app.hnotes.pane.as_ref().and_then(|pane| {
                pane.hits.iter().find(|(rect, _)| rect.contains(at)).map(|(_, hit)| hit.clone())
            });
            match hit {
                Some(Hit::TryAgain) => match app.hnotes.pane.as_mut() {
                    Some(pane) => {
                        pane.next_refresh = Some(0);
                        Vec::new()
                    }
                    None => Vec::new(),
                },
                Some(Hit::Retry(page)) => match super::shown_id(app) {
                    Some(id) => super::retry(app, &id, &page),
                    None => Vec::new(),
                },
                None => Vec::new(),
            }
        }
        _ => Vec::new(),
    }
}
