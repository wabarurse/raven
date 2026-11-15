//! The attachment viewer page (v2 §1.5, V6): one attachment fills the page between its header
//! (`‹ back  name`, and on the right the page and the zoom) and the shared status and command
//! rows.
//!
//! - A **picture** is fitted to the page; `+ - 0 w` zoom (re-encoded at the new size, never
//!   stretched), `h j k l` pan when it is bigger than the page.
//! - A **PDF** shows its page as a picture (CoreGraphics on macOS, `pdftoppm` elsewhere,
//!   `raven-pages`) at fit width: `j k` / `Ctrl-d Ctrl-u` scroll within the page and then on to
//!   the next, `] [` / `{n}G` / `gg G` turn pages, zoom re-renders sharp at the new width, and the
//!   pages either side are rendered ahead (`worker::idle`). Its **text layer** (v1's reader:
//!   pdf-extract) is behind `v` (select lines → `y` copy the link with the selection, `Y` copy as
//!   a quote, v1 M8) and `T`; `/ n N` find in it and turn to the page. A PDF no renderer can
//!   draw, or one shown with images off, is its text layer.
//! - A **video** is its card: `o` opens the system player.
//!
//! On every kind: `yy` copies (the picture, the link to the page), `Space` Quick Look, `o` the
//! default app, `F` Finder, `q` / `Esc` back (after closing Quick Look, a search, a selection).
//!
//! What is drawn is a "strip" (`worker::Strip`): the source at the zoom's width and as tall as
//! that makes it, cut to the page's columns. Scrolling moves it up and down without asking the
//! files thread for anything new — kitty and Ghostty crop the placeholders, iTerm2 / WezTerm get
//! one picture a row, sixel drops bands, half-blocks drop rows.

use std::sync::Arc;

use crossterm::event::{KeyModifiers, MouseButton, MouseEvent, MouseEventKind};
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
use super::worker::{
    FilesRequest, Graphics, Info, PdfText, PictureKey, STRIP_BAND, Strip, ZOOM_ONE, file_of,
};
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
pub const MIN_ZOOM: f64 = 0.1;
pub const LOADING: &str = "loading…";
pub const NO_TEXT: &str = "(this page has no text)";
pub const NO_OUTLINE: &str = "this pdf has no outline";
pub const IMAGES_OFF: &str = "images are off · o opens it";
pub const VIDEO_CARD: &str = "video — o opens it in the system player";
pub const RETRY_HINT: &str = "r retries";
pub const SELECT_FIRST: &str = "select lines first: v";
/// Rows `j` / `k` scroll a page by.
const LINE_ROWS: u16 = 2;
const WHEEL_ROWS: u16 = 3;
/// The widest the text of a page is drawn.
const TEXT_COLUMNS: u16 = 100;

/// "find in pdf": the pages that hold the text, and which of them is shown.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct Find {
    pub query: String,
    pub pages: Vec<u32>,
    pub at: usize,
}

/// How the zoom follows the page's size.
#[derive(Clone, Copy, Debug, PartialEq)]
pub enum Fit {
    /// The whole picture or page shows (`0`).
    Page,
    /// As wide as the page (`w`; a PDF opens so).
    Width,
    /// What `+` / `-` / the wheel made it.
    Zoom(f64),
}

pub struct Viewer {
    /// The source's key (`worker::source_key`).
    pub src: Arc<str>,
    pub name: String,
    pub kind: Kind,
    pub return_to: ScreenId,
    pub fit: Fit,
    /// The zoom the last frame drew at: 1 is the page's width.
    pub zoom: f64,
    /// The middle of what is shown across, in thousandths of the strip.
    pub centre_x: u16,
    /// The strip's first row on screen; past the end means "its end" (the page before, `k`).
    pub scroll: u16,
    /// The page of a PDF, from 1.
    pub page: u32,
    /// A PDF shows its text layer instead of its page.
    pub text_layer: bool,
    /// The line of the page's text the cursor is on.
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
    pub body: Rect,
    /// The rows of the strip the last frame drew, and the page's rows.
    pub strip_rows: u16,
    pub view_rows: u16,
    /// Where a drag that pans began.
    dragged: Option<(u16, u16)>,
}

impl Viewer {
    /// The selected lines, first and last; the cursor's line when nothing is selected.
    pub fn selection(&self) -> (usize, usize) {
        let anchor = self.anchor.unwrap_or(self.line);
        (anchor.min(self.line), anchor.max(self.line))
    }

    fn strip_cols(&self) -> u16 {
        ((f64::from(self.body.width) * self.zoom).round() as u16).max(1)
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

/// Whether the viewer's PDF is shown as its text (chosen, or nothing can draw its pages).
pub fn reading_text(app: &App) -> bool {
    let Some(viewer) = &app.attach.viewer else { return false };
    viewer.kind == Kind::Pdf
        && (viewer.text_layer
            || app.attach.graphics == Graphics::Off
            || pdf_of(app).is_some_and(|pdf| pdf.sizes.is_empty()))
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
    // A link that names a selection opens the text layer with it selected (v1 M8).
    let selected =
        position.as_ref().is_some_and(|position| position.selection.is_some() || position.text.is_some());
    app.attach.viewer = Some(Viewer {
        src: src.clone(),
        name,
        kind,
        return_to,
        fit: if kind == Kind::Pdf { Fit::Width } else { Fit::Page },
        zoom: 1.0,
        centre_x: 500,
        scroll: 0,
        page: position.as_ref().map_or(1, |position| position.page.max(1)),
        text_layer: selected,
        line: 0,
        anchor: None,
        top: 0,
        outline: None,
        find: None,
        pending: position,
        lines_shown: Vec::new(),
        body: Rect::default(),
        strip_rows: 0,
        view_rows: 0,
        dragged: None,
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

fn leave(app: &mut App) -> Vec<Command> {
    if app.attach.viewer.is_none() {
        return Vec::new();
    }
    let mut commands = super::close_quick_look(app);
    if crate::shell::viewer_open(app) {
        // Back: the page under the viewer has the keyboard again (`shell::back` lets go of it).
        commands.extend(crate::shell::back(app));
    }
    app.attach.viewer = None;
    app.attach.dialog = None;
    commands
}

/// `q` / `Esc`: closes Quick Look, then the outline, the search, the selection, the text layer
/// (when the pages can be drawn), then the viewer.
pub fn close(app: &mut App) -> Vec<Command> {
    if app.attach.quick_look_open {
        return super::close_quick_look(app);
    }
    let pictures =
        pdf_of(app).is_some_and(|pdf| !pdf.sizes.is_empty()) && app.attach.graphics != Graphics::Off;
    let Some(viewer) = &mut app.attach.viewer else { return Vec::new() };
    if viewer.outline.take().is_some() || viewer.find.take().is_some() || viewer.anchor.take().is_some() {
        return Vec::new();
    }
    if viewer.text_layer && pictures {
        viewer.text_layer = false;
        return Vec::new();
    }
    leave(app)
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
    viewer.page = viewer.page.clamp(1, pdf.page_count());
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

fn go_to(viewer: &mut Viewer, page: u32) {
    if viewer.page != page {
        viewer.page = page;
        viewer.line = 0;
        viewer.anchor = None;
        viewer.top = 0;
        viewer.scroll = 0;
    }
}

fn max_scroll(viewer: &Viewer) -> u16 {
    viewer.strip_rows.saturating_sub(viewer.view_rows)
}

/// `j k h l` and the arrows: the text layer's cursor moves a line; a page scrolls and goes on
/// to the next / previous page at its ends; a picture pans.
pub fn step(app: &mut App, dx: i32, dy: i32) -> Vec<Command> {
    scroll_by(app, dx, dy, LINE_ROWS)
}

fn scroll_by(app: &mut App, dx: i32, dy: i32, rows: u16) -> Vec<Command> {
    let text = reading_text(app);
    let pdf = pdf_of(app);
    let Some(viewer) = &mut app.attach.viewer else { return Vec::new() };
    if let (Some(chosen), Some(pdf)) = (&mut viewer.outline, &pdf) {
        *chosen = chosen.saturating_add_signed(dy as isize).min(pdf.outline.len().saturating_sub(1));
        return Vec::new();
    }
    if text {
        let Some(pdf) = pdf else { return Vec::new() };
        if dy != 0 {
            let lines = page_text(&pdf, viewer.page).split('\n').count();
            viewer.line = viewer.line.saturating_add_signed(dy as isize).min(lines.saturating_sub(1));
        } else if dx != 0 {
            return page(app, dx);
        }
        return Vec::new();
    }
    if dx != 0 {
        // A quarter of what is shown, across.
        let by = 250 * i32::from(viewer.body.width.max(1)) / i32::from(viewer.strip_cols().max(1));
        viewer.centre_x = (i32::from(viewer.centre_x) + dx * by.max(1)).clamp(0, 1000) as u16;
    }
    if dy != 0 {
        let at_end = viewer.scroll >= max_scroll(viewer);
        let at_top = viewer.scroll == 0;
        let pages = pdf.as_ref().map_or(1, |pdf| pdf.page_count());
        if viewer.kind == Kind::Pdf && dy > 0 && at_end && viewer.page < pages {
            go_to(viewer, viewer.page + 1);
        } else if viewer.kind == Kind::Pdf && dy < 0 && at_top && viewer.page > 1 {
            go_to(viewer, viewer.page - 1);
            viewer.scroll = u16::MAX;
        } else {
            let moved = i32::from(viewer.scroll.min(max_scroll(viewer))) + dy * i32::from(rows);
            viewer.scroll = moved.clamp(0, i32::from(max_scroll(viewer))) as u16;
        }
    }
    Vec::new()
}

/// `Ctrl-d` / `Ctrl-u`: half a screen down or up.
pub fn half_screen(app: &mut App, down: bool) -> Vec<Command> {
    let rows = app.attach.viewer.as_ref().map_or(1, |viewer| (viewer.view_rows / 2).max(1));
    if reading_text(app) {
        return step(app, 0, if down { i32::from(rows) } else { -i32::from(rows) });
    }
    scroll_by(app, 0, if down { 1 } else { -1 }, rows)
}

/// The next or the previous page of a PDF (`]` / `[`).
pub fn page(app: &mut App, by: i32) -> Vec<Command> {
    let Some(pdf) = pdf_of(app) else { return Vec::new() };
    let count = app.take_count().unwrap_or(1) as i64;
    if let Some(viewer) = &mut app.attach.viewer {
        let pages = i64::from(pdf.page_count());
        let page = (i64::from(viewer.page) + i64::from(by) * count).clamp(1, pages) as u32;
        go_to(viewer, page);
    }
    Vec::new()
}

/// `{n}G`: page n; `G` alone: the last page (a picture: its bottom).
pub fn go(app: &mut App) -> Vec<Command> {
    let count = app.take_count();
    let pages = pdf_of(app).map(|pdf| pdf.page_count());
    let Some(viewer) = &mut app.attach.viewer else { return Vec::new() };
    match pages {
        Some(pages) => go_to(viewer, count.map_or(pages, |n| (n as u32).clamp(1, pages))),
        None => viewer.scroll = u16::MAX,
    }
    Vec::new()
}

/// `gg`: the first page (a picture: its top); `{n}gg` page n, as `{n}G`.
pub fn first(app: &mut App) -> Vec<Command> {
    let count = app.take_count();
    let pages = pdf_of(app).map(|pdf| pdf.page_count());
    let Some(viewer) = &mut app.attach.viewer else { return Vec::new() };
    if let Some(pages) = pages {
        go_to(viewer, count.map_or(1, |n| (n as u32).clamp(1, pages)));
    }
    viewer.scroll = 0;
    Vec::new()
}

/// `+` / `-`: zoom by `factor` from what is shown, keeping the middle where it is.
pub fn zoom(app: &mut App, factor: f64) -> Vec<Command> {
    if let Some(viewer) = &mut app.attach.viewer {
        let old = viewer.zoom.max(MIN_ZOOM);
        let zoom = (old * factor).clamp(MIN_ZOOM, MAX_ZOOM);
        viewer.fit = Fit::Zoom(zoom);
        let middle = f64::from(viewer.scroll) + f64::from(viewer.view_rows) / 2.0;
        viewer.scroll = (middle * zoom / old - f64::from(viewer.view_rows) / 2.0).max(0.0) as u16;
        viewer.zoom = zoom;
    }
    Vec::new()
}

/// `0`: the whole picture or page shows.
pub fn fit_page(app: &mut App) -> Vec<Command> {
    if let Some(viewer) = &mut app.attach.viewer {
        viewer.fit = Fit::Page;
        viewer.scroll = 0;
        viewer.centre_x = 500;
    }
    Vec::new()
}

/// `w`: as wide as the page.
pub fn fit_width(app: &mut App) -> Vec<Command> {
    if let Some(viewer) = &mut app.attach.viewer {
        viewer.fit = Fit::Width;
        viewer.centre_x = 500;
    }
    Vec::new()
}

/// `v`: starts a selection in the text layer at the cursor's line (opening the text layer from
/// the page), or drops it.
pub fn select(app: &mut App) -> Vec<Command> {
    if let Some(viewer) = app.attach.viewer.as_mut().filter(|viewer| viewer.kind == Kind::Pdf) {
        viewer.text_layer = true;
        viewer.anchor = if viewer.anchor.is_some() { None } else { Some(viewer.line) };
    }
    Vec::new()
}

/// `T`: the PDF's text layer, or its page again.
pub fn toggle_text(app: &mut App) -> Vec<Command> {
    if let Some(viewer) = app.attach.viewer.as_mut().filter(|viewer| viewer.kind == Kind::Pdf) {
        viewer.text_layer = !viewer.text_layer;
        viewer.anchor = None;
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

/// `n` / Enter in the search: the next page that holds the text; `N` the one before.
pub fn find_step(app: &mut App, forward: bool) -> Vec<Command> {
    let Some(pdf) = pdf_of(app) else { return Vec::new() };
    let Some(viewer) = &mut app.attach.viewer else { return Vec::new() };
    let Some(find) = viewer.find.as_mut().filter(|find| !find.pages.is_empty()) else { return Vec::new() };
    let count = find.pages.len();
    find.at = if forward { (find.at + 1) % count } else { (find.at + count - 1) % count };
    let (page, query) = (find.pages[find.at], find.query.clone());
    go_to(viewer, page);
    viewer.line = first_match(page_text(&pdf, page), &query).unwrap_or(0);
    Vec::new()
}

pub fn find_next(app: &mut App) -> Vec<Command> {
    find_step(app, true)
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

/// Enter: goes to the outline's chosen entry, or the next page the search found.
pub fn accept(app: &mut App) -> Vec<Command> {
    let Some(pdf) = pdf_of(app) else { return Vec::new() };
    let Some(viewer) = &mut app.attach.viewer else { return Vec::new() };
    match viewer.outline.take() {
        Some(chosen) => {
            if let Some((_, page, _)) = pdf.outline.get(chosen) {
                let page = (*page).clamp(1, pdf.page_count());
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

/// `y` with lines selected, `yy` on a PDF: "copy link to page or selection".
pub fn copy_link(app: &mut App) -> Vec<Command> {
    match link(app, false) {
        Some((link, _)) => {
            toast::success(app, "link copied");
            vec![Command::Copy(link)]
        }
        None => Vec::new(),
    }
}

/// `yy`: the picture (v1 M7), or the link to the PDF's page.
pub fn yank(app: &mut App) -> Vec<Command> {
    match app.attach.viewer.as_ref().map(|viewer| viewer.kind) {
        Some(Kind::Image) => copy_image(app),
        _ => copy_link(app),
    }
}

/// `Y`: "copy quote with link" — the selected lines (in the text layer, the cursor's line).
pub fn copy_quote(app: &mut App) -> Vec<Command> {
    if pdf_of(app).is_none() {
        return Vec::new();
    }
    if !reading_text(app) {
        toast::info(app, SELECT_FIRST);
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

/// `F`: the file in Finder.
pub fn reveal(app: &mut App) -> Vec<Command> {
    let Some(viewer) = &app.attach.viewer else { return Vec::new() };
    vec![Command::Files(FilesRequest::Reveal { src: viewer.src.clone() })]
}

/// `Space`: Quick Look of what the viewer shows, or closes it.
pub fn quick_look(app: &mut App) -> Vec<Command> {
    if app.attach.quick_look_open {
        return super::close_quick_look(app);
    }
    let Some(viewer) = &app.attach.viewer else { return Vec::new() };
    let src = viewer.src.clone();
    super::quick_look(app, vec![src])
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

/// The source's size: a picture in pixels, a PDF page in points; `None` until it is known.
fn source_size(app: &App) -> Option<(u32, u32)> {
    let viewer = app.attach.viewer.as_ref()?;
    match app.attach.info.get(&viewer.src)? {
        Ok(Info::Image { width, height }) => Some((*width, *height)),
        Ok(Info::Pdf(pdf)) => pdf.size(viewer.page),
        Ok(Info::Video { thumbnail }) => *thumbnail,
        Err(_) => None,
    }
}

/// The picture key the viewer draws its source with for `body`, after fixing the zoom from its
/// [`Fit`] and keeping the scroll inside the strip. `None` until the source's size is known.
pub fn strip_key(app: &mut App, body: Rect) -> Option<PictureKey> {
    let size = source_size(app)?;
    let cell = app.attach.cell;
    let (graphics, tmux) = (app.attach.graphics, app.attach.tmux);
    let viewer = app.attach.viewer.as_mut()?;
    if body.width == 0 || body.height == 0 {
        return None;
    }
    // The zoom of each fit: the width is 1; the page is as much as lets its height show.
    let whole = Strip::new(size, body.width, ZOOM_ONE, cell);
    let page_fit =
        (f64::from(body.height) * f64::from(cell.1.max(1)) / f64::from(whole.pixels.1.max(1))).min(1.0);
    viewer.zoom = match viewer.fit {
        Fit::Width => 1.0,
        Fit::Page => page_fit,
        Fit::Zoom(zoom) => zoom,
    }
    .clamp(MIN_ZOOM, MAX_ZOOM);
    let zoom_key = (viewer.zoom * f64::from(ZOOM_ONE)).round() as u32;
    let geometry = Strip::new(size, body.width, zoom_key, cell);
    viewer.body = body;
    viewer.view_rows = body.height;
    viewer.strip_rows = geometry.rows;
    viewer.scroll = viewer.scroll.min(max_scroll(viewer));
    let scroll = viewer.scroll;
    let band = geometry.banded(body.height).then(|| {
        let first = (scroll / body.height).saturating_sub(1) * body.height;
        (first, body.height.saturating_mul(STRIP_BAND))
    });
    Some(PictureKey {
        src: viewer.src.clone(),
        cols: body.width,
        rows: 0,
        zoom: zoom_key,
        centre: (viewer.centre_x, 0),
        graphics,
        cell,
        page: if viewer.kind == Kind::Pdf { viewer.page } else { 0 },
        tmux,
        band,
    })
}

/// Draws the viewer's source as a strip in `body`; only the rows in view are drawn.
fn strip(app: &mut App, frame: &mut Frame, body: Rect) {
    let quiet = Style::new().fg(app.theme.muted).bg(app.theme.bg);
    if app.attach.graphics == Graphics::Off {
        centred(frame, body, &[IMAGES_OFF], quiet);
        return;
    }
    let Some(key) = strip_key(app, body) else {
        centred(frame, body, &[LOADING], quiet);
        return;
    };
    let scroll = app.attach.viewer.as_ref().map_or(0, |viewer| viewer.scroll);
    app.attach.shown_page(&key);
    match app.attach.picture_of(&key).cloned() {
        Some(Ok(picture)) => {
            let (width, height) = (picture.size.0.min(body.width), picture.size.1);
            let x = body.x + (body.width - width) / 2;
            // A strip shorter than the page sits in its middle.
            let y = body.y + body.height.saturating_sub(height) / 2;
            let area = Rect { x, y, width, height: body.bottom() - y };
            let offset = i32::from(picture.first_row) - i32::from(scroll);
            let position = SignedPosition { x: 0, y: offset.clamp(i32::from(i16::MIN), 0) as i16 };
            SlicedImage::new(&picture.rows, position).render(area, frame.buffer_mut());
        }
        Some(Err(why)) => centred(frame, body, &[&why], quiet),
        None => centred(frame, body, &[LOADING], quiet),
    }
}

fn pdf_text_layer(app: &mut App, frame: &mut Frame, body: Rect, pdf: &PdfText) {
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
    viewer.view_rows = body.height;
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
}

fn outline_panel(app: &App, frame: &mut Frame, body: Rect, pdf: &PdfText) {
    let Some(chosen) = app.attach.viewer.as_ref().and_then(|viewer| viewer.outline) else { return };
    let theme = &app.theme;
    let buffer = frame.buffer_mut();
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

/// What the header says on the right: `page 3 / 12 · fit width`, `2400×1600 · 125%`.
fn header_right(app: &App) -> String {
    let Some(viewer) = &app.attach.viewer else { return String::new() };
    let zoom = match viewer.fit {
        Fit::Page => "fit".to_owned(),
        Fit::Width => "fit width".to_owned(),
        Fit::Zoom(zoom) => format!("{}%", (zoom * 100.0).round() as u32),
    };
    match app.attach.info.get(&viewer.src) {
        Some(Ok(Info::Pdf(pdf))) => {
            let mut out = format!("page {} / {}", viewer.page, pdf.page_count());
            if let Some((from, to)) = viewer.anchor.map(|_| viewer.selection()) {
                let count = to + 1 - from;
                out.push_str(&format!(" · {count} line{} selected", if count == 1 { "" } else { "s" }));
            } else if reading_text(app) {
                out.push_str(" · text");
            } else {
                out.push_str(&format!(" · {zoom}"));
            }
            out
        }
        Some(Ok(Info::Image { width, height })) => format!("{width}×{height} · {zoom}"),
        Some(Ok(Info::Video { .. })) => "video".to_owned(),
        _ => String::new(),
    }
}

/// What `‹` goes back to: the note's title, the hnote's, or the page's name.
fn back_name(app: &App) -> String {
    let stack = &app.shell.stack;
    match stack.len().checked_sub(2).and_then(|at| stack.get(at)) {
        Some(crate::shell::Page::Editor) => {
            app.note.as_ref().map_or("editor".to_owned(), |open| open.title.clone())
        }
        Some(crate::shell::Page::Hnote(id)) => crate::hnotes::title(app, id),
        Some(page) => page.name().to_owned(),
        None => "notes".to_owned(),
    }
}

/// The status row's hints on this page, most useful first (`screens/rows.rs`).
pub fn hints(app: &App) -> Vec<String> {
    let owned = |items: &[&str]| items.iter().map(|item| (*item).to_owned()).collect::<Vec<_>>();
    let Some(viewer) = &app.attach.viewer else { return owned(&["q back"]) };
    if app.attach.quick_look_open {
        return owned(&["␣ close quick look", "q back"]);
    }
    match viewer.kind {
        Kind::Pdf if viewer.anchor.is_some() => {
            owned(&["j/k extend", "y copy link", "Y copy quote", "Esc cancel"])
        }
        Kind::Pdf if reading_text(app) => {
            owned(&["j/k line", "]/[ page", "v select", "Y quote", "/ find", "T page", "q back"])
        }
        Kind::Pdf => owned(&[
            "j/k scroll",
            "]/[ page",
            "12G page 12",
            "+/- zoom",
            "0 fit",
            "/ find",
            "␣ quick look",
            "o preview",
            "q back",
        ]),
        Kind::Image => owned(&["+/- zoom", "hjkl pan", "␣ quick look", "o open", "q back"]),
        Kind::Video => owned(&["o open", "␣ quick look", "q back"]),
    }
}

fn render(app: &mut App, frame: &mut Frame, area: Rect) {
    let theme = app.theme.clone();
    let base = Style::new().fg(theme.text).bg(theme.bg);
    let quiet = base.fg(theme.muted);
    frame.render_widget(Block::new().style(base), area);
    let Some(viewer) = &app.attach.viewer else { return };
    if area.height < 4 || area.width < 8 {
        return;
    }
    let (src, name, page) = (viewer.src.clone(), viewer.name.clone(), viewer.page);
    let back = format!("‹ {}", back_name(app));
    let info = app.attach.info_of(&src).cloned();
    let head = Rect { height: 1, ..area };
    let rule = Rect { y: area.y + 1, height: 1, ..area };
    let mut body = Rect { y: area.y + 2, height: area.height - 2, ..area };
    // The search field takes the page's last row while it is open.
    let finding = matches!(app.attach.dialog, Some(Dialog::Find { .. }));
    let find_row = (finding && body.height > 2).then(|| {
        body.height -= 1;
        Rect { y: body.bottom(), height: 1, ..area }
    });
    match &info {
        None => centred(frame, body, &[LOADING], quiet),
        Some(Err(why)) => {
            let retry = if why == UNAVAILABLE { RETRY_HINT } else { "" };
            centred(frame, body, &[why, retry], quiet);
        }
        Some(Ok(Info::Image { .. })) => strip(app, frame, body),
        Some(Ok(Info::Video { thumbnail })) => {
            if thumbnail.is_some() && body.height > 3 {
                strip(app, frame, Rect { height: body.height - 2, ..body });
                centred(frame, Rect { y: body.bottom() - 1, height: 1, ..body }, &[VIDEO_CARD], quiet);
            } else {
                centred(frame, body, &[VIDEO_CARD], quiet);
            }
        }
        Some(Ok(Info::Pdf(pdf))) => {
            if reading_text(app) {
                pdf_text_layer(app, frame, body, pdf);
            } else {
                strip(app, frame, body);
            }
            outline_panel(app, frame, body, pdf);
        }
    }
    let right = header_right(app);
    let buffer = frame.buffer_mut();
    buffer.set_style(head, base);
    buffer.set_string(head.x + 1, head.y, &back, base.fg(theme.accent));
    let x = head.x + 3 + back.width() as u16;
    let room = usize::from(head.right().saturating_sub(x + right.width() as u16 + 2));
    buffer.set_stringn(x, head.y, fit(&name, room), room, base.add_modifier(Modifier::BOLD));
    if usize::from(head.width) > right.width() + 2 {
        buffer.set_string(head.right() - 1 - right.width() as u16, head.y, &right, quiet);
    }
    buffer.set_string(rule.x, rule.y, "─".repeat(usize::from(rule.width)), base.fg(theme.border));
    let find = app.attach.viewer.as_ref().and_then(|viewer| viewer.find.clone());
    if let (Some(row), Some(Dialog::Find { query })) = (find_row, &app.attach.dialog) {
        // The search field.
        let width = usize::from(row.width) - 2;
        let label = "search pdf: ";
        let count = match &find {
            Some(find) if !find.pages.is_empty() => format!("{} of {} pages", find.at + 1, find.pages.len()),
            Some(find) if !find.query.is_empty() => "no matches".to_owned(),
            _ => String::new(),
        };
        let field = base.bg(theme.panel);
        let buffer = frame.buffer_mut();
        buffer.set_style(row, field);
        buffer.set_stringn(row.x + 1, row.y, label, width, field.fg(theme.muted));
        let x = row.x + 1 + label.width() as u16;
        let room = width.saturating_sub(label.width() + count.width() + 2);
        buffer.set_stringn(x, row.y, fit(query, room), room, field);
        if width > count.width() {
            buffer.set_string(row.right() - 1 - count.width() as u16, row.y, &count, field.fg(theme.muted));
        }
        frame.set_cursor_position((x + (query.width().min(room)) as u16, row.y));
    } else if let (Some(find), false, Some(Ok(Info::Pdf(pdf)))) = (&find, reading_text(app), &info)
        && !find.query.is_empty()
        && let Some(line) = first_match(page_text(pdf, page), &find.query)
        && body.height > 1
    {
        // On the page's picture, the line the search found is said over its last row (the
        // text layer marks it in place).
        let hit = page_text(pdf, page).split('\n').nth(line).unwrap_or_default().trim();
        let text = format!(" p. {page}: {hit} · n next · N previous ");
        let row = Rect { y: body.bottom() - 1, height: 1, ..body };
        let lit = base.bg(theme.find);
        let buffer = frame.buffer_mut();
        buffer.set_style(row, lit);
        buffer.set_stringn(row.x, row.y, fit(&text, usize::from(row.width)), usize::from(row.width), lit);
    }
}

fn mouse(app: &mut App, event: MouseEvent, _: Rect) -> Vec<Command> {
    if let Some(commands) = dialog::mouse(app, event) {
        return commands;
    }
    let text = reading_text(app);
    let Some(viewer) = &mut app.attach.viewer else { return Vec::new() };
    let line_under = |viewer: &Viewer| {
        let row = event.row.checked_sub(viewer.body.y)?;
        (event.row < viewer.body.bottom()).then(|| viewer.lines_shown.get(usize::from(row)).copied())?
    };
    let ctrl = event.modifiers.contains(KeyModifiers::CONTROL);
    match event.kind {
        // `‹` on the header goes back.
        MouseEventKind::Down(MouseButton::Left) if event.row == 0 && event.column < 3 => leave(app),
        MouseEventKind::ScrollUp if ctrl => zoom(app, WHEEL_ZOOM),
        MouseEventKind::ScrollDown if ctrl => zoom(app, 1.0 / WHEEL_ZOOM),
        MouseEventKind::ScrollUp if text => step(app, 0, -i32::from(WHEEL_ROWS)),
        MouseEventKind::ScrollDown if text => step(app, 0, i32::from(WHEEL_ROWS)),
        MouseEventKind::ScrollUp => scroll_by(app, 0, -1, WHEEL_ROWS),
        MouseEventKind::ScrollDown => scroll_by(app, 0, 1, WHEEL_ROWS),
        // The desktop's context menu on a picture has one item, "copy image".
        MouseEventKind::Down(MouseButton::Right) if viewer.kind == Kind::Image => copy_image(app),
        MouseEventKind::Down(MouseButton::Left) if text => {
            if let Some(line) = line_under(viewer) {
                viewer.line = line;
                viewer.anchor = None;
            }
            Vec::new()
        }
        MouseEventKind::Drag(MouseButton::Left) if text => {
            if let Some(line) = line_under(viewer) {
                viewer.anchor.get_or_insert(viewer.line);
                viewer.line = line;
            }
            Vec::new()
        }
        MouseEventKind::Down(MouseButton::Left) => {
            viewer.dragged = Some((event.column, event.row));
            Vec::new()
        }
        // A drag pans the page: the picture follows the pointer.
        MouseEventKind::Drag(MouseButton::Left) => {
            let Some((x, y)) = viewer.dragged.replace((event.column, event.row)) else { return Vec::new() };
            let dy = i32::from(y) - i32::from(event.row);
            let dx = i32::from(x) - i32::from(event.column);
            viewer.scroll = (i32::from(viewer.scroll) + dy).clamp(0, i32::from(max_scroll(viewer))) as u16;
            let per = 1000 / i32::from(viewer.strip_cols().max(1));
            viewer.centre_x = (i32::from(viewer.centre_x) + dx * per).clamp(0, 1000) as u16;
            Vec::new()
        }
        MouseEventKind::Up(_) => {
            viewer.dragged = None;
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
