//! A handwritten note in the main pane (H2) — `HnotePane.svelte` and `PagePreview.svelte`:
//! the title row with "link…", the page previews in position order (one canvas for an
//! infinite note), and the status row ("2 pages", "3 handwritten notes"). With no handwritten
//! tab open the handwritten view shows "select a handwritten note".
//!
//! A preview is a picture of phase 8's: real pixels on kitty, iTerm2 and sixel terminals, half
//! blocks elsewhere (shrunk keeping the ink, `attach/ink.rs`, so writing stays visible, if
//! coarse), a card when images are off. Enter or `p` previews the page full-screen in the
//! attachment viewer (zoom and pan, phase 8), `o` opens a .png copy of it in the system's
//! image viewer, `r` fetches it again ("retry page N"), `l` is "link…"; the note menu (Alt-M,
//! ⋯) has the same.

use crossterm::event::{MouseButton, MouseEvent, MouseEventKind};
use ratatui::Frame;
use ratatui::layout::{Position, Rect};
use ratatui::style::{Modifier, Style};
use ratatui::widgets::Block;
use raven_core::attachments::Kind;
use raven_net::remote::HnotePage;
use unicode_width::UnicodeWidthStr;

use super::{PREVIEW_SOURCE, Preview, Section, preview_stem};
use crate::app::App;
use crate::attach::embed::draw_picture;
use crate::attach::worker::{FilesRequest, Info, PictureKey, ZOOM_ONE};
use crate::event::Command;
use crate::keymap::Context;
use crate::screens::{EXPLORER, HNOTE, HNOTE_SEARCH, ScreenSpec, fit, no_mouse, no_text};
use crate::shell::View;

pub const SCREEN: ScreenSpec =
    ScreenSpec { id: HNOTE, context: Some(Context::Hnote), render, mouse, text: no_text };
/// The list's search field: drawn by the list, a screen of its own for the keyboard.
pub const SEARCH: ScreenSpec = ScreenSpec {
    id: HNOTE_SEARCH,
    context: Some(Context::HnoteSearch),
    render: |_, _, _| {},
    mouse: no_mouse,
    text: super::list::type_text,
};

pub const SELECT: &str = "select a handwritten note";
pub const SELECT_HINT: &str = "handwritten notes are written on your ipad and shown here.";
pub const NO_DRAWING: &str = "no drawing yet";
pub const NO_DRAWING_HINT: &str = "open this note on your ipad to add a drawing.";
pub const LOADING_PAGES: &str = "loading pages…";
pub const PAGES_FAILED: &str = "could not load pages.";
pub const LINK: &str = "link...";
pub const INFINITE: &str = "infinite canvas";
/// The status row's hint where a page has a picture.
pub const PREVIEW_HINT: &str = "p preview · o open externally";
/// The widest a page is drawn, in pixels (`max-width: 820px`).
const MAX_PAGE_PX: u32 = 820;
/// What a page is assumed to measure before its size is known (US Letter, as ravenh draws).
const LETTER: (u32, u32) = (612, 792);
const SCROLL_ROWS: u16 = 2;

/// Something a press can land on.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Hit {
    Link,
    TryAgain,
    Retry(String),
}

/// One page as the pane lays it out.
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

/// The handwritten pane is what the main pane shows: a handwritten tab is active, or the
/// handwritten view has no tab of its own to show.
pub fn is_drawn(app: &App) -> bool {
    app.layout().content == HNOTE
}

/// Whether the main pane shows the handwritten pane (the layout asks).
pub fn wanted(app: &App) -> bool {
    super::shown_id(app).is_some()
        || (app.shell.view == View::Hnotes && app.note.is_none() && !crate::graph::is_shown(app))
}

fn page_label(app: &App, id: &str, page: &HnotePage) -> String {
    if app.hnotes.find(id).is_some_and(raven_net::remote::Hnote::is_infinite) {
        INFINITE.to_owned()
    } else {
        format!("page {}", page.position + 1)
    }
}

/// The pages of the shown note as blocks of rows, for a column `width` cells wide.
fn blocks(app: &mut App, id: &str, width: u16) -> Vec<PageBlock> {
    let Some(Ok(pages)) = app.hnotes.pages.get(id).cloned() else { return Vec::new() };
    let cell = app.attach.cell;
    let cols = width.saturating_sub(2).min((MAX_PAGE_PX / u32::from(cell.0.max(1))) as u16).max(1);
    let mut top = 0u16;
    let mut out = Vec::new();
    for page in pages {
        let label = page_label(app, id, &page);
        let attempt = app.hnotes.attempts.get(&page.id).copied().unwrap_or(0);
        let state = match preview_stem(id, &page, attempt).map(|stem| app.hnotes.previews.get(&stem).cloned())
        {
            None => Shown::NoPreview,
            Some(None | Some(Preview::Loading)) => Shown::Loading,
            Some(Some(Preview::Failed(_))) => Shown::Failed,
            Some(Some(Preview::Ready(rel))) => {
                let src: std::sync::Arc<str> = format!("{PREVIEW_SOURCE}{rel}").into();
                Shown::Picture { src, cols }
            }
        };
        let body = match &state {
            Shown::Picture { src, cols } => {
                let (w, h) = match app.attach.info_of(src) {
                    Some(Ok(Info::Image { width, height })) => (*width, *height),
                    Some(Err(_)) => (0, 0),
                    _ => LETTER,
                };
                if w == 0 {
                    2
                } else {
                    let rows = u64::from(*cols) * u64::from(cell.0) * u64::from(h)
                        / (u64::from(w) * u64::from(cell.1.max(1))).max(1);
                    rows.clamp(1, 2000) as u16
                }
            }
            Shown::Failed => 2,
            Shown::NoPreview | Shown::Loading => 1,
        };
        out.push(PageBlock { page, label, top, body, state });
        top = top.saturating_add(body + 2);
    }
    out
}

/// The picture key a page's preview is drawn with.
fn key(app: &App, src: &std::sync::Arc<str>, cols: u16, rows: u16) -> PictureKey {
    PictureKey {
        src: src.clone(),
        cols,
        rows,
        zoom: ZOOM_ONE,
        centre: (500, 500),
        graphics: app.attach.graphics,
        cell: app.attach.cell,
    }
}

/// The page the keyboard acts on: the one at the top of the pane.
fn focused_block(app: &mut App) -> Option<PageBlock> {
    let id = super::shown_id(app)?;
    let width = app.layout().note.width;
    let scroll = app.hnotes.pane.as_ref().map_or(0, |pane| pane.scroll);
    let blocks = blocks(app, &id, width);
    blocks.iter().rev().find(|block| block.top <= scroll).or(blocks.first()).cloned()
}

fn body_area(area: Rect) -> Rect {
    Rect { y: area.y + 1, height: area.height.saturating_sub(2), ..area }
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
    // The title row: the note's name, and "link…" at the right.
    let title = super::title(app, &id);
    let link = format!(" {LINK} ");
    let link_x = area.right().saturating_sub(link.width() as u16 + 1);
    {
        let buffer = frame.buffer_mut();
        let room = usize::from(link_x.saturating_sub(area.x + 2));
        buffer.set_stringn(area.x + 1, area.y, fit(&title, room), room, base.add_modifier(Modifier::BOLD));
        buffer.set_string(link_x, area.y, &link, base.fg(theme.accent).bg(theme.hover));
    }
    hits.push((Rect { x: link_x, y: area.y, width: link.width() as u16, height: 1 }, Hit::Link));

    let body = body_area(area);
    let status = Rect { y: area.bottom() - 1, height: 1, ..area };
    let center = |text: &str, within: Rect| within.x + within.width.saturating_sub(text.width() as u16) / 2;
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
            let again = format!("[ {} ]", crate::screens::explorer::TRY_AGAIN);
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
        Some(Ok(_)) => {
            let blocks = blocks(app, &id, body.width);
            let total = blocks.last().map_or(0, |block| block.top + block.body + 1);
            let scroll = {
                let pane = app.hnotes.pane.get_or_insert_with(Default::default);
                pane.scroll = pane.scroll.min(total.saturating_sub(body.height));
                pane.scroll
            };
            let top_block =
                blocks.iter().rev().find(|block| block.top <= scroll).map(|block| block.page.id.clone());
            for block in &blocks {
                let first = block.top;
                let end = block.top + block.body + 1;
                if end <= scroll || first >= scroll + body.height {
                    continue;
                }
                // Where row `r` of the block lands on screen, if it does.
                let at =
                    |r: u16| (first + r).checked_sub(scroll).filter(|y| *y < body.height).map(|y| body.y + y);
                let caption_style = if focused && top_block.as_deref() == Some(block.page.id.as_str()) {
                    quiet.fg(theme.accent)
                } else {
                    quiet
                };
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
    // The status row (`knowledge-status`).
    let mut parts = Vec::new();
    if let Some(Ok(pages)) = app.hnotes.pages.get(&id) {
        let infinite = app.hnotes.find(&id).is_some_and(raven_net::remote::Hnote::is_infinite);
        parts.push(if infinite {
            INFINITE.to_owned()
        } else {
            format!("{} {}", pages.len(), if pages.len() == 1 { "page" } else { "pages" })
        });
    }
    if app.hnotes.loaded() {
        let count = app.hnotes.listed().len();
        parts.push(format!("{count} handwritten {}", if count == 1 { "note" } else { "notes" }));
    }
    // The way to a bigger picture than the column allows (the page's preview or the system's
    // image viewer), where there is a picture.
    let pictured = matches!(app.hnotes.pages.get(&id), Some(Ok(pages)) if pages.iter().any(|page| page.shown_url().is_some()));
    if pictured {
        parts.push(PREVIEW_HINT.to_owned());
    }
    let line = parts.join("  ·  ");
    frame.buffer_mut().set_stringn(
        status.x + 1,
        status.y,
        line,
        usize::from(status.width.saturating_sub(2)),
        quiet,
    );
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

/// PageDown / PageUp: the next or previous page comes to the top.
pub fn page(app: &mut App, by: i32) -> Vec<Command> {
    let Some(id) = super::shown_id(app) else { return Vec::new() };
    let width = app.layout().note.width;
    let tops: Vec<u16> = blocks(app, &id, width).iter().map(|block| block.top).collect();
    let Some(pane) = &mut app.hnotes.pane else { return Vec::new() };
    let now = tops.iter().rposition(|top| *top <= pane.scroll).unwrap_or(0) as i32;
    let to = (now + by).clamp(0, tops.len().saturating_sub(1) as i32) as usize;
    if let Some(top) = tops.get(to) {
        pane.scroll = *top;
    }
    Vec::new()
}

pub fn home(app: &mut App) -> Vec<Command> {
    if let Some(pane) = &mut app.hnotes.pane {
        pane.scroll = 0;
    }
    Vec::new()
}

pub fn end(app: &mut App) -> Vec<Command> {
    scroll(app, i32::from(i16::MAX))
}

/// "link…": the link picker on this handwritten note.
pub fn link(app: &mut App) -> Vec<Command> {
    match super::shown_id(app) {
        Some(id) => crate::links::open(app, "hnote", &id),
        None => Vec::new(),
    }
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

/// `o`: the page at the top in the system's image viewer.
pub fn open_externally(app: &mut App) -> Vec<Command> {
    let Some(block) = focused_block(app) else { return Vec::new() };
    match block.state {
        Shown::Picture { src, .. } => vec![Command::Files(FilesRequest::Open { src })],
        _ => Vec::new(),
    }
}

/// Esc: the keyboard goes back to the list.
pub fn leave(app: &mut App) -> Vec<Command> {
    if app.layout().explorer.is_some() {
        if app.shell.view == View::Hnotes && app.hnotes.section == Section::Search {
            app.set_focus(HNOTE_SEARCH);
        } else {
            app.set_focus(EXPLORER);
        }
    }
    Vec::new()
}

fn mouse(app: &mut App, event: MouseEvent, _area: Rect) -> Vec<Command> {
    let at = Position::new(event.column, event.row);
    match event.kind {
        MouseEventKind::ScrollDown => scroll(app, 3),
        MouseEventKind::ScrollUp => scroll(app, -3),
        MouseEventKind::Down(MouseButton::Left) => {
            if super::shown_id(app).is_some() {
                app.set_focus(HNOTE);
            }
            let hit = app.hnotes.pane.as_ref().and_then(|pane| {
                pane.hits.iter().find(|(rect, _)| rect.contains(at)).map(|(_, hit)| hit.clone())
            });
            match hit {
                Some(Hit::Link) => link(app),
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
