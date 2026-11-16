//! The segment map (plan §4, design 4): what one line looks like on screen and how its cells
//! relate to its source.
//!
//! A line is laid out in one of three forms — source, revealed (the caret's line in live
//! preview) or rendered — from the same spans of the inline pass. The result is visual rows of
//! segments; each segment is a source range, the text drawn for it, and whether it stands for
//! its range as one unit (a bullet, a checkbox, a tab). Cursor motion, selection painting and
//! mouse hits all go through [`Layout::col_of`] and [`Layout::offset_at`], so a hidden marker, a
//! glyph or a wide character is accounted for in exactly one place.
//!
//! Rows can also be virtual: drawn, but holding no source (the rule under a first-level
//! heading). Phase 6 reserves the rows of embeds and images the same way.

use unicode_segmentation::UnicodeSegmentation;
use unicode_width::UnicodeWidthStr;

use super::inline::{Face, Glyph, Role, Span};
use super::scan::LineKind;
use super::wrap::{self, TAB_WIDTH};

/// How a line is shown.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Form {
    /// Source mode: every character, styled.
    Source,
    /// The caret's line in live preview: source, except that a task box stays a box, as on the
    /// desktop (`taskCheckboxExtension` replaces it on every line).
    Revealed,
    /// Markers hidden, glyphs drawn.
    Rendered,
}

/// One run of a visual row.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Seg {
    /// The source chars it stands for, relative to the line.
    pub start: u32,
    pub end: u32,
    /// The first cell, counted from the left edge of the text area.
    pub x: u16,
    pub width: u16,
    /// What is drawn. For a plain segment this is the source text itself.
    pub text: Box<str>,
    pub face: Face,
    /// The whole segment is one step for the caret: a glyph, or a tab.
    pub unit: bool,
    pub glyph: Option<Glyph>,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct LayoutRow {
    /// The row's segments: a range of [`Layout::segs`].
    first: u32,
    last: u32,
    /// The source chars the row holds; rows cover the line without gaps.
    pub start: u32,
    pub end: u32,
    /// Cells left of the first segment (the hanging indent of a wrapped list item or quote).
    pub lead: u16,
    /// Drawn, but no source: the caret never rests here.
    pub virt: bool,
    /// A virtual row that is a line across the text column (under a first-level heading).
    pub rule: bool,
}

/// A row handed to [`Layout::assemble`] or [`Layout::push_virtual`]: its segments, placed.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct RowSpec {
    pub segs: Vec<Seg>,
    pub virt: bool,
    pub rule: bool,
    pub lead: u16,
}

/// What a line of a table was laid out for (E14): when any of it changes the line is laid out
/// again.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct TableMark {
    /// The cells' widths, the same for every line of the table.
    pub widths: std::rc::Rc<[u16]>,
    /// The cell shown as source — the one holding the caret — and the char of the line its
    /// source is shown up to (blanks typed at its end are part of it while it is being edited).
    pub focus: Option<(usize, u32)>,
    /// Header, separator, body, and whether it is the table's last line.
    pub role: (u8, bool),
}

/// What is painted behind or instead of a row's text.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Fill {
    None,
    /// The background of a code block, across the text column.
    Code,
    /// A horizontal rule across the text column.
    Rule,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Layout {
    pub form: Form,
    /// Chars in the line.
    pub len: u32,
    pub segs: Vec<Seg>,
    pub rows: Vec<LayoutRow>,
    pub fill: Fill,
    /// The language of a code block, shown at the right of its first line.
    pub badge: Option<Box<str>>,
    /// What rows after the first start with, `lead` cells wide: blanks, or the bars of a quote.
    pub lead_text: Box<str>,
    /// A source range the caret steps over in one go (the task box of a revealed line).
    pub atomic: Option<(u32, u32)>,
    /// Set on a line of a table drawn as a grid.
    pub table: Option<TableMark>,
    /// The line is an embed (K8) and the rows of its block follow.
    pub block: bool,
    /// The cells of a line of a table, left to right; empty for any other line.
    pub cells: Vec<CellBox>,
    /// How many of the last rows are kept for the line's embed (M5): virtual rows the widget
    /// draws the picture on.
    pub embed_rows: u16,
    /// The block of a note embed (K8) on this line.
    pub embed: Option<EmbedBlock>,
    /// Drawn `scale` times the base size (a heading in a terminal that sizes text): every
    /// segment's cells are already multiplied by it, its one text row is followed by
    /// `scale - 1` virtual rows the multicell characters cover, and a column inside a segment
    /// is `scale` cells a character cell. 1 for any other line.
    pub scale: u8,
}

/// Where a note embed's block is in a layout (K8).
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct EmbedBlock {
    /// The note a click on the block's first row opens; `None` when the block is a line of text.
    pub note: Option<String>,
    /// The block's first row; the rows from there on are the block.
    pub head: usize,
}

/// A cell of a table's line: where it is drawn and the source it holds.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct CellBox {
    pub x: u16,
    pub width: u16,
    /// Its text, in chars of the line. An empty cell is an empty range where the caret rests.
    pub start: u32,
    pub end: u32,
}

/// Which line of a table a layout is for.
pub const TABLE_HEADER: u8 = 0;
pub const TABLE_SEPARATOR: u8 = 1;
pub const TABLE_BODY: u8 = 2;

/// A piece of the line before wrapping: display chars `d` standing for source chars `s`.
struct Piece {
    d_start: u32,
    d_end: u32,
    s_start: u32,
    s_end: u32,
    face: Face,
    glyph: Option<Glyph>,
    /// Drawn as something other than its source, and one step for the caret: a glyph, the
    /// label of a link, the tag of an app link.
    unit: bool,
}

/// How a link of the line is shown (K1, K5, K6); the note index decides, so the editor fills
/// this in from [`super::inline::Link`].
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct LinkDecor {
    /// The link as written, and the text it shows.
    pub start: u32,
    pub end: u32,
    pub text: (u32, u32),
    /// What a rendered line shows instead of the text: `title › section` for `[[note#section]]`.
    pub label: Option<Box<str>>,
    /// The tag of a link to a known app, and its colour.
    pub badge: Option<(&'static str, (u8, u8, u8))>,
    /// It leads nowhere.
    pub missing: bool,
}

/// What the builder needs to know about the line besides its text.
pub struct LineInfo<'a> {
    pub kind: LineKind,
    pub spans: &'a [Span],
    /// Source chars of the block prefix that wrapped rows align after (0 for none).
    pub prefix: usize,
    /// The info string of a code block's first line.
    pub lang: Option<&'a str>,
    /// The links of the line, in order.
    pub links: &'a [LinkDecor],
    /// Rows to keep under the line for its embed (0 for none). Not kept in source mode.
    pub embed_rows: u16,
    /// The text size a heading asks for (owner 2026-11-16; the kitty text-sizing protocol, OSC
    /// 66): 1 is the base size. Honoured only for a line that fits on one row at that size —
    /// else the next size down — and never in source form. See [`Layout::scale`].
    pub scale: u8,
}

fn cells(grapheme: &str, col: usize) -> usize {
    if grapheme == "\t" { TAB_WIDTH - col % TAB_WIDTH } else { grapheme.width() }
}

impl Layout {
    /// Lays out `text` (one line, no line break) for a text area `width` cells wide.
    pub fn build(text: &str, info: &LineInfo, form: Form, width: usize) -> Self {
        let chars: Vec<char> = text.chars().collect();
        let len = chars.len() as u32;
        let rendered = form == Form::Rendered;
        let is_fence = matches!(info.kind, LineKind::FenceOpen | LineKind::FenceBody | LineKind::FenceClose);
        let mut layout = Layout {
            form,
            len,
            segs: Vec::new(),
            rows: Vec::new(),
            fill: if is_fence { Fill::Code } else { Fill::None },
            badge: None,
            lead_text: "".into(),
            atomic: None,
            table: None,
            block: false,
            cells: Vec::new(),
            embed_rows: 0,
            embed: None,
            scale: 1,
        };
        if info.kind == LineKind::FenceOpen
            && form != Form::Source
            && let Some(lang) = info.lang.filter(|lang| !lang.is_empty())
        {
            layout.badge = Some(lang.into());
        }

        // 1. Pieces: what is shown for each span in this form.
        let mut pieces: Vec<Piece> = Vec::with_capacity(info.spans.len());
        let mut display = String::with_capacity(text.len());
        let mut d = 0u32;
        for span in info.spans {
            let decor = info.links.iter().find(|link| link.start <= span.start && span.start < link.end);
            let missing = if decor.is_some_and(|link| link.missing) { Face::MISSING } else { 0 };
            if rendered && let Some(link) = decor {
                if span.start == link.start
                    && let Some((tag, color)) = link.badge
                {
                    // The tag stands before the link and holds no source.
                    let count = tag.chars().count() as u32 + 1;
                    display.push_str(tag);
                    display.push(' ');
                    pieces.push(Piece {
                        d_start: d,
                        d_end: d + count,
                        s_start: span.start,
                        s_end: span.start,
                        face: Face { color: Some(color), ..Face::of(Face::BADGE) },
                        glyph: None,
                        unit: true,
                    });
                    d += count;
                }
                if let Some(label) = &link.label
                    && span.role == Role::Text
                    && link.text.0 <= span.start
                    && span.start < link.text.1
                {
                    if span.start == link.text.0 {
                        let count = label.chars().count() as u32;
                        display.push_str(label);
                        pieces.push(Piece {
                            d_start: d,
                            d_end: d + count,
                            s_start: link.text.0,
                            s_end: link.text.1,
                            face: span.face.with(missing),
                            glyph: None,
                            unit: true,
                        });
                        d += count;
                    }
                    continue;
                }
            }
            let glyph = match span.role {
                Role::Text => None,
                Role::Mark if rendered => continue,
                Role::Mark => None,
                Role::Glyph(glyph) => match (form, glyph) {
                    (Form::Rendered, _) | (Form::Revealed, Glyph::Checkbox { .. }) => Some(glyph),
                    _ => None,
                },
            };
            if let Some(glyph) = glyph {
                if glyph == Glyph::Rule {
                    layout.fill = Fill::Rule;
                }
                if form == Form::Revealed {
                    layout.atomic = Some((span.start, span.end));
                }
                let shown = glyph.text();
                let count = shown.chars().count() as u32;
                display.push_str(&shown);
                pieces.push(Piece {
                    d_start: d,
                    d_end: d + count,
                    s_start: span.start,
                    s_end: span.end,
                    face: span.face,
                    glyph: Some(glyph),
                    unit: true,
                });
                d += count;
                continue;
            }
            // Markup shown as its characters reads as syntax.
            let face = match span.role {
                Role::Glyph(
                    Glyph::Rule
                    | Glyph::QuoteBar
                    | Glyph::Checkbox { .. }
                    | Glyph::Embed { .. }
                    | Glyph::Callout { .. },
                ) => span.face.with(Face::MARK),
                _ => span.face,
            }
            .with(missing);
            let count = span.end - span.start;
            display.extend(&chars[span.start as usize..span.end as usize]);
            match pieces.last_mut() {
                Some(last) if !last.unit && last.face == face && last.s_end == span.start => {
                    last.d_end += count;
                    last.s_end = span.end;
                }
                _ => pieces.push(Piece {
                    d_start: d,
                    d_end: d + count,
                    s_start: span.start,
                    s_end: span.end,
                    face,
                    glyph: None,
                    unit: false,
                }),
            }
            d += count;
        }

        // 2. The hanging indent: the cells the block prefix takes in this form.
        let mut hang = 0usize;
        let mut lead_text = String::new();
        if info.prefix > 0 {
            let prefix = info.prefix as u32;
            for piece in &pieces {
                if piece.s_start >= prefix {
                    break;
                }
                if let Some(glyph) = piece.glyph {
                    let shown = glyph.text();
                    hang += shown.width();
                    lead_text.push_str(if glyph == Glyph::QuoteBar { &shown } else { " " });
                    continue;
                }
                let take = (piece.s_end.min(prefix) - piece.s_start) as usize;
                let from = piece.s_start as usize;
                let slice: String = chars[from..from + take].iter().collect();
                for grapheme in slice.graphemes(true) {
                    let w = cells(grapheme, hang);
                    hang += w;
                    let bar = grapheme == ">" && info.kind == LineKind::Quote;
                    if bar {
                        lead_text.push_str(&Glyph::QuoteBar.text());
                    } else {
                        lead_text.extend(std::iter::repeat_n(' ', w));
                    }
                }
            }
            // Too narrow to hang anything: wrap to the edge instead.
            if hang * 2 > width {
                hang = 0;
                lead_text.clear();
            }
        }
        layout.lead_text = lead_text.into();

        // 3. Wrap what is displayed, then cut the pieces into rows.
        let wrapped = wrap::wrap_line_hanging(&display, width, hang);
        // What is displayed is usually the line itself; only otherwise is a second copy needed.
        let d_chars: Vec<char> = if display == text { Vec::new() } else { display.chars().collect() };
        let d_slice = |from: u32, to: u32| -> String {
            if d_chars.is_empty() {
                chars[from as usize..to as usize].iter().collect()
            } else {
                d_chars[from as usize..to as usize].iter().collect()
            }
        };
        let mut piece_at = 0usize;
        for (index, row) in wrapped.iter().enumerate() {
            let lead = if index == 0 { 0 } else { hang };
            let first = layout.segs.len() as u32;
            let mut col = 0usize;
            let mut row_start = None;
            while piece_at < pieces.len() && pieces[piece_at].d_start < row.end {
                let piece = &pieces[piece_at];
                let (from, to) = (piece.d_start.max(row.start), piece.d_end.min(row.end));
                if to > from || piece.d_start == piece.d_end {
                    let s_from = piece.s_start + if piece.unit { 0 } else { from - piece.d_start };
                    row_start.get_or_insert(s_from);
                    if piece.unit {
                        let shown = d_slice(from, to);
                        let w = shown.width();
                        layout.segs.push(Seg {
                            start: piece.s_start,
                            end: piece.s_end,
                            x: (lead + col) as u16,
                            width: w as u16,
                            text: shown.into(),
                            face: piece.face,
                            unit: true,
                            glyph: piece.glyph,
                        });
                        col += w;
                    } else {
                        push_plain(&mut layout.segs, &d_slice(from, to), s_from, piece.face, lead, &mut col);
                    }
                }
                if piece.d_end > row.end {
                    break;
                }
                piece_at += 1;
            }
            let start = if index == 0 { 0 } else { row_start.unwrap_or(len) };
            if let Some(previous) = layout.rows.last_mut() {
                previous.end = start;
            }
            layout.rows.push(LayoutRow {
                first,
                last: layout.segs.len() as u32,
                start,
                end: len,
                lead: lead as u16,
                virt: false,
                rule: false,
            });
        }

        // 3b. A heading in a terminal that sizes text: the largest size up to the one asked for
        //     at which the line still fits on its one row.
        if info.scale > 1 && form != Form::Source && layout.rows.len() == 1 && !is_fence {
            let natural = layout.row_width(0);
            if let Some(scale) = (2..=info.scale).rev().find(|s| natural * usize::from(*s) <= width) {
                for seg in &mut layout.segs {
                    seg.x *= u16::from(scale);
                    seg.width *= u16::from(scale);
                }
                layout.scale = scale;
                let at = layout.segs.len() as u32;
                for _ in 1..scale {
                    layout.rows.push(LayoutRow {
                        first: at,
                        last: at,
                        start: len,
                        end: len,
                        lead: 0,
                        virt: true,
                        rule: false,
                    });
                }
            }
        }

        // 4. Rows that hold no source. E2: a first-level heading gets a rule under it.
        if info.kind == LineKind::Heading(1) && form != Form::Source {
            let at = layout.segs.len() as u32;
            layout.rows.push(LayoutRow {
                first: at,
                last: at,
                start: len,
                end: len,
                lead: 0,
                virt: true,
                rule: true,
            });
        }
        // M5: the picture of an embed, also while the caret is on its line (the desktop keeps
        // the widget under the revealed source).
        if form != Form::Source {
            let at = layout.segs.len() as u32;
            for _ in 0..info.embed_rows {
                layout.rows.push(LayoutRow {
                    first: at,
                    last: at,
                    start: len,
                    end: len,
                    lead: 0,
                    virt: true,
                    rule: false,
                });
            }
            layout.embed_rows = info.embed_rows;
        }
        layout
    }

    /// A layout put together row by row (a line of a table, the head of an embed). Each text
    /// row holds the whole line; the segments carry their own cells and source.
    pub fn assemble(form: Form, len: u32, lead_text: &str, rows: Vec<RowSpec>) -> Self {
        let mut layout = Layout {
            form,
            len,
            segs: Vec::new(),
            rows: Vec::with_capacity(rows.len()),
            fill: Fill::None,
            badge: None,
            lead_text: lead_text.into(),
            atomic: None,
            table: None,
            block: false,
            cells: Vec::new(),
            embed_rows: 0,
            embed: None,
            scale: 1,
        };
        for row in rows {
            layout.push_row(row);
        }
        layout
    }

    fn push_row(&mut self, row: RowSpec) {
        let first = self.segs.len() as u32;
        self.segs.extend(row.segs);
        let (start, end) = if row.virt { (self.len, self.len) } else { (0, self.len) };
        self.rows.push(LayoutRow {
            first,
            last: self.segs.len() as u32,
            start,
            end,
            lead: row.lead,
            virt: row.virt,
            rule: row.rule,
        });
    }

    /// Adds a row as given (the rows of a note embed's block).
    pub fn push_spec(&mut self, row: RowSpec) {
        self.push_row(row);
    }

    /// Adds a row that holds no source under the line (the rows of an embed).
    pub fn push_virtual(&mut self, segs: Vec<Seg>, rule: bool) {
        self.push_row(RowSpec { segs, virt: true, rule, lead: 0 });
    }

    /// For one of the rows kept for the embed: which one, counted from the top of the picture.
    pub fn embed_row(&self, row: usize) -> Option<u16> {
        let first = self.rows.len() - usize::from(self.embed_rows);
        (row >= first).then(|| (row - first) as u16)
    }

    pub fn row_segs(&self, row: usize) -> &[Seg] {
        let row = &self.rows[row];
        &self.segs[row.first as usize..row.last as usize]
    }

    /// The rows the caret can rest on: the first of them and how many (a table's header has
    /// its top border above them; its separator has none).
    fn text_rows(&self) -> (usize, usize) {
        let first = self.rows.iter().position(|row| !row.virt).unwrap_or(0);
        (first, self.rows[first..].iter().take_while(|row| !row.virt).count())
    }

    /// The row holding source offset `at`. At a wrap boundary that is the lower row, unless
    /// `stick_end` says the caret belongs to the end of the upper one.
    pub fn row_of(&self, at: u32, stick_end: bool) -> usize {
        if self.table.is_some() {
            return self.table_row_of(at);
        }
        let (first, count) = self.text_rows();
        let rows = &self.rows[first..first + count];
        let mut row = rows.iter().rposition(|row| row.start <= at).unwrap_or(0);
        if stick_end && row > 0 && rows[row].start == at {
            row -= 1;
        }
        first + row
    }

    /// The cell column of source offset `at` in `row`. An offset inside hidden markup sits where
    /// the markup would be; one inside a unit sits before it.
    pub fn col_of(&self, row: usize, at: u32) -> usize {
        if !self.cells.is_empty() {
            let cell = self.cell_of_offset(at);
            let at = at.clamp(self.cells[cell].start, self.cells[cell].end);
            return Self::col_in(self.cell_segs(row, cell), usize::from(self.cells[cell].x), at, 1);
        }
        Self::col_in(self.row_segs(row), usize::from(self.rows[row].lead), at, usize::from(self.scale.max(1)))
    }

    fn col_in(segs: &[Seg], lead: usize, at: u32, scale: usize) -> usize {
        let mut col = lead;
        for seg in segs {
            if at <= seg.start {
                return usize::from(seg.x);
            }
            if at < seg.end {
                if seg.unit {
                    return usize::from(seg.x);
                }
                let mut pos = seg.start;
                let mut col = usize::from(seg.x);
                for grapheme in seg.text.graphemes(true) {
                    if pos >= at {
                        break;
                    }
                    col += grapheme.width() * scale;
                    pos += grapheme.chars().count() as u32;
                }
                return col;
            }
            col = usize::from(seg.x) + usize::from(seg.width);
        }
        col
    }

    /// Cells the row's text takes, the lead included.
    pub fn row_width(&self, row: usize) -> usize {
        self.row_segs(row)
            .last()
            .map_or(usize::from(self.rows[row].lead), |seg| usize::from(seg.x) + usize::from(seg.width))
    }

    /// The source offset at cell `col` of `row` — the boundary before whatever covers the cell,
    /// or after it for the right half of something wide — and the segment under the cell.
    /// Left of the text is the row's first position; right of it is the row's end.
    pub fn offset_at(&self, row: usize, col: usize) -> (u32, Option<&Seg>) {
        let info = &self.rows[row];
        if info.virt {
            return (self.len, None);
        }
        if !self.cells.is_empty() {
            let cell = self.cell_of_col(col);
            let segs = self.cell_segs(row, cell);
            // Below a cell's last row of text, and right of it, is the end of the cell.
            let last = self.rows.get(row + 1).is_none_or(|next| next.virt)
                || self.cell_segs(row + 1, cell).is_empty();
            let end = match segs.last() {
                Some(seg) if !last => seg.end,
                _ => self.cells[cell].end,
            };
            return Self::offset_in(segs, col, 1).unwrap_or((end, None));
        }
        // Past the text: the end of the row; on the line's last row that is the end of the line,
        // behind any hidden closing markers.
        Self::offset_in(self.row_segs(row), col, usize::from(self.scale.max(1))).unwrap_or((info.end, None))
    }

    fn offset_in(segs: &[Seg], col: usize, scale: usize) -> Option<(u32, Option<&Seg>)> {
        for seg in segs {
            let (x, w) = (usize::from(seg.x), usize::from(seg.width));
            if col >= x + w.max(1) {
                continue;
            }
            if col < x {
                return Some((seg.start, None));
            }
            if seg.unit {
                let past_middle = w > 1 && col >= x + w.div_ceil(2);
                return Some((if past_middle { seg.end } else { seg.start }, Some(seg)));
            }
            let mut at = x;
            let mut pos = seg.start;
            for grapheme in seg.text.graphemes(true) {
                let gw = grapheme.width() * scale;
                let chars = grapheme.chars().count() as u32;
                if col < at + gw.max(1) {
                    let past_middle = gw > 1 && col >= at + gw.div_ceil(2);
                    return Some((if past_middle { pos + chars } else { pos }, Some(seg)));
                }
                at += gw;
                pos += chars;
            }
            return Some((seg.end, Some(seg)));
        }
        None
    }

    /// The row's first caret position: the start of its first segment, so that Home on a
    /// rendered heading lands on its text.
    pub fn row_first(&self, row: usize) -> u32 {
        self.row_segs(row).first().map_or(self.rows[row].start, |seg| seg.start.max(self.rows[row].start))
    }

    /// The row's text as drawn, leading cells included (tests and snapshots read this).
    pub fn row_text(&self, row: usize) -> String {
        let info = &self.rows[row];
        let mut text = String::new();
        if self.table.is_some() {
            return self.table_row_text(row);
        }
        if info.rule {
            return Glyph::Rule.text().into_owned();
        }
        if info.lead > 0 {
            text.push_str(&self.lead_text);
        }
        for seg in self.row_segs(row) {
            text.push_str(&seg.text);
        }
        text
    }
}

/// The corners and joints of a table's border rows.
const BORDER_TOP: [char; 3] = ['┌', '┬', '┐'];
const BORDER_MIDDLE: [char; 3] = ['├', '┼', '┤'];
const BORDER_BOTTOM: [char; 3] = ['└', '┴', '┘'];

/// A cell of a table's line, laid out on its own at the width of its column.
pub struct CellSpec {
    pub start: u32,
    pub end: u32,
    /// The cell's text in pieces that each start a row (a rendered `<br>` separates two), with
    /// the char of the cell each starts at.
    pub parts: Vec<(u32, Layout)>,
    /// 0 left, 1 centre, 2 right.
    pub align: u8,
}

impl CellSpec {
    /// The rows of text the cell takes: the piece, its row, and the piece's place in the cell.
    fn rows(&self) -> impl Iterator<Item = (&Layout, usize, u32)> {
        self.parts.iter().flat_map(|(at, layout)| {
            (0..layout.rows.len())
                .take_while(|row| !layout.rows[*row].virt)
                .map(move |row| (layout, row, *at))
        })
    }
}

// --- tables (E14) ----------------------------------------------------------------------------
//
// A line of a table is drawn as one row of the grid: `│ cell │ cell │`, as many screen rows
// tall as its tallest cell wraps to. The header has the grid's top border above it, the
// separator line is the border under the header, and the last line has the bottom border below
// it — all rows without source. The borders are not segments: the painter draws them from the
// column widths, so a cell's segments are exactly its text.
impl Layout {
    /// The layout of one line of a table. `cells` is empty for the separator line.
    pub fn table_line(form: Form, len: u32, mark: TableMark, cells: Vec<CellSpec>) -> Self {
        let mut layout = Layout {
            form,
            len,
            segs: Vec::new(),
            rows: Vec::new(),
            fill: Fill::None,
            badge: None,
            lead_text: "".into(),
            atomic: None,
            table: None,
            block: false,
            cells: Vec::with_capacity(cells.len()),
            embed_rows: 0,
            embed: None,
            scale: 1,
        };
        let border = |layout: &mut Layout| {
            let at = layout.segs.len() as u32;
            layout.rows.push(LayoutRow {
                first: at,
                last: at,
                start: len,
                end: len,
                lead: 0,
                virt: true,
                rule: false,
            });
        };
        let (role, last) = mark.role;
        if role != TABLE_BODY {
            // The top border above the header; the separator line is itself a border.
            border(&mut layout);
        }
        if role != TABLE_SEPARATOR {
            let mut x = 2u16;
            for (cell, width) in cells.iter().zip(mark.widths.iter()) {
                layout.cells.push(CellBox { x, width: *width, start: cell.start, end: cell.end });
                x += width + 3;
            }
            let rows: Vec<Vec<(&Layout, usize, u32)>> =
                cells.iter().map(|cell| cell.rows().collect()).collect();
            let height = rows.iter().map(Vec::len).max().unwrap_or(1).max(1);
            for row in 0..height {
                let first = layout.segs.len() as u32;
                for ((cell, rows), place) in cells.iter().zip(&rows).zip(layout.cells.clone()) {
                    let Some(&(part, part_row, at)) = rows.get(row) else { continue };
                    let spare = usize::from(place.width).saturating_sub(part.row_width(part_row)) as u16;
                    let shift = place.x
                        + match cell.align {
                            1 => spare / 2,
                            2 => spare,
                            _ => 0,
                        };
                    for seg in part.row_segs(part_row) {
                        layout.segs.push(Seg {
                            start: seg.start + cell.start + at,
                            end: seg.end + cell.start + at,
                            x: seg.x + shift,
                            ..seg.clone()
                        });
                    }
                }
                layout.rows.push(LayoutRow {
                    first,
                    last: layout.segs.len() as u32,
                    start: 0,
                    end: len,
                    lead: 0,
                    virt: false,
                    rule: false,
                });
            }
        }
        if last {
            border(&mut layout);
        }
        layout.table = Some(mark);
        layout
    }

    /// The cell holding source offset `at`: the last one that starts at or before it.
    pub fn cell_of_offset(&self, at: u32) -> usize {
        self.cells.iter().rposition(|cell| cell.start <= at).unwrap_or(0)
    }

    /// The cell drawn at `col`; a border belongs to the cell on its right.
    fn cell_of_col(&self, col: usize) -> usize {
        self.cells.iter().rposition(|cell| usize::from(cell.x) <= col + 2).unwrap_or(0)
    }

    /// The segments of one cell on one row.
    fn cell_segs(&self, row: usize, cell: usize) -> &[Seg] {
        let segs = self.row_segs(row);
        let Some(place) = self.cells.get(cell) else { return &[] };
        let inside = |seg: &Seg| seg.x >= place.x && seg.x < place.x + place.width + 2;
        match segs.iter().position(inside) {
            Some(first) => {
                let count = segs[first..].iter().take_while(|seg| inside(seg)).count();
                &segs[first..first + count]
            }
            None => &[],
        }
    }

    /// The rows of the line on which `cell` has text: the first and the last. An empty cell
    /// has the line's first text row.
    pub fn cell_rows(&self, cell: usize) -> (usize, usize) {
        let first = self.rows.iter().position(|row| !row.virt).unwrap_or(0);
        let mut last = first;
        for row in first + 1..self.rows.len() {
            if self.rows[row].virt || self.cell_segs(row, cell).is_empty() {
                break;
            }
            last = row;
        }
        (first, last)
    }

    /// The source offset at cell column `col` of `row`, inside `cell` whatever is drawn there.
    pub fn cell_hit(&self, row: usize, cell: usize, col: usize) -> u32 {
        let Some(place) = self.cells.get(cell) else { return self.len };
        let segs = self.cell_segs(row, cell);
        let (_, last) = self.cell_rows(cell);
        let end = match segs.last() {
            Some(seg) if row < last => seg.end,
            _ => place.end,
        };
        let col = col.max(usize::from(place.x));
        Self::offset_in(segs, col, 1).map_or(end, |(at, _)| at)
    }

    /// The border under a table's last line, if `row` is it (a click there leaves the table).
    pub fn is_bottom_border(&self, row: usize) -> bool {
        self.table.as_ref().is_some_and(|mark| mark.role.1)
            && self.rows[row].virt
            && row > 0
            && row + 1 == self.rows.len()
    }

    fn table_row_of(&self, at: u32) -> usize {
        let first = self.rows.iter().position(|row| !row.virt).unwrap_or(0);
        if self.cells.is_empty() {
            return first;
        }
        let cell = self.cell_of_offset(at);
        let mut found = first;
        for row in first..self.rows.len() {
            if self.rows[row].virt {
                break;
            }
            if self.cell_segs(row, cell).first().is_some_and(|seg| seg.start <= at) {
                found = row;
            }
        }
        found
    }

    fn table_row_text(&self, row: usize) -> String {
        let Some(mark) = &self.table else { return String::new() };
        let mut text = String::new();
        if self.rows[row].virt {
            let (role, _) = mark.role;
            let [left, joint, right] = match (role, row) {
                (TABLE_HEADER, _) => BORDER_TOP,
                (TABLE_SEPARATOR, 0) => BORDER_MIDDLE,
                _ => BORDER_BOTTOM,
            };
            text.push(left);
            for (index, width) in mark.widths.iter().enumerate() {
                if index > 0 {
                    text.push(joint);
                }
                text.extend(std::iter::repeat_n('─', usize::from(*width) + 2));
            }
            text.push(right);
            return text;
        }
        let mut col = 0;
        for (index, width) in mark.widths.iter().enumerate() {
            text.push_str("│ ");
            col += 2;
            let end = col + usize::from(*width) + 1;
            for seg in self.cell_segs(row, index) {
                let x = usize::from(seg.x);
                text.extend(std::iter::repeat_n(' ', x.saturating_sub(col)));
                text.push_str(&seg.text);
                col = col.max(x) + usize::from(seg.width);
            }
            text.extend(std::iter::repeat_n(' ', end.saturating_sub(col)));
            col = end;
        }
        text.push('│');
        text
    }
}

/// Adds the segments of a run of plain text, with each tab as a unit of its own.
fn push_plain(segs: &mut Vec<Seg>, text: &str, mut start: u32, face: Face, lead: usize, col: &mut usize) {
    let mut run = String::new();
    let mut run_start = start;
    let mut run_x = *col;
    let flush = |segs: &mut Vec<Seg>, run: &mut String, run_start: u32, end: u32, x: usize, to: usize| {
        if !run.is_empty() {
            segs.push(Seg {
                start: run_start,
                end,
                x: (lead + x) as u16,
                width: (to - x) as u16,
                text: std::mem::take(run).into(),
                face,
                unit: false,
                glyph: None,
            });
        }
    };
    if !text.contains('\t') {
        let w = text.width();
        let count = text.chars().count() as u32;
        run.push_str(text);
        flush(segs, &mut run, start, start + count, *col, *col + w);
        *col += w;
        return;
    }
    for grapheme in text.graphemes(true) {
        let count = grapheme.chars().count() as u32;
        if grapheme == "\t" {
            flush(segs, &mut run, run_start, start, run_x, *col);
            let w = cells(grapheme, *col);
            segs.push(Seg {
                start,
                end: start + 1,
                x: (lead + *col) as u16,
                width: w as u16,
                text: " ".repeat(w).into(),
                face,
                unit: true,
                glyph: None,
            });
            *col += w;
            start += 1;
            run_start = start;
            run_x = *col;
        } else {
            run.push_str(grapheme);
            *col += grapheme.width();
            start += count;
        }
    }
    flush(segs, &mut run, run_start, start, run_x, *col);
}

#[cfg(test)]
mod tests {
    use super::super::inline;
    use super::*;

    fn kind_of(text: &str) -> (LineKind, u8) {
        let record = super::super::scan::scan_line(text, Default::default());
        (record.kind, record.depth)
    }

    fn build(text: &str, form: Form, width: usize) -> Layout {
        let (kind, depth) = kind_of(text);
        let spans = inline::spans(text, kind, depth, false);
        let prefix = match kind {
            LineKind::ListItem { .. } | LineKind::Task { .. } => inline::list_prefix_len(text),
            _ => 0,
        };
        Layout::build(
            text,
            &LineInfo { kind, spans: &spans, prefix, lang: None, links: &[], embed_rows: 0, scale: 1 },
            form,
            width,
        )
    }

    fn rows(layout: &Layout) -> Vec<String> {
        (0..layout.rows.len()).map(|row| layout.row_text(row)).collect()
    }

    #[test]
    fn the_three_forms_of_one_line() {
        let text = "- [ ] buy **milk**";
        assert_eq!(rows(&build(text, Form::Source, 40)), ["- [ ] buy **milk**"]);
        assert_eq!(rows(&build(text, Form::Revealed, 40)), ["- ☐ buy **milk**"]);
        assert_eq!(rows(&build(text, Form::Rendered, 40)), ["☐ buy milk"]);
        assert_eq!(build(text, Form::Revealed, 40).atomic, Some((2, 5)));
        assert_eq!(build(text, Form::Source, 40).atomic, None);
    }

    #[test]
    fn columns_and_offsets_agree_across_hidden_markers() {
        // "a **bold** z" is drawn "a bold z": cells 0..8.
        let layout = build("a **bold** z", Form::Rendered, 40);
        assert_eq!(rows(&layout), ["a bold z"]);
        // Every source offset has a cell; offsets inside the hidden `**` share the cell of what follows.
        let cols: Vec<usize> = (0..=12).map(|at| layout.col_of(0, at)).collect();
        assert_eq!(cols, [0, 1, 2, 2, 2, 3, 4, 5, 6, 6, 6, 7, 8]);
        // Every cell gives the offset of the character drawn there.
        let offsets: Vec<u32> = (0..9).map(|col| layout.offset_at(0, col).0).collect();
        assert_eq!(offsets, [0, 1, 4, 5, 6, 7, 10, 11, 12]);
        // A cell and its offset round-trip for every drawn character.
        for col in 0..8 {
            assert_eq!(layout.col_of(0, layout.offset_at(0, col).0), col);
        }
    }

    #[test]
    fn a_click_past_hidden_closing_markers_is_the_end_of_the_line() {
        let layout = build("say **this**", Form::Rendered, 40);
        assert_eq!(rows(&layout), ["say this"]);
        assert_eq!(layout.offset_at(0, 7).0, 9);
        assert_eq!(layout.offset_at(0, 8).0, 12);
        assert_eq!(layout.offset_at(0, 30).0, 12);
        // And a heading's first cell is its text, not the hidden `# `.
        let heading = build("## Title", Form::Rendered, 40);
        assert_eq!(heading.offset_at(0, 0).0, 3);
        assert_eq!(heading.row_first(0), 3);
        assert_eq!(heading.col_of(0, 0), 0);
    }

    #[test]
    fn units_take_one_step_and_wide_characters_split_at_their_middle() {
        let layout = build("1. [x] 日本", Form::Rendered, 40);
        assert_eq!(rows(&layout), ["1. ☑ 日本"]);
        // The box stands for `[x]`.
        assert_eq!(layout.offset_at(0, 0).0, 0);
        assert_eq!(layout.offset_at(0, 3).0, 3);
        assert_eq!(
            layout.offset_at(0, 3).1.and_then(|seg| seg.glyph),
            Some(Glyph::Checkbox { checked: true })
        );
        assert_eq!(layout.offset_at(0, 4).0, 6);
        // 日 covers cells 5 and 6: its left half is before it, its right half after it.
        assert_eq!(layout.offset_at(0, 5).0, 7);
        assert_eq!(layout.offset_at(0, 6).0, 8);
        assert_eq!(layout.col_of(0, 8), 7);
        assert_eq!(layout.col_of(0, 9), 9);
        // Offsets inside the box sit before it.
        assert_eq!(layout.col_of(0, 4), 3);
        assert_eq!(layout.col_of(0, 6), 4);
        // A bullet stands for its `-`, and a task's box for the bullet too.
        let bullet = build("- 日本", Form::Rendered, 40);
        assert_eq!(
            (rows(&bullet), bullet.offset_at(0, 0).0, bullet.offset_at(0, 1).0),
            (vec!["• 日本".to_owned()], 0, 1)
        );
        let task = build("- [ ] x", Form::Rendered, 40);
        assert_eq!(
            (rows(&task), task.offset_at(0, 0).0, task.offset_at(0, 1).0),
            (vec!["☐ x".to_owned()], 2, 5)
        );
    }

    #[test]
    fn tabs_are_units_that_reach_the_next_stop() {
        let layout = build("a\tb", Form::Source, 40);
        assert_eq!(rows(&layout), ["a   b"]);
        assert_eq!(layout.col_of(0, 2), 4);
        assert_eq!(layout.offset_at(0, 1).0, 1);
        assert_eq!(layout.offset_at(0, 2).0, 1);
        assert_eq!(layout.offset_at(0, 3).0, 2);
        assert_eq!(layout.offset_at(0, 4).0, 2);
    }

    #[test]
    fn wrapped_rows_of_a_list_item_hang_under_its_text() {
        let text = "  - [ ] one two three four five six seven";
        let layout = build(text, Form::Rendered, 20);
        assert_eq!(rows(&layout), ["  ☐ one two three ", "    four five six ", "    seven"]);
        assert_eq!(layout.rows[1].lead, 4);
        // The same line as source hangs under the wider raw prefix.
        let source = build(text, Form::Source, 20);
        assert_eq!(
            rows(&source),
            ["  - [ ] one two ", "        three four ", "        five six ", "        seven"]
        );
        // Columns on a hanging row count from the edge of the text area.
        let four = text.find("four").expect("four") as u32;
        assert_eq!(layout.row_of(four, false), 1);
        assert_eq!(layout.col_of(1, four), 4);
        assert_eq!(layout.offset_at(1, 4).0, four);
        // Left of the hanging text is the row's first position.
        assert_eq!(layout.offset_at(1, 0).0, four);
        // A paragraph wraps to the edge.
        assert_eq!(rows(&build("one two three four", Form::Rendered, 10)), ["one two ", "three four"]);
    }

    #[test]
    fn rows_cover_the_line_and_boundaries_stick_as_asked() {
        let text = "alpha **beta** gamma delta epsilon";
        for form in [Form::Source, Form::Revealed, Form::Rendered] {
            for width in 4..30 {
                let layout = build(text, form, width);
                assert_eq!(layout.rows[0].start, 0);
                assert_eq!(layout.rows.last().expect("a row").end, layout.len);
                for pair in layout.rows.windows(2) {
                    assert_eq!(pair[0].end, pair[1].start, "{form:?} at {width}");
                }
                for row in 1..layout.rows.len() {
                    let at = layout.rows[row].start;
                    assert_eq!(layout.row_of(at, false), row);
                    assert_eq!(layout.row_of(at, true), row - 1);
                }
            }
        }
    }

    #[test]
    fn a_first_level_heading_has_a_rule_row_the_caret_skips() {
        let layout = build("# Title", Form::Rendered, 40);
        assert_eq!(layout.rows.len(), 2);
        assert!(layout.rows[1].virt);
        assert_eq!(layout.row_of(7, false), 0);
        assert_eq!(layout.offset_at(1, 3).0, 7);
        assert_eq!(build("# Title", Form::Source, 40).rows.len(), 1);
        assert_eq!(build("## Title", Form::Rendered, 40).rows.len(), 1);
    }

    #[test]
    fn rules_and_fences_fill_their_row() {
        assert_eq!(build("---", Form::Rendered, 40).fill, Fill::Rule);
        assert_eq!(build("---", Form::Revealed, 40).fill, Fill::None);
        assert_eq!(rows(&build("---", Form::Revealed, 40)), ["---"]);
        let fence = build("```rust", Form::Rendered, 40);
        assert_eq!((fence.fill, rows(&fence)), (Fill::Code, vec![String::new()]));
    }
}
