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
}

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
                display.push_str(shown);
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
                Role::Glyph(Glyph::Rule | Glyph::QuoteBar | Glyph::Checkbox { .. }) => {
                    span.face.with(Face::MARK)
                }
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
                    lead_text.push_str(if glyph == Glyph::QuoteBar { shown } else { " " });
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
                        lead_text.push_str(Glyph::QuoteBar.text());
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
            });
        }

        // 4. Rows that hold no source. E2: a first-level heading gets a rule under it.
        if info.kind == LineKind::Heading(1) && form != Form::Source {
            let at = layout.segs.len() as u32;
            layout.rows.push(LayoutRow { first: at, last: at, start: len, end: len, lead: 0, virt: true });
        }
        layout
    }

    pub fn row_segs(&self, row: usize) -> &[Seg] {
        let row = &self.rows[row];
        &self.segs[row.first as usize..row.last as usize]
    }

    /// Rows the caret can rest on.
    fn text_rows(&self) -> usize {
        self.rows.iter().take_while(|row| !row.virt).count()
    }

    /// The row holding source offset `at`. At a wrap boundary that is the lower row, unless
    /// `stick_end` says the caret belongs to the end of the upper one.
    pub fn row_of(&self, at: u32, stick_end: bool) -> usize {
        let rows = &self.rows[..self.text_rows()];
        let mut row = rows.iter().rposition(|row| row.start <= at).unwrap_or(0);
        if stick_end && row > 0 && rows[row].start == at {
            row -= 1;
        }
        row
    }

    /// The cell column of source offset `at` in `row`. An offset inside hidden markup sits where
    /// the markup would be; one inside a unit sits before it.
    pub fn col_of(&self, row: usize, at: u32) -> usize {
        let mut col = usize::from(self.rows[row].lead);
        for seg in self.row_segs(row) {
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
                    col += grapheme.width();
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
        let segs = self.row_segs(row);
        for seg in segs {
            let (x, w) = (usize::from(seg.x), usize::from(seg.width));
            if col >= x + w.max(1) {
                continue;
            }
            if col < x {
                return (seg.start, None);
            }
            if seg.unit {
                let past_middle = w > 1 && col >= x + w.div_ceil(2);
                return (if past_middle { seg.end } else { seg.start }, Some(seg));
            }
            let mut at = x;
            let mut pos = seg.start;
            for grapheme in seg.text.graphemes(true) {
                let gw = grapheme.width();
                let chars = grapheme.chars().count() as u32;
                if col < at + gw.max(1) {
                    let past_middle = gw > 1 && col >= at + gw.div_ceil(2);
                    return (if past_middle { pos + chars } else { pos }, Some(seg));
                }
                at += gw;
                pos += chars;
            }
            return (seg.end, Some(seg));
        }
        // Past the text: the end of the row; on the line's last row that is the end of the line,
        // behind any hidden closing markers.
        (info.end, None)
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
        if info.virt {
            return Glyph::Rule.text().to_owned();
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
        Layout::build(text, &LineInfo { kind, spans: &spans, prefix, lang: None, links: &[] }, form, width)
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
