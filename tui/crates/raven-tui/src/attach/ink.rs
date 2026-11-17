//! Shrinking a handwritten page for half-blocks without losing the writing.
//!
//! A page preview (ravenh's `exportPreviewToFile`: the page fill, the template's ruling, then
//! the ink) is ~1200 px wide; half-blocks give it ~60 × 80 "pixels". Averaging (the Triangle
//! filter ratatui-image uses, after a Nearest pass) spreads a 2 px stroke over a 20 px block, so
//! it comes out at a tenth of its contrast — the page reads as blank paper, and a template's
//! lines alias into flat bands. Here each block of the page becomes one pixel that is the
//! *ink* in it when there is any, else the paper: strokes stay as dark (or as light, on dark
//! paper) as they were, only thicker, and faint ruling disappears instead of banding.

use image::{Rgb, RgbImage};

/// How far (largest channel difference, 0–255) a pixel must be from the paper to count as ink.
/// GoodNotes-style ruling is a few levels off the fill; pen ink is far off it.
pub const INK_DISTANCE: u8 = 64;
/// A block is ink when at least one in this many of its pixels is (and at least one is).
const INK_SHARE: usize = 60;

fn distance(a: Rgb<u8>, b: Rgb<u8>) -> u8 {
    (0..3).map(|c| a[c].abs_diff(b[c])).max().unwrap_or(0)
}

/// The page's fill: the most common colour (to 4 bits a channel), averaged within that bucket.
pub fn paper(image: &RgbImage) -> Rgb<u8> {
    let (w, h) = image.dimensions();
    if w == 0 || h == 0 {
        return Rgb([255, 255, 255]);
    }
    // At most ~250k samples, on a grid.
    let step = ((u64::from(w) * u64::from(h) / 250_000) as f64).sqrt().ceil().max(1.0) as u32;
    let mut buckets = vec![(0u32, [0u64; 3]); 4096];
    for y in (0..h).step_by(step as usize) {
        for x in (0..w).step_by(step as usize) {
            let p = image.get_pixel(x, y);
            let bucket = &mut buckets
                [(usize::from(p[0] >> 4) << 8) | (usize::from(p[1] >> 4) << 4) | usize::from(p[2] >> 4)];
            bucket.0 += 1;
            for c in 0..3 {
                bucket.1[c] += u64::from(p[c]);
            }
        }
    }
    let (count, sums) = buckets.iter().max_by_key(|(count, _)| *count).copied().unwrap_or_default();
    let count = u64::from(count.max(1));
    Rgb([(sums[0] / count) as u8, (sums[1] / count) as u8, (sums[2] / count) as u8])
}

/// `image` shrunk to exactly `width` × `height`, keeping the ink (see the module docs).
pub fn shrink(image: &RgbImage, width: u32, height: u32) -> RgbImage {
    let (w, h) = image.dimensions();
    let (width, height) = (width.max(1), height.max(1));
    if w == 0 || h == 0 {
        return RgbImage::new(width, height);
    }
    let fill = paper(image);
    let span = |i: u32, of: u32, full: u32| {
        let from = (u64::from(i) * u64::from(full) / u64::from(of)) as u32;
        let to = ((u64::from(i + 1) * u64::from(full) / u64::from(of)) as u32).max(from + 1).min(full);
        (from.min(full - 1), to)
    };
    RgbImage::from_fn(width, height, |x, y| {
        let (x0, x1) = span(x, width, w);
        let (y0, y1) = span(y, height, h);
        let (mut ink, mut sums, mut all, mut total) = (0usize, [0u64; 3], [0u64; 3], 0usize);
        for sy in y0..y1 {
            for sx in x0..x1 {
                let p = *image.get_pixel(sx, sy);
                total += 1;
                for c in 0..3 {
                    all[c] += u64::from(p[c]);
                }
                if distance(p, fill) >= INK_DISTANCE {
                    ink += 1;
                    for c in 0..3 {
                        sums[c] += u64::from(p[c]);
                    }
                }
            }
        }
        if ink > 0 && ink * INK_SHARE >= total {
            let n = ink as u64;
            Rgb([(sums[0] / n) as u8, (sums[1] / n) as u8, (sums[2] / n) as u8])
        } else if distance(mean(all, total), fill) < INK_DISTANCE / 2 {
            // Paper with ruling, or a sliver of a stroke its neighbour block draws: paper.
            fill
        } else {
            mean(all, total)
        }
    })
}

fn mean(sums: [u64; 3], count: usize) -> Rgb<u8> {
    let n = count.max(1) as u64;
    Rgb([(sums[0] / n) as u8, (sums[1] / n) as u8, (sums[2] / n) as u8])
}

#[cfg(test)]
mod tests {
    use super::*;

    /// A Letter page at 2× (1224 × 1584): light paper, faint ruling every 40 px, and three
    /// handwritten-looking strokes 2–3 px wide in near-black ink.
    pub(crate) fn written_page(paper: [u8; 3], rule: [u8; 3], ink: [u8; 3]) -> RgbImage {
        let mut page = RgbImage::from_pixel(1224, 1584, Rgb(paper));
        for y in (0..1584).step_by(40) {
            for x in 0..1224 {
                page.put_pixel(x, y, Rgb(rule));
            }
        }
        // A wavy line of "writing" across the upper third, a slanted stroke, a circle.
        for x in 120..1100u32 {
            let y = 300.0 + 30.0 * ((x as f64) / 40.0).sin();
            for t in 0..3 {
                page.put_pixel(x, y as u32 + t, Rgb(ink));
            }
        }
        for t in 0..400u32 {
            for d in 0..2 {
                page.put_pixel(200 + t + d, 600 + t, Rgb(ink));
            }
        }
        for a in 0..2000 {
            let angle = f64::from(a) / 2000.0 * std::f64::consts::TAU;
            let (x, y) = (800.0 + 150.0 * angle.cos(), 900.0 + 150.0 * angle.sin());
            page.put_pixel(x as u32, y as u32, Rgb(ink));
            page.put_pixel(x as u32 + 1, y as u32, Rgb(ink));
        }
        page
    }

    fn inked(image: &RgbImage, ink: [u8; 3]) -> usize {
        image.pixels().filter(|p| distance(**p, Rgb(ink)) < 48).count()
    }

    #[test]
    fn thin_strokes_survive_where_averaging_loses_them() {
        let page = written_page([246, 244, 238], [226, 224, 220], [20, 20, 30]);
        let (w, h) = (60, 78);
        let ours = shrink(&page, w, h);
        let averaged = image::imageops::resize(&page, w, h, image::imageops::FilterType::Triangle);
        // The averaged page has no pixel anywhere near the ink; ours has the writing.
        assert_eq!(inked(&averaged, [20, 20, 30]), 0, "averaging washes the strokes out");
        let kept = inked(&ours, [20, 20, 30]);
        assert!(kept >= 60, "the strokes are drawn in ink colour: {kept} pixels");
        // And the ruling is gone rather than banded: every other pixel is the paper.
        let paper = ours.pixels().filter(|p| **p == Rgb([246, 244, 238])).count();
        assert_eq!(kept + paper, (w * h) as usize, "nothing but paper and ink");
    }

    #[test]
    fn light_ink_on_dark_paper_too() {
        // ravenh's dark paper (#2b2b2b) with its first ink (#F3F3F3) and a grid a few levels off.
        let page = written_page([0x2b, 0x2b, 0x2b], [0x36, 0x36, 0x36], [0xf3, 0xf3, 0xf3]);
        assert_eq!(paper(&page), Rgb([0x2b, 0x2b, 0x2b]));
        let ours = shrink(&page, 60, 78);
        assert!(inked(&ours, [0xf3, 0xf3, 0xf3]) >= 60);
    }

    #[test]
    fn a_picture_on_the_page_keeps_its_colour() {
        let mut page = RgbImage::from_pixel(400, 400, Rgb([250, 250, 250]));
        for y in 100..300 {
            for x in 100..300 {
                page.put_pixel(x, y, Rgb([200, 40, 40]));
            }
        }
        let ours = shrink(&page, 20, 20);
        assert_eq!(*ours.get_pixel(10, 10), Rgb([200, 40, 40]));
        assert_eq!(*ours.get_pixel(1, 1), Rgb([250, 250, 250]));
    }
}
