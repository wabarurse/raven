//! The viewer (M7, M8, M9, W14): an attachment over the whole terminal. A picture can be
//! zoomed and panned, copied, saved and opened in the system viewer (the desktop's lightbox).
//! A PDF is read as text — a page at a time, with a line cursor to select with, find, the
//! outline, "copy link to page or selection" and "copy quote with link" (`pdfReader.ts`). A
//! video is its card: terminals do not play video, `o` opens the system player.
//!
//! The text of a PDF comes from the files thread once (`Info::Pdf`); turning pages, finding
//! and selecting are done on what is already in memory.

use std::sync::Arc;

use crossterm::event::{MouseButton, MouseEvent, MouseEventKind};
use ratatui::Frame;
use ratatui::layout::{Alignment, Rect};
use ratatui::style::{Modifier, Style};
use ratatui::text::Line;
use ratatui::widgets::{Block, Borders, Clear, Widget};
use ratatui_image::sliced::{SignedPosition, SlicedImage};
use raven_core::attachments::{
    Kind, Position, UNAVAILABLE, attachment_link, quote_with_link, stable_file_url,
};
use unicode_width::UnicodeWidthStr;

use super::dialog::{self, Dialog};
use super::embed::wrapped;
use super::kind_of;
use super::worker::{FilesRequest, Graphics, Info, PdfText, PictureKey, ZOOM_ONE, file_of};
use crate::app::App;
use crate::event::Command;
use crate::keymap::Context;
use crate::screens::{ATTACH_DIALOG, ATTACH_VIEWER, ScreenId, ScreenSpec, fit, no_text};
use crate::shell::toast;

pub const SCREEN: ScreenSpec =
    ScreenSpec { id: ATTACH_VIEWER, context: Some(Context::Viewer), render, mouse, text: no_text };

/// One wheel notch is a gentle ~10% (`imageLightbox.ts`, WAB-198: `exp(0.1)`); a key is 25%.
pub const WHEEL_ZOOM: f64 = 1.105_170_918_075_647_7;
pub const KEY_ZOOM: f64 = 1.25;
pub const MAX_ZOOM: f64 = 8.0;
pub const LOADING: &str = "loading…";
pub const NO_TEXT: &str = "(this page has no text)";
pub const NO_OUTLINE: &str = "this pdf has no outline";
pub const IMAGES_OFF: &str = "images are switched off — o opens it in the system viewer";
pub const VIDEO_CARD: &str = "video — o opens it in the system player";
pub const RETRY_HINT: &str = "r retries";
pub const IMAGE_KEYS: &str = "+/- zoom · arrows pan · 0 fit · c copy image · s save as · o open · esc close";
pub const PDF_KEYS: &str = "←/→ page · ↑/↓ line · v select · y copy link · q copy quote · / find · t outline · s save · o open · esc close";
pub const VIDEO_KEYS: &str = "o open in the system player · s save as · esc close";
const WHEEL_LINES: i32 = 3;
/// The widest the text of a page is drawn.
const TEXT_COLUMNS: u16 = 100;

/// "find in pdf": the pages that hold the text, and which of them is shown.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct Find {
    pub query: String,
    pub pages: Vec<u32>,
    pub at: usize,
}

pub struct Viewer {
    /// The source's key (`worker::source_key`).
    pub src: Arc<str>,
    pub name: String,
    pub kind: Kind,
    pub return_to: ScreenId,
    /// 1 shows the whole picture.
    pub zoom: f64,
    /// The middle of the part shown, in thousandths of the picture.
    pub centre: (u16, u16),
    /// The page of a PDF, from 1.
    pub page: u32,
    /// The line of the page the cursor is on.
    pub line: usize,
    /// Where a selection began: it runs from here to the cursor, in whole lines.
    pub anchor: Option<usize>,
    /// The first row of the page's wrapped text on screen.
    pub top: usize,
    /// The outline is open, with this entry chosen.
    pub outline: Option<usize>,
    pub find: Option<Find>,
    /// The place a link named, applied once the text is here.
    pending: Option<Position>,
    /// The line of each text row on screen and where they are, for the pointer.
    lines_shown: Vec<usize>,
    body: Rect,
}

impl Viewer {
    /// The selected lines, first and last; the cursor's line when nothing is selected.
    pub fn selection(&self) -> (usize, usize) {
        let anchor = self.anchor.unwrap_or(self.line);
        (anchor.min(self.line), anchor.max(self.line))
    }

    fn zoom_key(&self) -> u32 {
        (self.zoom * f64::from(ZOOM_ONE)).round() as u32
    }
}

fn pdf_of(app: &App) -> Option<Arc<PdfText>> {
    let viewer = app.attach.viewer.as_ref()?;
    match app.attach.info.get(&viewer.src)? {
        Ok(Info::Pdf(pdf)) => Some(pdf.clone()),
        _ => None,
    }
}

fn page_text(pdf: &PdfText, page: u32) -> &str {
    pdf.pages.get(page.saturating_sub(1) as usize).map(String::as_str).unwrap_or_default()
}

pub fn open(
    app: &mut App,
    src: Arc<str>,
    name: String,
    kind: Kind,
    position: Option<Position>,
) -> Vec<Command> {
    let return_to = match &app.attach.viewer {
        Some(viewer) => viewer.return_to,
        None if app.focus == ATTACH_DIALOG => app.attach.dialog_return,
        None => app.focus,
    };
    app.attach.dialog = None;
    app.attach.viewer = Some(Viewer {
        src: src.clone(),
        name,
        kind,
        return_to,
        zoom: 1.0,
        centre: (500, 500),
        page: position.as_ref().map_or(1, |position| position.page.max(1)),
        line: 0,
        anchor: None,
        top: 0,
        outline: None,
        find: None,
        pending: position,
        lines_shown: Vec::new(),
        body: Rect::default(),
    });
    // The viewer page goes on the stack (over the editor, or an hnote's pages).
    crate::shell::push(app, crate::shell::Page::Viewer);
    app.focus = ATTACH_VIEWER;
    info_arrived(app, &src);
    Vec::new()
}

/// Opens a stored file by id (the graph's file nodes).
pub fn open_file(app: &mut App, id: &str) -> Vec<Command> {
    let Some(file) = app.attach.file(id) else { return Vec::new() };
    let (name, kind) = (file.name.clone(), kind_of(file));
    open(app, format!("file:{id}").into(), name, kind, None)
}

fn leave(app: &mut App) {
    if app.attach.viewer.is_none() {
        return;
    }
    if crate::shell::viewer_open(app) {
        // Back: the page under the viewer has the keyboard again (`shell::back` lets go of it).
        let _ = crate::shell::back(app);
    }
    app.attach.viewer = None;
    app.attach.dialog = None;
}

/// Esc: closes the outline, then the search, then the selection, then the viewer.
pub fn close(app: &mut App) -> Vec<Command> {
    let Some(viewer) = &mut app.attach.viewer else { return Vec::new() };
    if viewer.outline.take().is_some() || viewer.find.take().is_some() || viewer.anchor.take().is_some() {
        return Vec::new();
    }
    leave(app);
    Vec::new()
}

/// The UTF-16 offset of byte `at` of `text`: what a JavaScript string index is.
fn utf16_at(text: &str, at: usize) -> u32 {
    text[..at].encode_utf16().count() as u32
}

/// The line that holds UTF-16 offset `at` of a page.
fn line_at(page: &str, at: u32) -> usize {
    let mut seen = 0u32;
    for (index, line) in page.split('\n').enumerate() {
        seen += line.encode_utf16().count() as u32 + 1;
        if at < seen {
            return index;
        }
    }
    page.split('\n').count().saturating_sub(1)
}

/// The text of the lines `first..=last` of a page, and where it starts and ends in UTF-16.
fn selected_text(page: &str, first: usize, last: usize) -> (String, u32, u32) {
    let mut start = 0;
    for line in page.split('\n').take(first) {
        start += line.len() + 1;
    }
    let text = page.split('\n').skip(first).take(last + 1 - first).collect::<Vec<_>>().join("\n");
    let from = utf16_at(page, start.min(page.len()));
    let to = from + text.encode_utf16().count() as u32;
    (text, from, to)
}

/// The files thread reported on `src`: a place a link named is gone to now that the text is here.
pub fn info_arrived(app: &mut App, src: &Arc<str>) {
    let Some(pdf) = pdf_of(app) else { return };
    let Some(viewer) = app.attach.viewer.as_mut().filter(|viewer| &viewer.src == src) else { return };
    let pages = pdf.pages.len().max(1) as u32;
    viewer.page = viewer.page.clamp(1, pages);
    let Some(position) = viewer.pending.take() else { return };
    let page = page_text(&pdf, viewer.page);
    // The text the link carries is looked for first: it holds across apps, whose offsets into
    // a page's text differ with the extractor.
    let found = position
        .text
        .as_deref()
        .filter(|text| !text.is_empty())
        .and_then(|text| page.find(text).map(|at| (utf16_at(page, at), utf16_at(page, at + text.len()))));
    let total = page.encode_utf16().count() as u32;
    let range = found.or(position.selection.filter(|(from, to)| from < to && *to <= total));
    if let Some((from, to)) = range {
        viewer.anchor = Some(line_at(page, from));
        viewer.line = line_at(page, to.saturating_sub(1));
    }
}

/// The arrows: a picture is panned; a PDF turns its page (←/→) and moves its cursor (↑/↓),
/// or its outline's choice while that is open.
pub fn step(app: &mut App, dx: i32, dy: i32) -> Vec<Command> {
    let pdf = pdf_of(app);
    let Some(viewer) = &mut app.attach.viewer else { return Vec::new() };
    match viewer.kind {
        Kind::Image => {
            // A quarter of what is shown.
            let by = (250.0 / viewer.zoom).round() as i32;
            let moved = |at: u16, d: i32| (i32::from(at) + d * by).clamp(0, 1000) as u16;
            if viewer.zoom > 1.0 {
                viewer.centre = (moved(viewer.centre.0, dx), moved(viewer.centre.1, dy));
            }
        }
        Kind::Pdf => {
            let Some(pdf) = pdf else { return Vec::new() };
            if let Some(chosen) = &mut viewer.outline {
                *chosen = chosen.saturating_add_signed(dy as isize).min(pdf.outline.len().saturating_sub(1));
            } else if dy != 0 {
                let lines = page_text(&pdf, viewer.page).split('\n').count();
                viewer.line = viewer.line.saturating_add_signed(dy as isize).min(lines.saturating_sub(1));
            } else if dx != 0 {
                return page(app, dx);
            }
        }
        Kind::Video => {}
    }
    Vec::new()
}

fn go_to(viewer: &mut Viewer, page: u32) {
    if viewer.page != page {
        viewer.page = page;
        viewer.line = 0;
        viewer.anchor = None;
        viewer.top = 0;
    }
}

/// The next or the previous page of a PDF.
pub fn page(app: &mut App, by: i32) -> Vec<Command> {
    let Some(pdf) = pdf_of(app) else { return Vec::new() };
    if let Some(viewer) = &mut app.attach.viewer {
        let pages = pdf.pages.len().max(1) as i64;
        let page = (i64::from(viewer.page) + i64::from(by)).clamp(1, pages) as u32;
        go_to(viewer, page);
    }
    Vec::new()
}

/// Zooms a picture by `factor`; back at 1 it is whole and centred again.
pub fn zoom(app: &mut App, factor: f64) -> Vec<Command> {
    if let Some(viewer) = app.attach.viewer.as_mut().filter(|viewer| viewer.kind == Kind::Image) {
        viewer.zoom = if factor == 0.0 { 1.0 } else { (viewer.zoom * factor).clamp(1.0, MAX_ZOOM) };
        if viewer.zoom <= 1.0 {
            viewer.centre = (500, 500);
        }
    }
    Vec::new()
}

/// `v`: starts a selection at the cursor's line, or drops it.
pub fn select(app: &mut App) -> Vec<Command> {
    if let Some(viewer) = app.attach.viewer.as_mut().filter(|viewer| viewer.kind == Kind::Pdf) {
        viewer.anchor = if viewer.anchor.is_some() { None } else { Some(viewer.line) };
    }
    Vec::new()
}

/// `/`: "find in pdf".
pub fn find(app: &mut App) -> Vec<Command> {
    let Some(viewer) = app.attach.viewer.as_mut().filter(|viewer| viewer.kind == Kind::Pdf) else {
        return Vec::new();
    };
    viewer.outline = None;
    let query = viewer.find.get_or_insert_with(Find::default).query.clone();
    dialog::open(app, Dialog::Find { query });
    Vec::new()
}

fn first_match(page: &str, query: &str) -> Option<usize> {
    let query = query.to_lowercase();
    page.split('\n').position(|line| line.to_lowercase().contains(&query))
}

/// The search text changed: the pages that hold it, and the first of them from the one shown.
pub fn set_query(app: &mut App, query: &str) {
    let Some(pdf) = pdf_of(app) else { return };
    let Some(viewer) = &mut app.attach.viewer else { return };
    let needle = query.to_lowercase();
    let pages: Vec<u32> = if needle.is_empty() {
        Vec::new()
    } else {
        (1..=pdf.pages.len() as u32)
            .filter(|page| page_text(&pdf, *page).to_lowercase().contains(&needle))
            .collect()
    };
    let at = pages.iter().position(|page| *page >= viewer.page).unwrap_or(0);
    if let Some(page) = pages.get(at).copied() {
        go_to(viewer, page);
        viewer.line = first_match(page_text(&pdf, page), query).unwrap_or(0);
    }
    viewer.find = Some(Find { query: query.to_owned(), pages, at });
}

/// Enter in the search: the next page that holds the text.
pub fn find_next(app: &mut App) -> Vec<Command> {
    let Some(pdf) = pdf_of(app) else { return Vec::new() };
    let Some(viewer) = &mut app.attach.viewer else { return Vec::new() };
    let Some(find) = viewer.find.as_mut().filter(|find| !find.pages.is_empty()) else { return Vec::new() };
    find.at = (find.at + 1) % find.pages.len();
    let (page, query) = (find.pages[find.at], find.query.clone());
    go_to(viewer, page);
    viewer.line = first_match(page_text(&pdf, page), &query).unwrap_or(0);
    Vec::new()
}

pub fn close_find(app: &mut App) {
    if let Some(viewer) = &mut app.attach.viewer {
        viewer.find = None;
    }
}

/// `t`: the outline.
pub fn outline(app: &mut App) -> Vec<Command> {
    let Some(pdf) = pdf_of(app) else { return Vec::new() };
    if pdf.outline.is_empty() {
        toast::info(app, NO_OUTLINE);
        return Vec::new();
    }
    if let Some(viewer) = &mut app.attach.viewer {
        viewer.outline = match viewer.outline {
            Some(_) => None,
            // The entry of the page shown, or the one before it.
            None => Some(pdf.outline.iter().rposition(|(_, page, _)| *page <= viewer.page).unwrap_or(0)),
        };
    }
    Vec::new()
}

/// Enter: goes to the outline's chosen entry.
pub fn accept(app: &mut App) -> Vec<Command> {
    let Some(pdf) = pdf_of(app) else { return Vec::new() };
    let Some(viewer) = &mut app.attach.viewer else { return Vec::new() };
    match viewer.outline.take() {
        Some(chosen) => {
            if let Some((_, page, _)) = pdf.outline.get(chosen) {
                let page = (*page).clamp(1, pdf.pages.len().max(1) as u32);
                go_to(viewer, page);
            }
            Vec::new()
        }
        None => find_next(app),
    }
}

/// The link to what the viewer shows: the file, and for a PDF the page and the selection.
fn link(app: &App, with_selection: bool) -> Option<(String, String)> {
    let viewer = app.attach.viewer.as_ref()?;
    let id = file_of(&viewer.src)?;
    let address = stable_file_url(&app.sync.server, id);
    let Some(pdf) = pdf_of(app) else {
        return Some((attachment_link(&address, &viewer.name, None), String::new()));
    };
    let (first, last) = viewer.selection();
    let (text, from, to) = selected_text(page_text(&pdf, viewer.page), first, last);
    let selected = (with_selection || viewer.anchor.is_some()) && !text.trim().is_empty();
    let position = Position {
        page: viewer.page,
        selection: selected.then_some((from, to)),
        text: selected.then(|| text.clone()),
    };
    Some((attachment_link(&address, &viewer.name, Some(&position)), text))
}

/// `y`: "copy link to page or selection".
pub fn copy_link(app: &mut App) -> Vec<Command> {
    match link(app, false) {
        Some((link, _)) => {
            toast::success(app, "link copied");
            vec![Command::Copy(link)]
        }
        None => Vec::new(),
    }
}

/// `q`: "copy quote with link" — the selected lines, or the cursor's line.
pub fn copy_quote(app: &mut App) -> Vec<Command> {
    if pdf_of(app).is_none() {
        return Vec::new();
    }
    match link(app, true) {
        Some((link, text)) if !text.trim().is_empty() => {
            toast::success(app, "quote copied");
            vec![Command::Copy(quote_with_link(&text, &link))]
        }
        _ => {
            toast::info(app, "there is no text on this line");
            Vec::new()
        }
    }
}

pub fn open_external(app: &mut App) -> Vec<Command> {
    let Some(viewer) = &app.attach.viewer else { return Vec::new() };
    vec![Command::Files(FilesRequest::Open { src: viewer.src.clone() })]
}

pub fn save(app: &mut App) -> Vec<Command> {
    let Some(viewer) = &app.attach.viewer else { return Vec::new() };
    let (src, name) = (viewer.src.clone(), viewer.name.clone());
    dialog::save(app, src, &name)
}

pub fn copy_image(app: &mut App) -> Vec<Command> {
    let Some(viewer) = &app.attach.viewer else { return Vec::new() };
    if viewer.kind != Kind::Image {
        toast::info(app, super::NOT_AN_IMAGE);
        return Vec::new();
    }
    vec![Command::Files(FilesRequest::CopyImage { src: viewer.src.clone() })]
}

// --- drawing ---------------------------------------------------------------------------------

fn centred(frame: &mut Frame, area: Rect, lines: &[&str], style: Style) {
    let top = area.y + area.height.saturating_sub(lines.len() as u16) / 2;
    for (row, text) in lines.iter().enumerate() {
        let y = top + row as u16;
        if y < area.bottom() {
            let line = Line::styled(fit(text, usize::from(area.width)), style).alignment(Alignment::Center);
            frame.render_widget(line, Rect { y, height: 1, ..area });
        }
    }
}

/// Draws the picture of the viewer's source in the middle of `area`.
fn picture(app: &mut App, frame: &mut Frame, area: Rect, zoom: u32, centre: (u16, u16)) {
    let Some(src) = app.attach.viewer.as_ref().map(|viewer| viewer.src.clone()) else { return };
    let quiet = Style::new().fg(app.theme.muted).bg(app.theme.bg);
    if app.attach.graphics == Graphics::Off {
        centred(frame, area, &[IMAGES_OFF], quiet);
        return;
    }
    if area.width == 0 || area.height == 0 {
        return;
    }
    let key = PictureKey {
        src,
        cols: area.width,
        rows: area.height,
        zoom,
        centre,
        graphics: app.attach.graphics,
        cell: app.attach.cell,
    };
    match app.attach.picture_of(&key).cloned() {
        Some(Ok(picture)) => {
            let (width, height) = (picture.size.0.min(area.width), picture.size.1.min(area.height));
            let place = Rect {
                x: area.x + (area.width - width) / 2,
                y: area.y + (area.height - height) / 2,
                width,
                height,
            };
            SlicedImage::new(&picture.rows, SignedPosition { x: 0, y: 0 }).render(place, frame.buffer_mut());
        }
        Some(Err(why)) => centred(frame, area, &[&why], quiet),
        None => centred(frame, area, &[LOADING], quiet),
    }
}

fn pdf(app: &mut App, frame: &mut Frame, body: Rect, pdf: &PdfText) {
    let theme = app.theme.clone();
    let base = Style::new().fg(theme.text).bg(theme.bg);
    let Some(viewer) = &mut app.attach.viewer else { return };
    let text = page_text(pdf, viewer.page);
    let width = body.width.saturating_sub(4).min(TEXT_COLUMNS);
    if width == 0 || body.height == 0 {
        return;
    }
    let x = body.x + (body.width - width) / 2;
    let rows = wrapped(text, usize::from(width));
    let lines = text.split('\n').count();
    viewer.line = viewer.line.min(lines.saturating_sub(1));
    // The cursor's line stays on screen.
    let height = usize::from(body.height);
    let first = rows.iter().position(|(line, _)| *line == viewer.line).unwrap_or(0);
    let last = rows.iter().rposition(|(line, _)| *line == viewer.line).unwrap_or(first);
    if first < viewer.top {
        viewer.top = first;
    } else if last >= viewer.top + height {
        viewer.top = last + 1 - height;
    }
    viewer.top = viewer.top.min(rows.len().saturating_sub(1));
    viewer.lines_shown = rows.iter().skip(viewer.top).take(height).map(|(line, _)| *line).collect();
    viewer.body = body;
    let (from, to) = viewer.selection();
    let selecting = viewer.anchor.is_some();
    let needle = viewer.find.as_ref().map(|find| find.query.to_lowercase()).filter(|query| !query.is_empty());
    let buffer = frame.buffer_mut();
    if text.trim().is_empty() {
        buffer.set_stringn(x, body.y, NO_TEXT, usize::from(width), base.fg(theme.muted));
        return;
    }
    for (index, (line, shown)) in rows.iter().enumerate().skip(viewer.top).take(height) {
        let y = body.y + (index - viewer.top) as u16;
        let chosen = selecting && (from..=to).contains(line);
        let style = if chosen { base.bg(theme.selection) } else { base };
        if chosen {
            buffer.set_style(Rect { x, y, width, height: 1 }, style);
        }
        if *line == viewer.line && x >= 2 {
            buffer.set_stringn(x - 2, y, "▸", 1, base.fg(theme.accent));
        }
        buffer.set_stringn(x, y, shown, usize::from(width), style);
        if let Some(needle) = &needle {
            let lower = shown.to_lowercase();
            let mut at = 0;
            while let Some(offset) = lower[at..].find(needle.as_str()) {
                let start = at + offset;
                let cells = (lower[..start].width() as u16).min(width);
                let length = (needle.width() as u16).min(width - cells);
                buffer.set_style(
                    Rect { x: x + cells, y, width: length, height: 1 },
                    Style::new().bg(theme.find),
                );
                at = start + needle.len().max(1);
            }
        }
    }
    if let Some(chosen) = viewer.outline {
        let width = 44.min(body.width.saturating_sub(2));
        let height = (pdf.outline.len() as u16 + 2).min(body.height);
        let area = Rect { x: body.x + 1, y: body.y, width, height };
        Clear.render(area, buffer);
        let panel = Style::new().fg(theme.text).bg(theme.panel);
        Block::new()
            .borders(Borders::ALL)
            .border_style(panel.fg(theme.border))
            .style(panel)
            .title(" outline ")
            .render(area, buffer);
        let rows = usize::from(height.saturating_sub(2));
        let offset = chosen.saturating_sub(rows.saturating_sub(1));
        for (index, (title, page, depth)) in pdf.outline.iter().enumerate().skip(offset).take(rows) {
            let y = area.y + 1 + (index - offset) as u16;
            let lit = index == chosen;
            let style = if lit { panel.bg(theme.selection).add_modifier(Modifier::BOLD) } else { panel };
            let inner = usize::from(width.saturating_sub(2));
            buffer.set_style(Rect { x: area.x + 1, y, width: width.saturating_sub(2), height: 1 }, style);
            let label = format!("{}{title}", "  ".repeat(usize::from(depth.saturating_sub(1))));
            let number = format!("p. {page}");
            buffer.set_stringn(
                area.x + 1,
                y,
                fit(&label, inner.saturating_sub(number.width() + 1)),
                inner,
                style,
            );
            if inner > number.width() {
                let x = area.x + 1 + (inner - number.width()) as u16;
                buffer.set_stringn(x, y, &number, number.width(), style);
            }
        }
    }
}

fn render(app: &mut App, frame: &mut Frame, area: Rect) {
    let theme = app.theme.clone();
    let base = Style::new().fg(theme.text).bg(theme.bg);
    let quiet = base.fg(theme.muted);
    frame.render_widget(Block::new().style(base), area);
    let Some(viewer) = &app.attach.viewer else { return };
    if area.height < 3 || area.width < 8 {
        return;
    }
    let (src, kind, name) = (viewer.src.clone(), viewer.kind, viewer.name.clone());
    let (zoom, centre, page) = (viewer.zoom_key(), viewer.centre, viewer.page);
    let (percent, selected) =
        ((viewer.zoom * 100.0).round() as u32, viewer.anchor.map(|_| viewer.selection()));
    let info = app.attach.info_of(&src).cloned();
    let head = Rect { height: 1, ..area };
    let foot = Rect { y: area.bottom() - 1, height: 1, ..area };
    let body = Rect { y: area.y + 1, height: area.height - 2, ..area };
    let mut title = name;
    let mut keys = match kind {
        Kind::Image => IMAGE_KEYS,
        Kind::Pdf => PDF_KEYS,
        Kind::Video => VIDEO_KEYS,
    };
    match &info {
        None => centred(frame, body, &[LOADING], quiet),
        Some(Err(why)) => {
            let retry = if why == UNAVAILABLE { RETRY_HINT } else { "" };
            centred(frame, body, &[why, retry], quiet);
            keys = "r retry · esc close";
        }
        Some(Ok(Info::Image { width, height })) => {
            title = format!("{title} · {width}×{height} · {percent}%");
            picture(app, frame, body, zoom, centre);
        }
        Some(Ok(Info::Video { thumbnail })) => {
            title = format!("{title} · video");
            if thumbnail.is_some() && body.height > 3 {
                picture(app, frame, Rect { height: body.height - 2, ..body }, ZOOM_ONE, (500, 500));
                centred(frame, Rect { y: body.bottom() - 1, height: 1, ..body }, &[VIDEO_CARD], quiet);
            } else {
                centred(frame, body, &[VIDEO_CARD], quiet);
            }
        }
        Some(Ok(Info::Pdf(text))) => {
            title = format!("{title} · page {page} of {}", text.pages.len().max(1));
            if let Some((from, to)) = selected {
                let count = to + 1 - from;
                title = format!("{title} · {count} line{} selected", if count == 1 { "" } else { "s" });
            }
            pdf(app, frame, body, text);
        }
    }
    let bar = Style::new().fg(theme.text).bg(theme.panel);
    let buffer = frame.buffer_mut();
    buffer.set_style(head, bar);
    buffer.set_stringn(
        head.x + 1,
        head.y,
        fit(&title, usize::from(head.width) - 2),
        usize::from(head.width),
        bar.add_modifier(Modifier::BOLD),
    );
    buffer.set_style(foot, bar.fg(theme.muted));
    let width = usize::from(foot.width) - 2;
    match (&app.attach.dialog, app.attach.viewer.as_ref().and_then(|viewer| viewer.find.as_ref())) {
        (Some(Dialog::Find { query }), find) => {
            let label = "search pdf: ";
            let count = match find {
                Some(find) if !find.pages.is_empty() => {
                    format!("{} of {} pages", find.at + 1, find.pages.len())
                }
                Some(find) if !find.query.is_empty() => "no matches".to_owned(),
                _ => String::new(),
            };
            buffer.set_stringn(foot.x + 1, foot.y, label, width, bar.fg(theme.muted));
            let x = foot.x + 1 + label.width() as u16;
            let room = width.saturating_sub(label.width() + count.width() + 2);
            buffer.set_stringn(x, foot.y, fit(query, room), room, bar);
            if width > count.width() {
                let at = foot.right() - 1 - count.width() as u16;
                buffer.set_stringn(at, foot.y, &count, count.width(), bar.fg(theme.muted));
            }
            let cursor = x + (query.width().min(room)) as u16;
            frame.set_cursor_position((cursor, foot.y));
        }
        (_, Some(find)) if !find.pages.is_empty() => {
            let text =
                format!("{} of {} pages · enter next · esc closes the search", find.at + 1, find.pages.len());
            buffer.set_stringn(foot.x + 1, foot.y, fit(&text, width), width, bar.fg(theme.muted));
        }
        _ => {
            buffer.set_stringn(foot.x + 1, foot.y, fit(keys, width), width, bar.fg(theme.muted));
        }
    }
    // What a key just did ("image copied", "saved to …") is said here too, above the keys.
    toast::render(app, frame, area);
    dialog::render(app, frame, area);
}

fn mouse(app: &mut App, event: MouseEvent, _: Rect) -> Vec<Command> {
    if let Some(commands) = dialog::mouse(app, event) {
        return commands;
    }
    let Some(viewer) = &mut app.attach.viewer else { return Vec::new() };
    let line_under = |viewer: &Viewer| {
        let row = event.row.checked_sub(viewer.body.y)?;
        (event.row < viewer.body.bottom()).then(|| viewer.lines_shown.get(usize::from(row)).copied())?
    };
    match (viewer.kind, event.kind) {
        (Kind::Image, MouseEventKind::ScrollUp) => zoom(app, WHEEL_ZOOM),
        (Kind::Image, MouseEventKind::ScrollDown) => zoom(app, 1.0 / WHEEL_ZOOM),
        // The desktop's context menu on a picture has one item, "copy image".
        (Kind::Image, MouseEventKind::Down(MouseButton::Right)) => copy_image(app),
        (Kind::Pdf, MouseEventKind::ScrollUp) => step(app, 0, -WHEEL_LINES),
        (Kind::Pdf, MouseEventKind::ScrollDown) => step(app, 0, WHEEL_LINES),
        (Kind::Pdf, MouseEventKind::Down(MouseButton::Left)) => {
            if let Some(line) = line_under(viewer) {
                viewer.line = line;
                viewer.anchor = None;
            }
            Vec::new()
        }
        (Kind::Pdf, MouseEventKind::Drag(MouseButton::Left)) => {
            if let Some(line) = line_under(viewer) {
                viewer.anchor.get_or_insert(viewer.line);
                viewer.line = line;
            }
            Vec::new()
        }
        _ => Vec::new(),
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const PAGE: &str = "Title — é\n\nSearch token: aurora-on-page-2.\nlast";

    #[test]
    fn a_selection_is_whole_lines_with_javascript_offsets() {
        let (text, from, to) = selected_text(PAGE, 2, 2);
        assert_eq!(text, "Search token: aurora-on-page-2.");
        // "Title — é" is 9 UTF-16 units, then two line breaks.
        assert_eq!((from, to), (11, 11 + 31));
        assert_eq!(line_at(PAGE, from), 2);
        assert_eq!(line_at(PAGE, to - 1), 2);
        let (both, from, to) = selected_text(PAGE, 2, 3);
        assert_eq!(both, "Search token: aurora-on-page-2.\nlast");
        assert_eq!((line_at(PAGE, from), line_at(PAGE, to - 1)), (2, 3));
        assert_eq!(line_at(PAGE, 0), 0);
        assert_eq!(line_at(PAGE, 9_999), 3);
    }

    #[test]
    fn the_wheel_and_the_key_zoom_as_the_lightbox_does() {
        // `data-scale` in `note-images.spec.ts`: 1.1052 after one notch, 1.3815 after a press.
        assert_eq!(format!("{WHEEL_ZOOM:.4}"), "1.1052");
        assert_eq!(format!("{:.4}", WHEEL_ZOOM * KEY_ZOOM), "1.3815");
    }

    #[test]
    fn the_first_line_holding_the_text_is_found_whatever_its_case() {
        assert_eq!(first_match(PAGE, "AURORA"), Some(2));
        assert_eq!(first_match(PAGE, "nowhere"), None);
    }
}
