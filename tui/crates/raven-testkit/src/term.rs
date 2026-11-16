//! A screen that keeps pixels: the terminal's side of kitty graphics (Unicode placeholders),
//! iTerm2 inline images and sixel, replayed from what the app wrote, so a test can look at what
//! a graphics terminal would *show* after a run of frames — not only at the pictures it was
//! sent. Built for the owner's 2026-11-16 report "mouse-wheel scrolling breaks on pages with
//! images": a picture moved by a scroll must end up where the text says it is, with nothing of
//! it left behind on the rows it left.
//!
//! What it models, from the protocol docs (kitty `graphics-protocol` "Unicode placeholders",
//! iTerm2 "Inline Images Protocol", the VT340 sixel description as foot / WezTerm draw it):
//!
//! - text: the cursor (`CUP`, `CUU/CUD/CUF/CUB`, CR, LF, BS), printed characters (combining
//!   marks join the cell before), `ECH`, `ED 2`, `EL`; SGR only for the foreground colour;
//! - kitty: transmissions (`a=T`/`a=t`, chunked, raw RGBA / RGB) are kept by image id; a cell
//!   holding U+10EEEE shows the part of its image its row / column diacritics name, a cell
//!   without them continues the placeholder to its left (resolved when the screen is looked
//!   at, as kitty and Ghostty resolve it when they render);
//! - iTerm2 (`OSC 1337;File=`) and sixel (`DCS … q`): the pixels are laid at the cursor; a
//!   character printed into a cell, or a cell erased, clears the pixels on it. A sixel that
//!   runs past the last row would scroll a real screen: that is recorded in
//!   [`Screen::overflowed`].

use std::collections::HashMap;

use image::{Rgba, RgbaImage};

use crate::graphics;

const PLACEHOLDER: char = '\u{10EEEE}';

/// The row / column diacritics of the kitty protocol (`rowcolumn-diacritics.txt`), in order.
static DIACRITICS: [char; 297] = [
    '\u{305}',
    '\u{30D}',
    '\u{30E}',
    '\u{310}',
    '\u{312}',
    '\u{33D}',
    '\u{33E}',
    '\u{33F}',
    '\u{346}',
    '\u{34A}',
    '\u{34B}',
    '\u{34C}',
    '\u{350}',
    '\u{351}',
    '\u{352}',
    '\u{357}',
    '\u{35B}',
    '\u{363}',
    '\u{364}',
    '\u{365}',
    '\u{366}',
    '\u{367}',
    '\u{368}',
    '\u{369}',
    '\u{36A}',
    '\u{36B}',
    '\u{36C}',
    '\u{36D}',
    '\u{36E}',
    '\u{36F}',
    '\u{483}',
    '\u{484}',
    '\u{485}',
    '\u{486}',
    '\u{487}',
    '\u{592}',
    '\u{593}',
    '\u{594}',
    '\u{595}',
    '\u{597}',
    '\u{598}',
    '\u{599}',
    '\u{59C}',
    '\u{59D}',
    '\u{59E}',
    '\u{59F}',
    '\u{5A0}',
    '\u{5A1}',
    '\u{5A8}',
    '\u{5A9}',
    '\u{5AB}',
    '\u{5AC}',
    '\u{5AF}',
    '\u{5C4}',
    '\u{610}',
    '\u{611}',
    '\u{612}',
    '\u{613}',
    '\u{614}',
    '\u{615}',
    '\u{616}',
    '\u{617}',
    '\u{657}',
    '\u{658}',
    '\u{659}',
    '\u{65A}',
    '\u{65B}',
    '\u{65D}',
    '\u{65E}',
    '\u{6D6}',
    '\u{6D7}',
    '\u{6D8}',
    '\u{6D9}',
    '\u{6DA}',
    '\u{6DB}',
    '\u{6DC}',
    '\u{6DF}',
    '\u{6E0}',
    '\u{6E1}',
    '\u{6E2}',
    '\u{6E4}',
    '\u{6E7}',
    '\u{6E8}',
    '\u{6EB}',
    '\u{6EC}',
    '\u{730}',
    '\u{732}',
    '\u{733}',
    '\u{735}',
    '\u{736}',
    '\u{73A}',
    '\u{73D}',
    '\u{73F}',
    '\u{740}',
    '\u{741}',
    '\u{743}',
    '\u{745}',
    '\u{747}',
    '\u{749}',
    '\u{74A}',
    '\u{7EB}',
    '\u{7EC}',
    '\u{7ED}',
    '\u{7EE}',
    '\u{7EF}',
    '\u{7F0}',
    '\u{7F1}',
    '\u{7F3}',
    '\u{816}',
    '\u{817}',
    '\u{818}',
    '\u{819}',
    '\u{81B}',
    '\u{81C}',
    '\u{81D}',
    '\u{81E}',
    '\u{81F}',
    '\u{820}',
    '\u{821}',
    '\u{822}',
    '\u{823}',
    '\u{825}',
    '\u{826}',
    '\u{827}',
    '\u{829}',
    '\u{82A}',
    '\u{82B}',
    '\u{82C}',
    '\u{82D}',
    '\u{951}',
    '\u{953}',
    '\u{954}',
    '\u{F82}',
    '\u{F83}',
    '\u{F86}',
    '\u{F87}',
    '\u{135D}',
    '\u{135E}',
    '\u{135F}',
    '\u{17DD}',
    '\u{193A}',
    '\u{1A17}',
    '\u{1A75}',
    '\u{1A76}',
    '\u{1A77}',
    '\u{1A78}',
    '\u{1A79}',
    '\u{1A7A}',
    '\u{1A7B}',
    '\u{1A7C}',
    '\u{1B6B}',
    '\u{1B6D}',
    '\u{1B6E}',
    '\u{1B6F}',
    '\u{1B70}',
    '\u{1B71}',
    '\u{1B72}',
    '\u{1B73}',
    '\u{1CD0}',
    '\u{1CD1}',
    '\u{1CD2}',
    '\u{1CDA}',
    '\u{1CDB}',
    '\u{1CE0}',
    '\u{1DC0}',
    '\u{1DC1}',
    '\u{1DC3}',
    '\u{1DC4}',
    '\u{1DC5}',
    '\u{1DC6}',
    '\u{1DC7}',
    '\u{1DC8}',
    '\u{1DC9}',
    '\u{1DCB}',
    '\u{1DCC}',
    '\u{1DD1}',
    '\u{1DD2}',
    '\u{1DD3}',
    '\u{1DD4}',
    '\u{1DD5}',
    '\u{1DD6}',
    '\u{1DD7}',
    '\u{1DD8}',
    '\u{1DD9}',
    '\u{1DDA}',
    '\u{1DDB}',
    '\u{1DDC}',
    '\u{1DDD}',
    '\u{1DDE}',
    '\u{1DDF}',
    '\u{1DE0}',
    '\u{1DE1}',
    '\u{1DE2}',
    '\u{1DE3}',
    '\u{1DE4}',
    '\u{1DE5}',
    '\u{1DE6}',
    '\u{1DFE}',
    '\u{20D0}',
    '\u{20D1}',
    '\u{20D4}',
    '\u{20D5}',
    '\u{20D6}',
    '\u{20D7}',
    '\u{20DB}',
    '\u{20DC}',
    '\u{20E1}',
    '\u{20E7}',
    '\u{20E9}',
    '\u{20F0}',
    '\u{2CEF}',
    '\u{2CF0}',
    '\u{2CF1}',
    '\u{2DE0}',
    '\u{2DE1}',
    '\u{2DE2}',
    '\u{2DE3}',
    '\u{2DE4}',
    '\u{2DE5}',
    '\u{2DE6}',
    '\u{2DE7}',
    '\u{2DE8}',
    '\u{2DE9}',
    '\u{2DEA}',
    '\u{2DEB}',
    '\u{2DEC}',
    '\u{2DED}',
    '\u{2DEE}',
    '\u{2DEF}',
    '\u{2DF0}',
    '\u{2DF1}',
    '\u{2DF2}',
    '\u{2DF3}',
    '\u{2DF4}',
    '\u{2DF5}',
    '\u{2DF6}',
    '\u{2DF7}',
    '\u{2DF8}',
    '\u{2DF9}',
    '\u{2DFA}',
    '\u{2DFB}',
    '\u{2DFC}',
    '\u{2DFD}',
    '\u{2DFE}',
    '\u{2DFF}',
    '\u{A66F}',
    '\u{A67C}',
    '\u{A67D}',
    '\u{A6F0}',
    '\u{A6F1}',
    '\u{A8E0}',
    '\u{A8E1}',
    '\u{A8E2}',
    '\u{A8E3}',
    '\u{A8E4}',
    '\u{A8E5}',
    '\u{A8E6}',
    '\u{A8E7}',
    '\u{A8E8}',
    '\u{A8E9}',
    '\u{A8EA}',
    '\u{A8EB}',
    '\u{A8EC}',
    '\u{A8ED}',
    '\u{A8EE}',
    '\u{A8EF}',
    '\u{A8F0}',
    '\u{A8F1}',
    '\u{AAB0}',
    '\u{AAB2}',
    '\u{AAB3}',
    '\u{AAB7}',
    '\u{AAB8}',
    '\u{AABE}',
    '\u{AABF}',
    '\u{AAC1}',
    '\u{FE20}',
    '\u{FE21}',
    '\u{FE22}',
    '\u{FE23}',
    '\u{FE24}',
    '\u{FE25}',
    '\u{FE26}',
    '\u{10A0F}',
    '\u{10A38}',
    '\u{1D185}',
    '\u{1D186}',
    '\u{1D187}',
    '\u{1D188}',
    '\u{1D189}',
    '\u{1D1AA}',
    '\u{1D1AB}',
    '\u{1D1AC}',
    '\u{1D1AD}',
    '\u{1D242}',
    '\u{1D243}',
    '\u{1D244}',
];

#[derive(Clone, Debug, Default)]
struct Cell {
    text: String,
    fg: Option<[u8; 3]>,
}

/// The terminal: text cells, the pixels laid by iTerm2 / sixel, kitty's images.
pub struct Screen {
    cols: u32,
    rows: u32,
    cell: (u32, u32),
    cells: Vec<Cell>,
    layer: RgbaImage,
    kitty: HashMap<u32, RgbaImage>,
    cursor: (u32, u32),
    fg: Option<[u8; 3]>,
    /// A sixel ran past the last row (a real terminal scrolls everything up).
    pub overflowed: bool,
}

fn diacritic_index(c: char) -> Option<u32> {
    DIACRITICS.iter().position(|d| *d == c).map(|i| i as u32)
}

impl Screen {
    /// A blank `cols`×`rows` screen of `cell`-pixel cells (width, height).
    pub fn new(cols: u16, rows: u16, cell: (u16, u16)) -> Self {
        let (cols, rows) = (u32::from(cols), u32::from(rows));
        let cell = (u32::from(cell.0.max(1)), u32::from(cell.1.max(1)));
        Self {
            cols,
            rows,
            cell,
            cells: vec![Cell::default(); (cols * rows) as usize],
            layer: RgbaImage::new(cols * cell.0, rows * cell.1),
            kitty: HashMap::new(),
            cursor: (0, 0),
            fg: None,
            overflowed: false,
        }
    }

    /// A screen after `raw` (tmux passthrough unwrapped first).
    pub fn replay(cols: u16, rows: u16, cell: (u16, u16), raw: &[u8]) -> Self {
        let mut screen = Self::new(cols, rows, cell);
        screen.feed(&graphics::unwrap_tmux(raw));
        screen
    }

    fn index(&self, row: u32, col: u32) -> Option<usize> {
        (row < self.rows && col < self.cols).then(|| (row * self.cols + col) as usize)
    }

    fn clear_pixels(&mut self, row: u32, col: u32) {
        let (cw, ch) = self.cell;
        for y in row * ch..(row + 1) * ch {
            for x in col * cw..(col + 1) * cw {
                if x < self.layer.width() && y < self.layer.height() {
                    self.layer.put_pixel(x, y, Rgba([0, 0, 0, 0]));
                }
            }
        }
    }

    fn erase(&mut self, row: u32, col: u32) {
        if let Some(i) = self.index(row, col) {
            self.cells[i] = Cell::default();
            self.clear_pixels(row, col);
        }
    }

    fn lay(&mut self, image: &RgbaImage) {
        let (cw, ch) = self.cell;
        let (x0, y0) = (self.cursor.1 * cw, self.cursor.0 * ch);
        if y0 + image.height() > self.layer.height() {
            self.overflowed = true;
        }
        for (x, y, px) in image.enumerate_pixels() {
            if px[3] == 0 {
                continue;
            }
            let (sx, sy) = (x0 + x, y0 + y);
            if sx < self.layer.width() && sy < self.layer.height() {
                self.layer.put_pixel(sx, sy, *px);
            }
        }
    }

    fn print(&mut self, c: char) {
        use unicode_width::UnicodeWidthChar as _;
        let width = if c == PLACEHOLDER { 1 } else { c.width().unwrap_or(0) as u32 };
        if width == 0 {
            // A combining mark: joins the cell before the cursor.
            let col = self.cursor.1.saturating_sub(1);
            if let Some(i) = self.index(self.cursor.0, col) {
                self.cells[i].text.push(c);
            }
            return;
        }
        let (row, col) = self.cursor;
        if let Some(i) = self.index(row, col) {
            self.cells[i] = Cell { text: c.to_string(), fg: self.fg };
            self.clear_pixels(row, col);
            for extra in 1..width {
                self.erase(row, col + extra);
            }
        }
        self.cursor.1 = (col + width).min(self.cols);
    }

    fn sgr(&mut self, params: &[u32]) {
        let mut i = 0;
        if params.is_empty() {
            self.fg = None;
        }
        while i < params.len() {
            match params[i] {
                0 | 39 => self.fg = None,
                38 if params.get(i + 1) == Some(&2) && i + 4 < params.len() => {
                    let p = |k: usize| params.get(i + k).copied().unwrap_or(0).min(255) as u8;
                    self.fg = Some([p(2), p(3), p(4)]);
                    i += 4;
                }
                38 | 48 if params.get(i + 1) == Some(&5) => i += 2,
                48 if params.get(i + 1) == Some(&2) => i += 4,
                _ => {}
            }
            i += 1;
        }
    }

    fn csi(&mut self, params: &str, final_byte: u8) {
        if params.starts_with(['?', '>', '<', '=']) {
            return;
        }
        let numbers: Vec<u32> =
            params.split(';').map(|p| p.split(':').next().unwrap_or("").parse().unwrap_or(0)).collect();
        let n = |i: usize, default: u32| numbers.get(i).copied().filter(|v| *v != 0).unwrap_or(default);
        match final_byte {
            b'H' | b'f' => {
                self.cursor = ((n(0, 1) - 1).min(self.rows - 1), (n(1, 1) - 1).min(self.cols - 1));
            }
            b'A' => self.cursor.0 = self.cursor.0.saturating_sub(n(0, 1)),
            b'B' => self.cursor.0 = (self.cursor.0 + n(0, 1)).min(self.rows - 1),
            b'C' => self.cursor.1 = (self.cursor.1 + n(0, 1)).min(self.cols - 1),
            b'D' => self.cursor.1 = self.cursor.1.saturating_sub(n(0, 1)),
            b'G' => self.cursor.1 = (n(0, 1) - 1).min(self.cols - 1),
            b'X' => {
                let (row, col) = self.cursor;
                for c in col..(col + n(0, 1)).min(self.cols) {
                    self.erase(row, c);
                }
            }
            b'K' => {
                let (row, col) = self.cursor;
                let range = match numbers.first().copied().unwrap_or(0) {
                    1 => 0..col + 1,
                    2 => 0..self.cols,
                    _ => col..self.cols,
                };
                for c in range {
                    self.erase(row, c);
                }
            }
            b'J' if matches!(numbers.first(), Some(2 | 3)) => {
                for row in 0..self.rows {
                    for col in 0..self.cols {
                        self.erase(row, col);
                    }
                }
            }
            b'm' => {
                let values: Vec<u32> = if params.is_empty() { Vec::new() } else { numbers.clone() };
                self.sgr(&values);
            }
            _ => {}
        }
    }

    /// Takes more output.
    pub fn feed(&mut self, raw: &[u8]) {
        let mut at = 0;
        while at < raw.len() {
            let byte = raw[at];
            match byte {
                0x1b => {
                    let Some(&next) = raw.get(at + 1) else { break };
                    match next {
                        b'[' => {
                            let mut end = at + 2;
                            while end < raw.len() && !(0x40..=0x7e).contains(&raw[end]) {
                                end += 1;
                            }
                            let Some(&final_byte) = raw.get(end) else { break };
                            let params = String::from_utf8_lossy(&raw[at + 2..end]).into_owned();
                            // Intermediates (`ESC [ 6 SP q`) are not cursor or text commands.
                            if !params.bytes().any(|b| (0x20..=0x2f).contains(&b)) {
                                self.csi(&params, final_byte);
                            }
                            at = end + 1;
                        }
                        b']' => {
                            let (body, end) = string_until(raw, at + 2, true);
                            if let Some(rest) = body.strip_prefix(b"1337;File=")
                                && let Some(colon) = rest.iter().position(|b| *b == b':')
                                && let Some(image) = decode_b64_image(&rest[colon + 1..])
                            {
                                self.lay(&image);
                            }
                            at = end;
                        }
                        b'P' => {
                            let (body, end) = string_until(raw, at + 2, false);
                            let mut whole = b"\x1bP".to_vec();
                            whole.extend_from_slice(body);
                            whole.extend_from_slice(b"\x1b\\");
                            if let Some(found) = graphics::sixel(&whole).into_iter().next() {
                                self.lay(&found.image);
                            }
                            at = end;
                        }
                        b'_' => {
                            // Kitty APCs come in chunks; gather the run of them and decode it.
                            let start = at;
                            let mut end = at;
                            loop {
                                let (_, after) = string_until(raw, end + 2, false);
                                end = after;
                                if !raw[end..].starts_with(b"\x1b_G") {
                                    break;
                                }
                            }
                            for found in graphics::kitty(&raw[start..end]) {
                                self.kitty.insert(found.id, found.image);
                            }
                            at = end;
                        }
                        b'(' | b')' => at += 3,
                        _ => at += 2,
                    }
                }
                b'\r' => {
                    self.cursor.1 = 0;
                    at += 1;
                }
                b'\n' => {
                    self.cursor.0 = (self.cursor.0 + 1).min(self.rows - 1);
                    at += 1;
                }
                0x08 => {
                    self.cursor.1 = self.cursor.1.saturating_sub(1);
                    at += 1;
                }
                0x00..=0x1f | 0x7f => at += 1,
                _ => {
                    let len = match byte {
                        0xf0..=0xf7 => 4,
                        0xe0..=0xef => 3,
                        0xc0..=0xdf => 2,
                        _ => 1,
                    };
                    let end = (at + len).min(raw.len());
                    if let Some(c) = std::str::from_utf8(&raw[at..end]).ok().and_then(|s| s.chars().next()) {
                        self.print(c);
                    }
                    at = end;
                }
            }
        }
    }

    /// The text of row `row` (placeholders as `▒`), trailing blanks removed.
    pub fn row_text(&self, row: u32) -> String {
        let mut out = String::new();
        for col in 0..self.cols {
            let cell = &self.cells[(row * self.cols + col) as usize];
            match cell.text.chars().next() {
                Some(PLACEHOLDER) => out.push('▒'),
                Some(c) => out.push(c),
                None => out.push(' '),
            }
        }
        out.trim_end().to_owned()
    }

    /// The screen as text, one line a row.
    pub fn text(&self) -> String {
        (0..self.rows).map(|row| self.row_text(row)).collect::<Vec<_>>().join("\n")
    }

    /// What the screen shows as pixels: the iTerm2 / sixel layer with every kitty placeholder
    /// painted from its image. Pixels no picture covers are transparent.
    pub fn pixels(&self) -> RgbaImage {
        let mut out = self.layer.clone();
        let (cw, ch) = self.cell;
        for row in 0..self.rows {
            // (image id, picture row, picture column) of the placeholder to the left.
            let mut left: Option<(u32, u32, u32)> = None;
            for col in 0..self.cols {
                let cell = &self.cells[(row * self.cols + col) as usize];
                let mut chars = cell.text.chars();
                if chars.next() != Some(PLACEHOLDER) {
                    left = None;
                    continue;
                }
                let marks: Vec<u32> = chars.filter_map(diacritic_index).collect();
                let low = cell.fg.map_or(0, |[r, g, b]| u32::from_be_bytes([0, r, g, b]));
                let continues = left.filter(|(id, _, _)| *id & 0x00ff_ffff == low);
                let high =
                    marks.get(2).copied().or_else(|| continues.map(|(id, _, _)| id >> 24)).unwrap_or(0);
                let id = (high << 24) | low;
                let pic_row = marks.first().copied().or(continues.map(|(_, r, _)| r)).unwrap_or(0);
                let pic_col = marks.get(1).copied().or(continues.map(|(_, _, c)| c + 1)).unwrap_or(0);
                left = Some((id, pic_row, pic_col));
                let Some(image) = self.kitty.get(&id) else { continue };
                for y in 0..ch {
                    for x in 0..cw {
                        let (ix, iy) = (pic_col * cw + x, pic_row * ch + y);
                        if ix < image.width() && iy < image.height() {
                            out.put_pixel(col * cw + x, row * ch + y, *image.get_pixel(ix, iy));
                        }
                    }
                }
            }
        }
        out
    }

    /// The rows (0-based) that show any pixel of a picture.
    pub fn picture_rows(&self) -> Vec<u32> {
        let pixels = self.pixels();
        let ch = self.cell.1;
        (0..self.rows)
            .filter(|row| {
                (row * ch..(row + 1) * ch)
                    .any(|y| (0..pixels.width()).any(|x| pixels.get_pixel(x, y)[3] != 0))
            })
            .collect()
    }

    /// The pixels of rows `from..to` (cells), as one picture, cut to the columns that hold any.
    pub fn picture_in_rows(&self, from: u32, to: u32) -> Option<RgbaImage> {
        let pixels = self.pixels();
        let ch = self.cell.1;
        let (y0, y1) = (from * ch, to.min(self.rows) * ch);
        let columns: Vec<u32> =
            (0..pixels.width()).filter(|x| (y0..y1).any(|y| pixels.get_pixel(*x, y)[3] != 0)).collect();
        let (x0, x1) = (*columns.first()?, *columns.last()? + 1);
        Some(image::imageops::crop_imm(&pixels, x0, y0, x1 - x0, y1 - y0).to_image())
    }
}

/// An OSC / DCS / APC body from `from` to its terminator; `bel`: BEL ends it too. Returns the
/// body and where the next byte after the terminator is.
fn string_until(raw: &[u8], from: usize, bel: bool) -> (&[u8], usize) {
    let mut i = from;
    while i < raw.len() {
        if bel && raw[i] == 0x07 {
            return (&raw[from..i], i + 1);
        }
        if raw[i] == 0x1b && raw.get(i + 1) == Some(&b'\\') {
            return (&raw[from..i], i + 2);
        }
        i += 1;
    }
    (&raw[from..], raw.len())
}

fn decode_b64_image(text: &[u8]) -> Option<RgbaImage> {
    use base64::Engine as _;
    let compact: Vec<u8> = text.iter().copied().filter(|b| !b.is_ascii_whitespace()).collect();
    let bytes = base64::engine::general_purpose::STANDARD.decode(compact).ok()?;
    Some(image::load_from_memory(&bytes).ok()?.to_rgba8())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_kitty_placeholder_row_continues_from_its_first_cell() {
        // Image 7 (2×2 cells of 1×1 px): red, green / blue, white.
        let image = RgbaImage::from_fn(2, 2, |x, y| match (x, y) {
            (0, 0) => Rgba([255, 0, 0, 255]),
            (1, 0) => Rgba([0, 255, 0, 255]),
            (0, 1) => Rgba([0, 0, 255, 255]),
            _ => Rgba([255, 255, 255, 255]),
        });
        let mut screen = Screen::new(4, 3, (1, 1));
        screen.kitty.insert(7, image);
        // Row 1 shows the picture's row 1: the first cell names it, the second continues.
        let row1 =
            format!("\x1b[38;2;0;0;7m\x1b[2;1H{PLACEHOLDER}{}{}{PLACEHOLDER}", DIACRITICS[1], DIACRITICS[0]);
        screen.feed(row1.as_bytes());
        let pixels = screen.pixels();
        assert_eq!(pixels.get_pixel(0, 1), &Rgba([0, 0, 255, 255]));
        assert_eq!(pixels.get_pixel(1, 1), &Rgba([255, 255, 255, 255]));
        assert_eq!(screen.picture_rows(), vec![1]);
        // Text over it takes it away.
        screen.feed(b"\x1b[2;1Hab");
        assert!(screen.picture_rows().is_empty());
    }

    #[test]
    fn iterm2_pixels_go_where_text_is_printed_over_them() {
        let mut png = Vec::new();
        RgbaImage::from_pixel(2, 2, Rgba([9, 9, 9, 255]))
            .write_to(&mut std::io::Cursor::new(&mut png), image::ImageFormat::Png)
            .expect("png");
        use base64::Engine as _;
        let b64 = base64::engine::general_purpose::STANDARD.encode(png);
        let mut screen = Screen::new(4, 4, (1, 1));
        screen.feed(format!("\x1b[2;2H\x1b]1337;File=inline=1:{b64}\x07").as_bytes());
        assert_eq!(screen.picture_rows(), vec![1, 2]);
        screen.feed(b"\x1b[3;2H\x1b[2X");
        assert_eq!(screen.picture_rows(), vec![1]);
    }
}
