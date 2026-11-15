//! A picture in a terminal's protocol (v2 V6): the decoded pixels, scaled to the box they get,
//! turned into ratatui-image's row-sliced protocols — kitty graphics with Unicode placeholders,
//! iTerm2 inline images (one per row, so a picture scrolled half off still shows its rows),
//! sixel, or half-blocks.
//!
//! The protocols are built here rather than through ratatui-image's `Picker`: every `Picker`
//! constructor looks at `TERM` and, inside tmux, runs `tmux set -p allow-passthrough on` —
//! changing the user's tmux behind their back, once a picture. Here tmux passthrough is used
//! only when the user has it on (`probe.rs`), and then the escapes are wrapped for it
//! (`\ePtmux;…\e\\`). Sixel is the one protocol still made through a `Picker`, kept for the
//! whole run, because its band slicing is private to ratatui-image; it is only chosen outside
//! tmux, or inside it with passthrough already on, so that `tmux set` changes nothing.

use std::sync::atomic::{AtomicU32, Ordering};

use image::DynamicImage;
use image::imageops::FilterType;
use ratatui::layout::Size;
use ratatui_image::picker::{Picker, ProtocolType};
use ratatui_image::protocol::Protocol;
use ratatui_image::protocol::halfblocks::Halfblocks;
use ratatui_image::protocol::iterm2::Iterm2;
use ratatui_image::protocol::kitty::Kitty;
use ratatui_image::sliced::SlicedProtocol;
use ratatui_image::{FontSize, Resize};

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

/// Builds pictures for one protocol and cell size; holds the sixel `Picker`.
pub struct Encoder {
    sixel: Option<((u16, u16), Picker)>,
}

impl Default for Encoder {
    fn default() -> Self {
        Self::new()
    }
}

impl Encoder {
    pub const fn new() -> Self {
        Self { sixel: None }
    }

    #[allow(deprecated)]
    fn sixel_picker(&mut self, cell: (u16, u16)) -> &Picker {
        if self.sixel.as_ref().is_none_or(|(at, _)| *at != cell) {
            let mut picker = Picker::from_fontsize(FontSize::new(cell.0.max(1), cell.1.max(1)));
            picker.set_protocol_type(ProtocolType::Sixel);
            self.sixel = Some((cell, picker));
        }
        &self.sixel.as_ref().expect("just made").1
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
    ) -> Result<(SlicedProtocol, (u16, u16)), String> {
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
                SlicedProtocol::Halfblocks(Halfblocks::new(source, size).map_err(failed)?)
            }
            Graphics::Kitty => {
                SlicedProtocol::Kitty(Kitty::new(scaled(), size, kitty_id(), tmux, false).map_err(failed)?)
            }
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
                    rows.push(Protocol::ITerm2(one));
                }
                SlicedProtocol::Sliced(rows)
            }
            Graphics::Sixel => {
                let picker = self.sixel_picker(cell);
                SlicedProtocol::new_with_resize(picker, scaled(), size, Resize::Fit(None)).map_err(failed)?
            }
        };
        let got = sliced.size();
        Ok((sliced, (got.width, got.height)))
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
