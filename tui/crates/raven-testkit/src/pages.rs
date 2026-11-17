//! Handwritten page fixtures that look like what ravenh exports (`exportPreviewToFile`: the
//! page fill, the template's ruling, then the ink): thin dark strokes on light paper, so a
//! test that only sees flat bands of colour — or blank paper — fails.

use image::{Rgb, RgbImage};

/// The page's paper (the specs' pale green).
pub const PAPER: [u8; 3] = [225, 236, 228];
/// The template's ruling: a few levels off the paper, as GoodNotes-style lines are.
pub const RULE: [u8; 3] = [205, 216, 210];
/// The pen's ink: near black.
pub const INK: [u8; 3] = [24, 28, 40];

/// A page `width` × `height` px (US Letter's proportions at 612 × 792): ruled every 1/20 of
/// its height, with three lines of "writing" (waves of 2-px strokes), a slanted stroke and a
/// circle, all in [`INK`]. Strokes are about 1/300 of the page wide, like a pen on an iPad.
pub fn written_page(width: u32, height: u32) -> RgbImage {
    let mut page = RgbImage::from_pixel(width, height, Rgb(PAPER));
    let thick = (width / 300).max(1);
    let step = (height / 20).max(2);
    for y in (step..height).step_by(step as usize) {
        for x in 0..width {
            page.put_pixel(x, y, Rgb(RULE));
        }
    }
    let mut dot = |x: f64, y: f64| {
        for dx in 0..thick {
            for dy in 0..thick {
                let (px, py) = (x as u32 + dx, y as u32 + dy);
                if px < width && py < height {
                    page.put_pixel(px, py, Rgb(INK));
                }
            }
        }
    };
    let (w, h) = (f64::from(width), f64::from(height));
    // Three lines of cursive-ish waves in the top half.
    for line in 0..3 {
        let base = h * (0.15 + 0.1 * f64::from(line));
        let mut x = w * 0.1;
        while x < w * 0.88 {
            dot(x, base + h * 0.018 * (x / (w * 0.02)).sin());
            x += 0.25;
        }
    }
    // A slanted stroke and a circle in the bottom half.
    let mut t = 0.0;
    while t < 1.0 {
        dot(w * (0.15 + 0.35 * t), h * (0.55 + 0.3 * t));
        t += 0.0005;
    }
    let mut a: f64 = 0.0;
    while a < std::f64::consts::TAU {
        dot(w * 0.7 + w * 0.15 * a.cos(), h * 0.7 + w * 0.15 * a.sin());
        a += 0.001;
    }
    page
}

/// [`written_page`] as PNG bytes.
pub fn written_page_png(width: u32, height: u32) -> Vec<u8> {
    let mut bytes = Vec::new();
    written_page(width, height)
        .write_to(&mut std::io::Cursor::new(&mut bytes), image::ImageFormat::Png)
        .expect("a page encodes");
    bytes
}
