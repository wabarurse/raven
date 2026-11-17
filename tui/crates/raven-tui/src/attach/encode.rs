//! A picture in a terminal's protocol (v2 V6): the decoded pixels, scaled to the box they get,
//! turned into ratatui-image's row-sliced protocols — kitty graphics with Unicode placeholders,
//! iTerm2 inline images (one per row, so a picture scrolled half off still shows its rows),
//! sixel, or half-blocks.
//!
//! The protocols are built here rather than through ratatui-image's `Picker`: every `Picker`
//! constructor looks at `TERM` and, inside tmux, runs `tmux set -p allow-passthrough on` —
//! changing the user's tmux behind their back, once a picture. Here tmux passthrough is used
//! only when the user has it on (`probe.rs`), and then the escapes are wrapped for it
//! (`\ePtmux;…\e\\`). No `Picker` is made at all.
//!
//! What is drawn of a picture scrolled part-way out is [`Rows::render`]'s, not ratatui-image's
//! `SlicedImage`: for a picture cut at the top *and* the bottom (taller than what shows it —
//! a page in the viewer at fit width or zoomed in, a tall hnote page) its iTerm2 rows and sixel
//! bands drew as many rows too many as were cut at the top, past the area: onto the status
//! rows, and a sixel running past the last row scrolls a real terminal's whole screen (found
//! for the owner's 2026-11-16 scrolling report, `tests/pty/wheel_pictures.rs`). Kitty and
//! half-blocks crop right there and still go through it.

use std::num::NonZeroU16;
use std::sync::atomic::{AtomicU32, Ordering};

use image::DynamicImage;
use image::imageops::FilterType;
use ratatui::buffer::{Buffer, CellDiffOption};
use ratatui::layout::{Rect, Size};
use ratatui::widgets::Widget;
use ratatui_image::protocol::halfblocks::Halfblocks;
use ratatui_image::protocol::iterm2::Iterm2;
use ratatui_image::protocol::kitty::Kitty;
use ratatui_image::protocol::sixel::Sixel;
use ratatui_image::sliced::{SignedPosition, SlicedImage, SlicedProtocol};

use super::worker::Graphics;

/// The box a picture is fitted into, in cells. `rows == 0`: as tall as the width makes it
/// (a PDF page at fit width, scrolled in the viewer).
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Fit {
    pub cols: u16,
    pub rows: u16,
}

/// How many pixels a picture of `size` gets in `fit` at `cell`: scaled up or down to fit,
/// proportions kept.
pub fn fitted_pixels(size: (u32, u32), fit: Fit, cell: (u16, u16)) -> (u32, u32) {
    let (w, h) = (f64::from(size.0.max(1)), f64::from(size.1.max(1)));
    let box_w = f64::from(fit.cols.max(1)) * f64::from(cell.0.max(1));
    let scale = if fit.rows == 0 {
        box_w / w
    } else {
        (box_w / w).min(f64::from(fit.rows) * f64::from(cell.1.max(1)) / h)
    };
    (((w * scale).round() as u32).max(1), ((h * scale).round() as u32).max(1))
}

/// The cells `pixels` cover.
pub fn cells_for(pixels: (u32, u32), cell: (u16, u16)) -> (u16, u16) {
    let cw = u32::from(cell.0.max(1));
    let ch = u32::from(cell.1.max(1));
    (
        pixels.0.div_ceil(cw).min(u32::from(u16::MAX)) as u16,
        pixels.1.div_ceil(ch).min(u32::from(u16::MAX)) as u16,
    )
}

/// A fresh kitty image id: different between runs (a second raven in another pane must not
/// replace this one's pictures) and never 0. The high byte is carried by a diacritic, the low
/// three by the placeholder's colour.
fn kitty_id() -> u32 {
    static NEXT: AtomicU32 = AtomicU32::new(0);
    let seed = std::process::id().wrapping_mul(2_654_435_761);
    loop {
        let n = NEXT.fetch_add(1, Ordering::Relaxed);
        let id = seed.wrapping_add(n.wrapping_mul(97)) | 1;
        if id != 0 {
            return id;
        }
    }
}

/// Builds pictures for one protocol and cell size.
#[derive(Default)]
pub struct Encoder;

impl Encoder {
    pub const fn new() -> Self {
        Self
    }

    /// `image` fitted into `fit` as `graphics` draws it, and the cells it takes. `small` is a
    /// ready-made half-block source (a handwritten page shrunk keeping its ink, `ink.rs`).
    pub fn sliced(
        &mut self,
        image: &DynamicImage,
        fit: Fit,
        cell: (u16, u16),
        graphics: Graphics,
        tmux: bool,
        small: Option<&dyn Fn((u16, u16)) -> DynamicImage>,
    ) -> Result<(Rows, (u16, u16)), String> {
        let failed =
            |error: ratatui_image::errors::Errors| format!("this picture could not be drawn: {error}");
        let pixels = fitted_pixels((image.width(), image.height()), fit, cell);
        let cells = cells_for(pixels, cell);
        let size = Size::new(cells.0.max(1), cells.1.max(1));
        let scaled = || image.resize_exact(pixels.0, pixels.1, FilterType::Triangle);
        let sliced = match graphics {
            Graphics::Off => return Err("images are switched off".to_owned()),
            Graphics::Halfblocks => {
                let source = match small {
                    Some(shrink) => shrink(cells),
                    None => image.clone(),
                };
                Rows::Sliced(SlicedProtocol::Halfblocks(Halfblocks::new(source, size).map_err(failed)?))
            }
            Graphics::Kitty => Rows::Sliced(SlicedProtocol::Kitty(
                Kitty::new(scaled(), size, kitty_id(), tmux, false).map_err(failed)?,
            )),
            Graphics::Iterm2 => {
                let scaled = scaled();
                let row = u32::from(cell.1.max(1));
                let mut rows = Vec::with_capacity(usize::from(size.height));
                for index in 0..u32::from(size.height) {
                    let y = index * row;
                    if y >= scaled.height() {
                        break;
                    }
                    let part = scaled.crop_imm(0, y, scaled.width(), row.min(scaled.height() - y));
                    let one = Iterm2::new(part, Size::new(size.width, 1), tmux).map_err(failed)?;
                    rows.push(one.data);
                }
                Rows::Iterm2 { rows, width: size.width }
            }
            Graphics::Sixel => {
                let sixel = Sixel::new(scaled(), size, false).map_err(failed)?;
                Rows::Sixel(SixelBands::parse(&sixel.data, size, cell.1, tmux)?)
            }
        };
        let got = sliced.size();
        Ok((sliced, (got.width, got.height)))
    }
}

/// The width ratatui-image gives the cell that carries an escape (so the escape's bytes do not
/// count as cells).
const UNIT_WIDTH: CellDiffOption = CellDiffOption::ForcedWidth(NonZeroU16::MIN);

/// A picture ready for the screen, a row at a time: what [`Rows::render`] draws of it when it
/// is scrolled part-way out.
pub enum Rows {
    /// Kitty (Unicode placeholders) and half-blocks: ratatui-image crops these right.
    Sliced(SlicedProtocol),
    /// iTerm2: one inline image a row (a picture half scrolled keeps its rows), as escapes.
    Iterm2 { rows: Vec<String>, width: u16 },
    /// Sixel: the bands of one image, sent from the first row in view to the last.
    Sixel(SixelBands),
}

impl Rows {
    /// The size in cells.
    pub fn size(&self) -> Size {
        match self {
            Rows::Sliced(sliced) => sliced.size(),
            Rows::Iterm2 { rows, width } => Size::new(*width, rows.len() as u16),
            Rows::Sixel(bands) => bands.size,
        }
    }

    /// Draws the picture's rows from `skip` on into `area` (from its top-left cell): as many as
    /// fit in it and the picture has, never a row outside it.
    pub fn render(&self, area: Rect, skip: u16, buf: &mut Buffer) {
        let size = self.size();
        let shown = size.height.saturating_sub(skip).min(area.height);
        if shown == 0 || area.width == 0 {
            return;
        }
        match self {
            Rows::Sliced(sliced) => {
                let area = Rect { height: shown, ..area };
                SlicedImage::new(sliced, SignedPosition { x: 0, y: -(skip.min(i16::MAX as u16) as i16) })
                    .render(area, buf);
            }
            Rows::Iterm2 { rows, width } => {
                // A row is only drawn whole (ratatui-image's rule): narrower than the picture, none.
                if area.width < *width {
                    return;
                }
                for (index, row) in rows.iter().skip(usize::from(skip)).take(usize::from(shown)).enumerate() {
                    let at = Rect { x: area.x, y: area.y + index as u16, width: *width, height: 1 };
                    carry(buf, at, row);
                }
            }
            Rows::Sixel(bands) => {
                if area.width < bands.size.width {
                    return;
                }
                let area = Rect { width: bands.size.width, height: shown, ..area };
                carry(buf, area, &bands.sequence(skip, shown));
            }
        }
    }
}

/// An escape that draws over `area`: in its first cell (counted one cell wide), the other
/// cells left to the picture (never written by ratatui).
fn carry(buf: &mut Buffer, area: Rect, escape: &str) {
    let mut cells = area.positions();
    if let Some(first) = cells.next()
        && let Some(cell) = buf.cell_mut(first)
    {
        cell.set_symbol(escape).set_diff_option(UNIT_WIDTH);
    }
    for position in cells {
        if let Some(cell) = buf.cell_mut(position) {
            cell.set_diff_option(CellDiffOption::Skip);
        }
    }
}

/// One sixel image split into its bands (six pixel rows each), so the rows in view are sent
/// as an image of their own: from the first band wholly below the top of the area to the last
/// wholly above its bottom (at most five pixel rows short at either end, never outside it).
pub struct SixelBands {
    size: Size,
    cell_height: u16,
    tmux: bool,
    /// `ESC P … q`.
    intro: String,
    /// The raster attributes up to the height (`"1;1;W;`), if there were any.
    raster: Option<String>,
    /// The colour registers.
    colours: String,
    bands: Vec<String>,
}

impl SixelBands {
    /// Splits an encoded sixel (`ESC P … q "1;1;W;H #… bands ESC \`), anything before the
    /// `ESC P` dropped (the encoder's own clearing).
    fn parse(data: &str, size: Size, cell_height: u16, tmux: bool) -> Result<Self, String> {
        let bad =
            || "this picture could not be drawn: the sixel encoder said something unexpected".to_owned();
        let start = data.find("\x1bP").ok_or_else(bad)?;
        let data = &data[start..];
        let q = data.find('q').ok_or_else(bad)?;
        let intro = data[..=q].to_owned();
        let body = data[q + 1..].trim_end_matches("\x1b\\");
        let bytes = body.as_bytes();
        let mut at = 0;
        let digits = |at: &mut usize| {
            while *at < bytes.len() && (bytes[*at].is_ascii_digit() || bytes[*at] == b';') {
                *at += 1;
            }
        };
        let mut raster = None;
        if bytes.first() == Some(&b'"') {
            at = 1;
            digits(&mut at);
            let attributes = &body[1..at];
            let mut parts: Vec<&str> = attributes.split(';').collect();
            if parts.len() == 4 {
                parts.pop();
                raster = Some(format!("\"{};", parts.join(";")));
            }
        }
        // Colour definitions: `#n;2;r;g;b` (`#n` alone selects a colour: band data begins).
        let colours_start = at;
        while at < bytes.len() && bytes[at] == b'#' {
            let mut end = at + 1;
            digits(&mut end);
            if !body[at + 1..end].contains(';') {
                break;
            }
            at = end;
        }
        let colours = body[colours_start..at].to_owned();
        let mut bands: Vec<String> = body[at..].split('-').map(str::to_owned).collect();
        if bands.last().is_some_and(String::is_empty) {
            bands.pop();
        }
        Ok(Self { size, cell_height: cell_height.max(1), tmux, intro, raster, colours, bands })
    }

    /// The escape for rows `skip..skip + shown`: the cells cleared, then the bands in them.
    fn sequence(&self, skip: u16, shown: u16) -> String {
        use std::fmt::Write as _;
        let ch = usize::from(self.cell_height);
        let first = (usize::from(skip) * ch).div_ceil(6);
        let last = ((usize::from(skip) + usize::from(shown)) * ch / 6).min(self.bands.len());
        let bands = self.bands.get(first..last.max(first)).unwrap_or_default();
        let mut out = String::new();
        // Cleared first (as ratatui-image does), so what the bands leave out is not stale.
        if shown == 1 {
            let _ = write!(out, "\x1b[{}X", self.size.width);
        } else {
            for _ in 0..shown {
                let _ = write!(out, "\x1b[{}X\x1b[1B", self.size.width);
            }
            let _ = write!(out, "\x1b[{shown}A");
        }
        out.push_str(&self.intro);
        if let Some(raster) = &self.raster {
            let _ = write!(out, "{raster}{}", bands.len() * 6);
        }
        out.push_str(&self.colours);
        out.push_str(&bands.join("-"));
        if !bands.is_empty() {
            out.push('-');
        }
        out.push_str("\x1b\\");
        if self.tmux {
            // tmux passthrough: every escape doubled inside `ESC P tmux; … ESC \`.
            format!("\x1bPtmux;{}\x1b\\", out.replace('\x1b', "\x1b\x1b"))
        } else {
            out
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_picture_is_fitted_to_its_box_keeping_its_proportions() {
        // 600×800 into 30×20 cells of 10×20 px (300×400 px): height bound, 300×400.
        assert_eq!(fitted_pixels((600, 800), Fit { cols: 30, rows: 20 }, (10, 20)), (300, 400));
        // Into 60×10 cells: 600×200 px, height bound again: 150×200.
        assert_eq!(fitted_pixels((600, 800), Fit { cols: 60, rows: 10 }, (10, 20)), (150, 200));
        // Fit width (rows 0): as tall as it comes, scaled up too.
        assert_eq!(fitted_pixels((300, 400), Fit { cols: 60, rows: 0 }, (10, 20)), (600, 800));
        assert_eq!(cells_for((600, 800), (10, 20)), (60, 40));
        assert_eq!(cells_for((601, 801), (10, 20)), (61, 41));
    }

    #[test]
    fn kitty_ids_differ_and_are_never_zero() {
        let a = kitty_id();
        let b = kitty_id();
        assert_ne!(a, b);
        assert!(a != 0 && b != 0);
    }
}
