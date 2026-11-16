//! Pictures back out of what a terminal was sent (v2 V6): the kitty graphics protocol, iTerm2
//! inline images and sixel are decoded into RGBA, so a test can compare the pixels the app
//! wrote with the picture it meant — no graphics terminal needed. tmux passthrough
//! (`ESC P tmux; … ESC \`, escapes doubled inside) is unwrapped first.

use base64::Engine as _;
use image::{Rgba, RgbaImage};

/// One picture found in the output, in the order it was sent.
#[derive(Clone, Debug)]
pub struct Found {
    /// `kitty`, `iterm2` or `sixel`.
    pub protocol: &'static str,
    /// The kitty image id; 0 for the others.
    pub id: u32,
    pub image: RgbaImage,
    /// Where in the output it began.
    pub at: usize,
}

/// The output with every tmux passthrough sequence replaced by what it carries.
pub fn unwrap_tmux(raw: &[u8]) -> Vec<u8> {
    const START: &[u8] = b"\x1bPtmux;";
    let mut out = Vec::with_capacity(raw.len());
    let mut at = 0;
    while at < raw.len() {
        if raw[at..].starts_with(START) {
            at += START.len();
            while at < raw.len() {
                match (raw[at], raw.get(at + 1)) {
                    (0x1b, Some(0x1b)) => {
                        out.push(0x1b);
                        at += 2;
                    }
                    (0x1b, Some(b'\\')) => {
                        at += 2;
                        break;
                    }
                    (byte, _) => {
                        out.push(byte);
                        at += 1;
                    }
                }
            }
        } else {
            out.push(raw[at]);
            at += 1;
        }
    }
    out
}

/// Whether the output wraps anything in tmux passthrough.
pub fn has_tmux_passthrough(raw: &[u8]) -> bool {
    raw.windows(7).any(|window| window == b"\x1bPtmux;")
}

fn find(haystack: &[u8], needle: &[u8], from: usize) -> Option<usize> {
    haystack.get(from..)?.windows(needle.len()).position(|window| window == needle).map(|at| at + from)
}

fn b64(text: &[u8]) -> Option<Vec<u8>> {
    let compact: Vec<u8> = text.iter().copied().filter(|byte| !byte.is_ascii_whitespace()).collect();
    base64::engine::general_purpose::STANDARD.decode(compact).ok()
}

/// Every kitty transmission (`ESC _ G … ; payload ESC \`, chunked with `m=1`), as RGBA. Only
/// raw RGBA (`f=32`) and RGB (`f=24`) are decoded, uncompressed.
pub fn kitty(raw: &[u8]) -> Vec<Found> {
    let raw = unwrap_tmux(raw);
    let mut found = Vec::new();
    // The transmission being read: its first chunk's keys, the payload so far, where it began.
    type Params = Vec<(String, String)>;
    let mut open: Option<(Params, Vec<u8>, usize)> = None;
    let mut at = 0;
    while let Some(start) = find(&raw, b"\x1b_G", at) {
        let Some(end) = find(&raw, b"\x1b\\", start) else { break };
        let body = &raw[start + 3..end];
        at = end + 2;
        let (params, payload) = match body.iter().position(|byte| *byte == b';') {
            Some(semi) => (&body[..semi], &body[semi + 1..]),
            None => (body, &b""[..]),
        };
        let params: Vec<(String, String)> = String::from_utf8_lossy(params)
            .split(',')
            .filter_map(|pair| pair.split_once('=').map(|(k, v)| (k.to_owned(), v.to_owned())))
            .collect();
        let get = |key: &str, list: &[(String, String)]| {
            list.iter().find(|(k, _)| k == key).map(|(_, v)| v.clone())
        };
        let more = get("m", &params).is_some_and(|m| m == "1");
        match &mut open {
            Some((_, data, _)) => data.extend_from_slice(payload),
            None => {
                if get("a", &params).as_deref() == Some("q") {
                    continue;
                }
                open = Some((params.clone(), payload.to_vec(), start));
            }
        }
        if more {
            continue;
        }
        let Some((first, data, began)) = open.take() else { continue };
        let Some(bytes) = b64(&data) else { continue };
        // raven never compresses (`o=z` needs the terminal to say it can inflate).
        if get("o", &first).is_some() {
            continue;
        }
        let number = |key: &str| get(key, &first).and_then(|v| v.parse::<u32>().ok()).unwrap_or(0);
        let (w, h, format) = (number("s"), number("v"), number("f"));
        let image = match format {
            32 => RgbaImage::from_raw(w, h, bytes),
            24 => RgbaImage::from_fn(w, h, |x, y| {
                let i = ((y * w + x) * 3) as usize;
                Rgba([bytes[i], bytes[i + 1], bytes[i + 2], 255])
            })
            .into(),
            _ => None,
        };
        if let Some(image) = image {
            found.push(Found { protocol: "kitty", id: number("i"), image, at: began });
        }
    }
    found
}

/// How many kitty placeholder cells (U+10EEEE) the output has.
pub fn kitty_placeholders(raw: &[u8]) -> usize {
    String::from_utf8_lossy(raw).matches('\u{10EEEE}').count()
}

/// Every iTerm2 inline image (`ESC ] 1337;File=…:base64 BEL`), decoded.
pub fn iterm2(raw: &[u8]) -> Vec<Found> {
    let raw = unwrap_tmux(raw);
    let mut found = Vec::new();
    let mut at = 0;
    while let Some(start) = find(&raw, b"\x1b]1337;File=", at) {
        let Some(colon) = find(&raw, b":", start) else { break };
        let Some(end) = find(&raw, b"\x07", colon) else { break };
        at = end + 1;
        if let Some(bytes) = b64(&raw[colon + 1..end])
            && let Ok(image) = image::load_from_memory(&bytes)
        {
            found.push(Found { protocol: "iterm2", id: 0, image: image.to_rgba8(), at: start });
        }
    }
    found
}

/// The iTerm2 images the screen holds after the output: each image is drawn at the cursor
/// position last set before it (`ESC [ row ; col H`, as ratatui writes), a later one at the
/// same place replacing it. ratatui only rewrites cells that changed, so a row whose image is
/// the same as before is not sent again — the screen, not the stream, has the whole picture.
pub fn iterm2_screen(raw: &[u8]) -> std::collections::BTreeMap<(u32, u32), RgbaImage> {
    let raw = unwrap_tmux(raw);
    let mut screen = std::collections::BTreeMap::new();
    let mut cursor = (1u32, 1u32);
    let mut at = 0;
    while at < raw.len() {
        if raw[at] == 0x1b && raw.get(at + 1) == Some(&b'[') {
            let mut end = at + 2;
            while end < raw.len() && (raw[end].is_ascii_digit() || raw[end] == b';') {
                end += 1;
            }
            if raw.get(end) == Some(&b'H') {
                let text = String::from_utf8_lossy(&raw[at + 2..end]).into_owned();
                let mut parts = text.split(';').map(|part| part.parse::<u32>().unwrap_or(1));
                cursor = (parts.next().unwrap_or(1), parts.next().unwrap_or(1));
                at = end + 1;
                continue;
            }
        }
        if raw[at..].starts_with(b"\x1b]1337;File=") {
            let Some(colon) = find(&raw, b":", at) else { break };
            let Some(end) = find(&raw, b"\x07", colon) else { break };
            if let Some(bytes) = b64(&raw[colon + 1..end])
                && let Ok(image) = image::load_from_memory(&bytes)
            {
                screen.insert(cursor, image.to_rgba8());
            }
            at = end + 1;
            continue;
        }
        // Clearing the screen takes every picture with it.
        if raw[at..].starts_with(b"\x1b[2J") {
            screen.clear();
            at += 4;
            continue;
        }
        // Any other escape sequence (colours, modes, OSC) writes no cell.
        if raw[at] == 0x1b {
            at += skip_escape(&raw[at..]);
            continue;
        }
        // Text written on the cell a picture row starts on replaces it, as in the terminal.
        if raw[at] >= 0x20 && (raw[at] & 0xc0) != 0x80 {
            screen.remove(&cursor);
            cursor.1 += 1;
        }
        at += 1;
    }
    screen
}

/// The length of the escape sequence at the start of `raw` (CSI, OSC, or a two-byte one).
fn skip_escape(raw: &[u8]) -> usize {
    match raw.get(1) {
        Some(b'[') => {
            let mut end = 2;
            while end < raw.len() && !(0x40..=0x7e).contains(&raw[end]) {
                end += 1;
            }
            (end + 1).min(raw.len())
        }
        Some(b']') | Some(b'P') | Some(b'_') => {
            let mut end = 2;
            while end < raw.len() {
                if raw[end] == 0x07 {
                    return end + 1;
                }
                if raw[end] == 0x1b && raw.get(end + 1) == Some(&b'\\') {
                    return end + 2;
                }
                end += 1;
            }
            raw.len()
        }
        Some(_) => 2,
        None => 1,
    }
}

/// The picture the iTerm2 rows at column `col` make, from row `from` down while they follow
/// each other with the same width.
pub fn iterm2_picture_at(
    screen: &std::collections::BTreeMap<(u32, u32), RgbaImage>,
    col: u32,
    from: u32,
) -> Option<RgbaImage> {
    let mut rows = Vec::new();
    let mut row = from;
    while let Some(image) = screen.get(&(row, col)) {
        if rows.first().is_some_and(|first: &Found| first.image.width() != image.width()) {
            break;
        }
        rows.push(Found { protocol: "iterm2", id: 0, image: image.clone(), at: 0 });
        row += 1;
    }
    stack_rows(&rows)
}

/// iTerm2 rows sent one after the other (ratatui-image sends a picture a row at a time, so a
/// half-scrolled one keeps its rows): consecutive images of the same width, stacked.
pub fn stack_rows(rows: &[Found]) -> Option<RgbaImage> {
    let width = rows.first()?.image.width();
    let rows: Vec<&Found> = rows.iter().take_while(|row| row.image.width() == width).collect();
    let height = rows.iter().map(|row| row.image.height()).sum();
    let mut out = RgbaImage::new(width, height);
    let mut y = 0;
    for row in rows {
        image::imageops::replace(&mut out, &row.image, 0, i64::from(y));
        y += row.image.height();
    }
    Some(out)
}

/// Every sixel image (`ESC P … q … ESC \`), decoded: colour registers (`#n;2;r;g;b` in percent),
/// repeats (`!n`), carriage returns (`$`) and new bands (`-`). Pixels never painted stay
/// transparent.
pub fn sixel(raw: &[u8]) -> Vec<Found> {
    let raw = unwrap_tmux(raw);
    let mut found = Vec::new();
    let mut at = 0;
    while let Some(start) = find(&raw, b"\x1bP", at) {
        let Some(end) = find(&raw, b"\x1b\\", start) else { break };
        at = end + 2;
        let body = &raw[start + 2..end];
        let Some(q) = body.iter().position(|byte| *byte == b'q') else { continue };
        if !body[..q].iter().all(|byte| byte.is_ascii_digit() || *byte == b';') {
            continue;
        }
        if let Some(image) = decode_sixel(&body[q + 1..]) {
            found.push(Found { protocol: "sixel", id: 0, image, at: start });
        }
    }
    found
}

fn decode_sixel(data: &[u8]) -> Option<RgbaImage> {
    let mut palette = vec![[0u8, 0, 0]; 1024];
    let mut pixels: Vec<(u32, u32, [u8; 3])> = Vec::new();
    let (mut x, mut band, mut colour) = (0u32, 0u32, 0usize);
    let (mut width, mut height) = (0u32, 0u32);
    let mut declared: Option<(u32, u32)> = None;
    let mut i = 0;
    let number = |i: &mut usize| {
        let start = *i;
        while *i < data.len() && data[*i].is_ascii_digit() {
            *i += 1;
        }
        std::str::from_utf8(&data[start..*i]).ok()?.parse::<u32>().ok()
    };
    while i < data.len() {
        match data[i] {
            b'"' => {
                i += 1;
                let mut values = Vec::new();
                loop {
                    values.push(number(&mut i).unwrap_or(0));
                    if i < data.len() && data[i] == b';' {
                        i += 1;
                    } else {
                        break;
                    }
                }
                if values.len() >= 4 {
                    declared = Some((values[2], values[3]));
                }
            }
            b'#' => {
                i += 1;
                let register = number(&mut i).unwrap_or(0) as usize % palette.len();
                if i < data.len() && data[i] == b';' {
                    let mut values = Vec::new();
                    while i < data.len() && data[i] == b';' {
                        i += 1;
                        values.push(number(&mut i).unwrap_or(0));
                    }
                    if values.len() >= 4 && values[0] == 2 {
                        let pct = |v: u32| ((v.min(100) * 255 + 50) / 100) as u8;
                        palette[register] = [pct(values[1]), pct(values[2]), pct(values[3])];
                    }
                }
                colour = register;
            }
            b'!' => {
                i += 1;
                let count = number(&mut i).unwrap_or(1);
                if i < data.len() && (0x3f..=0x7e).contains(&data[i]) {
                    let bits = data[i] - 0x3f;
                    for _ in 0..count {
                        paint(&mut pixels, x, band, bits, palette[colour]);
                        x += 1;
                    }
                    i += 1;
                }
                width = width.max(x);
            }
            b'$' => {
                x = 0;
                i += 1;
            }
            b'-' => {
                x = 0;
                band += 1;
                i += 1;
            }
            byte @ 0x3f..=0x7e => {
                paint(&mut pixels, x, band, byte - 0x3f, palette[colour]);
                x += 1;
                width = width.max(x);
                i += 1;
            }
            _ => i += 1,
        }
        height = height.max(band * 6 + 6);
    }
    let (w, h) = declared.filter(|(w, h)| *w > 0 && *h > 0).unwrap_or((width, height));
    if w == 0 || h == 0 {
        return None;
    }
    let mut image = RgbaImage::new(w, h);
    for (px, py, [r, g, b]) in pixels {
        if px < w && py < h {
            image.put_pixel(px, py, Rgba([r, g, b, 255]));
        }
    }
    Some(image)
}

fn paint(pixels: &mut Vec<(u32, u32, [u8; 3])>, x: u32, band: u32, bits: u8, colour: [u8; 3]) {
    for bit in 0..6u8 {
        if bits & (1 << bit) != 0 {
            pixels.push((x, band * 6 + u32::from(bit), colour));
        }
    }
}

/// The mean difference per channel (0–255) between `got` and `want` scaled to `got`'s size,
/// over the pixels `got` has (transparent ones are skipped).
pub fn mean_difference(got: &RgbaImage, want: &RgbaImage) -> f64 {
    let want =
        image::imageops::resize(want, got.width(), got.height(), image::imageops::FilterType::Triangle);
    let (mut total, mut count) = (0u64, 0u64);
    for (a, b) in got.pixels().zip(want.pixels()) {
        if a[3] == 0 {
            continue;
        }
        for c in 0..3 {
            total += u64::from(a[c].abs_diff(b[c]));
        }
        count += 3;
    }
    if count == 0 { f64::MAX } else { total as f64 / count as f64 }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn tmux_passthrough_is_unwrapped() {
        let wrapped = b"a\x1bPtmux;\x1b\x1b_Gi=1;QUFB\x1b\x1b\\\x1b\\b";
        assert_eq!(unwrap_tmux(wrapped), b"a\x1b_Gi=1;QUFB\x1b\\b");
        assert!(has_tmux_passthrough(wrapped));
    }

    #[test]
    fn a_sixel_band_is_decoded() {
        // Two pixels wide, six tall: register 1 red, all six bits (`~`) twice.
        let raw = b"\x1bPq\"1;1;2;6#1;2;100;0;0#1!2~-\x1b\\";
        let found = sixel(raw);
        assert_eq!(found.len(), 1);
        let image = &found[0].image;
        assert_eq!(image.dimensions(), (2, 6));
        assert_eq!(image.get_pixel(1, 5), &Rgba([255, 0, 0, 255]));
    }
}
