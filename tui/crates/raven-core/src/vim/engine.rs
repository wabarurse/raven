//! The state machine: modes, pending keys, counts, motions, Visual mode, `.`, macros, marks, the
//! jump list and undo grouping. Operators live in `ops.rs`, Insert mode and the command line in
//! `insert.rs`.

use std::collections::HashMap;

use super::buffer::{Buffer, Edit, Group, Transaction};
use super::doc::{Doc, Pos};
use super::ex::ExCommand;
use super::key::Key;
use super::motion::{self, MotionKind};
use super::parse::{self, Action, AppKey, Cmd, Motion, Object, Parse, Scroll, Target, VisualMode};
use super::registers::{Clipboard, MemoryClipboard, Register, Registers};
use super::search;
use super::textobj::{self, Selected, VisualIn};

/// The options the engine honours. `Default` is raven's configuration; the golden runs vim with
/// the same values (`golden/vim.mjs` `OPTIONS`).
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Options {
    pub shiftwidth: usize,
    pub tabstop: usize,
    pub expandtab: bool,
    pub autoindent: bool,
    pub ignorecase: bool,
    pub smartcase: bool,
    pub wrapscan: bool,
    pub startofline: bool,
    pub joinspaces: bool,
    /// Lines kept above and below the cursor when scrolling.
    pub scrolloff: usize,
}

impl Default for Options {
    fn default() -> Self {
        Self {
            shiftwidth: 4,
            tabstop: 8,
            expandtab: true,
            autoindent: true,
            ignorecase: true,
            smartcase: true,
            wrapscan: true,
            startofline: true,
            joinspaces: false,
            scrolloff: 0,
        }
    }
}

/// The mode, for the status row and the cursor shape.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum ModeView {
    Normal,
    OperatorPending,
    Insert,
    Replace,
    Visual,
    VisualLine,
    VisualBlock,
    /// The `:`, `/` or `?` line is open.
    CmdLine(char),
}

/// What the host has to do after a key.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Effect {
    /// A command failed (vim beeps): the rest of a macro is dropped.
    Bell,
    /// For the command row: an error or a notice.
    Message(String),
    /// A `:` command the engine does not run itself (`:w`, `:q`, `:e …`, `:set …`).
    Ex(ExCommand),
    /// A raven command or a key the page owns (refine, peek, back, links, folds).
    App(AppKey),
    /// Search highlighting on (after a search) or off (`:noh`).
    Highlight(bool),
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(super) enum State {
    Normal,
    Insert,
    Replace,
    Visual(VisualMode),
    CmdLine,
}

/// The repeatable last change (`.`): its keys without count and register, and for a change made
/// in Visual mode the size of the selection it was made on.
#[derive(Clone, Debug)]
pub(super) struct Dot {
    pub reg: Option<char>,
    pub count: Option<usize>,
    pub keys: Vec<Key>,
    pub visual: Option<DotVisual>,
}

#[derive(Clone, Copy, Debug)]
pub(super) struct DotVisual {
    pub mode: VisualMode,
    pub lines: usize,
    /// Charwise on one line / blockwise: the width; charwise over lines: the end column.
    pub cols: usize,
    pub to_end: bool,
}

#[derive(Clone, Copy, Debug)]
pub(super) struct LastVisual {
    pub anchor: Pos,
    pub cursor: Pos,
    pub mode: VisualMode,
    pub curswant: usize,
}

/// The command line being typed.
#[derive(Clone, Debug)]
pub(super) struct CmdLine {
    pub kind: char,
    pub text: String,
    /// An operator or motion waiting for the search pattern.
    pub prefix: Option<Cmd>,
    /// Ctrl-R was typed: the next key names a register.
    pub ctrl_r: bool,
    /// Where `↑` / `↓` are in the history.
    pub history_at: Option<usize>,
    /// The cursor in `text`, in chars (←, →, Home, End, Option+← / →).
    pub at: usize,
}

/// The insert session (`i` … `Esc`).
#[derive(Clone, Debug)]
pub(super) struct InsertState {
    /// Where typing began on this line: Ctrl-W and Ctrl-U stop here once.
    pub start: Pos,
    pub repeat: usize,
    /// `o` / `O`: each repeat opens another line.
    pub open_line: bool,
    /// The keys typed, for `.` and the count repeat.
    pub keys: Vec<Key>,
    /// The line whose indent was put there by autoindent and is still all that is on it.
    pub ai_line: Option<usize>,
    /// Replace mode: the chars overwritten, for Backspace (`None` where a char was appended).
    pub replaced: Vec<Option<char>>,
    /// Visual-block `I` / `A` / `c`: the lines below to repeat the text on, the column, whether
    /// short lines are padded (`A`), and the block's left column.
    pub block: Option<(usize, usize, usize, bool, usize)>,
    /// Ctrl-R was typed: the next key names a register.
    pub ctrl_r: bool,
    /// Ctrl-O: one normal command, then back here.
    pub one_shot: bool,
}

/// A note's marks and jumps while another note is in the editor ([`Vim::take_note_state`]).
#[derive(Clone, Debug, Default)]
pub struct NoteState {
    marks: HashMap<char, Pos>,
    jumps: Vec<Pos>,
    jump_idx: usize,
    last_visual: Option<LastVisual>,
}

pub struct Vim {
    pub options: Options,
    pub(super) cursor: Pos,
    /// The column vertical motions aim for; `usize::MAX` after `$`.
    pub(super) curswant: usize,
    pub(super) state: State,
    pub(super) pending: Vec<Key>,
    pub(super) regs: Registers,
    pub(super) marks: HashMap<char, Pos>,
    pub(super) jumps: Vec<Pos>,
    pub(super) jump_idx: usize,
    /// The direction of the last `/` (true) or `?`.
    pub(super) search_forward: bool,
    pub(super) last_find: Option<(char, bool, bool)>,
    pub(super) dot: Option<Dot>,
    /// While a change is being made: its keys so far (becomes `dot` when it ends).
    pub(super) dot_building: Option<Dot>,
    pub(super) recording: Option<(char, Vec<Key>)>,
    pub(super) last_macro: Option<char>,
    pub(super) anchor: Pos,
    pub(super) last_visual: Option<LastVisual>,
    pub(super) insert: Option<InsertState>,
    pub(super) cmdline: Option<CmdLine>,
    pub(super) history: HashMap<char, Vec<String>>,
    /// The next change joins the current undo step.
    pub(super) step_open: bool,
    pub(super) effects: Vec<Effect>,
    pub(super) top: usize,
    pub(super) height: usize,
    pub(super) last_sub: Option<(String, String, bool)>,
    /// Inside `.` or a macro: keys come from the engine, not the keyboard.
    pub(super) replaying: usize,
    /// The last command failed.
    pub(super) failed: bool,
    /// After `.` in Visual mode, where the size of the selection comes from.
    pub(super) redo_visual: Option<DotVisual>,
    /// `.` is replaying the last change.
    pub(super) in_dot: bool,
    /// A motion moved part of the way and failed (vim beeps after `3w` at the end).
    pub(super) bell_after: bool,
    pub(super) pattern_cache: Option<((String, bool, bool, bool), search::Pattern)>,
}

impl Default for Vim {
    fn default() -> Self {
        Self::new(Box::new(MemoryClipboard::default()))
    }
}

impl Vim {
    pub fn new(clipboard: Box<dyn Clipboard>) -> Self {
        Self {
            options: Options::default(),
            cursor: Pos::default(),
            curswant: 0,
            state: State::Normal,
            pending: Vec::new(),
            regs: Registers::new(clipboard),
            marks: HashMap::new(),
            jumps: Vec::new(),
            jump_idx: 0,
            search_forward: true,
            last_find: None,
            dot: None,
            dot_building: None,
            recording: None,
            last_macro: None,
            anchor: Pos::default(),
            last_visual: None,
            insert: None,
            cmdline: None,
            history: HashMap::new(),
            step_open: false,
            effects: Vec::new(),
            top: 0,
            height: 24,
            last_sub: None,
            replaying: 0,
            failed: false,
            redo_visual: None,
            in_dot: false,
            bell_after: false,
            pattern_cache: None,
        }
    }

    // ------------------------------------------------------------------ host API

    /// The cursor as a char offset into the buffer.
    pub fn cursor_offset(&self, buf: &dyn Buffer) -> usize {
        Doc::new(buf.rope()).offset(self.cursor)
    }

    pub fn cursor(&self) -> Pos {
        self.cursor
    }

    /// Puts the cursor at a char offset (a click, a buffer changed from outside).
    pub fn set_cursor_offset(&mut self, buf: &dyn Buffer, offset: usize) {
        let doc = Doc::new(buf.rope());
        self.cursor = doc.pos(offset);
        self.clamp_cursor(&doc);
        self.curswant = self.cursor.col;
    }

    pub fn mode(&self) -> ModeView {
        match self.state {
            State::Normal if !self.pending.is_empty() && self.operator_pending() => ModeView::OperatorPending,
            State::Normal => ModeView::Normal,
            State::Insert => ModeView::Insert,
            State::Replace => ModeView::Replace,
            State::Visual(VisualMode::Char) => ModeView::Visual,
            State::Visual(VisualMode::Line) => ModeView::VisualLine,
            State::Visual(VisualMode::Block) => ModeView::VisualBlock,
            State::CmdLine => ModeView::CmdLine(self.cmdline.as_ref().map_or(':', |c| c.kind)),
        }
    }

    fn operator_pending(&self) -> bool {
        let mut i = 0;
        while i < self.pending.len()
            && matches!(self.pending[i], Key::Char(c) if c.is_ascii_digit() || c == '"')
        {
            i += if self.pending[i] == Key::Char('"') { 2 } else { 1 };
        }
        matches!(self.pending.get(i), Some(Key::Char('d' | 'c' | 'y' | '>' | '<')))
            || matches!(
                (self.pending.get(i), self.pending.get(i + 1)),
                (Some(Key::Char('g')), Some(Key::Char('u' | 'U' | '~')))
            )
    }

    /// The keys of a command still being typed (vim's 'showcmd').
    pub fn pending_keys(&self) -> &[Key] {
        &self.pending
    }

    /// Drops the keys of a command not finished yet (the host ran it itself, e.g. `gj` by
    /// screen row), without leaving Visual mode as Esc would.
    pub fn clear_pending(&mut self) {
        self.pending.clear();
    }

    /// The command line's text while it is open, with its `:` / `/` / `?`.
    pub fn cmdline(&self) -> Option<(char, &str)> {
        self.cmdline.as_ref().map(|c| (c.kind, c.text.as_str()))
    }

    /// Where the cursor is in the command line's text, in chars.
    pub fn cmdline_cursor(&self) -> Option<usize> {
        self.cmdline.as_ref().map(|c| c.at.min(c.text.chars().count()))
    }

    /// The Visual selection as anchor and cursor, while Visual mode is on.
    pub fn visual(&self) -> Option<(Pos, Pos, ModeView)> {
        matches!(self.state, State::Visual(_)).then(|| (self.anchor, self.cursor, self.mode()))
    }

    pub fn recording(&self) -> Option<char> {
        self.recording.as_ref().map(|r| r.0)
    }

    /// The register as vim's `getreg()` shows it (the unnamed one is the last written).
    pub fn register(&self, name: char) -> Option<Register> {
        self.regs.peek(name)
    }

    pub fn set_register(&mut self, name: char, reg: Register) {
        self.regs.set(name, reg);
    }

    /// The first line on screen and the number of lines shown, for `H M L`, `Ctrl-D` and `zz`.
    pub fn set_viewport(&mut self, top: usize, height: usize) {
        self.top = top;
        self.height = height.max(1);
    }

    pub fn top(&self) -> usize {
        self.top
    }

    pub fn mark(&self, name: char) -> Option<Pos> {
        self.marks.get(&name).copied()
    }

    // ------------------------------------------------------------------ host edits (v2 V5)

    /// The group for an edit the host makes itself (a list continued on Enter, a `[[` choice,
    /// a format chord, a task toggled): in Insert mode it joins the insert session's step (and
    /// opens it if this is the session's first change); elsewhere it is a step of its own.
    pub fn host_group(&mut self) -> Group {
        match self.state {
            State::Insert | State::Replace => {
                let group = if self.step_open { Group::Join } else { Group::New };
                self.step_open = true;
                group
            }
            _ => {
                self.step_open = false;
                Group::New
            }
        }
    }

    /// Keys the host carried out itself in Insert mode: `.` and the count repeat replay them.
    pub fn host_typed(&mut self, keys: &[Key]) {
        if !matches!(self.state, State::Insert | State::Replace) {
            return;
        }
        for &key in keys {
            // A macro being recorded keeps them too (`feed` never saw them).
            if let Some((_, recorded)) = &mut self.recording {
                recorded.push(key);
            }
            self.dot_push(key);
            if let Some(ins) = &mut self.insert {
                ins.keys.push(key);
            }
            if let (Key::Char(c), Some(ins)) = (key, &mut self.insert)
                && !super::doc::is_blank(c)
            {
                ins.ai_line = None;
            }
        }
    }

    /// The cursor goes to `offset` after the buffer changed or the caret moved outside the
    /// engine (a click, a host edit). In Normal mode it lands on a char, as vim's does; in
    /// Insert mode it may sit past the end of the line.
    pub fn sync_cursor(&mut self, buf: &dyn Buffer, offset: usize) {
        let doc = Doc::new(buf.rope());
        self.cursor = doc.pos(offset);
        if !matches!(self.state, State::Insert | State::Replace) {
            self.clamp_cursor(&doc);
        }
        self.curswant = self.cursor.col;
        if let Some(ins) = &mut self.insert
            && matches!(self.state, State::Insert | State::Replace)
            && ins.start.line != self.cursor.line
        {
            ins.start = self.cursor;
        }
    }

    /// The cursor was moved outside the engine (a click, the wheel, a link followed): as a
    /// cursor key in Insert mode, it ends the undo step and `.` starts over from here.
    pub fn cursor_moved(&mut self, buf: &dyn Buffer, offset: usize) {
        self.sync_cursor(buf, offset);
        self.step_open = false;
        if matches!(self.state, State::Insert | State::Replace) {
            self.restart_insert_here_host();
        }
    }

    /// The view scrolls `count` lines down (`down`) or up and the cursor stays in it — exactly
    /// what `{count}Ctrl-E` / `{count}Ctrl-Y` do in Normal mode, whatever the mode, a pending
    /// count or operator, or a macro being recorded (the mouse wheel, vim's
    /// `<ScrollWheelDown>` / `<ScrollWheelUp>`). Call [`Vim::set_viewport`] first.
    pub fn scroll_lines(&mut self, buf: &mut dyn Buffer, down: bool, count: usize) {
        let s = if down { Scroll::LineDown } else { Scroll::LineUp };
        self.scroll(buf, s, Some(count.max(1)));
    }

    /// After the host put the view where a scroll asked (lines `top..=bottom` are the ones it
    /// really shows — a line with a picture is many rows, so fewer lines fit than the viewport
    /// said), the cursor comes into it as vim's scrolls leave it: on the nearest line in view,
    /// at the column it was aiming for.
    pub fn keep_cursor_in(&mut self, buf: &dyn Buffer, top: usize, bottom: usize) {
        let doc = Doc::new(buf.rope());
        let line = self.cursor.line.clamp(top, bottom.max(top)).min(doc.last_line());
        if line != self.cursor.line {
            let insert = matches!(self.state, State::Insert | State::Replace);
            self.cursor.line = line;
            self.cursor.col = coladvance(&doc, line, self.curswant, insert);
        }
    }

    /// Visual mode from the host (a drag, a double or triple click): `anchor` to `cursor`, in
    /// `mode` (`Visual`, `VisualLine` or `VisualBlock`; anything else is charwise). Leaves
    /// Insert mode first, as a mouse selection does in vim.
    pub fn set_visual(&mut self, buf: &mut dyn Buffer, anchor: usize, cursor: usize, mode: ModeView) {
        if matches!(self.state, State::Insert | State::Replace) {
            self.feed(buf, Key::Esc);
        }
        if self.state == State::CmdLine {
            self.feed(buf, Key::Esc);
        }
        self.pending.clear();
        let doc = Doc::new(buf.rope());
        let visual = match mode {
            ModeView::VisualLine => VisualMode::Line,
            ModeView::VisualBlock => VisualMode::Block,
            _ => VisualMode::Char,
        };
        self.anchor = doc.pos(anchor);
        self.cursor = doc.pos(cursor);
        self.clamp_cursor(&doc);
        let len = doc.len(self.anchor.line);
        self.anchor.col = self.anchor.col.min(len.saturating_sub(1));
        self.curswant = self.cursor.col;
        self.state = State::Visual(visual);
    }

    /// Replaces what is typed on the `:` line (Tab completion by the host).
    pub fn set_cmdline_text(&mut self, text: &str) {
        if let Some(line) = &mut self.cmdline {
            line.text = text.to_owned();
            line.at = line.text.chars().count();
        }
    }

    /// The per-note part of the engine's state (marks, jump list, the last Visual area), taken
    /// out when the editor leaves a note and put back when it returns. Registers, macros, the
    /// last search and `.` are the editor's, shared by every note, as in vim.
    pub fn take_note_state(&mut self, buf: &mut dyn Buffer) -> NoteState {
        if self.state != State::Normal {
            self.feed(buf, Key::Esc);
            if self.state != State::Normal {
                self.feed(buf, Key::Esc);
            }
        }
        self.pending.clear();
        self.insert = None;
        self.step_open = false;
        NoteState {
            marks: std::mem::take(&mut self.marks),
            jumps: std::mem::take(&mut self.jumps),
            jump_idx: std::mem::take(&mut self.jump_idx),
            last_visual: self.last_visual.take(),
        }
    }

    /// Puts back what [`Vim::take_note_state`] took (a fresh [`NoteState`] for a note never
    /// opened), with the cursor at `offset`, in Normal mode.
    pub fn set_note_state(&mut self, buf: &dyn Buffer, state: NoteState, offset: usize) {
        self.marks = state.marks;
        self.jumps = state.jumps;
        self.jump_idx = state.jump_idx.min(self.jumps.len());
        self.last_visual = state.last_visual;
        self.state = State::Normal;
        self.pending.clear();
        self.insert = None;
        self.cmdline = None;
        self.step_open = false;
        let doc = Doc::new(buf.rope());
        let last = doc.last_line();
        for p in self.marks.values_mut() {
            p.line = p.line.min(last);
        }
        for p in &mut self.jumps {
            p.line = p.line.min(last);
        }
        self.sync_cursor(buf, offset);
    }

    /// Insert mode at `offset` (a new note's first line, the title left with Enter).
    pub fn start_insert(&mut self, buf: &mut dyn Buffer, offset: usize) {
        if self.state != State::Normal {
            self.feed(buf, Key::Esc);
        }
        let doc = Doc::new(buf.rope());
        let at = doc.pos(offset);
        self.step_open = false;
        self.dot_building = Some(Dot { reg: None, count: None, keys: vec![Key::Char('i')], visual: None });
        self.begin_insert_at(at, 1, false);
    }

    /// One key. Returns what the host has to do.
    pub fn feed(&mut self, buf: &mut dyn Buffer, key: Key) -> Vec<Effect> {
        let key = key.normalize();
        if let Some((_, keys)) = &mut self.recording {
            keys.push(key);
        }
        self.dispatch(buf, key);
        std::mem::take(&mut self.effects)
    }

    /// Several keys, as `feed` one by one; the effects of all of them.
    pub fn feed_keys(&mut self, buf: &mut dyn Buffer, keys: &[Key]) -> Vec<Effect> {
        let mut out = Vec::new();
        for &k in keys {
            out.extend(self.feed(buf, k));
        }
        out
    }

    // ------------------------------------------------------------------ dispatch

    pub(super) fn dispatch(&mut self, buf: &mut dyn Buffer, key: Key) {
        match self.state {
            State::Insert | State::Replace => self.insert_key(buf, key),
            State::CmdLine => self.cmdline_key(buf, key),
            State::Normal | State::Visual(_) => {
                if self.pending.is_empty() && self.replaying == 0 {
                    // A new command typed at the keyboard: a new undo step.
                    self.step_open = false;
                }
                if self.pending.is_empty() {
                    self.failed = false;
                    // A bare `q` while recording ends the recording.
                    if key == Key::Char('q') && self.recording.is_some() {
                        self.record(None);
                        return;
                    }
                }
                self.pending.push(key);
                let visual = matches!(self.state, State::Visual(_));
                let parsed = if visual {
                    parse::parse_visual(&self.pending)
                } else {
                    parse::parse_normal(&self.pending)
                };
                match parsed {
                    Parse::More => {}
                    Parse::Invalid => {
                        let was_esc = key == Key::Esc;
                        self.pending.clear();
                        if !was_esc {
                            self.fail();
                        }
                    }
                    Parse::Done(cmd) => {
                        self.pending.clear();
                        self.run(buf, cmd);
                        self.after_command(buf);
                    }
                    Parse::NeedLine { prefix, kind } => {
                        self.pending.clear();
                        self.open_cmdline(kind, Some(prefix), false);
                    }
                }
            }
        }
    }

    /// Feeds keys from inside the engine (`.`, a macro, `:normal`). Stops at the first failure
    /// when `abort` is set.
    pub(super) fn replay(&mut self, buf: &mut dyn Buffer, keys: &[Key], abort: bool) -> bool {
        self.replaying += 1;
        let mut ok = true;
        for &k in keys {
            self.failed = false;
            self.dispatch(buf, k);
            if self.failed && abort {
                ok = false;
                break;
            }
        }
        // A command cut off at the end of the keys is dropped, as vim drops it.
        if !self.pending.is_empty() {
            self.pending.clear();
        }
        self.replaying -= 1;
        ok
    }

    pub(super) fn fail(&mut self) {
        self.failed = true;
        self.effects.push(Effect::Bell);
    }

    pub(super) fn message(&mut self, text: impl Into<String>) {
        self.effects.push(Effect::Message(text.into()));
    }

    /// Housekeeping after a normal or Visual command.
    fn after_command(&mut self, buf: &mut dyn Buffer) {
        // Ctrl-O from Insert mode: back to Insert after the one command.
        if self.state == State::Normal
            && let Some(ins) = &self.insert
            && ins.one_shot
        {
            if let Some(ins) = &mut self.insert {
                ins.one_shot = false;
            }
            self.state = State::Insert;
            return;
        }
        let doc = Doc::new(buf.rope());
        if self.state == State::Normal {
            self.clamp_cursor(&doc);
        }
    }

    /// Normal mode: the cursor on an existing char (vim's `check_cursor`).
    pub(super) fn clamp_cursor(&mut self, doc: &Doc) {
        self.cursor.line = self.cursor.line.min(doc.last_line());
        self.cursor.col = self.cursor.col.min(doc.max_col(self.cursor.line));
    }

    // ------------------------------------------------------------------ edits

    /// Applies edits as one transaction, joining the open undo step if there is one.
    pub(super) fn apply(&mut self, buf: &mut dyn Buffer, edits: Vec<Edit>) {
        if edits.is_empty() {
            return;
        }
        let doc = Doc::new(buf.rope());
        let cursor = doc.offset(self.cursor).min(buf.rope().len_chars());
        // Line shifts for the marks, worked out before the text changes.
        let mut shifts = Vec::with_capacity(edits.len());
        {
            let mut rope = buf.rope().clone();
            for e in &edits {
                let d = Doc::new(&rope);
                let line = d.pos(e.at).line;
                let removed = rope.slice(e.at..(e.at + e.remove).min(rope.len_chars())).to_string();
                let gone = removed.matches('\n').count();
                let added = e.insert.matches('\n').count();
                // Whole lines out (`dd`): the first line counted is the edit's own.
                let whole = d.pos(e.at).col == 0
                    && removed.ends_with('\n')
                    && (e.insert.is_empty() || e.insert.ends_with('\n'));
                shifts.push((line as i64 - i64::from(whole), gone, added));
                rope.remove(e.at..(e.at + e.remove).min(rope.len_chars()));
                rope.insert(e.at, &e.insert);
            }
        }
        let group = if self.step_open { Group::Join } else { Group::New };
        buf.apply(Transaction { edits, group, cursor });
        self.step_open = true;
        for (line, gone, added) in shifts {
            self.adjust_marks(line, gone, added);
        }
        let doc = Doc::new(buf.rope());
        let last = doc.last_line();
        for p in self.marks.values_mut() {
            p.line = p.line.min(last);
        }
    }

    /// An undo step with no change in it: vim saves a line before an operator on an empty
    /// region, so `u` stops there and the redo list is gone.
    pub(super) fn apply_empty(&mut self, buf: &mut dyn Buffer) {
        let doc = Doc::new(buf.rope());
        let cursor = doc.offset(self.cursor);
        let group = if self.step_open { Group::Join } else { Group::New };
        buf.apply(Transaction { edits: vec![Edit::new(cursor, 0, "")], group, cursor });
        self.step_open = true;
    }

    /// Vim's `mark_adjust`: lines below a change move with it; marks on deleted lines go.
    /// `line` is the last line kept above the change (-1: none).
    fn adjust_marks(&mut self, line: i64, gone: usize, added: usize) {
        if gone == added {
            return;
        }
        let (gone, added) = (gone as i64, added as i64);
        let moved = |l: usize| -> Option<usize> {
            let l = l as i64;
            if l > line + gone {
                Some((l + added - gone) as usize)
            } else if l > line && gone > added && l > line + added {
                None
            } else {
                Some(l as usize)
            }
        };
        let mut drop = Vec::new();
        for (name, p) in self.marks.iter_mut() {
            match moved(p.line) {
                Some(l) => p.line = l,
                None if name.is_ascii_lowercase() => drop.push(*name),
                None => p.line = line.max(0) as usize,
            }
        }
        for name in drop {
            self.marks.remove(&name);
        }
        for p in &mut self.jumps {
            p.line = moved(p.line).unwrap_or(line.max(0) as usize);
        }
    }

    // ------------------------------------------------------------------ marks and jumps

    /// Vim's `setpcmark`: the position before a jump, for `''` and `Ctrl-O`.
    pub(super) fn set_pcmark(&mut self) {
        let here = self.cursor;
        self.marks.insert('\'', here);
        self.jumps.retain(|p| p.line != here.line);
        self.jumps.push(here);
        if self.jumps.len() > 100 {
            self.jumps.remove(0);
        }
        self.jump_idx = self.jumps.len();
    }

    fn jump(&mut self, doc: &Doc, count: i64) -> bool {
        if self.jumps.is_empty() {
            return false;
        }
        if self.jump_idx == self.jumps.len() && count < 0 {
            self.set_pcmark();
            self.jump_idx = self.jumps.len() - 1;
        }
        let target = self.jump_idx as i64 + count;
        if target < 0 || target >= self.jumps.len() as i64 {
            return false;
        }
        let target = target as usize;
        let mut p = self.jumps[target];
        // An entry on the line the cursor is on is skipped over, as vim cleans its list.
        if p.line == self.cursor.line {
            let next = target as i64 + count.signum();
            if next >= 0 && (next as usize) < self.jumps.len() {
                self.jump_idx = next as usize;
                p = self.jumps[self.jump_idx];
            } else {
                self.jump_idx = target;
            }
        } else {
            self.jump_idx = target;
        }
        self.marks.insert('\'', self.cursor);
        self.cursor = Pos::new(p.line.min(doc.last_line()), p.col);
        self.clamp_cursor(doc);
        self.curswant = self.cursor.col;
        true
    }

    pub(super) fn get_mark(&self, doc: &Doc, name: char) -> Option<Pos> {
        let p = match name {
            '`' => self.marks.get(&'\'').copied(),
            '<' | '>' => {
                let v = self.last_visual?;
                let (a, b) = if v.anchor <= v.cursor { (v.anchor, v.cursor) } else { (v.cursor, v.anchor) };
                let (a, b) = if v.mode == VisualMode::Line {
                    (Pos::new(a.line, 0), Pos::new(b.line, doc.len(b.line).max(1) - 1))
                } else {
                    (a, b)
                };
                Some(if name == '<' { a } else { b })
            }
            c if c.is_ascii_uppercase() => {
                self.marks.get(&c.to_ascii_lowercase()).copied().or_else(|| self.marks.get(&c).copied())
            }
            c => self.marks.get(&c).copied(),
        }?;
        Some(Pos::new(p.line.min(doc.last_line()), p.col))
    }

    // ------------------------------------------------------------------ running commands

    fn run(&mut self, buf: &mut dyn Buffer, cmd: Cmd) {
        let visual = matches!(self.state, State::Visual(_));
        match cmd.action.clone() {
            Action::Move(m) => {
                if visual {
                    self.visual_motion(buf, &m, cmd.count);
                } else {
                    let doc = Doc::new(buf.rope());
                    match self.eval_motion(&doc, &m, cmd.count, false) {
                        Some(r) => self.move_to(&doc, r, &m),
                        None => self.fail(),
                    }
                    if std::mem::take(&mut self.bell_after) {
                        self.fail();
                    }
                }
            }
            Action::Operate { op, force, target } => {
                if visual {
                    if let Target::Object { object, include } = target {
                        self.visual_object(buf, object, include, cmd.count.unwrap_or(1));
                    } else {
                        self.start_dot(&cmd);
                        self.visual_operator(buf, op, cmd.reg, cmd.count);
                    }
                } else {
                    self.start_dot(&cmd);
                    self.operator(buf, op, force, &target, cmd.reg, cmd.count);
                }
            }
            Action::Visual(mode) => self.visual_key(buf, mode, cmd.count),
            Action::SwapEnds(block) => {
                if block && self.state == State::Visual(VisualMode::Block) {
                    let (a, c) = (self.anchor, self.cursor);
                    self.anchor = Pos::new(a.line, c.col);
                    self.cursor = Pos::new(c.line, a.col);
                } else {
                    std::mem::swap(&mut self.anchor, &mut self.cursor);
                }
                self.curswant = self.cursor.col;
            }
            Action::Reselect => self.reselect(buf),
            Action::Cancel => {
                if visual {
                    self.leave_visual(buf);
                }
            }
            Action::Undo => {
                if visual {
                    // `u` in Visual mode is lower case (parsed as an operator); here only Ctrl-Z.
                    self.leave_visual(buf);
                }
                self.undo(buf, cmd.count.unwrap_or(1), true);
            }
            Action::Redo => self.undo(buf, cmd.count.unwrap_or(1), false),
            Action::Dot => self.repeat_dot(buf, cmd.count),
            Action::Record(reg) => self.record(reg),
            Action::Play(reg) => self.play(buf, reg, cmd.count.unwrap_or(1)),
            Action::SetMark(name) => {
                let p = self.cursor;
                match name {
                    '\'' | '`' => self.set_pcmark(),
                    '<' | '>' => {}
                    c => {
                        self.marks.insert(c.to_ascii_lowercase(), p);
                    }
                }
            }
            Action::JumpOlder | Action::JumpNewer => {
                let doc = Doc::new(buf.rope());
                let n = cmd.count.unwrap_or(1) as i64;
                if !self.jump(&doc, if cmd.action == Action::JumpOlder { -n } else { n }) {
                    self.fail();
                }
            }
            Action::Scroll(s) => self.scroll(buf, s, cmd.count),
            Action::CmdLine(kind) => {
                if visual {
                    self.leave_visual(buf);
                    self.open_cmdline(kind, None, true);
                } else {
                    let mut c = None;
                    if let Some(n) = cmd.count {
                        // `3:` is `:.,.+2`
                        c = Some(if n > 1 { format!(".,.+{}", n - 1) } else { ".".into() });
                    }
                    self.open_cmdline(kind, None, false);
                    if let (Some(text), Some(line)) = (c, &mut self.cmdline) {
                        line.at = text.chars().count();
                        line.text = text;
                    }
                }
            }
            Action::App(k) => {
                if visual && k != AppKey::Refine {
                    self.leave_visual(buf);
                }
                self.effects.push(Effect::App(k));
            }
            Action::RepeatSubstitute => {
                self.start_dot(&cmd);
                let whole = cmd.keys.first() == Some(&Key::Char('g'));
                let line = if whole { "%s//~/&".to_string() } else { "s".to_string() };
                self.run_ex(buf, &line);
                self.finish_dot();
            }
            Action::Insert(kind) => {
                if visual {
                    self.visual_insert(buf, kind);
                } else {
                    self.start_dot(&cmd);
                    self.begin_insert(buf, kind, cmd.count.unwrap_or(1));
                }
            }
            Action::ReplaceMode => {
                self.start_dot(&cmd);
                self.begin_replace(cmd.count.unwrap_or(1));
            }
            Action::DeleteChar
            | Action::DeleteCharBack
            | Action::DeleteToEnd
            | Action::ChangeToEnd
            | Action::YankLine
            | Action::SubstChar
            | Action::SubstLine => {
                if visual {
                    self.start_dot(&cmd);
                    self.visual_shorthand(buf, &cmd.action, cmd.reg, cmd.count);
                } else {
                    if cmd.action != Action::YankLine {
                        self.start_dot(&cmd);
                    }
                    self.shorthand(buf, &cmd.action, cmd.reg, cmd.count);
                }
            }
            Action::Put { before, cursor_after, indent } => {
                self.start_dot(&cmd);
                if visual {
                    self.visual_put(buf, cmd.reg, cmd.count.unwrap_or(1), before);
                } else {
                    self.put(buf, cmd.reg, cmd.count.unwrap_or(1), before, cursor_after, indent);
                }
                self.finish_dot();
            }
            Action::Join(spaces) => {
                self.start_dot(&cmd);
                self.join_cmd(buf, cmd.count, spaces);
                self.finish_dot();
            }
            Action::ToggleCase => {
                self.start_dot(&cmd);
                self.tilde(buf, cmd.count.unwrap_or(1));
                self.finish_dot();
            }
            Action::Replace(c) => {
                self.start_dot(&cmd);
                if visual {
                    self.visual_replace(buf, c);
                } else {
                    self.replace_chars(buf, c, cmd.count.unwrap_or(1));
                }
                self.finish_dot();
            }
            Action::Increment(up) => {
                self.start_dot(&cmd);
                let n = cmd.count.unwrap_or(1) as i64;
                if visual {
                    self.visual_increment(buf, if up { n } else { -n });
                } else {
                    self.increment(buf, if up { n } else { -n });
                }
                self.finish_dot();
            }
        }
    }

    // ------------------------------------------------------------------ `.` and macros

    /// Starts recording a change for `.` (not while `.` itself replays).
    pub(super) fn start_dot(&mut self, cmd: &Cmd) {
        if self.replaying > 0 && self.dot_replaying() {
            return;
        }
        let visual = match self.state {
            State::Visual(mode) => {
                let (a, b) = if self.anchor <= self.cursor {
                    (self.anchor, self.cursor)
                } else {
                    (self.cursor, self.anchor)
                };
                let lines = b.line - a.line + 1;
                let cols = match mode {
                    VisualMode::Block => a.col.max(b.col) - a.col.min(b.col) + 1,
                    _ if lines == 1 => b.col - a.col + 1,
                    _ => b.col,
                };
                Some(DotVisual { mode, lines, cols, to_end: self.curswant == usize::MAX })
            }
            _ => None,
        };
        self.dot_building = Some(Dot { reg: cmd.reg, count: cmd.count, keys: cmd.keys.clone(), visual });
    }

    /// Keys typed in Insert mode join the change being recorded.
    pub(super) fn dot_push(&mut self, key: Key) {
        if let Some(d) = &mut self.dot_building {
            d.keys.push(key);
        }
    }

    /// The change is complete: it becomes what `.` repeats.
    pub(super) fn finish_dot(&mut self) {
        if let Some(d) = self.dot_building.take() {
            self.dot = Some(d);
        }
    }

    pub(super) fn cancel_dot(&mut self) {
        self.dot_building = None;
    }

    fn dot_replaying(&self) -> bool {
        self.redo_visual.is_some() || self.in_dot
    }

    fn repeat_dot(&mut self, buf: &mut dyn Buffer, count: Option<usize>) {
        let Some(mut dot) = self.dot.clone() else {
            return;
        };
        if count.is_some() {
            dot.count = count;
        }
        // `"1p` . . puts "2, then "3.
        if let (Some(r @ '1'..='8'), Some(Key::Char('p' | 'P'))) = (dot.reg, dot.keys.first()) {
            dot.reg = Some(Registers::next_numbered(r));
        }
        let mut keys = Vec::new();
        if let Some(r) = dot.reg {
            keys.push(Key::Char('"'));
            keys.push(Key::Char(r));
        }
        if let Some(n) = dot.count
            && dot.visual.is_none()
        {
            keys.extend(n.to_string().chars().map(Key::Char));
        }
        keys.extend(dot.keys.iter().copied());
        self.in_dot = true;
        if let Some(v) = dot.visual {
            self.redo_visual = Some(v);
            self.start_visual_redo(buf, v, dot.count);
        }
        self.replay(buf, &keys, true);
        if self.insert.is_some() {
            // An insert cut off at the end of its keys ends as if Esc was typed.
            self.replay(buf, &[Key::Esc], false);
        }
        self.redo_visual = None;
        self.in_dot = false;
        // `.` keeps the change it repeated (with its new count and register).
        self.dot = Some(dot);
    }

    fn record(&mut self, reg: Option<char>) {
        if let Some((name, mut keys)) = self.recording.take() {
            // The `q` that stopped the recording is not part of it.
            keys.pop();
            let text: String = keys.iter().map(|k| k.to_register_char()).collect();
            self.regs.set(name, Register::new(text, super::registers::RegKind::Char));
            return;
        }
        if let Some(r) = reg {
            if r.is_ascii_uppercase() {
                // Appending: start from what is there.
                self.recording = Some((r, Vec::new()));
            } else {
                self.recording = Some((r, Vec::new()));
            }
        }
    }

    fn play(&mut self, buf: &mut dyn Buffer, reg: char, count: usize) {
        let name = if reg == '@' {
            match self.last_macro {
                Some(r) => r,
                None => {
                    self.fail();
                    return;
                }
            }
        } else {
            reg
        };
        if name == ':' {
            let Some(line) = self.regs.command.clone() else {
                self.fail();
                return;
            };
            self.last_macro = Some(':');
            for _ in 0..count {
                self.run_ex(buf, &line);
            }
            return;
        }
        let Some(r) = self.regs.get(if name == '"' { None } else { Some(name) }) else {
            self.fail();
            return;
        };
        self.last_macro = Some(name);
        let mut keys: Vec<Key> = r.text.chars().map(Key::from_register_char).collect();
        if r.kind == super::registers::RegKind::Line && keys.last() != Some(&Key::Enter) {
            keys.push(Key::Enter);
        }
        let mut all = Vec::with_capacity(keys.len() * count);
        for _ in 0..count {
            all.extend(keys.iter().copied());
        }
        if !self.replay(buf, &all, true) {
            self.failed = true;
        }
        if self.insert.is_some() && self.state != State::Normal {
            // vim ends an insert left open at the end of a register like :normal does.
        }
    }

    // ------------------------------------------------------------------ undo

    fn undo(&mut self, buf: &mut dyn Buffer, count: usize, undo: bool) {
        let mut done = 0;
        for _ in 0..count {
            let before = self.cursor;
            let step = if undo { buf.undo() } else { buf.redo() };
            let Some(step) = step else { break };
            done += 1;
            self.set_pcmark();
            self.cursor =
                super::undo::cursor_after(buf.rope(), &step, undo, before, self.options.startofline);
            self.marks.insert('\'', before);
        }
        self.step_open = false;
        let doc = Doc::new(buf.rope());
        self.clamp_cursor(&doc);
        self.curswant = self.cursor.col;
        if done == 0 {
            self.message(if undo { "Already at oldest change" } else { "Already at newest change" });
            self.fail();
        }
    }

    // ------------------------------------------------------------------ motions

    /// Where a motion goes, or `None` when it fails. `op`: an operator is pending (changes how
    /// `w`, `l`, `j` … end).
    pub(super) fn eval_motion(
        &mut self,
        doc: &Doc,
        m: &Motion,
        count: Option<usize>,
        op: bool,
    ) -> Option<MotionResult> {
        self.eval_motion_in(doc, m, count, op, false)
    }

    pub(super) fn eval_motion_in(
        &mut self,
        doc: &Doc,
        m: &Motion,
        count: Option<usize>,
        op: bool,
        visual: bool,
    ) -> Option<MotionResult> {
        let n = count.unwrap_or(1).max(1);
        let cur = self.cursor;
        let last = doc.last_line();
        let past_line = visual;
        let r = |pos: Pos, kind: MotionKind| {
            Some(MotionResult { pos, kind, curswant: Curswant::Col, no_adjust: false })
        };
        match m {
            Motion::Left => {
                if cur.col == 0 {
                    if op {
                        return r(cur, MotionKind::Exclusive);
                    }
                    return None;
                }
                r(Pos::new(cur.line, cur.col.saturating_sub(n)), MotionKind::Exclusive)
            }
            Motion::Right => {
                let len = doc.len(cur.line);
                let max = if op || past_line { len } else { len.saturating_sub(1) };
                if cur.col >= max {
                    if op && len > 0 {
                        return Some(MotionResult {
                            pos: Pos::new(cur.line, len - 1),
                            kind: MotionKind::Inclusive,
                            curswant: Curswant::Col,
                            no_adjust: false,
                        });
                    }
                    if op {
                        return r(cur, MotionKind::Exclusive);
                    }
                    return None;
                }
                let target = (cur.col + n).min(max);
                if op && cur.col + n > len {
                    // `5x` near the end: as far as there is, last char included.
                    return Some(MotionResult {
                        pos: Pos::new(cur.line, len - 1),
                        kind: MotionKind::Inclusive,
                        curswant: Curswant::Col,
                        no_adjust: false,
                    });
                }
                r(Pos::new(cur.line, target), MotionKind::Exclusive)
            }
            Motion::LeftWrap => {
                let mut p = cur;
                for i in 0..n {
                    if p.col > 0 {
                        p.col -= 1;
                    } else if p.line > 0 {
                        p.line -= 1;
                        p.col = if op || past_line { doc.len(p.line) } else { doc.max_col(p.line) };
                    } else {
                        if i == 0 && !op {
                            return None;
                        }
                        break;
                    }
                }
                r(p, MotionKind::Exclusive)
            }
            Motion::RightWrap => {
                let mut p = cur;
                for i in 0..n {
                    let len = doc.len(p.line);
                    let max = if op || past_line { len } else { len.saturating_sub(1) };
                    if p.col < max {
                        p.col += 1;
                    } else if p.line < last {
                        p.line += 1;
                        p.col = 0;
                    } else {
                        if i == 0 && !op {
                            return None;
                        }
                        break;
                    }
                }
                r(p, MotionKind::Exclusive)
            }
            Motion::Up | Motion::DisplayUp => {
                if cur.line == 0 {
                    return None;
                }
                let line = cur.line.saturating_sub(n);
                Some(MotionResult {
                    pos: Pos::new(line, 0),
                    kind: MotionKind::Linewise,
                    curswant: Curswant::Keep,
                    no_adjust: false,
                })
            }
            Motion::Down | Motion::DisplayDown => {
                if cur.line >= last {
                    return None;
                }
                let line = (cur.line + n).min(last);
                Some(MotionResult {
                    pos: Pos::new(line, 0),
                    kind: MotionKind::Linewise,
                    curswant: Curswant::Keep,
                    no_adjust: false,
                })
            }
            Motion::DownFirst | Motion::LineFirst | Motion::UpFirst => {
                let line = match m {
                    Motion::DownFirst => {
                        if cur.line + n > last {
                            return None;
                        }
                        cur.line + n
                    }
                    Motion::UpFirst => {
                        if n > cur.line {
                            return None;
                        }
                        cur.line - n
                    }
                    _ => {
                        if cur.line + n - 1 > last {
                            return None;
                        }
                        cur.line + n - 1
                    }
                };
                r(Pos::new(line, doc.first_non_blank(line)), MotionKind::Linewise)
            }
            Motion::WordFwd(big) => {
                let mut p = cur;
                let mut no_adjust = false;
                let ok = motion::fwd_word(doc, &mut p, n, *big, op);
                if !ok && !op {
                    // vim keeps the words it did move over and beeps.
                    if p == cur {
                        return None;
                    }
                    self.bell_after = true;
                }
                let mut kind = MotionKind::Exclusive;
                // Don't leave the cursor on the NUL past the end of a line.
                if cur < p && p.col > 0 && p.col >= doc.len(p.line) && !past_line {
                    p.col -= 1;
                    if op {
                        kind = MotionKind::Inclusive;
                    }
                }
                if !ok {
                    no_adjust = false;
                }
                Some(MotionResult { pos: p, kind, curswant: Curswant::Col, no_adjust })
            }
            Motion::WordBack(big) => {
                let mut p = cur;
                if !motion::bck_word(doc, &mut p, n, *big, false) {
                    if op || p == cur {
                        return None;
                    }
                    self.bell_after = true;
                }
                r(p, MotionKind::Exclusive)
            }
            Motion::WordEnd(big) => {
                let mut p = cur;
                if !motion::end_word(doc, &mut p, n, *big, false, false) && !op {
                    if p == cur {
                        return None;
                    }
                    self.bell_after = true;
                }
                r(p, MotionKind::Inclusive)
            }
            Motion::WordEndBack(big) => {
                let mut p = cur;
                if !motion::bckend_word(doc, &mut p, n, *big, false) {
                    if op || p == cur {
                        return None;
                    }
                    self.bell_after = true;
                }
                r(p, MotionKind::Inclusive)
            }
            Motion::LineStart => r(Pos::new(cur.line, 0), MotionKind::Exclusive),
            Motion::FirstNonBlank => {
                r(Pos::new(cur.line, doc.first_non_blank(cur.line)), MotionKind::Exclusive)
            }
            Motion::LineEnd => {
                let line = cur.line + n - 1;
                if line > last {
                    return None;
                }
                let len = doc.len(line);
                let col = if past_line { len } else { len.saturating_sub(1) };
                Some(MotionResult {
                    pos: Pos::new(line, col),
                    kind: MotionKind::Inclusive,
                    curswant: Curswant::End,
                    no_adjust: false,
                })
            }
            Motion::LastNonBlank => {
                let line = cur.line + n - 1;
                if line > last {
                    return None;
                }
                let chars = doc.line_chars(line);
                let mut col = chars.len().saturating_sub(1);
                while col > 0 && super::doc::is_blank(chars[col]) {
                    col -= 1;
                }
                r(Pos::new(line, col), MotionKind::Inclusive)
            }
            Motion::GotoLine(first) => {
                let line = match count {
                    Some(c) => c.max(1).min(last + 1) - 1,
                    None if *first => 0,
                    None => last,
                };
                let col = if self.options.startofline {
                    doc.first_non_blank(line)
                } else {
                    self.curswant.min(doc.max_col(line))
                };
                Some(MotionResult {
                    pos: Pos::new(line, col),
                    kind: MotionKind::Linewise,
                    curswant: if self.options.startofline { Curswant::Col } else { Curswant::Keep },
                    no_adjust: false,
                })
            }
            Motion::Column => {
                let col = (n - 1).min(doc.max_col(cur.line));
                Some(MotionResult {
                    pos: Pos::new(cur.line, col),
                    kind: MotionKind::Exclusive,
                    curswant: Curswant::Set(n - 1),
                    no_adjust: false,
                })
            }
            Motion::Find { c, forward, till } => {
                self.last_find = Some((*c, *forward, *till));
                let p = motion::find_char(doc, cur, *c, *forward, *till, n, false)?;
                r(p, if *forward { MotionKind::Inclusive } else { MotionKind::Exclusive })
            }
            Motion::RepeatFind(same) => {
                let (c, forward, till) = self.last_find?;
                let forward = if *same { forward } else { !forward };
                let p = motion::find_char(doc, cur, c, forward, till, n, true)?;
                r(p, if forward { MotionKind::Inclusive } else { MotionKind::Exclusive })
            }
            Motion::MatchPair => {
                if let Some(c) = count {
                    // N%: to N percent of the lines.
                    if c > 100 {
                        return None;
                    }
                    let line = ((c * (last + 1)).div_ceil(100)).max(1) - 1;
                    return r(Pos::new(line, doc.first_non_blank(line)), MotionKind::Linewise);
                }
                let p = motion::match_pair(doc, cur)?;
                r(p, MotionKind::Inclusive)
            }
            Motion::ParaFwd | Motion::ParaBack => {
                let (p, incl) = motion::findpar(doc, cur, matches!(m, Motion::ParaFwd), n, '\0', false)?;
                r(p, if incl { MotionKind::Inclusive } else { MotionKind::Exclusive })
            }
            Motion::SentFwd | Motion::SentBack => {
                let p = motion::findsent(doc, cur, matches!(m, Motion::SentFwd), n)?;
                r(p, MotionKind::Exclusive)
            }
            Motion::Unmatched(c) => {
                let (find, other, forward) = match c {
                    '(' => ('(', ')', false),
                    '{' => ('{', '}', false),
                    ')' => (')', '(', true),
                    _ => ('}', '{', true),
                };
                let mut p = cur;
                for _ in 0..n {
                    p = motion::find_unmatched(doc, p, find, other, forward, false)?;
                }
                r(p, if forward { MotionKind::Inclusive } else { MotionKind::Exclusive })
            }
            Motion::ScreenTop | Motion::ScreenMiddle | Motion::ScreenBottom => {
                let bottom = (self.top + self.height).min(last + 1).saturating_sub(1);
                let line = match m {
                    Motion::ScreenTop => (self.top + n - 1).min(bottom),
                    Motion::ScreenBottom => bottom.saturating_sub(n - 1).max(self.top),
                    _ => self.top + (bottom - self.top) / 2,
                };
                r(Pos::new(line, doc.first_non_blank(line)), MotionKind::Linewise)
            }
            Motion::Search { pattern, forward } => {
                let pattern = if pattern.is_empty() { self.regs.search.clone()? } else { pattern.clone() };
                self.regs.search = Some(pattern.clone());
                self.search_forward = *forward;
                self.effects.push(Effect::Highlight(true));
                let p = self.search_from(doc, &pattern, cur, *forward, n, true)?;
                r(p, MotionKind::Exclusive)
            }
            Motion::SearchNext(same) => {
                let pattern = self.regs.search.clone()?;
                let forward = if *same { self.search_forward } else { !self.search_forward };
                self.effects.push(Effect::Highlight(true));
                let p = self.search_from(doc, &pattern, cur, forward, n, true)?;
                r(p, MotionKind::Exclusive)
            }
            Motion::Star { forward, whole } => {
                let (word, start) = word_under(doc, cur)?;
                let escaped: String = word
                    .chars()
                    .map(|c| if "\\/.*$^~[]".contains(c) { format!("\\{c}") } else { c.to_string() })
                    .collect();
                let keyword = word.chars().all(super::doc::is_word_char);
                let pattern = if *whole && keyword { format!("\\<{escaped}\\>") } else { escaped };
                self.regs.search = Some(pattern.clone());
                self.search_forward = *forward;
                self.effects.push(Effect::Highlight(true));
                // `#` starts from the word's start so it does not find the word itself first.
                let from = if *forward { cur } else { start };
                let p = self.search_from(doc, &pattern, from, *forward, n, false)?;
                r(p, MotionKind::Exclusive)
            }
            Motion::Mark { name, exact } => {
                let p = self.get_mark(doc, *name)?;
                if *exact {
                    let col = p.col.min(doc.len(p.line));
                    r(Pos::new(p.line, col), MotionKind::Exclusive)
                } else {
                    r(Pos::new(p.line, doc.first_non_blank(p.line)), MotionKind::Linewise)
                }
            }
        }
    }

    pub(super) fn search_from(
        &mut self,
        doc: &Doc,
        pattern: &str,
        from: Pos,
        forward: bool,
        count: usize,
        smart: bool,
    ) -> Option<Pos> {
        // Compiling is most of a search's cost; `n` reuses the last pattern.
        let key = (pattern.to_string(), smart, self.options.ignorecase, self.options.smartcase);
        let pat = match &self.pattern_cache {
            Some((k, p)) if *k == key => p.clone(),
            _ => {
                let Some(p) =
                    search::compile(pattern, self.options.ignorecase, self.options.smartcase, smart)
                else {
                    self.message(format!("E486: Pattern not found: {pattern}"));
                    return None;
                };
                self.pattern_cache = Some((key, p.clone()));
                p
            }
        };
        match search::find(doc, &pat, from, forward, self.options.wrapscan, count) {
            Some((start, _)) => Some(doc.pos(start)),
            None => {
                self.message(format!("E486: Pattern not found: {pattern}"));
                None
            }
        }
    }

    /// Moves the cursor in normal mode.
    fn move_to(&mut self, doc: &Doc, r: MotionResult, m: &Motion) {
        if m.is_jump() {
            self.set_pcmark();
        }
        let mut pos = r.pos;
        match r.curswant {
            Curswant::Keep => pos.col = coladvance(doc, pos.line, self.curswant, false),
            Curswant::End => {
                self.curswant = usize::MAX;
            }
            Curswant::Col => {}
            Curswant::Set(c) => self.curswant = c,
        }
        if r.kind == MotionKind::Linewise
            && r.curswant == Curswant::Col
            && matches!(m, Motion::Up | Motion::Down)
        {
            pos.col = coladvance(doc, pos.line, self.curswant, false);
        }
        self.cursor = pos;
        self.clamp_cursor(doc);
        if r.curswant == Curswant::Col {
            self.curswant = self.cursor.col;
        }
    }

    // ------------------------------------------------------------------ Visual mode

    fn visual_key(&mut self, buf: &mut dyn Buffer, mode: VisualMode, count: Option<usize>) {
        match self.state {
            State::Visual(cur) if cur == mode => self.leave_visual(buf),
            State::Visual(_) => self.state = State::Visual(mode),
            _ => {
                self.anchor = self.cursor;
                self.state = State::Visual(mode);
                if let Some(n) = count
                    && n > 1
                    && mode == VisualMode::Line
                {
                    let doc = Doc::new(buf.rope());
                    self.cursor.line = (self.cursor.line + n - 1).min(doc.last_line());
                }
            }
        }
    }

    pub(super) fn leave_visual(&mut self, buf: &dyn Buffer) {
        if let State::Visual(mode) = self.state {
            self.last_visual =
                Some(LastVisual { anchor: self.anchor, cursor: self.cursor, mode, curswant: self.curswant });
        }
        self.state = State::Normal;
        let doc = Doc::new(buf.rope());
        self.clamp_cursor(&doc);
    }

    fn reselect(&mut self, buf: &mut dyn Buffer) {
        let Some(v) = self.last_visual else {
            self.fail();
            return;
        };
        if let State::Visual(mode) = self.state {
            self.last_visual =
                Some(LastVisual { anchor: self.anchor, cursor: self.cursor, mode, curswant: self.curswant });
        }
        let doc = Doc::new(buf.rope());
        let clamp = |p: Pos| {
            let line = p.line.min(doc.last_line());
            Pos::new(line, p.col.min(doc.len(line).max(1) - 1))
        };
        self.anchor = clamp(v.anchor);
        self.cursor = clamp(v.cursor);
        self.curswant = v.curswant;
        self.state = State::Visual(v.mode);
    }

    fn visual_motion(&mut self, buf: &mut dyn Buffer, m: &Motion, count: Option<usize>) {
        let doc = Doc::new(buf.rope());
        let Some(r) = self.eval_motion_in(&doc, m, count, false, true) else {
            self.fail();
            return;
        };
        if std::mem::take(&mut self.bell_after) {
            self.fail();
        }
        if m.is_jump() {
            self.set_pcmark();
        }
        let mut pos = r.pos;
        match r.curswant {
            Curswant::Keep => pos.col = coladvance(&doc, pos.line, self.curswant, true),
            Curswant::End => self.curswant = usize::MAX,
            Curswant::Set(c) => self.curswant = c,
            Curswant::Col => {}
        }
        if matches!(m, Motion::Up | Motion::Down | Motion::DisplayUp | Motion::DisplayDown) {
            pos.col = coladvance(&doc, pos.line, self.curswant, true);
        }
        pos.col = pos.col.min(doc.len(pos.line));
        // A cursor past the end only when the line has chars and selection may include its end.
        if pos.col == doc.len(pos.line)
            && pos.col > 0
            && !matches!(r.curswant, Curswant::End | Curswant::Keep)
            && !matches!(m, Motion::Right | Motion::RightWrap | Motion::LeftWrap)
        {
            pos.col -= 1;
        }
        self.cursor = pos;
        if matches!(r.curswant, Curswant::Col) {
            self.curswant = self.cursor.col;
        }
    }

    fn visual_object(&mut self, buf: &mut dyn Buffer, object: Object, include: bool, count: usize) {
        let doc = Doc::new(buf.rope());
        let mode = match self.state {
            State::Visual(m) => m,
            _ => VisualMode::Char,
        };
        let vin = VisualIn { anchor: self.anchor, linewise: mode == VisualMode::Line };
        let sel = self.object(&doc, object, include, count, Some(vin));
        let Some(sel) = sel else {
            self.fail();
            return;
        };
        if let Some(a) = sel.start {
            self.anchor = a;
        }
        self.cursor = sel.cursor;
        self.curswant = self.cursor.col;
        if sel.linewise {
            self.state = State::Visual(VisualMode::Line);
        } else if mode == VisualMode::Line || matches!(object, Object::Block(..)) {
            self.state = State::Visual(VisualMode::Char);
        }
    }

    pub(super) fn object(
        &mut self,
        doc: &Doc,
        object: Object,
        include: bool,
        count: usize,
        visual: Option<VisualIn>,
    ) -> Option<Selected> {
        let cur = self.cursor;
        match object {
            Object::Word(big) => textobj::current_word(doc, cur, visual, count, include, big),
            Object::Sentence => textobj::current_sent(doc, cur, visual, count, include),
            Object::Paragraph => textobj::current_par(doc, cur, visual, count, include),
            Object::Quote(q) => textobj::current_quote(doc, cur, visual, count, include, q),
            Object::Block(a, b) => {
                if visual.is_none() {
                    self.set_pcmark_silent();
                }
                textobj::current_block(doc, cur, visual, count, include, a, b)
            }
            Object::Link => textobj::md_link(doc, cur, include),
            Object::Emphasis => textobj::md_emphasis(doc, cur, include),
            Object::Code => textobj::md_code(doc, cur, include),
            Object::Tag => textobj::tag_block(doc, cur, count, include),
        }
    }

    /// `current_block` sets the pcmark without it counting as a jump target change visible to
    /// the user; kept for `''` fidelity.
    fn set_pcmark_silent(&mut self) {
        self.marks.insert('\'', self.cursor);
    }

    /// `.` of a change made in Visual mode: the same size of selection at the cursor.
    fn start_visual_redo(&mut self, buf: &mut dyn Buffer, v: DotVisual, _count: Option<usize>) {
        let doc = Doc::new(buf.rope());
        self.anchor = self.cursor;
        let line = (self.cursor.line + v.lines - 1).min(doc.last_line());
        let col = match v.mode {
            VisualMode::Line => self.cursor.col,
            VisualMode::Block => self.cursor.col + v.cols - 1,
            VisualMode::Char if v.lines <= 1 => self.cursor.col + v.cols - 1,
            VisualMode::Char => v.cols,
        };
        let col = if v.to_end { doc.len(line).max(1) - 1 } else { col.min(doc.len(line)) };
        self.cursor = Pos::new(line, col);
        if v.to_end {
            self.curswant = usize::MAX;
        }
        self.state = State::Visual(v.mode);
    }

    // ------------------------------------------------------------------ scrolling

    fn scroll(&mut self, buf: &mut dyn Buffer, s: Scroll, count: Option<usize>) {
        let doc = Doc::new(buf.rope());
        let last = doc.last_line();
        let h = self.height.max(1);
        let half = count.unwrap_or((h / 2).max(1));
        let line = self.cursor.line;
        let move_line = |v: &mut Vim, l: usize| {
            v.cursor.line = l.min(last);
            v.cursor.col = doc.first_non_blank(v.cursor.line);
            v.curswant = v.cursor.col;
        };
        match s {
            Scroll::HalfDown => {
                if line == last {
                    self.fail();
                    return;
                }
                // Never back up: with the end already on screen (the view may sit past it) only
                // the cursor moves.
                self.top = (self.top + half).min(last.saturating_sub(h - 1).max(self.top));
                move_line(self, line + half);
            }
            Scroll::HalfUp => {
                if line == 0 {
                    self.fail();
                    return;
                }
                self.top = self.top.saturating_sub(half);
                move_line(self, line.saturating_sub(half));
            }
            Scroll::PageDown => {
                let n = count.unwrap_or(1) * h.saturating_sub(2).max(1);
                self.top = (self.top + n).min(last);
                move_line(self, self.top.max(line.min(last)));
            }
            Scroll::PageUp => {
                let n = count.unwrap_or(1) * h.saturating_sub(2).max(1);
                self.top = self.top.saturating_sub(n);
                let bottom = (self.top + h - 1).min(last);
                move_line(self, line.min(bottom));
            }
            Scroll::LineDown => {
                self.top = (self.top + count.unwrap_or(1)).min(last);
                if self.cursor.line < self.top {
                    self.cursor.line = self.top;
                    self.cursor.col = coladvance(&doc, self.top, self.curswant, false);
                }
            }
            Scroll::LineUp => {
                self.top = self.top.saturating_sub(count.unwrap_or(1));
                let bottom = (self.top + h - 1).min(last);
                if self.cursor.line > bottom {
                    self.cursor.line = bottom;
                    self.cursor.col = coladvance(&doc, bottom, self.curswant, false);
                }
            }
            Scroll::CursorTop(first) | Scroll::CursorMiddle(first) | Scroll::CursorBottom(first) => {
                if let Some(n) = count {
                    self.cursor.line = n.max(1).min(last + 1) - 1;
                }
                let l = self.cursor.line;
                self.top = match s {
                    Scroll::CursorTop(_) => l,
                    Scroll::CursorMiddle(_) => l.saturating_sub(h / 2),
                    _ => l.saturating_sub(h - 1),
                };
                if first {
                    self.cursor.col = doc.first_non_blank(l);
                    self.curswant = self.cursor.col;
                }
            }
        }
    }
}

/// How a motion leaves the column vertical motions aim for.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(super) enum Curswant {
    /// The new column becomes the goal.
    Col,
    /// Vertical: keep the goal and land on it.
    Keep,
    /// `$`: the end of every line.
    End,
    Set(usize),
}

#[derive(Clone, Copy, Debug)]
pub(super) struct MotionResult {
    pub pos: Pos,
    pub kind: MotionKind,
    pub curswant: Curswant,
    /// vim's `CA_NO_ADJ_OP_END`.
    pub no_adjust: bool,
}

/// Vim's `coladvance`: the column on `line` nearest `want`. `one_more` (Visual mode) lets it
/// land on the end of the line.
pub(super) fn coladvance(doc: &Doc, line: usize, want: usize, one_more: bool) -> usize {
    let len = doc.len(line);
    if want == usize::MAX {
        return if one_more { len } else { len.saturating_sub(1) };
    }
    if one_more { want.min(len) } else { want.min(len.saturating_sub(1)) }
}

/// The keyword under or after the cursor on its line (for `*` / `#`), else the non-blank run.
/// Returns the word and where it starts.
fn word_under(doc: &Doc, cur: Pos) -> Option<(String, Pos)> {
    let chars = doc.line_chars(cur.line);
    let is_kw = |c: char| super::doc::is_word_char(c);
    let mut col = cur.col;
    // A keyword at or after the cursor.
    let mut k = col;
    while k < chars.len() && !is_kw(chars[k]) {
        k += 1;
    }
    if k < chars.len() {
        if k == col {
            while col > 0 && is_kw(chars[col - 1]) {
                col -= 1;
            }
        } else {
            col = k;
        }
        let mut end = col;
        while end < chars.len() && is_kw(chars[end]) {
            end += 1;
        }
        return Some((chars[col..end].iter().collect(), Pos::new(cur.line, col)));
    }
    // No keyword: the non-blank run under or after the cursor.
    let mut k = cur.col;
    while k < chars.len() && super::doc::is_blank(chars[k]) {
        k += 1;
    }
    if k >= chars.len() {
        return None;
    }
    let mut start = k;
    while start > 0 && !super::doc::is_blank(chars[start - 1]) && !is_kw(chars[start - 1]) {
        start -= 1;
    }
    let mut end = k;
    while end < chars.len() && !super::doc::is_blank(chars[end]) && !is_kw(chars[end]) {
        end += 1;
    }
    Some((chars[start..end].iter().collect(), Pos::new(cur.line, start)))
}

pub(super) fn is_reg_one_motion(m: &Motion) -> bool {
    matches!(
        m,
        Motion::MatchPair
            | Motion::SentFwd
            | Motion::SentBack
            | Motion::ParaFwd
            | Motion::ParaBack
            | Motion::Search { .. }
            | Motion::SearchNext(_)
            | Motion::Mark { exact: true, .. }
    )
}
