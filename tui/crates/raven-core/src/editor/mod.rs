//! The editor core (plan §4): a rope buffer, one selection in source offsets, a transaction log,
//! an incremental block scanner, the inline pass, and the segment map between source offsets and
//! screen cells that cursor motion, selection painting and mouse hits all share.
//!
//! Live preview is a property of the layout, not of the buffer: the line holding the caret or
//! any part of the selection is laid out as source, every other line rendered ([`Mode`],
//! [`layout::Form`]). Rendering never changes the document.
//!
//! Nothing here knows about a terminal: the widget in `raven-tui` feeds [`Action`]s in and paints
//! the [`View`] that comes out, and the tests drive it the same way.

mod actions;
mod complete;
mod embed;
mod find;
mod fold;
mod format;
pub mod highlight;
mod history;
pub mod inline;
pub mod layout;
mod links;
mod markup;
mod paste;
mod replace;
pub mod scan;
mod table;
mod view;
pub mod wrap;

use std::rc::Rc;

use ropey::Rope;

pub use complete::{Choice, Completion, Completions};
pub use format::Format;
use highlight::CodeState;
use history::{Change, EditKind, History};
pub use history::{FILE_BYTES, FILE_STEPS, GROUP_DELAY_MS, Grouping, UndoHistory, text_hash};
pub use inline::{Face, Glyph, Link, LinkKind};
use layout::LineInfo;
pub use layout::{Fill, Form, Layout, LinkDecor, Seg};
pub use links::{Follow, LinkContext, app_badge};
pub use paste::PastedLink;
pub use scan::LineKind;
use scan::{Carry, LineRecord, scan_line};
pub use table::{TABLE_MENU, TableMenu, TableMenuItem};
pub use view::{View, ViewRow};

/// How the note is shown (W6). Per note; the desktop's default is live preview.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Default)]
pub enum Mode {
    /// The line holding the caret or a selection shows source; every other line is rendered.
    #[default]
    Live,
    /// Every line raw, still styled.
    Source,
    /// Every line rendered. Read-only; selecting and copying work.
    Reading,
}

/// The indent unit of `shared/notesEngine/src/listIndentExtension.ts` (`INDENT_UNIT`).
pub const INDENT_UNIT: &str = "    ";

/// A selection in char offsets. `anchor` stays put, `head` is where the caret is.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Default)]
pub struct Selection {
    pub anchor: usize,
    pub head: usize,
}

impl Selection {
    pub fn caret(at: usize) -> Self {
        Self { anchor: at, head: at }
    }
    pub fn from(self) -> usize {
        self.anchor.min(self.head)
    }
    pub fn to(self) -> usize {
        self.anchor.max(self.head)
    }
    pub fn is_empty(self) -> bool {
        self.anchor == self.head
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Motion {
    Left,
    Right,
    Up,
    Down,
    WordLeft,
    WordRight,
    /// Start / end of the visual row, as Home and End do in the desktop editor.
    LineStart,
    LineEnd,
    DocStart,
    DocEnd,
    PageUp,
    PageDown,
}

/// Everything the editor can be asked to do. Screen coordinates are cells relative to the text
/// area; `y` may be outside it while dragging.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Action {
    Insert(char),
    Paste(String),
    Newline,
    /// Shift-Enter: a line break inside a table's cell (`<br>`); Enter anywhere else.
    SoftBreak,
    Backspace,
    Delete,
    BackspaceWord,
    DeleteWord,
    Indent,
    Outdent,
    /// A command of `formattingCommands.ts` (E4, W8).
    Format(Format),
    /// `toggleTaskListItem` (E5).
    ToggleTask,
    /// `exitCodeBlock` (E10): from inside a code block to the line after it.
    ExitCodeBlock,
    Move(Motion, bool),
    SelectAll,
    Undo,
    Redo,
    Copy,
    Cut,
    /// `count` is 1 for a click, 2 for a double click (word), 3 for a triple click (line).
    Click {
        x: u16,
        y: u16,
        count: u8,
        extend: bool,
    },
    Drag {
        x: u16,
        y: i32,
    },
    /// Wheel: positive scrolls down. The caret does not move.
    Scroll(i32),
}

/// What an action did.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct Outcome {
    /// The document changed (autosave should be scheduled).
    pub changed: bool,
    /// Text to put on the system clipboard (copy and cut).
    pub clipboard: Option<String>,
    /// A link was clicked (K3, K5): what following it asks of the app.
    pub follow: Option<Follow>,
    /// A pasted app URL was written as a link (K6); a Linear one wants its title (K7).
    pub pasted: Option<PastedLink>,
}

/// What is shown as source for a selection at a revision: the lines, or a table's cell.
type Reveal = (Selection, u64, (usize, usize), Option<table::CellAt>);

/// A line of a code block as the highlighter left it.
pub(crate) struct CodeLine {
    /// The highlighter after this line; `None` when no grammar knows the block's language.
    state: Option<CodeState>,
    tokens: highlight::Tokens,
}

/// A position in the wrapped document: a line and one of its visual rows.
#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord, Default)]
pub(crate) struct RowPos {
    pub line: usize,
    pub row: usize,
}

pub struct Editor {
    rope: Rope,
    sel: Selection,
    /// The caret sits at a soft-wrap boundary and belongs to the end of the upper row.
    stick_end: bool,
    /// The cell column vertical motion tries to keep.
    goal_col: Option<usize>,
    mode: Mode,
    lines: Vec<LineRecord>,
    /// Each line's layout, built when the line is first shown and dropped when it changes. A
    /// cached layout in the wrong form (the caret arrived or left) is rebuilt on its next use.
    layouts: Vec<Option<Rc<Layout>>>,
    /// Highlighter results for lines of code blocks. Within a block the cached lines are always
    /// the first ones: a line is highlighted from the state the line above it left.
    code: Vec<Option<Rc<CodeLine>>>,
    /// The lines shown as source in live preview, the table cell being edited instead when the
    /// selection sits in one (E14), and the selection and revision they are for.
    reveal: Option<Reveal>,
    /// The tables of the note (E14), found again after a change.
    tables: Option<(u64, Rc<Vec<table::TableBlock>>)>,
    /// For a line of a table: the width each of its cells takes rendered. Kept in step with
    /// `layouts`.
    cell_widths: Vec<Option<Rc<[u16]>>>,
    /// The column widths of the tables on screen, for one revision and width: a table's first
    /// line, the cell being edited, the widths.
    grids: ((u64, u16), Vec<table::Grid>),
    find: Option<find::Find>,
    /// The note index links are resolved against (K1); `None` until the app has one.
    links: Option<LinkContext>,
    words: usize,
    history: History,
    /// Closing brackets inserted automatically that still sit right after the caret, nearest last.
    pending_closers: Vec<char>,
    top: RowPos,
    width: u16,
    height: u16,
    /// Rows kept between the caret and the top / bottom edge (vim's `scrolloff`; the app sets
    /// it, the core's default is none). Clamped to half the viewport.
    scrolloff: u16,
    /// The margins are held off for now (`Editor::hold_scrolloff`).
    scrolloff_held: bool,
    /// The view may scroll past the end of the note until its last row is about halfway up
    /// (CodeMirror's `scrollPastEnd`, the desktop's bottom padding); empty rows fill below.
    past_end: bool,
    revision: u64,
    last_rescan: usize,
    /// M5: how many rows to keep under a line for the embed it holds, asked with the line's
    /// text and the text width. The app answers from what it knows of the files; the editor
    /// does not know what a picture is.
    embed_rows: Option<EmbedRows>,
    /// For the editor inside a note embed's block (K8): the notes embedded on the way to it,
    /// outermost first. Empty for the note pane's own editor.
    embed_trail: Vec<String>,
    /// The folded ranges (E12), in chars, sorted.
    folds: Vec<(usize, usize)>,
    /// A caret in a table's cell edits that cell in the grid (E14). Off on the editor page of
    /// v2 (V5): the whole table is source while the cursor is in it.
    cell_editing: bool,
    /// Where the terminal's cursor is drawn when that is not the selection's head (vim's Visual
    /// mode: the cursor sits on a char inside the selection, v2 V5).
    cursor_at: Option<usize>,
    /// The text size of each heading level, `# ` first (owner 2026-11-16): all 1 unless the
    /// app found a terminal that sizes text. See [`Editor::set_heading_scales`].
    heading_scales: [u8; 6],
}

/// See [`Editor::set_embed_rows`].
pub type EmbedRows = Rc<dyn Fn(&str, u16) -> u16>;

impl Editor {
    /// Line breaks are normalised to `\n`, as CodeMirror does when it loads a document.
    pub fn new(text: &str) -> Self {
        let rope = Rope::from_str(&normalize_newlines(text));
        let count = rope.len_lines();
        let mut editor = Self {
            rope,
            sel: Selection::default(),
            stick_end: false,
            goal_col: None,
            mode: Mode::default(),
            lines: vec![LineRecord::default(); count],
            layouts: vec![None; count],
            code: vec![None; count],
            reveal: None,
            tables: None,
            cell_widths: vec![None; count],
            grids: ((0, 0), Vec::new()),
            find: None,
            links: None,
            words: 0,
            history: History::default(),
            pending_closers: Vec::new(),
            top: RowPos::default(),
            width: 80,
            height: 24,
            scrolloff: 0,
            scrolloff_held: false,
            past_end: false,
            revision: 0,
            last_rescan: 0,
            embed_rows: None,
            embed_trail: Vec::new(),
            folds: Vec::new(),
            cell_editing: true,
            cursor_at: None,
            heading_scales: [1; 6],
        };
        editor.rescan(0, count);
        editor
    }

    pub fn text(&self) -> String {
        self.rope.to_string()
    }

    /// Whether there is anything to undo or redo.
    pub fn has_history(&self) -> bool {
        !self.history.is_empty()
    }

    /// Takes the undo history out (the editor keeps none), with the text it belongs to.
    pub fn take_history(&mut self) -> UndoHistory {
        let explicit = self.history.is_explicit();
        let taken = UndoHistory { history: std::mem::take(&mut self.history), text: self.text() };
        self.history.set_explicit(explicit);
        taken
    }

    /// A copy of the history for an undo file, with the text it belongs to.
    pub fn history_file(&self) -> Option<Vec<u8>> {
        let history = self.history.snapshot();
        UndoHistory { history, text: self.text() }.to_file()
    }

    /// Steps to undo and to redo.
    pub fn history_depth(&self) -> (usize, usize) {
        self.history.depth()
    }

    /// Undo steps are cut where the caller says (the vim engine, v2 V5) instead of by kind and
    /// time: see [`Editor::begin_group`].
    pub fn set_explicit_undo(&mut self, on: bool) {
        self.history.set_explicit(on);
    }

    /// With explicit undo: the edits until [`Editor::end_group`] make one step, a new one or
    /// the one on top. Without a group every edit is a step of its own.
    pub fn begin_group(&mut self, group: Grouping) {
        self.history.begin_group(group);
    }

    pub fn end_group(&mut self) {
        self.history.end_group();
    }

    /// Draws the cursor at `at` instead of at the selection's head (`None`: at the head).
    pub fn set_cursor_at(&mut self, at: Option<usize>) {
        self.cursor_at = at;
    }

    /// Whether a caret in a table cell edits the cell in the grid (E14, the default) or shows
    /// the whole table as source (v2 V5).
    pub fn set_cell_editing(&mut self, on: bool) {
        self.cell_editing = on;
        self.reveal = None;
        self.layouts.fill(None);
    }

    /// Takes over a history taken from another editor, when it was recorded on this very text;
    /// otherwise it is dropped and `false` returned. The next edit starts a new step.
    pub fn adopt_history(&mut self, mut taken: UndoHistory) -> bool {
        if taken.text != self.rope {
            return false;
        }
        taken.history.seal();
        let explicit = self.history.is_explicit();
        self.history = taken.history;
        self.history.set_explicit(explicit);
        true
    }
    pub fn rope(&self) -> &Rope {
        &self.rope
    }
    /// Bumps on every document change; the app compares it with the last saved value.
    pub fn revision(&self) -> u64 {
        self.revision
    }
    pub fn selection(&self) -> Selection {
        self.sel
    }
    pub fn len_chars(&self) -> usize {
        self.rope.len_chars()
    }
    pub fn line_count(&self) -> usize {
        self.rope.len_lines()
    }
    /// Words as the desktop status bar counts them, kept up to date per edited line.
    pub fn word_count(&self) -> usize {
        self.words
    }
    /// The desktop's "characters": UTF-16 code units.
    pub fn utf16_len(&self) -> usize {
        self.rope.len_utf16_cu()
    }
    pub fn line_kind(&self, line: usize) -> LineKind {
        self.lines[line].kind
    }
    /// For a list item: how many lists it sits in (1 at the top level); 0 for any other line.
    pub fn list_depth(&self, line: usize) -> usize {
        usize::from(self.lines[line].depth)
    }
    pub fn mode(&self) -> Mode {
        self.mode
    }
    /// Switches between live preview, source and reading. The document and selection stay.
    pub fn set_mode(&mut self, mode: Mode) {
        if mode == self.mode {
            return;
        }
        self.mode = mode;
        self.history.seal();
        self.pending_closers.clear();
        if mode == Mode::Reading {
            self.clamp_top();
        } else {
            self.ensure_caret_visible();
        }
    }
    /// Lines the last edit rescanned (the block scanner stops as soon as a record is unchanged).
    pub fn last_rescan(&self) -> usize {
        self.last_rescan
    }
    pub fn selected_text(&self) -> Option<String> {
        (!self.sel.is_empty()).then(|| self.rope.slice(self.sel.from()..self.sel.to()).to_string())
    }

    /// Place the caret (clamped), e.g. when a note is reopened.
    pub fn set_selection(&mut self, sel: Selection) {
        let len = self.rope.len_chars();
        self.sel = Selection { anchor: sel.anchor.min(len), head: sel.head.min(len) };
        self.after_motion(false);
        self.ensure_caret_visible();
    }

    /// The text size of each heading level (`# ` to `###### `), for a terminal that sizes text
    /// (the kitty text-sizing protocol): a heading is laid out that many times wider and taller
    /// when it fits on one row so (else the next size down), and cursor, selection and mouse
    /// go through the same layout. `[1; 6]` (the default) turns it off.
    pub fn set_heading_scales(&mut self, scales: [u8; 6]) {
        let scales = scales.map(|s| s.clamp(1, 7));
        if self.heading_scales != scales {
            self.heading_scales = scales;
            self.layouts.fill(None);
            self.clamp_top();
        }
    }

    pub fn heading_scales(&self) -> [u8; 6] {
        self.heading_scales
    }

    /// Says how many rows each line's embed takes (M5). The answers are kept with the line
    /// layouts: call [`Editor::embeds_changed`] when they would differ.
    pub fn set_embed_rows(&mut self, rows: Option<EmbedRows>) {
        self.embed_rows = rows;
        self.embeds_changed();
    }

    /// What [`Editor::set_embed_rows`] answers has changed (a picture's size became known, the
    /// terminal's cell size, images switched off): every line is laid out again when next shown.
    pub fn embeds_changed(&mut self) {
        self.layouts.fill(None);
        self.clamp_top();
    }

    /// The size of the text area in cells. Text wraps one cell short of it so the caret always
    /// has a cell of its own at the end of a full row.
    pub fn set_viewport(&mut self, width: u16, height: u16) {
        let (width, height) = (width.max(2), height.max(1));
        if width != self.width {
            self.layouts.iter_mut().for_each(|layout| *layout = None);
            self.top.row = 0;
        }
        let grew = (width, height) != (self.width, self.height);
        (self.width, self.height) = (width, height);
        if grew {
            self.ensure_caret_visible();
        }
    }

    /// vim's `scrolloff`: the rows kept between the caret and either edge of the viewport while
    /// it moves or the text grows (at most half the viewport, as vim clamps it).
    pub fn set_scrolloff(&mut self, rows: u16) {
        self.scrolloff = rows;
        self.ensure_caret_visible();
    }

    pub fn scrolloff(&self) -> u16 {
        self.scrolloff
    }

    /// Lets the view scroll past the end of the note until its last row is about halfway up.
    pub fn set_scroll_past_end(&mut self, on: bool) {
        self.past_end = on;
        self.clamp_top();
    }

    // --- lines -----------------------------------------------------------------------------

    /// A line without its line break.
    pub(crate) fn line_text(&self, line: usize) -> String {
        let mut text: String = self.rope.line(line).chunks().collect();
        if text.ends_with('\n') {
            text.pop();
        }
        text
    }

    pub(crate) fn line_start(&self, line: usize) -> usize {
        self.rope.line_to_char(line)
    }

    /// Chars in the line, line break excluded.
    pub(crate) fn line_len(&self, line: usize) -> usize {
        let len = self.rope.line(line).len_chars();
        if line + 1 < self.rope.len_lines() { len - 1 } else { len }
    }

    pub(crate) fn char_at(&self, at: usize) -> Option<char> {
        (at < self.rope.len_chars()).then(|| self.rope.char(at))
    }

    fn wrap_width(&self) -> usize {
        (self.width as usize).saturating_sub(1).max(1)
    }

    /// The first and last line shown as source in live preview: the lines the selection touches,
    /// widened to the whole code block at either end (a block shows its fences as soon as the
    /// caret is anywhere inside it, as on the desktop).
    fn reveal_range(&mut self) -> (usize, usize) {
        self.reveal_state().0
    }

    /// [`Self::reveal_range`], and the cell of a table the selection sits in: that cell alone
    /// shows its source and the table stays a grid. A selection that touches a table any other
    /// way shows all of it as source.
    pub(crate) fn reveal_state(&mut self) -> ((usize, usize), Option<table::CellAt>) {
        if let Some((sel, revision, range, cell)) = self.reveal
            && sel == self.sel
            && revision == self.revision
        {
            return (range, cell);
        }
        let mut first = self.rope.char_to_line(self.sel.from());
        let mut last = self.rope.char_to_line(self.sel.to());
        while first > 0 && matches!(self.lines[first].kind, LineKind::FenceBody | LineKind::FenceClose) {
            first -= 1;
        }
        while last + 1 < self.lines.len()
            && matches!(self.lines[last].kind, LineKind::FenceOpen | LineKind::FenceBody)
        {
            last += 1;
        }
        let cell = if self.cell_editing { self.selection_cell() } else { None };
        if cell.is_none() {
            if let Some(block) = self.table_of(first) {
                first = block.first;
            }
            if let Some(block) = self.table_of(last) {
                last = block.last;
            }
        }
        self.reveal = Some((self.sel, self.revision, (first, last), cell));
        ((first, last), cell)
    }

    /// Whether `line` is shown as source, revealed or rendered right now.
    pub(crate) fn form_of(&mut self, line: usize) -> Form {
        match self.mode {
            Mode::Source => Form::Source,
            Mode::Reading => Form::Rendered,
            Mode::Live => {
                let (first, last) = self.reveal_range();
                if (first..=last).contains(&line) { Form::Revealed } else { Form::Rendered }
            }
        }
    }

    /// The layout of a line in its current form, built once per (line version, width, form).
    pub(crate) fn layout(&mut self, line: usize) -> Rc<Layout> {
        if self.lines[line].table != 0
            && let Some(layout) = self.table_layout(line)
        {
            return layout;
        }
        let form = self.form_of(line);
        if let Some(layout) = &self.layouts[line]
            && layout.form == form
            && layout.table.is_none()
        {
            return Rc::clone(layout);
        }
        let text = self.line_text(line);
        let record = self.lines[line];
        let spans = if record.kind == LineKind::FenceBody {
            let code = self.code_tokens(line);
            (inline::code_spans(text.chars().count(), &code.tokens), Vec::new())
        } else {
            let in_comment = line > 0 && self.lines[line - 1].carry.comment;
            inline::spans_and_links(&text, record.kind, record.depth, in_comment)
        };
        let (spans, links) = spans;
        let decor: Vec<LinkDecor> = match (&self.links, form) {
            (Some(context), Form::Revealed | Form::Rendered) => {
                links.iter().map(|link| context.decor(link)).collect()
            }
            _ => Vec::new(),
        };
        let prefix = match record.kind {
            LineKind::ListItem { .. } | LineKind::Task { .. } => inline::list_prefix_len(&text),
            LineKind::Quote => inline::quote_prefix_len(&text),
            _ => 0,
        };
        let lang = (record.kind == LineKind::FenceOpen).then(|| highlight::language(&text)).flatten();
        let code = matches!(record.kind, LineKind::FenceOpen | LineKind::FenceBody | LineKind::FenceClose);
        // K8: a line holding only an embed of a note shows the note, except in source mode.
        let note_embed = (!code && form != Form::Source).then(|| embed::embed_target(&text)).flatten();
        let embed_rows = match &self.embed_rows {
            Some(rows) if !code && note_embed.is_none() && text.contains("![") => {
                rows(&text, self.wrap_width() as u16)
            }
            _ => 0,
        };
        let scale = match record.kind {
            LineKind::Heading(level) if form != Form::Source => {
                self.heading_scales[usize::from(level.clamp(1, 6)) - 1]
            }
            _ => 1,
        };
        let info =
            LineInfo { kind: record.kind, spans: &spans, prefix, lang, links: &decor, embed_rows, scale };
        let mut layout = Layout::build(&text, &info, form, self.wrap_width());
        if let Some(target) = note_embed {
            self.embed_block(&mut layout, &target);
        }
        let layout = Rc::new(layout);
        self.layouts[line] = Some(Rc::clone(&layout));
        layout
    }

    /// The highlighter's tokens for a line of a code block. Lines above it in the block that have
    /// not been highlighted yet are done first, from the nearest one that has.
    fn code_tokens(&mut self, line: usize) -> Rc<CodeLine> {
        if let Some(code) = &self.code[line] {
            return Rc::clone(code);
        }
        let mut from = line;
        while from > 0 && self.lines[from - 1].kind == LineKind::FenceBody && self.code[from - 1].is_none() {
            from -= 1;
        }
        let mut state = match from.checked_sub(1) {
            Some(above) if self.lines[above].kind == LineKind::FenceBody => {
                self.code[above].as_ref().and_then(|code| code.state.clone())
            }
            Some(above) if self.lines[above].kind == LineKind::FenceOpen => {
                highlight::language(&self.line_text(above)).and_then(highlight::start)
            }
            _ => None,
        };
        for at in from..=line {
            let tokens = match &mut state {
                Some(state) => highlight::line(state, &self.line_text(at)),
                None => Vec::new(),
            };
            self.code[at] = Some(Rc::new(CodeLine { state: state.clone(), tokens }));
        }
        Rc::clone(self.code[line].as_ref().expect("highlighted in the loop above"))
    }

    // --- changes ---------------------------------------------------------------------------

    /// Replace `remove` chars at `at` with `insert`; returns what was removed. The one place the
    /// rope changes: it keeps the per-line records and wrap cache in step.
    fn splice(&mut self, at: usize, remove: usize, insert: &str) -> String {
        let first = self.rope.char_to_line(at);
        let last = self.rope.char_to_line(at + remove);
        // Where the highlighter was after the last line being replaced: if it ends up in the
        // same place, the code below is still highlighted correctly.
        let code_before = self.code[last].clone();
        let removed = self.rope.slice(at..at + remove).to_string();
        self.map_folds(at, remove, insert.chars().count());
        if remove > 0 {
            self.rope.remove(at..at + remove);
        }
        if !insert.is_empty() {
            self.rope.insert(at, insert);
        }
        let fresh = 1 + insert.bytes().filter(|&b| b == b'\n').count();
        self.words -= self.lines[first..=last].iter().map(|record| record.words as usize).sum::<usize>();
        self.lines.splice(first..=last, std::iter::repeat_n(LineRecord::default(), fresh));
        self.layouts.splice(first..=last, std::iter::repeat_n(None, fresh));
        self.cell_widths.splice(first..=last, std::iter::repeat_n(None, fresh));
        self.code.splice(first..=last, std::iter::repeat_n(None, fresh));
        let stop = self.rescan(first, fresh);
        self.settle_code(first + fresh - 1, stop, code_before);
        self.revision += 1;
        removed
    }

    /// After an edit ending on line `last_fresh`: drop the highlighting of the code below it,
    /// unless the highlighter leaves the edited line in the state it left it before.
    fn settle_code(&mut self, last_fresh: usize, stop: usize, before: Option<Rc<CodeLine>>) {
        let next = last_fresh + 1;
        let mut at = next.max(stop);
        if at >= self.code.len() || self.code[at].is_none() {
            return;
        }
        if stop <= next
            && self.lines[last_fresh].kind == LineKind::FenceBody
            && let Some(before) = before
            && self.code_tokens(last_fresh).state == before.state
        {
            return;
        }
        while at < self.code.len() && self.code[at].is_some() {
            self.code[at] = None;
            self.layouts[at] = None;
            at += 1;
        }
    }

    /// Scan `fresh` lines from `first`, then keep going until a record equals its cached one.
    /// Returns the first line that did not have to change.
    fn rescan(&mut self, first: usize, fresh: usize) -> usize {
        let mut carry = if first == 0 { Carry::default() } else { self.lines[first - 1].carry };
        let mut scanned = 0;
        let mut stop = self.lines.len();
        for line in first..self.lines.len() {
            let record = scan_line(&self.line_text(line), carry);
            scanned += 1;
            if line >= first + fresh {
                if record == self.lines[line] {
                    stop = line;
                    break;
                }
                // The line itself did not change but what it is did: its layout is stale.
                self.layouts[line] = None;
                self.cell_widths[line] = None;
                self.code[line] = None;
            }
            self.words = self.words - self.lines[line].words as usize + record.words as usize;
            self.lines[line] = record;
            carry = record.carry;
        }
        self.last_rescan = scanned;
        stop
    }

    /// Apply replacements in order (each in the coordinates left by the one before), record them
    /// as one undo step and move the selection.
    fn edit(&mut self, changes: Vec<(usize, usize, String)>, after: Selection, kind: EditKind, now: u64) {
        let before = self.sel;
        let mut log = Vec::with_capacity(changes.len());
        for (at, remove, inserted) in changes {
            let removed = self.splice(at, remove, &inserted);
            log.push(Change { at, removed, inserted });
        }
        self.history.record(log, before, after, kind, now);
        self.sel = after;
        self.stick_end = false;
        self.goal_col = None;
        self.settle_folds();
    }

    /// Replace the selection (or insert at the caret) and leave the caret after the new text.
    fn replace_selection(&mut self, text: &str, kind: EditKind, now: u64) {
        let (from, to) = (self.sel.from(), self.sel.to());
        let after = Selection::caret(from + text.chars().count());
        self.edit(vec![(from, to - from, text.to_string())], after, kind, now);
    }

    fn undo(&mut self) -> Option<crate::vim::Undone> {
        let step = self.history.take_undo()?;
        for change in step.changes.iter().rev() {
            self.splice(change.at, change.inserted.chars().count(), &change.removed);
        }
        self.sel = step.before;
        self.settle_folds();
        Some(undone(&step.changes, step.before.head))
    }

    fn redo(&mut self) -> Option<crate::vim::Undone> {
        let step = self.history.take_redo()?;
        for change in &step.changes {
            self.splice(change.at, change.removed.chars().count(), &change.inserted);
        }
        self.sel = step.after;
        self.settle_folds();
        Some(undone(&step.changes, step.before.head))
    }

    /// Housekeeping after the caret moved without an edit.
    fn after_motion(&mut self, vertical: bool) {
        self.settle_folds();
        self.history.seal();
        self.pending_closers.clear();
        if !vertical {
            self.goal_col = None;
        }
    }
}

fn undone(changes: &[Change], cursor: usize) -> crate::vim::Undone {
    crate::vim::Undone {
        changes: changes
            .iter()
            .map(|change| crate::vim::Change {
                at: change.at,
                removed: change.removed.clone(),
                inserted: change.inserted.clone(),
            })
            .collect(),
        cursor,
    }
}

/// The vim engine edits the editor (v2 V5): its transactions are the editor's edits, its undo
/// steps the editor's history (explicit grouping, [`Editor::set_explicit_undo`]), so vim keys,
/// refine, sync pulls and autosave share one history.
impl crate::vim::Buffer for Editor {
    fn rope(&self) -> &Rope {
        &self.rope
    }

    fn apply(&mut self, tx: crate::vim::Transaction) {
        let len = self.rope.len_chars();
        let caret = Selection::caret(tx.cursor.min(len));
        if tx.group == crate::vim::Group::New {
            self.sel = caret;
        }
        let mut changes = Vec::with_capacity(tx.edits.len());
        let mut end = 0;
        let mut rope_len = len;
        for edit in tx.edits {
            let at = edit.at.min(rope_len);
            let remove = edit.remove.min(rope_len - at);
            rope_len = rope_len - remove + edit.insert.chars().count();
            end = at + edit.insert.chars().count();
            changes.push((at, remove, edit.insert));
        }
        let explicit = self.history.is_explicit();
        self.history.set_explicit(true);
        self.history.begin_group(match tx.group {
            crate::vim::Group::New => Grouping::New,
            crate::vim::Group::Join => Grouping::Join,
        });
        self.pending_closers.clear();
        self.edit(changes, Selection::caret(end.min(rope_len)), EditKind::Other, 0);
        self.history.end_group();
        self.history.set_explicit(explicit);
        self.refresh_find();
    }

    fn undo(&mut self) -> Option<crate::vim::Undone> {
        self.pending_closers.clear();
        let undone = Editor::undo(self);
        self.refresh_find();
        undone
    }

    fn redo(&mut self) -> Option<crate::vim::Undone> {
        self.pending_closers.clear();
        let redone = Editor::redo(self);
        self.refresh_find();
        redone
    }
}

/// `\r\n` and lone `\r` become `\n`.
pub fn normalize_newlines(text: &str) -> String {
    if !text.contains('\r') {
        return text.to_string();
    }
    text.replace("\r\n", "\n").replace('\r', "\n")
}

#[cfg(test)]
mod golden;
#[cfg(test)]
mod tests;
#[cfg(test)]
mod tests_complete;
#[cfg(test)]
mod tests_embed;
#[cfg(test)]
mod tests_fold;
#[cfg(test)]
mod tests_links;
#[cfg(test)]
mod tests_live;
#[cfg(test)]
mod tests_paste;
#[cfg(test)]
mod tests_table;
#[cfg(test)]
mod tests_vim;
