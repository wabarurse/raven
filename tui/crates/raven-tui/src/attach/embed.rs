//! An embed in the note (M5, M6): how many rows the editor keeps under its line, and what is
//! painted on them — the picture, a video's thumbnail and card, a PDF's page.
//!
//! v2 V6: a PDF embed is its page as a picture (page 1, or the `#page=N` of its link, or the
//! page alt-pgdn turned to) at half the text's width, with `name · page 1 of 12 · ⏎ open`
//! beside it; where no renderer can draw pages (Linux without poppler) it is the page's text,
//! as in v1. Every picture is at most `[display] inline_max_rows` rows tall.
//!
//! This file is the seam with the editor page (V5): it calls [`paint`] and [`press`], and the
//! sizer callback `attach::after_update` installs; the editor knows nothing else of pictures.
//!
//! The editor asks for the rows while it lays a line out ([`Sizer::rows`]) and knows nothing
//! else; the answer comes from what the files thread has reported so far, never from a file.
//! Until a picture's size is known its line has no rows, so text never waits for pixels.

use std::cell::{Cell, RefCell};
use std::collections::HashMap;
use std::sync::Arc;

use crossterm::event::MouseButton;
use ratatui::buffer::Buffer;
use ratatui::layout::Rect;
use ratatui::style::Style;
use ratatui::widgets::Widget;
use ratatui_image::sliced::{SignedPosition, SlicedImage};
use raven_core::attachments::{Embed, Kind, MIN_EMBED_PX, embeds_in, parse_embed_alt};
use raven_core::editor::{Mode, View};

use super::worker::{FilesRequest, Graphics, Info, PictureKey, source_key};
use super::{State, file_links, line_text};
use crate::app::App;
use crate::event::Command;
use crate::screens::fit;
use crate::screens::note::Open;
use crate::theme::Theme;

/// The most rows a picture takes in the note until the pane's height is known; the viewer
/// shows it whole.
pub const MAX_ROWS: u16 = 20;
/// The least that most is, however short the pane.
pub const LEAST_MAX_ROWS: u16 = 6;
/// The rows of a PDF embed without a height of its own: a header and nine lines of the page.
pub const PDF_ROWS: u16 = 10;
pub const READING_PDF: &str = "reading the pdf…";
pub const VIDEO_HINT: &str = "video · alt-o opens it in the system player";
pub const PDF_PICTURE_HINT: &str = "⏎ open · alt-pgdn / alt-pgup turn the page";
pub const PDF_HINT: &str = "alt-pgdn / alt-pgup turn the page · alt-o opens the reader";
/// `[display] inline_max_rows`, until settings.toml says otherwise.
pub const INLINE_MAX_ROWS: u16 = 24;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
enum Known {
    Image(u32, u32),
    /// The size of its first page in points, when pages can be drawn.
    Pdf(Option<(u32, u32)>),
    Video(Option<(u32, u32)>),
    Failed,
}

/// The rows of one embed: the box of its picture and what comes with it.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct Block {
    /// The width the embed takes, in cells.
    pub cols: u16,
    /// Every row kept under the line.
    pub rows: u16,
    /// How many of them, from the top, are the picture.
    pub picture: u16,
}

/// What the editors ask. Shared with them, so it changes from inside.
pub struct Sizer {
    graphics: Cell<Graphics>,
    cell: Cell<(u16, u16)>,
    known: RefCell<HashMap<Arc<str>, Known>>,
    /// The most rows an embed takes: the pane's height less two, so a picture at the width of
    /// the text is never taller than what shows it.
    max_rows: Cell<u16>,
    /// `[display] inline_max_rows`.
    cap: Cell<u16>,
}

fn div_ceil(a: u64, b: u64) -> u64 {
    a.div_ceil(b.max(1))
}

impl Sizer {
    pub fn new(graphics: Graphics, cell: (u16, u16)) -> Self {
        Self {
            graphics: Cell::new(graphics),
            cell: Cell::new(cell),
            known: RefCell::default(),
            max_rows: Cell::new(MAX_ROWS),
            cap: Cell::new(INLINE_MAX_ROWS),
        }
    }

    /// Tells the text's height in rows. Returns whether the most rows of an embed changed.
    pub fn set_text_rows(&self, rows: u16) -> bool {
        let most = rows.saturating_sub(2).max(LEAST_MAX_ROWS);
        self.max_rows.replace(most) != most
    }

    /// `[display] inline_max_rows`. Returns whether it changed.
    pub fn set_cap(&self, rows: u16) -> bool {
        self.cap.replace(rows.max(1)) != rows.max(1)
    }

    pub fn set_graphics(&self, graphics: Graphics, cell: (u16, u16)) {
        self.graphics.set(graphics);
        self.cell.set((cell.0.max(1), cell.1.max(1)));
    }

    /// Takes what the files thread found out about a source.
    pub fn learn(&self, src: &Arc<str>, info: &Result<Info, String>) {
        let known = match info {
            Ok(Info::Image { width, height }) => Known::Image(*width, *height),
            Ok(Info::Pdf(pdf)) => Known::Pdf(pdf.size(1)),
            Ok(Info::Video { thumbnail }) => Known::Video(*thumbnail),
            Err(_) => Known::Failed,
        };
        self.known.borrow_mut().insert(src.clone(), known);
    }

    pub fn forget_failures(&self) {
        self.known.borrow_mut().retain(|_, known| *known != Known::Failed);
    }

    /// The rows to keep under a line for its first embed, in a text column `width` cells wide.
    pub fn rows(&self, line: &str, width: u16) -> u16 {
        embeds_in(line).first().map_or(0, |embed| self.block(embed, width).rows)
    }

    pub fn block(&self, embed: &Embed, width: u16) -> Block {
        if self.graphics.get() == Graphics::Off || width == 0 {
            return Block::default();
        }
        let (cell_w, cell_h) = self.cell.get();
        let (cell_w, cell_h) = (u64::from(cell_w), u64::from(cell_h));
        let alt = parse_embed_alt(&embed.alt);
        let most = self.max_rows.get().min(self.cap.get()).max(1);
        // `![alt|W](…)`: W pixels wide; without it, the width of the text.
        let cols =
            alt.width.map_or(width, |px| (div_ceil(u64::from(px), cell_w) as u16).clamp(4.min(width), width));
        let picture_rows = |w: u32, h: u32| {
            let rows = match alt.height {
                Some(px) => div_ceil(u64::from(px), cell_h),
                None => {
                    div_ceil(u64::from(cols) * cell_w * u64::from(h.max(1)), u64::from(w.max(1)) * cell_h)
                }
            };
            (rows as u16).clamp(1, most)
        };
        let known = self.known.borrow().get(&source_key(&embed.src)).copied();
        let one = Block { cols, rows: 1, picture: 0 };
        match (embed.kind(), known) {
            (_, Some(Known::Failed)) => one,
            (Kind::Image, Some(Known::Image(w, h))) => {
                let rows = picture_rows(w, h);
                Block { cols, rows, picture: rows }
            }
            // Its size is not known yet: no rows, so nothing moves twice.
            (Kind::Image, _) => Block { cols, rows: 0, picture: 0 },
            // Its page as a picture at half the text's width (the caption goes beside it).
            (Kind::Pdf, Some(Known::Pdf(Some((w, h))))) => {
                let cols = if alt.width.is_some() { cols } else { (width / 2).max(4.min(width)) };
                let rows = match alt.height {
                    Some(px) => div_ceil(u64::from(px), cell_h),
                    None => {
                        div_ceil(u64::from(cols) * cell_w * u64::from(h.max(1)), u64::from(w.max(1)) * cell_h)
                    }
                };
                let rows = (rows as u16).clamp(1, most);
                Block { cols, rows, picture: rows }
            }
            (Kind::Pdf, Some(Known::Pdf(None))) => {
                let rows = alt.height.map_or(PDF_ROWS, |px| div_ceil(u64::from(px), cell_h) as u16);
                Block { cols, rows: rows.clamp(3, most), picture: 0 }
            }
            (Kind::Video, Some(Known::Video(Some((w, h))))) => {
                let rows = picture_rows(w, h);
                Block { cols, rows: rows + 1, picture: rows }
            }
            (Kind::Pdf | Kind::Video, _) => one,
        }
    }
}

/// M6: the width one step wider or narrower, and the height to keep. `None` when the embed is
/// already as wide or as narrow as it goes.
pub fn resized(embed: &Embed, wider: bool, full_px: u32, cell_px: u32) -> Option<(u32, Option<u32>)> {
    let alt = parse_embed_alt(&embed.alt);
    let cell = cell_px.max(1);
    let full = full_px.max(cell);
    let current = alt.width.unwrap_or(full).min(full);
    // A tenth of the text's width, in whole cells and never less than two.
    let step = ((full / 10) / cell * cell).max(2 * cell);
    let least = MIN_EMBED_PX.max(4 * cell).min(full);
    let next =
        if wider { current.saturating_add(step).min(full) } else { current.saturating_sub(step).max(least) };
    (next != current || alt.width.is_none() && !wider).then_some((next, alt.height))
}

/// `text` cut into rows of at most `width` cells, at blanks where there are any. Each row
/// comes with the line of `text` it belongs to.
pub fn wrapped(text: &str, width: usize) -> Vec<(usize, String)> {
    use unicode_width::UnicodeWidthChar;
    let width = width.max(1);
    let mut rows = Vec::new();
    for (index, line) in text.split('\n').enumerate() {
        let mut row = String::new();
        let mut used = 0;
        for word in line.split_inclusive(' ') {
            let cells: usize = word.chars().map(|c| c.width().unwrap_or(0)).sum();
            if used + cells > width && used > 0 {
                rows.push((index, std::mem::take(&mut row).trim_end().to_owned()));
                used = 0;
            }
            if cells > width {
                // A word longer than a row is cut.
                for c in word.chars() {
                    let w = c.width().unwrap_or(0);
                    if used + w > width {
                        rows.push((index, std::mem::take(&mut row)));
                        used = 0;
                    }
                    row.push(c);
                    used += w;
                }
            } else {
                row.push_str(word);
                used += cells;
            }
        }
        rows.push((index, row.trim_end().to_owned()));
    }
    rows
}

fn say(buffer: &mut Buffer, area: Rect, row: u16, text: &str, style: Style) {
    if row < area.height && area.width > 0 {
        let width = usize::from(area.width);
        buffer.set_stringn(area.x, area.y + row, fit(text, width), width, style);
    }
}

/// Draws the picture for `key` with its first `skip` rows above `area`. Says so on the first
/// row when it cannot be shown; draws nothing while it is on its way.
pub fn draw_picture(
    attach: &mut State,
    key: &PictureKey,
    area: Rect,
    skip: u16,
    buffer: &mut Buffer,
    quiet: Style,
) {
    match attach.picture_of(key).cloned() {
        Some(Ok(picture)) => {
            SlicedImage::new(&picture.rows, SignedPosition { x: 0, y: -(skip as i16) }).render(area, buffer);
        }
        Some(Err(why)) if skip == 0 => say(buffer, area, 0, &why, quiet),
        _ => {}
    }
}

/// The rows of one block that are on screen: `area`, the first of them being row `first`.
fn paint_block(attach: &mut State, text: &str, first: u16, area: Rect, buffer: &mut Buffer, theme: &Theme) {
    let Some(embed) = embeds_in(text).into_iter().next() else { return };
    let quiet = Style::new().fg(theme.muted).bg(theme.bg);
    let block = attach.sizer.block(&embed, area.width);
    let src = source_key(&embed.src);
    let info = attach.info_of(&src).cloned();
    let whole = area;
    let area = Rect { width: block.cols.min(area.width), ..area };
    // Where row `index` of the block is on screen, if it is.
    let at = |index: u16| index.checked_sub(first).filter(|row| *row < area.height);
    if let Some(Err(why)) = &info {
        if let Some(row) = at(0) {
            say(buffer, area, row, why, quiet);
        }
        return;
    }
    let page = match &info {
        Some(Ok(Info::Pdf(pdf))) => Some(shown_page(attach, &embed, &src, pdf.page_count())),
        _ => None,
    };
    if block.picture > first {
        let mut key = attach.key(src.clone(), block.cols, block.picture);
        key.page = page.unwrap_or(0);
        let shown = Rect { height: (block.picture - first).min(area.height), ..area };
        draw_picture(attach, &key, shown, first, buffer, quiet);
    }
    match (embed.kind(), info) {
        // The page's picture, with what it is and how to open it beside it.
        (Kind::Pdf, Some(Ok(Info::Pdf(pdf)))) if block.picture > 0 => {
            let page = page.unwrap_or(1);
            let name = super::embed_name(attach, &embed);
            let beside = Rect {
                x: whole.x + block.cols + 2,
                width: whole.width.saturating_sub(block.cols + 2),
                ..whole
            };
            let lines =
                [format!("{name} · page {page} of {}", pdf.page_count()), PDF_PICTURE_HINT.to_owned()];
            for (index, line) in lines.iter().enumerate() {
                if let Some(row) = at(index as u16)
                    && beside.width > 4
                {
                    let style = if index == 0 { Style::new().fg(theme.text).bg(theme.bg) } else { quiet };
                    say(buffer, beside, row, line, style);
                }
            }
        }
        (Kind::Video, _) => {
            if let Some(row) = at(block.picture) {
                say(buffer, area, row, VIDEO_HINT, quiet);
            }
        }
        (Kind::Pdf, Some(Ok(Info::Pdf(pdf)))) => {
            let pages = pdf.page_count();
            let page = page.unwrap_or(1);
            if let Some(row) = at(0) {
                say(buffer, area, row, &format!("page {page} of {pages} · {PDF_HINT}"), quiet);
            }
            let body = pdf.pages.get(page as usize - 1).map(String::as_str).unwrap_or_default();
            let inner = Rect { x: area.x + 2.min(area.width), width: area.width.saturating_sub(2), ..area };
            let lines = wrapped(body, usize::from(inner.width));
            for index in 1..block.rows {
                let Some(row) = at(index) else { continue };
                buffer.set_stringn(area.x, area.y + row, "│", 1, Style::new().fg(theme.border).bg(theme.bg));
                if let Some((_, line)) = lines.get(usize::from(index) - 1) {
                    say(buffer, inner, row, line, Style::new().fg(theme.text).bg(theme.bg));
                }
            }
        }
        (Kind::Pdf, _) => {
            if let Some(row) = at(0) {
                say(buffer, area, row, READING_PDF, quiet);
            }
        }
        (Kind::Image, _) => {}
    }
}

/// The page a PDF embed shows: the one alt-pgdn turned to, else its link's `#page=N`, else 1.
pub fn shown_page(attach: &State, embed: &Embed, src: &Arc<str>, pages: u32) -> u32 {
    let linked = raven_core::attachments::attachment_position(&embed.src).page.max(1);
    attach.pdf_pages.get(src).copied().unwrap_or(linked).clamp(1, pages.max(1))
}

/// Paints the embeds of the rows on screen. The editor's own rows are painted already.
pub fn paint(attach: &mut State, open: &Open, view: &View, buffer: &mut Buffer, text: Rect, theme: &Theme) {
    let mut y = 0;
    while y < view.rows.len() && y < usize::from(text.height) {
        let row = &view.rows[y];
        let Some(first) = row.embed_row() else {
            // A card: what it shows is asked for here, where its line has no rows yet.
            if row.row == 0 && row.segs().iter().any(|seg| seg.text.starts_with('▣')) {
                card(attach, &line_text(open, row.line), row.layout.row_width(0), y, buffer, text, theme);
            }
            y += 1;
            continue;
        };
        let mut count = 1;
        while view.rows.get(y + count).is_some_and(|next| next.line == row.line && next.embed_row().is_some())
        {
            count += 1;
        }
        let height = (count as u16).min(text.height - y as u16);
        let area = Rect { y: text.y + y as u16, height, ..text };
        paint_block(attach, &line_text(open, row.line), first, area, buffer, theme);
        y += count;
    }
}

/// The card of an embed (`▣ name`): asks what the embed is, and with images switched off says
/// the picture's size after the name — `▣ name · 1200×800`.
fn card(
    attach: &mut State,
    line: &str,
    used: usize,
    y: usize,
    buffer: &mut Buffer,
    text: Rect,
    theme: &Theme,
) {
    let Some(embed) = embeds_in(line).into_iter().next() else { return };
    let info = attach.info_of(&source_key(&embed.src)).cloned();
    if attach.graphics != Graphics::Off {
        return;
    }
    let note = match info {
        Some(Ok(Info::Image { width, height })) => format!(" · {width}×{height}"),
        Some(Ok(Info::Pdf(pdf))) => format!(" · pdf · {} pages", pdf.page_count()),
        Some(Ok(Info::Video { .. })) => " · video".to_owned(),
        Some(Err(why)) => format!(" · {why}"),
        None => return,
    };
    let width = usize::from(text.width);
    if used < width {
        let quiet = Style::new().fg(theme.muted).bg(theme.bg);
        buffer.set_stringn(
            text.x + used as u16,
            text.y + y as u16,
            fit(&note, width - used),
            width - used,
            quiet,
        );
    }
}

/// A press on row `y` of the text. The left button on an embed's picture opens the viewer (the
/// desktop's click on an image); in reading view so does a press on a line with an embed or a
/// link to an attachment. The right button on a picture copies it (the desktop's context
/// menu there has the one item, "copy image"). `None`: the press is the editor's.
pub fn press(app: &mut App, button: MouseButton, y: u16) -> Option<Vec<Command>> {
    let open = app.note.as_mut()?;
    let reading = open.editor.mode() == Mode::Reading;
    let view = open.editor.view();
    let row = view.rows.get(usize::from(y))?;
    let on_block = row.embed_row().is_some();
    let text = line_text(open, row.line);
    let embed = embeds_in(&text).into_iter().next();
    match button {
        MouseButton::Left => {
            let opens = on_block || reading && (embed.is_some() || !file_links(&text).is_empty());
            if opens { super::open_line(app, &text) } else { None }
        }
        MouseButton::Right => {
            let embed = embed.filter(|embed| on_block && embed.kind() == Kind::Image)?;
            Some(vec![Command::Files(FilesRequest::CopyImage { src: source_key(&embed.src) })])
        }
        MouseButton::Middle => None,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    const ID: &str = "3f2b8c1e-5a4d-4e6f-9a7b-1c2d3e4f5a6b";

    fn line(alt: &str, title: &str) -> String {
        format!("![{alt}](http://127.0.0.1:1/api/files/{ID}/content{title})")
    }

    fn sizer(known: Result<Info, String>) -> Sizer {
        let sizer = Sizer::new(Graphics::Halfblocks, (8, 16));
        sizer.learn(&format!("file:{ID}").into(), &known);
        sizer
    }

    #[test]
    fn a_picture_takes_the_rows_of_its_shape_at_the_width_of_the_text() {
        let sizer = sizer(Ok(Info::Image { width: 400, height: 300 }));
        // 80 cells are 640 px; 4:3 makes 480 px, 30 rows of 16 px — capped.
        assert_eq!(sizer.rows(&line("cat", ""), 80), MAX_ROWS);
        // 40 cells are 320 px wide and 240 px tall: 15 rows.
        assert_eq!(sizer.rows(&line("cat", ""), 40), 15);
        // `|160`: 20 cells, 120 px tall, 8 rows — whatever the text's width.
        assert_eq!(
            sizer.block(&embeds_in(&line("cat|160", ""))[0], 80),
            Block { cols: 20, rows: 8, picture: 8 }
        );
        // Wider than the text: the text's width.
        assert_eq!(sizer.block(&embeds_in(&line("cat|4000", ""))[0], 40).cols, 40);
        // `|WxH`: the height as written.
        assert_eq!(sizer.rows(&line("cat|160x64", ""), 80), 4);
    }

    #[test]
    fn a_line_without_an_embed_or_with_an_unknown_picture_keeps_no_rows() {
        let unknown = Sizer::new(Graphics::Halfblocks, (8, 16));
        assert_eq!(unknown.rows(&line("cat", ""), 80), 0);
        assert_eq!(unknown.rows("plain text", 80), 0);
        // A PDF and a video say what they are on one row until more is known.
        assert_eq!(unknown.rows(&line("📄 a.pdf", " \"open:x\""), 80), 1);
        assert_eq!(unknown.rows(&line("clip.mp4", " \"video\""), 80), 1);
    }

    #[test]
    fn a_pdf_a_video_and_a_failure_have_their_rows() {
        let pdf = sizer(Ok(Info::Pdf(Arc::default())));
        // With a renderer the page is a picture at half the text's width: 300×400 points in
        // 40 cells of 8 px is 320×427 px, 27 rows of 16 — capped at 20 (the pane), and at
        // `inline_max_rows` when that is less.
        let drawn = super::super::worker::PdfText { sizes: vec![(300, 400)], ..Default::default() };
        let pictured = sizer(Ok(Info::Pdf(Arc::new(drawn))));
        let embed = embeds_in(&line("📄 a.pdf", " \"open:x\""))[0].clone();
        assert_eq!(pictured.block(&embed, 80), Block { cols: 40, rows: MAX_ROWS, picture: MAX_ROWS });
        assert!(pictured.set_cap(12));
        assert_eq!(pictured.block(&embed, 80), Block { cols: 40, rows: 12, picture: 12 });
        assert_eq!(pictured.block(&embed, 20), Block { cols: 10, rows: 7, picture: 7 });
        assert_eq!(pdf.rows(&line("📄 a.pdf", " \"open:x\""), 80), PDF_ROWS);
        assert_eq!(pdf.rows(&line("📄 a.pdf|600x400", " \"open:x\""), 80), MAX_ROWS);
        assert_eq!(pdf.rows(&line("📄 a.pdf|600x96", " \"open:x\""), 80), 6);
        let video = sizer(Ok(Info::Video { thumbnail: Some((320, 160)) }));
        assert_eq!(
            video.block(&embeds_in(&line("clip.mp4|160", " \"video\""))[0], 80),
            Block { cols: 20, rows: 6, picture: 5 }
        );
        assert_eq!(sizer(Ok(Info::Video { thumbnail: None })).rows(&line("clip.mp4", " \"video\""), 80), 1);
        let failed = sizer(Err("attachment unavailable. retry when connected.".to_owned()));
        assert_eq!(failed.rows(&line("cat", ""), 80), 1);
        failed.forget_failures();
        assert_eq!(failed.rows(&line("cat", ""), 80), 0);
    }

    #[test]
    fn images_switched_off_keep_no_rows() {
        let sizer = sizer(Ok(Info::Image { width: 400, height: 300 }));
        sizer.set_graphics(Graphics::Off, (8, 16));
        assert_eq!(sizer.rows(&line("cat", ""), 80), 0);
    }

    #[test]
    fn a_resize_steps_by_a_tenth_of_the_text_and_stays_inside_it() {
        let embed = |alt: &str| embeds_in(&line(alt, "")).remove(0);
        // 88 cells of 8 px: 704 px; a step is 64 px (8 cells, 70 px rounded down to cells).
        assert_eq!(resized(&embed("cat"), false, 704, 8), Some((640, None)));
        assert_eq!(resized(&embed("cat|640"), false, 704, 8), Some((576, None)));
        assert_eq!(resized(&embed("cat|640"), true, 704, 8), Some((704, None)));
        assert_eq!(resized(&embed("cat|704"), true, 704, 8), None);
        assert_eq!(resized(&embed("cat"), true, 704, 8), None);
        // Never narrower than the desktop's 80 px, and the height stays.
        assert_eq!(resized(&embed("cat|96"), false, 704, 8), Some((80, None)));
        assert_eq!(resized(&embed("cat|80"), false, 704, 8), None);
        assert_eq!(resized(&embed("📄 a.pdf|640x400"), false, 704, 8), Some((576, Some(400))));
    }

    #[test]
    fn text_wraps_at_blanks_and_keeps_its_lines() {
        assert_eq!(
            wrapped("one two three\n\nfour", 8),
            [(0, "one two".to_owned()), (0, "three".to_owned()), (1, String::new()), (2, "four".to_owned())]
        );
        assert_eq!(
            wrapped("abcdefghij", 4),
            [(0, "abcd".to_owned()), (0, "efgh".to_owned()), (0, "ij".to_owned())]
        );
        assert_eq!(wrapped("", 4), [(0, String::new())]);
    }
}
