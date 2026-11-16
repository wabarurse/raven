//! The inline pass (plan §4, design 3): one line of markdown → spans, each a source range with
//! how it looks and what it is — text, a marker that hides when the line is rendered, or markup
//! that is drawn as a glyph (a bullet, a checkbox, a quote bar, a rule).
//!
//! The line's block prefix comes from the scanner's [`LineKind`]. The rest goes through
//! pulldown-cmark (emphasis, strikethrough, code spans, links, `[[wiki links]]`, math), then
//! raven's own `==highlight==` and `%%comment%%` are laid over it, following the desktop's
//! rules (`strata-editor`'s wysiwyg extension and `referenceDecorations.ts`).
//!
//! Nothing here knows whether the line is being shown as source or rendered: the layout decides
//! that per line and drops or keeps the markers accordingly. Phase 6 adds links' targets, embeds
//! and tables on the same spans ([`Role`] is where a new kind of rendered markup goes).

use std::borrow::Cow;

use pulldown_cmark::{Event, LinkType, Options, Parser, Tag, TagEnd};

use super::scan::LineKind;
use crate::attachments::Kind;
use crate::icons::Icon;

/// How a run of text looks. The terminal widget turns this into colours and SGR attributes.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Default, Hash)]
pub struct Face {
    pub bits: u32,
    /// Heading level 1–6; 0 outside a heading.
    pub heading: u8,
    /// A code token's colour, from the syntax theme.
    pub color: Option<(u8, u8, u8)>,
}

impl Face {
    pub const BOLD: u32 = 1 << 0;
    pub const ITALIC: u32 = 1 << 1;
    pub const STRIKE: u32 = 1 << 2;
    /// Inline code or a line of a code block.
    pub const CODE: u32 = 1 << 3;
    pub const HIGHLIGHT: u32 = 1 << 4;
    pub const LINK: u32 = 1 << 5;
    /// Markdown syntax shown as source: `**`, `#`, `[`, `](url)` …
    pub const MARK: u32 = 1 << 6;
    pub const QUOTE: u32 = 1 << 7;
    /// The text of a completed task.
    pub const DONE: u32 = 1 << 8;
    pub const COMMENT: u32 = 1 << 9;
    /// A list marker: the bullet glyph or the number.
    pub const LIST_MARK: u32 = 1 << 10;
    pub const RULE: u32 = 1 << 11;
    /// TeX source (E19: a terminal cannot typeset it).
    pub const MATH: u32 = 1 << 12;
    /// A checkbox glyph.
    pub const CHECKBOX: u32 = 1 << 13;
    /// A link that leads nowhere: no note has the name, or the note has no such heading (K1).
    pub const MISSING: u32 = 1 << 14;
    /// The tag in front of a link to a known app (K6).
    pub const BADGE: u32 = 1 << 15;
    /// A `#tag` (strata-editor's `.cm-tag`: its own colour on its own ground).
    pub const TAG: u32 = 1 << 16;
    /// A footnote's `[^id]` or the `[^id]:` of its definition (`.cm-footnote-ref` / `-def`).
    pub const FOOTNOTE: u32 = 1 << 17;
    /// The header of a callout (`> [!info] title`): its icon and title, bold, in the type's
    /// colour (carried in [`Face::color`]).
    pub const CALLOUT: u32 = 1 << 18;

    pub const fn plain() -> Self {
        Self { bits: 0, heading: 0, color: None }
    }
    pub const fn of(bits: u32) -> Self {
        Self { bits, heading: 0, color: None }
    }
    pub const fn has(self, bits: u32) -> bool {
        self.bits & bits != 0
    }
    pub const fn with(self, bits: u32) -> Self {
        Self { bits: self.bits | bits, ..self }
    }
}

/// Markup that is drawn as something other than its characters when the line is rendered.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Glyph {
    /// `-`, `*` or `+`. Hollow at every second depth (`listBulletStyle.ts`).
    Bullet { hollow: bool },
    /// `[ ]` or `[x]`.
    Checkbox { checked: bool },
    /// The `>` of a quote.
    QuoteBar,
    /// `---`: drawn across the whole text column.
    Rule,
    /// The `![` of an image or attachment embed (M5): the card's mark (the icon of its kind),
    /// before its label.
    Embed { kind: Kind },
    /// The `> [!type]` of a callout's first line: its icon, and the type's default title when
    /// the line has no title of its own.
    Callout { kind: Callout, titled: bool },
}

/// The callout types strata-editor knows (`CALLOUT_TYPES`); any other type is drawn as
/// [`Callout::Other`], with the info icon, as there.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Callout {
    Note,
    Info,
    Tip,
    Warning,
    Danger,
    Success,
    Question,
    Quote,
    Example,
    Bug,
    Important,
    Caution,
    Abstract,
    Other,
}

impl Callout {
    /// The type as written (`[!INFO]` is `info`).
    pub fn of(kind: &str) -> Self {
        match kind.to_ascii_lowercase().as_str() {
            "note" => Self::Note,
            "info" => Self::Info,
            "tip" => Self::Tip,
            "warning" => Self::Warning,
            "danger" => Self::Danger,
            "success" => Self::Success,
            "question" => Self::Question,
            "quote" => Self::Quote,
            "example" => Self::Example,
            "bug" => Self::Bug,
            "important" => Self::Important,
            "caution" => Self::Caution,
            "abstract" => Self::Abstract,
            _ => Self::Other,
        }
    }

    /// The header's colour in the desktop's dark theme: `DARK_CALLOUTS[styleType].header`,
    /// with the editor theme's own `info` header (`editorTheme.ts`). The style type folds
    /// aliases as `getCalloutStyleType` does (important / caution → warning, abstract → info);
    /// an unknown type has no colours of its own there, so it takes the text's.
    pub const fn header(self) -> Option<(u8, u8, u8)> {
        Some(match self {
            Self::Info | Self::Abstract => (0x44, 0x8a, 0xff),
            Self::Warning | Self::Important | Self::Caution => (0xd0, 0xb0, 0x78),
            Self::Danger => (0xd0, 0x88, 0x88),
            Self::Success => (0x78, 0xb8, 0x88),
            Self::Tip => (0x68, 0xb8, 0xa8),
            Self::Note => (0x88, 0x98, 0xc8),
            Self::Question => (0x98, 0x88, 0xc0),
            Self::Quote => (0x88, 0x90, 0x98),
            Self::Example => (0x68, 0xa8, 0xc8),
            Self::Bug => (0xc8, 0x88, 0x88),
            Self::Other => return None,
        })
    }

    /// The header's icon (`crate::icons`).
    const fn icon_kind(self) -> Icon {
        match self {
            Self::Note | Self::Abstract => Icon::Note,
            Self::Info | Self::Other => Icon::Info,
            Self::Tip => Icon::Tip,
            Self::Warning | Self::Important | Self::Caution => Icon::Warning,
            Self::Danger => Icon::Danger,
            Self::Success => Icon::Success,
            Self::Question => Icon::Question,
            Self::Quote => Icon::Quote,
            Self::Example => Icon::Example,
            Self::Bug => Icon::Bug,
        }
    }

    /// The default title (`defaultTitle`), after the icon of a header without a title.
    const fn default_title(self) -> &'static str {
        match self {
            Self::Note => "Note",
            Self::Info => "Info",
            Self::Tip => "Tip",
            Self::Warning => "Warning",
            Self::Danger => "Danger",
            Self::Success => "Success",
            Self::Question => "Question",
            Self::Quote => "Quote",
            Self::Example => "Example",
            Self::Bug => "Bug",
            Self::Important => "Important",
            Self::Caution => "Caution",
            Self::Abstract => "Abstract",
            Self::Other => "",
        }
    }
}

impl Glyph {
    /// What the glyph is drawn as. Icons (embeds, callouts) come from [`crate::icons`] in the
    /// set this thread draws with; the rest are typography.
    pub fn text(self) -> Cow<'static, str> {
        Cow::Borrowed(match self {
            Glyph::Bullet { hollow: false } => "•",
            Glyph::Bullet { hollow: true } => "◦",
            Glyph::Checkbox { checked: false } => "☐",
            Glyph::Checkbox { checked: true } => "☑",
            Glyph::QuoteBar => "▎",
            Glyph::Rule => "─",
            Glyph::Embed { kind } => return Cow::Owned(format!("{} ", embed_icon(kind).glyph())),
            Glyph::Callout { kind, titled: true } => {
                return Cow::Owned(format!("{} ", kind.icon_kind().glyph()));
            }
            Glyph::Callout { kind, titled: false } => {
                return Cow::Owned(format!("{} {}", kind.icon_kind().glyph(), kind.default_title()));
            }
        })
    }
}

/// The icon on the card of an embed of this kind.
pub const fn embed_icon(kind: Kind) -> Icon {
    match kind {
        Kind::Image => Icon::Picture,
        Kind::Pdf => Icon::Pdf,
        Kind::Video => Icon::Video,
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Role {
    Text,
    /// Hidden when the line is rendered, shown (muted) when it is source.
    Mark,
    /// One glyph when rendered, its characters when source.
    Glyph(Glyph),
}

/// A run of the line: chars `start..end`, how it looks and what it is.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Span {
    pub start: u32,
    pub end: u32,
    pub face: Face,
    pub role: Role,
}

/// What a link is, which decides what following it does.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum LinkKind {
    /// `[[target]]` or `[[target|alias]]`.
    Wiki,
    /// `![[target]]`.
    Embed,
    /// `[text](Note.md#part)` or `[text](#part)`: a markdown link to a note. The target is
    /// the address decoded, without `.md`.
    Internal,
    /// `[text](https://…)` or `<https://…>`.
    External,
}

/// A link of the line (K1, K5): chars `start..end` as written, and the chars of the text it
/// shows when rendered.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Link {
    pub start: u32,
    pub end: u32,
    pub text: (u32, u32),
    pub kind: LinkKind,
    pub target: String,
    /// A wiki link with its own text after `|`.
    pub alias: bool,
}

/// `LIST_PREFIX` of `shared/notesEngine/src/listHangingIndent.ts`: the number of leading chars a
/// wrapped row aligns after — indent, list marker, optional task box and the whitespace after
/// them. 0 when the line is not a list item with text.
pub fn list_prefix_len(text: &str) -> usize {
    let bytes = text.as_bytes();
    let blanks = |from: usize| bytes[from..].iter().take_while(|b| matches!(b, b' ' | b'\t')).count();
    let mut at = blanks(0);
    match bytes.get(at) {
        Some(b'-' | b'+' | b'*') => at += 1,
        Some(b'0'..=b'9') => {
            let digits = bytes[at..].iter().take_while(|b| b.is_ascii_digit()).count();
            if digits > 9 || !matches!(bytes.get(at + digits), Some(b'.' | b')')) {
                return 0;
            }
            at += digits + 1;
        }
        _ => return 0,
    }
    let gap = blanks(at);
    if gap == 0 {
        return 0;
    }
    at += gap;
    if bytes.len() >= at + 3
        && bytes[at] == b'['
        && matches!(bytes[at + 1], b' ' | b'x' | b'X')
        && bytes[at + 2] == b']'
    {
        let gap = blanks(at + 3);
        if gap > 0 {
            at += 3 + gap;
        }
    }
    // All of the prefix is ASCII, so bytes are chars.
    if at < bytes.len() { at } else { 0 }
}

/// Chars of a quote's `>` markers and the space after them: what its wrapped rows align after.
pub fn quote_prefix_len(text: &str) -> usize {
    let indent = text.bytes().take(3).take_while(|&b| b == b' ').count();
    let quote = super::scan::quote_prefix(&text[indent..]);
    if quote == 0 {
        return 0;
    }
    // A list item inside the quote hangs under its own text.
    let end = indent + quote;
    let end = end + list_prefix_len(&text[end..]);
    if end < text.len() { end } else { 0 }
}

/// The chars of a task item's `[ ]` or `[x]`, when the line is one — also inside a quote.
pub fn checkbox_range(text: &str) -> Option<(usize, usize)> {
    let bytes = text.as_bytes();
    let blanks = |from: usize| bytes[from..].iter().take_while(|b| matches!(b, b' ' | b'\t')).count();
    let mut at = blanks(0);
    if bytes.get(at) == Some(&b'>') {
        at += super::scan::quote_prefix(&text[at..]);
        at += blanks(at);
    }
    match bytes.get(at)? {
        b'-' | b'+' | b'*' => at += 1,
        b'0'..=b'9' => {
            let digits = bytes[at..].iter().take_while(|b| b.is_ascii_digit()).count();
            if digits > 9 || !matches!(bytes.get(at + digits), Some(b'.' | b')')) {
                return None;
            }
            at += digits + 1;
        }
        _ => return None,
    }
    let gap = blanks(at);
    at += gap;
    let boxed = gap > 0
        && bytes.len() >= at + 3
        && bytes[at] == b'['
        && matches!(bytes[at + 1], b' ' | b'x' | b'X')
        && bytes[at + 2] == b']'
        && matches!(bytes.get(at + 3), None | Some(b' ' | b'\t'));
    boxed.then_some((at, at + 3))
}

/// What is known about one char while the line is being worked out.
#[derive(Clone, Copy, PartialEq, Eq)]
enum Cell {
    Text,
    Mark,
    Glyph(Glyph),
    /// A further char of the glyph that started before it.
    GlyphMore,
}

struct Canvas {
    faces: Vec<Face>,
    cells: Vec<Cell>,
    links: Vec<Link>,
}

impl Canvas {
    fn new(len: usize, face: Face) -> Self {
        Self { faces: vec![face; len], cells: vec![Cell::Text; len], links: Vec::new() }
    }
    fn add(&mut self, from: usize, to: usize, bits: u32) {
        for face in &mut self.faces[from.min(to)..to] {
            face.bits |= bits;
        }
    }
    fn mark(&mut self, from: usize, to: usize) {
        for at in from.min(to)..to {
            self.cells[at] = Cell::Mark;
            self.faces[at].bits |= Face::MARK;
        }
    }
    fn glyph(&mut self, from: usize, to: usize, glyph: Glyph, bits: u32) {
        for at in from..to {
            self.cells[at] = if at == from { Cell::Glyph(glyph) } else { Cell::GlyphMore };
            self.faces[at].bits |= bits;
        }
    }
    fn finish(mut self) -> (Vec<Span>, Vec<Link>) {
        let links = std::mem::take(&mut self.links);
        (self.spans(), links)
    }
    fn spans(self) -> Vec<Span> {
        let mut spans: Vec<Span> = Vec::new();
        for (at, (&cell, &face)) in self.cells.iter().zip(&self.faces).enumerate() {
            let at = at as u32;
            let role = match cell {
                Cell::Text => Role::Text,
                Cell::Mark => Role::Mark,
                Cell::Glyph(glyph) => Role::Glyph(glyph),
                Cell::GlyphMore => {
                    if let Some(last) = spans.last_mut() {
                        last.end = at + 1;
                    }
                    continue;
                }
            };
            match spans.last_mut() {
                Some(last) if last.role == role && last.face == face && !matches!(role, Role::Glyph(_)) => {
                    last.end = at + 1;
                }
                _ => spans.push(Span { start: at, end: at + 1, face, role }),
            }
        }
        spans
    }
}

/// Characters that can start inline markup; a line without any is plain text.
fn has_inline_markup(text: &str) -> bool {
    text.bytes()
        .any(|b| matches!(b, b'*' | b'_' | b'~' | b'`' | b'[' | b'\\' | b'<' | b'=' | b'%' | b'$' | b'&'))
}

/// The spans of a line of a code block. `tokens` are `(chars, colour)` runs from the highlighter.
pub fn code_spans(len: usize, tokens: &[(u32, (u8, u8, u8))]) -> Vec<Span> {
    let face = Face::of(Face::CODE);
    let mut spans = Vec::with_capacity(tokens.len().max(1));
    let mut at = 0u32;
    for &(chars, color) in tokens {
        let end = (at + chars).min(len as u32);
        if end > at {
            let face = Face { color: Some(color), ..face };
            match spans.last_mut() {
                Some(Span { end: last_end, face: last_face, .. }) if *last_face == face => *last_end = end,
                _ => spans.push(Span { start: at, end, face, role: Role::Text }),
            }
        }
        at = end;
    }
    if (at as usize) < len {
        spans.push(Span { start: at, end: len as u32, face, role: Role::Text });
    }
    spans
}

/// The spans of one line. `depth` is the list depth the scanner found (1 for a top-level item);
/// `in_comment` says a `%%` comment was already open when the line began. Lines of a code block
/// go through [`code_spans`] instead.
pub fn spans(text: &str, kind: LineKind, depth: u8, in_comment: bool) -> Vec<Span> {
    spans_and_links(text, kind, depth, in_comment).0
}

/// [`spans`], and the links of the line in the order they are written.
pub fn spans_and_links(text: &str, kind: LineKind, depth: u8, in_comment: bool) -> (Vec<Span>, Vec<Link>) {
    let chars: Vec<char> = text.chars().collect();
    let len = chars.len();
    if len == 0 {
        return (Vec::new(), Vec::new());
    }
    let mut canvas = Canvas::new(len, Face::plain());
    let indent = chars.iter().take_while(|c| matches!(c, ' ' | '\t')).count();
    // Where the inline content starts, after the block's own markup.
    let mut content = 0;
    match kind {
        LineKind::Heading(level) => {
            for face in &mut canvas.faces {
                face.heading = level;
            }
            let hashes = indent + usize::from(level);
            let gap = chars[hashes.min(len)..].iter().take_while(|c| matches!(c, ' ' | '\t')).count();
            content = (hashes + gap).min(len);
            canvas.mark(indent, content);
        }
        LineKind::ListItem { .. } | LineKind::Task { .. } => {
            content = list_markup(&chars, indent, depth, &mut canvas);
        }
        LineKind::Quote => {
            let mut at = indent;
            while at < len && chars[at] == '>' {
                canvas.glyph(at, at + 1, Glyph::QuoteBar, Face::QUOTE);
                at += 1;
                if at < len && chars[at] == ' ' {
                    at += 1;
                }
                content = at;
                // A nested quote: up to three spaces, then another `>`.
                let gap = chars[at..].iter().take(3).take_while(|c| **c == ' ').count();
                if chars.get(at + gap) == Some(&'>') {
                    at += gap;
                }
            }
            canvas.add(0, len, Face::QUOTE);
            if let Some(start) = callout_header(&chars, &mut canvas) {
                content = start;
            }
            // A list item inside the quote (the scanner says so with a depth).
            if depth > 0 {
                let marker =
                    content + chars[content..].iter().take_while(|c| matches!(c, ' ' | '\t')).count();
                content = list_markup(&chars, marker, depth, &mut canvas);
            }
        }
        LineKind::Rule => {
            canvas.glyph(indent, len, Glyph::Rule, Face::RULE);
            return canvas.finish();
        }
        LineKind::FenceOpen | LineKind::FenceClose => {
            canvas.add(0, len, Face::CODE);
            canvas.mark(0, len);
            return canvas.finish();
        }
        LineKind::FenceBody => {
            canvas.add(0, len, Face::CODE);
            return canvas.finish();
        }
        LineKind::Blank | LineKind::Paragraph | LineKind::TableRow | LineKind::Embed => {}
    }
    let rest: String = chars[content..].iter().collect();
    if has_inline_markup(&rest) {
        inline(&rest, content, &mut canvas);
    }
    bare_urls(&rest, content, &mut canvas);
    footnotes(&chars, content, &mut canvas);
    tags(&chars, content, &mut canvas);
    if in_comment || rest.contains("%%") {
        comments(&chars, in_comment, &mut canvas);
    }
    // A link inside a comment is not one.
    let Canvas { faces, links, .. } = &mut canvas;
    links.retain(|link| !faces[link.start as usize].has(Face::COMMENT));
    canvas.finish()
}

/// What a markdown link's address leads to: a note (`Note.md#part`, `#part`, as `surface.ts`
/// tells them apart) or the web.
fn address_kind(address: &str) -> Option<(LinkKind, String)> {
    let lower = address.to_ascii_lowercase();
    let note = address.starts_with('#')
        || lower.find(".md").is_some_and(|at| matches!(lower.as_bytes().get(at + 3), None | Some(b'#')));
    if note {
        let decoded = crate::text::decode_uri_component(address).unwrap_or_else(|| address.to_owned());
        let lower = decoded.to_ascii_lowercase();
        let target = match lower.find(".md") {
            Some(at) if matches!(lower.as_bytes().get(at + 3), None | Some(b'#')) => {
                format!("{}{}", &decoded[..at], &decoded[at + 3..])
            }
            _ => decoded,
        };
        return Some((LinkKind::Internal, target));
    }
    (lower.starts_with("http://") || lower.starts_with("https://"))
        .then(|| (LinkKind::External, address.to_owned()))
}

/// The markup of a list item whose marker is at char `at`: the bullet (or number), and the box
/// of a task. Returns where the item's text starts.
fn list_markup(chars: &[char], at: usize, depth: u8, canvas: &mut Canvas) -> usize {
    let len = chars.len();
    let marker_end = at + chars[at..].iter().take_while(|c| !matches!(c, ' ' | '\t')).count();
    let mut content = marker_end + chars[marker_end..].iter().take_while(|c| matches!(c, ' ' | '\t')).count();
    let boxed = content > marker_end
        && content + 3 <= len
        && chars[content] == '['
        && matches!(chars[content + 1], ' ' | 'x' | 'X')
        && chars[content + 2] == ']'
        && matches!(chars.get(content + 3), None | Some(' ' | '\t'));
    let bullet = marker_end == at + 1 && matches!(chars[at], '-' | '*' | '+');
    if bullet && boxed {
        // The box stands in for the bullet (`.cm-line:has(.cm-task-checkbox) .cm-list-bullet`
        // is not displayed on the desktop).
        canvas.add(at, marker_end, Face::LIST_MARK);
        canvas.mark(at, content);
    } else if bullet {
        // Solid at depth 1, hollow at 2, solid at 3 … (`lists.length % 2` in the desktop).
        let hollow = depth.is_multiple_of(2) && depth > 0;
        canvas.glyph(at, marker_end, Glyph::Bullet { hollow }, Face::LIST_MARK);
    } else {
        canvas.add(at, marker_end, Face::LIST_MARK);
    }
    if boxed {
        let checked = chars[content + 1] != ' ';
        canvas.glyph(content, content + 3, Glyph::Checkbox { checked }, Face::CHECKBOX);
        content += 3;
        if checked {
            canvas.add(content, len, Face::DONE);
        }
    }
    content
}

/// The inline markup of `rest`, which starts at char `base` of the line.
fn inline(rest: &str, base: usize, canvas: &mut Canvas) {
    // Parsed as the tail of a paragraph ("a " in front), so nothing in it can be taken for a
    // block: an indented line is not a code block, a leading `#` or `-` is text. A space before
    // the content flanks emphasis the same way the start of a line does.
    const LEAD: usize = 2;
    let source = format!("a {rest}");
    // Byte offset in `source` → char offset in the line.
    let ascii = rest.is_ascii();
    let table: Vec<u32> = if ascii {
        Vec::new()
    } else {
        let mut table = vec![0u32; rest.len() + 1];
        let mut count = 0u32;
        for (byte, c) in rest.char_indices() {
            for slot in &mut table[byte..byte + c.len_utf8()] {
                *slot = count;
            }
            count += 1;
        }
        table[rest.len()] = count;
        table
    };
    let at = |byte: usize| -> usize {
        let byte = byte.saturating_sub(LEAD).min(rest.len());
        base + if ascii { byte } else { table[byte] as usize }
    };
    let bytes = rest.as_bytes();
    let run =
        |from: usize, c: u8, max: usize| bytes[from..].iter().take(max).take_while(|&&b| b == c).count();

    let options = Options::ENABLE_STRIKETHROUGH | Options::ENABLE_WIKILINKS | Options::ENABLE_MATH;
    // Links being walked: where the link starts, where its last piece of text ended, and its
    // place in `canvas.links` when it leads somewhere.
    let mut links: Vec<(usize, usize, LinkType, Option<usize>)> = Vec::new();
    for (event, range) in Parser::new_ext(&source, options).into_offset_iter() {
        if range.start < LEAD {
            continue;
        }
        let (from, to) = (at(range.start), at(range.end));
        // Offsets in `rest`, for looking at the delimiter characters.
        let (first, last) = (range.start - LEAD, range.end - LEAD);
        if let Some(link) = links.last_mut()
            && !matches!(event, Event::End(TagEnd::Link))
        {
            link.1 = link.1.max(to);
        }
        match event {
            Event::Start(Tag::Strong) => {
                canvas.add(from, to, Face::BOLD);
                canvas.mark(from, from + 2);
                canvas.mark(to - 2, to);
            }
            Event::Start(Tag::Emphasis) => {
                canvas.add(from, to, Face::ITALIC);
                canvas.mark(from, from + 1);
                canvas.mark(to - 1, to);
            }
            Event::Start(Tag::Strikethrough) => {
                let width = run(first, b'~', 2).max(1);
                canvas.add(from, to, Face::STRIKE);
                canvas.mark(from, from + width);
                canvas.mark(to - width, to);
            }
            Event::Code(_) => {
                let ticks = run(first, b'`', last - first).max(1);
                canvas.add(from, to, Face::CODE);
                canvas.mark(from, from + ticks);
                canvas.mark(to.saturating_sub(ticks).max(from), to);
            }
            Event::InlineMath(_) | Event::DisplayMath(_) => canvas.add(from, to, Face::MATH),
            Event::Start(Tag::Link { link_type, dest_url, .. }) => {
                canvas.add(from, to, Face::LINK);
                let mut found = None;
                match link_type {
                    LinkType::WikiLink { has_pothole } => {
                        canvas.mark(from, from + 2);
                        canvas.mark(to - 2, to);
                        let inner = &rest[first + 2..last - 2];
                        let pipe = if has_pothole { inner.find('|') } else { None };
                        let text_from = match pipe {
                            Some(pipe) => {
                                let after = at(range.start + 2 + pipe + 1);
                                canvas.mark(from, after);
                                after
                            }
                            None => from + 2,
                        };
                        let target = inner[..pipe.unwrap_or(inner.len())].trim().to_owned();
                        found = Some((LinkKind::Wiki, target, (text_from, to - 2), pipe.is_some()));
                    }
                    LinkType::Autolink | LinkType::Email => {
                        canvas.mark(from, from + 1);
                        canvas.mark(to - 1, to);
                        if let Some((kind, target)) = address_kind(&dest_url) {
                            found = Some((kind, target, (from + 1, to - 1), false));
                        }
                    }
                    _ => {
                        canvas.mark(from, from + 1);
                        if let Some((kind, target)) = address_kind(&dest_url) {
                            found = Some((kind, target, (from + 1, from + 1), false));
                        }
                    }
                }
                let slot = found.map(|(kind, target, text, alias)| {
                    canvas.links.push(Link {
                        start: from as u32,
                        end: to as u32,
                        text: (text.0 as u32, text.1 as u32),
                        kind,
                        target,
                        alias,
                    });
                    canvas.links.len() - 1
                });
                links.push((from, from + 1, link_type, slot));
            }
            Event::End(TagEnd::Link) => {
                if let Some((_, text_end, link_type, slot)) = links.pop()
                    && !matches!(link_type, LinkType::WikiLink { .. } | LinkType::Autolink | LinkType::Email)
                {
                    // `](url)`, or `][ref]`: everything after the link's text.
                    canvas.mark(text_end, to);
                    if let Some(slot) = slot {
                        canvas.links[slot].text.1 = text_end as u32;
                    }
                }
            }
            // `![[note]]` is a note embed (K8). M5: any other embed is drawn as a card,
            // `▣ label`; its picture goes on rows of its own under the line
            // (`Layout::embed_rows`). One written by reference keeps its source.
            Event::Start(Tag::Image { link_type, .. }) => {
                canvas.add(from, to, Face::LINK);
                let source = &rest[first..last];
                if matches!(link_type, LinkType::WikiLink { .. }) {
                    if last - first >= 5 {
                        let inner = &rest[first + 3..last - 2];
                        let target = inner.split('|').next().unwrap_or(inner).trim().to_owned();
                        canvas.links.push(Link {
                            start: from as u32,
                            end: to as u32,
                            text: (from as u32 + 3, to as u32 - 2),
                            kind: LinkKind::Embed,
                            target,
                            alias: inner.contains('|'),
                        });
                    }
                } else if let Some(close) = source.rfind("](")
                    && source.starts_with("![")
                    && source.ends_with(')')
                {
                    let alt = &source[2..close];
                    let label = crate::attachments::parse_embed_alt(alt).label;
                    let kind = crate::attachments::embeds_in(source)
                        .first()
                        .map_or(Kind::Image, crate::attachments::Embed::kind);
                    canvas.glyph(from, from + 2, Glyph::Embed { kind }, 0);
                    // A PDF's label starts with the desktop's `PDF_MARK` (`attachments.ts`): the
                    // card's icon says it already, and no emoji is drawn (as the desktop's
                    // preview strips it, `fileEmbedPreviewExtension.ts`).
                    if let Some(after) = label.strip_prefix(crate::attachments::PDF_MARK) {
                        let shown = after.trim_start();
                        let hidden = label.len() - shown.len();
                        canvas.mark(from + 2, at(range.start + 2 + hidden));
                    }
                    // The size after the label (`|640`, `|640x400`) and the address are syntax.
                    canvas.mark(at(range.start + 2 + label.len()), to);
                }
            }
            _ => {}
        }
    }
    // A backslash escape hides its backslash.
    let line: Vec<(usize, char)> = rest.char_indices().collect();
    let mut index = 0;
    while index + 1 < line.len() {
        let (_, c) = line[index];
        let position = base + index;
        if c == '\\'
            && line[index + 1].1.is_ascii_punctuation()
            && !canvas.faces[position].has(Face::CODE | Face::MATH)
        {
            canvas.mark(position, position + 1);
            index += 2;
        } else {
            index += 1;
        }
    }
    highlights(rest, base, canvas);
}

/// Bare web addresses (K5), as the GFM `Autolink` of `@lezer/markdown` finds them: `www.` or
/// `http(s)://` not after a word character, a host with a dot in it, an optional `/path` up to
/// a space or `<`, and trailing punctuation left out. Nothing inside code, math or another link.
fn bare_urls(rest: &str, base: usize, canvas: &mut Canvas) {
    if !rest.contains("www.") && !rest.contains("://") {
        return;
    }
    let chars: Vec<char> = rest.chars().collect();
    let word = |c: char| c.is_ascii_alphanumeric() || c == '_';
    let host = |c: char| word(c) || c == '-';
    let starts = |at: usize, text: &str| chars[at..].iter().copied().take(text.len()).eq(text.chars());
    let mut at = 0;
    while at < chars.len() {
        let prefix = ["https://", "http://", "www."].into_iter().find(|prefix| starts(at, prefix));
        let Some(prefix) = prefix.filter(|_| at == 0 || !word(chars[at - 1])) else {
            at += 1;
            continue;
        };
        if canvas.faces[base + at].has(Face::CODE | Face::MATH | Face::LINK | Face::COMMENT) {
            at += 1;
            continue;
        }
        // `[\w-]+(\.[\w-]+)+(\/[^\s<]*)?`
        let from = at + prefix.len();
        let mut end = from;
        let mut labels = Vec::new();
        loop {
            let label = chars[end..].iter().take_while(|&&c| host(c)).count();
            if label == 0 {
                // A dot with nothing after it is not part of the host.
                end -= usize::from(!labels.is_empty());
                break;
            }
            labels.push((end, end + label));
            end += label;
            if chars.get(end) == Some(&'.') {
                end += 1;
            } else {
                break;
            }
        }
        // The last two labels of the host have no `_`.
        let named =
            labels.len() >= 2 && !labels[labels.len() - 2..].iter().any(|&(a, b)| chars[a..b].contains(&'_'));
        if !named {
            at += 1;
            continue;
        }
        if chars.get(end) == Some(&'/') {
            end += chars[end..].iter().take_while(|&&c| !c.is_whitespace() && c != '<').count();
        }
        while end > from {
            let last = chars[end - 1];
            let count = |c: char| chars[from..end].iter().filter(|&&other| other == c).count();
            if matches!(last, '?' | '!' | '.' | ',' | ':' | '*' | '_' | '~')
                || (last == ')' && count(')') > count('('))
            {
                end -= 1;
            } else if last == ';' {
                // `&name;` at the end is an entity, not part of the address.
                let body = chars[from..end - 1].iter().rev().take_while(|&&c| word(c) || c == '#').count();
                let amp = end - 1 - body;
                if body > 0 && amp > from && chars[amp - 1] == '&' {
                    end = amp - 1;
                } else {
                    break;
                }
            } else {
                break;
            }
        }
        let address: String = chars[at..end].iter().collect();
        let target = if prefix == "www." { format!("https://{address}") } else { address };
        canvas.add(base + at, base + end, Face::LINK);
        let (start, stop) = ((base + at) as u32, (base + end) as u32);
        let slot = canvas.links.partition_point(|link| link.start < start);
        canvas.links.insert(
            slot,
            Link { start, end: stop, text: (start, stop), kind: LinkKind::External, target, alias: false },
        );
        at = end.max(at + 1);
    }
}

/// The first line of a callout, strata-editor's `^(>\s*\[!(\w+)\]([+-])?)\s*(.*)?$`: the
/// syntax part becomes the icon (and the default title when the line has none), the title is
/// bold in the type's colour. Returns where the title starts. Only a line that starts with its
/// `>` qualifies, as there.
fn callout_header(chars: &[char], canvas: &mut Canvas) -> Option<usize> {
    let word = |c: char| c.is_ascii_alphanumeric() || c == '_';
    if chars.first() != Some(&'>') {
        return None;
    }
    let mut at = 1 + chars[1..].iter().take_while(|c| c.is_whitespace()).count();
    if chars.get(at) != Some(&'[') || chars.get(at + 1) != Some(&'!') {
        return None;
    }
    let kind_from = at + 2;
    let kind_to = kind_from + chars[kind_from..].iter().take_while(|&&c| word(c)).count();
    if kind_to == kind_from || chars.get(kind_to) != Some(&']') {
        return None;
    }
    at = kind_to + 1;
    if matches!(chars.get(at), Some('+' | '-')) {
        at += 1;
    }
    let syntax_end = at;
    let title = syntax_end + chars[syntax_end..].iter().take_while(|c| c.is_whitespace()).count();
    let kind = Callout::of(&chars[kind_from..kind_to].iter().collect::<String>());
    let titled = title < chars.len();
    let face = Face { bits: Face::CALLOUT | Face::QUOTE, heading: 0, color: kind.header() };
    // The bar the quote put on the `>` gives way to the icon: the whole syntax is one glyph.
    for at in 0..syntax_end {
        canvas.cells[at] =
            if at == 0 { Cell::Glyph(Glyph::Callout { kind, titled }) } else { Cell::GlyphMore };
        canvas.faces[at] = face;
    }
    // The space between the syntax and the title hides with it.
    canvas.mark(syntax_end, title);
    for at in title..chars.len() {
        canvas.faces[at].bits |= face.bits;
        canvas.faces[at].color = face.color;
    }
    Some(title)
}

/// Footnotes (strata-editor's `[^id]` references and `[^id]: ` definitions): rendered, the id
/// alone, bold, in the footnote colour; `[^` and `]` hide. A definition is a line that starts
/// with one (from char 0, as `^\[\^([^\]]+)\]:\s*` there). Nothing inside code or a link.
fn footnotes(chars: &[char], base: usize, canvas: &mut Canvas) {
    let len = chars.len();
    if !chars[base.min(len)..].windows(2).any(|pair| pair == ['[', '^']) {
        return;
    }
    let mut at = base;
    while at + 3 < len + 1 {
        if !(chars[at] == '[' && chars.get(at + 1) == Some(&'^')) {
            at += 1;
            continue;
        }
        let id_from = at + 2;
        let id_to = id_from + chars[id_from..].iter().take_while(|&&c| c != ']').count();
        if id_to >= len || id_to == id_from {
            at += 1;
            continue;
        }
        let quiet = (at..=id_to).any(|i| {
            canvas.cells[i] != Cell::Text || canvas.faces[i].has(Face::CODE | Face::MATH | Face::LINK)
        });
        if quiet {
            at = id_to + 1;
            continue;
        }
        canvas.mark(at, id_from);
        canvas.add(id_from, id_to, Face::FOOTNOTE);
        canvas.mark(id_to, id_to + 1);
        at = id_to + 1;
    }
}

/// `#tag`, strata-editor's `(?<![&\w])#([\w][\w/-]*)` (`\w` is ASCII there): the `#` and the
/// name in the tag's colours. Nothing inside code, a link, math or a comment.
fn tags(chars: &[char], base: usize, canvas: &mut Canvas) {
    let len = chars.len();
    if !chars[base.min(len)..].contains(&'#') {
        return;
    }
    let word = |c: char| c.is_ascii_alphanumeric() || c == '_';
    let mut at = base;
    while at < len {
        let starts = chars[at] == '#'
            && chars.get(at + 1).is_some_and(|&c| word(c))
            && (at == 0 || !(word(chars[at - 1]) || chars[at - 1] == '&'));
        if !starts {
            at += 1;
            continue;
        }
        let end = at + 1 + chars[at + 1..].iter().take_while(|&&c| word(c) || c == '/' || c == '-').count();
        let quiet = (at..end).any(|i| {
            canvas.cells[i] != Cell::Text
                || canvas.faces[i].has(Face::CODE | Face::MATH | Face::LINK | Face::COMMENT)
        });
        if !quiet {
            canvas.add(at, end, Face::TAG);
        }
        at = end;
    }
}

/// `==text==`, with strata-editor's pattern `==((?:[^=]|=[^=])+)==`; code is not looked into.
fn highlights(rest: &str, base: usize, canvas: &mut Canvas) {
    if !rest.contains("==") {
        return;
    }
    let chars: Vec<char> = rest.chars().collect();
    let is = |at: usize, c: char| chars.get(at) == Some(&c) && !canvas.faces[base + at].has(Face::CODE);
    let mut at = 0;
    let mut found = Vec::new();
    while at + 1 < chars.len() {
        if !(is(at, '=') && is(at + 1, '=')) {
            at += 1;
            continue;
        }
        // The body: any char but `=`, or an `=` followed by something else.
        let mut end = at + 2;
        loop {
            if end >= chars.len() {
                break;
            }
            if !is(end, '=') {
                end += 1;
            } else if end + 1 < chars.len() && !is(end + 1, '=') {
                end += 2;
            } else {
                break;
            }
        }
        if end > at + 2 && is(end, '=') && is(end + 1, '=') {
            found.push((at, end + 2));
            at = end + 2;
        } else {
            at += 1;
        }
    }
    for (from, to) in found {
        canvas.add(base + from, base + to, Face::HIGHLIGHT);
        canvas.mark(base + from, base + from + 2);
        canvas.mark(base + to - 2, base + to);
    }
}

/// `%%comment%%`: the whole comment hides when the line is rendered (`referenceDecorations.ts`).
/// A comment left open runs to the end of the line and on into the next.
fn comments(chars: &[char], mut open: bool, canvas: &mut Canvas) {
    let len = chars.len();
    let mut from = 0;
    let mut at = 0;
    while at < len {
        let delimiter =
            at + 1 < len && chars[at] == '%' && chars[at + 1] == '%' && !canvas.faces[at].has(Face::CODE);
        if !delimiter {
            at += 1;
            continue;
        }
        if open {
            canvas.add(from, at + 2, Face::COMMENT);
            canvas.mark(from, at + 2);
        } else {
            from = at;
        }
        open = !open;
        at += 2;
    }
    if open {
        canvas.add(from, len, Face::COMMENT);
        canvas.mark(from, len);
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    /// The line as it reads rendered (marks dropped, glyphs drawn) and as `text{face}` runs.
    fn rendered(text: &str, kind: LineKind) -> String {
        let chars: Vec<char> = text.chars().collect();
        spans(text, kind, 1, false)
            .iter()
            .filter_map(|span| match span.role {
                Role::Mark => None,
                Role::Glyph(glyph) => Some(glyph.text().into_owned()),
                Role::Text => Some(chars[span.start as usize..span.end as usize].iter().collect::<String>()),
            })
            .collect()
    }

    fn face_of(text: &str, kind: LineKind, needle: &str) -> Face {
        let at =
            text.find(needle).map(|byte| text[..byte].chars().count()).expect("needle is in the line") as u32;
        spans(text, kind, 1, false)
            .into_iter()
            .find(|span| span.start <= at && at < span.end)
            .expect("a span covers the needle")
            .face
    }

    const P: LineKind = LineKind::Paragraph;

    /// P11: the three gaps P4 and P6 left (Appendix C, E3).
    #[test]
    fn tags_take_their_colours_where_strata_editor_finds_them() {
        let line = "plan #project/raven-tui, not a&#x27; or word#tag, `#code` and [#link](https://a.b)";
        assert!(face_of(line, P, "#project/raven-tui").has(Face::TAG));
        assert!(!face_of(line, P, "x27").has(Face::TAG), "after & it is an entity");
        assert!(!face_of(line, P, "tag,").has(Face::TAG), "after a word character it is not a tag");
        assert!(!face_of(line, P, "code").has(Face::TAG), "nothing inside code");
        assert!(!face_of(line, P, "link").has(Face::TAG), "nothing inside a link");
        assert!(!face_of("# heading", LineKind::Heading(1), "heading").has(Face::TAG));
        assert!(face_of("## heading #tagged", LineKind::Heading(2), "#tagged").has(Face::TAG));
        assert_eq!(rendered("a #tag stays written", P), "a #tag stays written");
    }

    #[test]
    fn footnotes_show_their_id_alone() {
        assert_eq!(rendered("a claim[^1] and another[^note-2].", P), "a claim1 and anothernote-2.");
        assert!(face_of("a claim[^1] here", P, "1").has(Face::FOOTNOTE));
        assert_eq!(rendered("[^1]: the source", P), "1: the source");
        assert!(face_of("[^1]: the source", P, "1").has(Face::FOOTNOTE));
        assert!(!face_of("[^1]: the source", P, "source").has(Face::FOOTNOTE));
        assert_eq!(rendered("`[^1]` stays code, [^] is nothing", P), "[^1] stays code, [^] is nothing");
    }

    #[test]
    fn a_callouts_first_line_is_its_icon_and_title() {
        let q = LineKind::Quote;
        // Icons are Nerd Font symbols (`crate::icons`), ASCII with `icons = "ascii"`.
        assert_eq!(rendered("> [!info]", q), "\u{f05a} Info");
        assert_eq!(rendered("> [!WARNING]- careful now", q), "\u{f071} careful now");
        assert_eq!(rendered("> [!tip] a **bold** tip", q), "\u{f0eb} a bold tip");
        assert_eq!(rendered("> [!custom] own words", q), "\u{f05a} own words");
        let face = face_of("> [!danger] hot", q, "hot");
        assert!(face.has(Face::CALLOUT));
        assert_eq!(face.color, Some((0xd0, 0x88, 0x88)));
        assert_eq!(face_of("> [!custom] own", q, "own").color, None);
        // The body is a quote as before; a `[!x]` that is not at the start is text.
        assert_eq!(rendered("> the body", q), "▎ the body");
        assert_eq!(rendered("> see [!info] later", q), "▎ see [!info] later");
        assert_eq!(rendered(">[!note]", q), "\u{f044} Note");
        crate::icons::set(crate::icons::Set::Ascii);
        assert_eq!(rendered("> [!info]", q), "i Info");
        assert_eq!(rendered("> [!WARNING]- careful now", q), "! careful now");
        crate::icons::set(crate::icons::Set::Nerd);
    }

    #[test]
    fn emphasis_hides_its_markers_and_styles_the_text() {
        assert_eq!(
            rendered("a **bold** and *it* and ~~gone~~ and `code`", P),
            "a bold and it and gone and code"
        );
        let line = "a **bold** and *it* and ~~gone~~ and `code` and ***both***";
        assert!(face_of(line, P, "bold").has(Face::BOLD));
        assert!(face_of(line, P, "it").has(Face::ITALIC));
        assert!(face_of(line, P, "gone").has(Face::STRIKE));
        assert!(face_of(line, P, "code").has(Face::CODE));
        let both = face_of(line, P, "both");
        assert!(both.has(Face::BOLD) && both.has(Face::ITALIC));
        assert_eq!(face_of(line, P, "and"), Face::plain());
        assert_eq!(rendered("__bold__ _it_ snake_case_word 2*3*4", P), "bold it snake_case_word 234");
    }

    #[test]
    fn unbalanced_or_escaped_markers_stay_text() {
        assert_eq!(rendered("a * b ** c", P), "a * b ** c");
        assert_eq!(rendered(r"\*not it\* and \\ and a\b", P), r"*not it* and \ and a\b");
        assert_eq!(rendered("`**code**` stays", P), "**code** stays");
        assert_eq!(rendered("``a ` b``", P), "a ` b");
    }

    #[test]
    fn links_show_their_text() {
        assert_eq!(rendered("see [the docs](https://x.y/z) now", P), "see the docs now");
        assert_eq!(
            rendered("[[Target]] and [[Target|shown]] and [[a_b_c]]", P),
            "Target and shown and a_b_c"
        );
        assert_eq!(rendered("<https://x.y> [**b**](u)", P), "https://x.y b");
        assert!(face_of("see [the docs](https://x.y/z)", P, "docs").has(Face::LINK));
        assert!(face_of("[[Target|shown]]", P, "shown").has(Face::LINK));
        // An unresolved reference keeps its source.
        assert_eq!(rendered("[ref] [a][b]", P), "[ref] [a][b]");
    }

    #[test]
    fn an_embed_shows_as_a_card_with_its_label() {
        // The card's icon says the kind: a picture, a PDF (`"open:…"`), a video (`"video"`).
        assert_eq!(rendered("![alt](pic.png) after", P), "\u{f1c5} alt after");
        // The size kept in the alt text and the title are syntax.
        assert_eq!(rendered("![cat|640](http://h/api/files/f1/content)", P), "\u{f1c5} cat");
        // The desktop's emoji before a PDF's name is never drawn.
        assert_eq!(rendered("![\u{1f4c4} report.pdf|640x400](u \"open:u\")", P), "\u{f1c1} report.pdf");
        assert_eq!(rendered("![clip](v.mp4 \"video\")", P), "\u{f1c8} clip");
        assert_eq!(rendered("![a|b](u)", P), "\u{f1c5} a|b");
        crate::icons::set(crate::icons::Set::Ascii);
        assert_eq!(rendered("![\u{1f4c4} report.pdf](u \"open:u\")", P), "= report.pdf");
        assert_eq!(rendered("![alt](pic.png)", P), "# alt");
        crate::icons::set(crate::icons::Set::Nerd);
        assert!(face_of("![alt](pic.png)", P, "alt").has(Face::LINK));
        // Written by reference there is no address to hide.
        assert_eq!(rendered("![alt][ref]", P), "![alt][ref]");
    }

    #[test]
    fn bare_web_addresses_are_links_as_gfm_finds_them() {
        let found = |text: &str| -> Vec<(String, String)> {
            let chars: Vec<char> = text.chars().collect();
            spans_and_links(text, P, 0, false)
                .1
                .iter()
                .filter(|link| link.text == (link.start, link.end))
                .map(|link| {
                    (chars[link.start as usize..link.end as usize].iter().collect(), link.target.clone())
                })
                .collect()
        };
        let same = |text: &str, address: &str| {
            assert_eq!(found(text), [(address.to_owned(), address.to_owned())], "{text}")
        };
        same("see https://example.com/x", "https://example.com/x");
        same("(https://example.com/a_(b)) and", "https://example.com/a_(b)");
        same("go to http://a.b/c?d=1, then", "http://a.b/c?d=1");
        same("is it https://x.y/z?", "https://x.y/z");
        same("https://x.y/z&amp; more", "https://x.y/z");
        same("**https://x.y/z**", "https://x.y/z");
        assert_eq!(
            found("at www.example.com."),
            [("www.example.com".to_owned(), "https://www.example.com".to_owned())]
        );
        // Not after a word character, not without a dot in the host, not in code or a link.
        for text in [
            "xhttps://example.com",
            "http://localhost/x",
            "http://a_b.c_d/x",
            "`https://example.com`",
            "[text](https://example.com/x)",
            "<https://example.com/x>",
            "[[https://example.com/x]]",
        ] {
            assert_eq!(found(text), [], "{text}");
        }
        // The address keeps its text when rendered and is drawn as a link.
        assert_eq!(rendered("see https://x.y/z now", P), "see https://x.y/z now");
        assert!(face_of("see https://x.y/z now", P, "x.y").has(Face::LINK));
    }

    #[test]
    fn highlight_and_comment_are_ravens_own() {
        assert_eq!(rendered("a ==marked== b %%hidden%% c", P), "a marked b  c");
        assert!(face_of("a ==marked== b", P, "marked").has(Face::HIGHLIGHT));
        assert_eq!(rendered("==a=b== ==**both**== =x= ====", P), "a=b both =x= ====");
        assert_eq!(rendered("`==code==` and `%%code%%`", P), "==code== and %%code%%");
        // An unclosed comment runs to the end of the line; one already open ends at the first `%%`.
        assert_eq!(rendered("keep %%dropped", P), "keep ");
        let open: String = {
            let text = "still hidden %% shown";
            let chars: Vec<char> = text.chars().collect();
            spans(text, P, 0, true)
                .iter()
                .filter(|span| span.role == Role::Text)
                .map(|span| chars[span.start as usize..span.end as usize].iter().collect::<String>())
                .collect()
        };
        assert_eq!(open, " shown");
    }

    #[test]
    fn block_prefixes_become_glyphs_or_hide() {
        assert_eq!(rendered("## Title with *it*", LineKind::Heading(2)), "Title with it");
        assert_eq!(face_of("## Title", LineKind::Heading(2), "Title").heading, 2);
        let item = LineKind::ListItem { indent: 0, ordered: false };
        assert_eq!(rendered("- item", item), "• item");
        assert_eq!(rendered("    * item", LineKind::ListItem { indent: 4, ordered: false }), "    • item");
        assert_eq!(rendered("12. item", LineKind::ListItem { indent: 0, ordered: true }), "12. item");
        // A task shows its box in place of the bullet; a numbered task keeps its number.
        assert_eq!(rendered("- [ ] todo", LineKind::Task { indent: 0, checked: false }), "☐ todo");
        assert_eq!(rendered("- [x] done", LineKind::Task { indent: 0, checked: true }), "☑ done");
        assert_eq!(rendered("  1. [x] done", LineKind::Task { indent: 2, checked: true }), "  1. ☑ done");
        assert!(face_of("- [x] done", LineKind::Task { indent: 0, checked: true }, "done").has(Face::DONE));
        assert_eq!(rendered("> quoted **text**", LineKind::Quote), "▎ quoted text");
        assert_eq!(rendered("> > nested", LineKind::Quote), "▎ ▎ nested");
        assert_eq!(rendered("> - [x] in a quote", LineKind::Quote), "▎ ☑ in a quote");
        assert_eq!(rendered("> - item in a quote", LineKind::Quote), "▎ • item in a quote");
        assert_eq!(rendered("---", LineKind::Rule), "─");
        assert_eq!(rendered("```rust", LineKind::FenceOpen), "");
        assert_eq!(rendered("# not *parsed*", LineKind::FenceBody), "# not *parsed*");
    }

    #[test]
    fn bullets_are_hollow_at_every_second_depth() {
        let item = LineKind::ListItem { indent: 0, ordered: false };
        let glyph = |depth| spans("- x", item, depth, false)[0].role;
        assert_eq!(glyph(1), Role::Glyph(Glyph::Bullet { hollow: false }));
        assert_eq!(glyph(2), Role::Glyph(Glyph::Bullet { hollow: true }));
        assert_eq!(glyph(3), Role::Glyph(Glyph::Bullet { hollow: false }));
        assert_eq!(glyph(4), Role::Glyph(Glyph::Bullet { hollow: true }));
    }

    #[test]
    fn spans_cover_the_line_exactly_once_whatever_it_holds() {
        let lines = [
            "plain",
            "日本語 **太字** と `コード` と [[リンク|別名]]",
            "    indented *text* is not a code block",
            "# heading ==with== %%all%% **of** it",
            "- [x] task with [link](u) and \\* escape",
            "> quote with ~~strike~~ and $x^2$ math",
            "| a | **b** |",
            "e\u{301} *x* 👍🏽 **y**",
            "***",
            "*",
            "[",
            "%%",
            "====",
        ];
        let kinds = [
            P,
            LineKind::Heading(1),
            LineKind::ListItem { indent: 0, ordered: false },
            LineKind::Task { indent: 0, checked: true },
            LineKind::Quote,
            LineKind::TableRow,
            LineKind::FenceOpen,
            LineKind::Rule,
        ];
        for line in lines {
            for kind in kinds {
                for in_comment in [false, true] {
                    let found = spans(line, kind, 2, in_comment);
                    let mut at = 0;
                    for span in &found {
                        assert_eq!(span.start, at, "{line:?} as {kind:?}");
                        assert!(span.end > span.start, "{line:?} as {kind:?}");
                        at = span.end;
                    }
                    assert_eq!(at as usize, line.chars().count(), "{line:?} as {kind:?}");
                }
            }
        }
    }

    #[test]
    fn quote_prefix_and_checkbox_range() {
        assert_eq!(quote_prefix_len("> text"), 2);
        assert_eq!(quote_prefix_len(">text"), 1);
        assert_eq!(quote_prefix_len("> > deep"), 4);
        assert_eq!(quote_prefix_len(">"), 0);
        assert_eq!(quote_prefix_len("plain"), 0);
        assert_eq!(quote_prefix_len("> - [ ] task"), 8);
        assert_eq!(checkbox_range("> - [x] task"), Some((4, 7)));
        assert_eq!(checkbox_range("- [ ] a"), Some((2, 5)));
        assert_eq!(checkbox_range("  1. [x]"), Some((5, 8)));
        assert_eq!(checkbox_range("- [ ]a"), None);
        assert_eq!(checkbox_range("[ ] a"), None);
    }

    #[test]
    fn the_hanging_indent_prefix_is_the_typescripts() {
        for (line, len) in [
            ("- item", 2),
            ("  - nested", 4),
            ("  - [ ] task", 8),
            ("1. ordered", 3),
            ("12) x", 4),
            ("- ", 0),
            ("-", 0),
            ("plain", 0),
            ("- [ ]", 2),
            ("- [x]  done", 7),
            ("\t* tab", 3),
            ("-  two spaces", 3),
            ("1234567890. x", 0),
        ] {
            assert_eq!(list_prefix_len(line), len, "{line:?}");
        }
    }
}
