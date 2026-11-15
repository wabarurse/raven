//! Operators and the other changing commands: delete, change, yank, shift, case, join, put,
//! replace, increment — each as vim's `ops.c` / `register.c` does it, including where the
//! cursor ends and which registers are written.

use super::buffer::{Buffer, Edit};
use super::doc::{Doc, Pos, is_blank};
use super::engine::{State, Vim, coladvance, is_reg_one_motion};
use super::motion::{self, MotionKind};
use super::parse::{Action, Force, InsertCmd, Motion, Op, Target, VisualMode};
use super::registers::{RegKind, Register};

/// The text an operator works on.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(super) enum Shape {
    Char {
        inclusive: bool,
    },
    Line,
    /// Columns `left..=right` (`right` `usize::MAX`: to the end of each line).
    Block {
        left: usize,
        right: usize,
    },
}

#[derive(Clone, Copy, Debug)]
pub(super) struct Region {
    pub start: Pos,
    pub end: Pos,
    pub shape: Shape,
    pub visual: bool,
}

impl Region {
    fn lines(&self) -> usize {
        self.end.line - self.start.line + 1
    }
}

impl Vim {
    /// An operator with a motion, a text object or doubled.
    pub(super) fn operator(
        &mut self,
        buf: &mut dyn Buffer,
        op: Op,
        force: Option<Force>,
        target: &Target,
        reg: Option<char>,
        count: Option<usize>,
    ) {
        if op == Op::Yank {
            self.cancel_dot();
        }
        let doc = Doc::new(buf.rope());
        let n = count.unwrap_or(1).max(1);
        let cur = self.cursor;
        let mut reg_one = false;
        let (start, end, mut shape, no_adjust) = match target {
            Target::Line => {
                if n > 1 && cur.line >= doc.last_line() {
                    self.cancel_dot();
                    self.fail();
                    return;
                }
                let end = (cur.line + n - 1).min(doc.last_line());
                // `dd`, `cc`, `>>`, `gUU` … start from the first non-blank (`yy` stays put).
                let start = if op == Op::Yank {
                    cur
                } else {
                    Pos::new(cur.line, first_non_blank_fix(&doc, cur.line))
                };
                (start, Pos::new(end, cur.col), Shape::Line, false)
            }
            Target::Object { object, include } => {
                let Some(sel) = self.object(&doc, *object, *include, n, None) else {
                    self.cancel_dot();
                    self.fail();
                    return;
                };
                let start = sel.start.unwrap_or(cur);
                let shape = if sel.linewise { Shape::Line } else { Shape::Char { inclusive: sel.inclusive } };
                (start, sel.cursor, shape, false)
            }
            Target::Motion(m) => {
                let mut m = m.clone();
                // `cw` is `ce` when on a word (vim's "funny Vi behaviour").
                let mut cw_end = false;
                if op == Op::Change
                    && let Motion::WordFwd(big) = m
                {
                    let c = doc.ch(cur);
                    if c != '\0' && !is_blank(c) {
                        cw_end = true;
                        m = Motion::WordEnd(big);
                        let mut p = cur;
                        if !motion::end_word(&doc, &mut p, n, big, true, false) {
                            self.cancel_dot();
                            self.fail();
                            return;
                        }
                        let _ = p;
                    }
                }
                if m.is_jump() {
                    self.set_pcmark();
                }
                reg_one = is_reg_one_motion(&m);
                let r = if cw_end {
                    let Motion::WordEnd(big) = m else { unreachable!() };
                    let mut p = cur;
                    motion::end_word(&doc, &mut p, n, big, true, false);
                    Some(super::engine::MotionResult {
                        pos: p,
                        kind: MotionKind::Inclusive,
                        curswant: super::engine::Curswant::Col,
                        no_adjust: false,
                    })
                } else {
                    self.eval_motion(&doc, &m, count, true)
                };
                let Some(r) = r else {
                    self.cancel_dot();
                    self.fail();
                    return;
                };
                let mut pos = r.pos;
                if matches!(r.curswant, super::engine::Curswant::Keep) {
                    pos.col = coladvance(&doc, pos.line, self.curswant, false);
                }
                let shape = match r.kind {
                    MotionKind::Linewise => Shape::Line,
                    MotionKind::Inclusive => Shape::Char { inclusive: true },
                    MotionKind::Exclusive => Shape::Char { inclusive: false },
                };
                (cur, pos, shape, r.no_adjust)
            }
        };
        let (mut start, mut end) = if start <= end { (start, end) } else { (end, start) };
        match force {
            Some(Force::Line) => shape = Shape::Line,
            Some(Force::Char) => {
                shape = match shape {
                    Shape::Line => Shape::Char { inclusive: false },
                    Shape::Char { inclusive } => Shape::Char { inclusive: !inclusive },
                    s => s,
                }
            }
            None => {}
        }
        // An exclusive motion ending in column 0 ends at the end of the line before; when it
        // also started in the indent the motion becomes linewise (`:help exclusive`).
        if let Shape::Char { inclusive: false } = shape
            && !no_adjust
            && end.col == 0
            && end.line > start.line
        {
            end.line -= 1;
            if doc.first_non_blank(start.line) >= start.col {
                shape = Shape::Line;
            } else {
                let len = doc.len(end.line);
                end.col = len;
                if len > 0 {
                    end.col = len - 1;
                    shape = Shape::Char { inclusive: true };
                }
            }
        }
        // `d` that leaves only blanks on both lines becomes linewise (cpo-z "d-special").
        if op == Op::Delete
            && force.is_none()
            && let Shape::Char { inclusive } = shape
            && end.line > start.line
        {
            let chars = doc.line_chars(end.line);
            let mut k = end.col + usize::from(inclusive && end.col < chars.len());
            while k < chars.len() && is_blank(chars[k]) {
                k += 1;
            }
            if k >= chars.len() && doc.first_non_blank(start.line) >= start.col {
                shape = Shape::Line;
            }
        }
        if shape == Shape::Line {
            // keep the columns: yank and case operators leave the cursor at the start.
        }
        let _ = &mut start;
        let region = Region { start, end, shape, visual: false };
        self.do_operator(buf, op, reg, region, n, reg_one);
    }

    /// Runs `op` on a region (from an operator or a Visual selection).
    pub(super) fn do_operator(
        &mut self,
        buf: &mut dyn Buffer,
        op: Op,
        reg: Option<char>,
        region: Region,
        count: usize,
        reg_one: bool,
    ) {
        match op {
            Op::Delete => {
                self.delete_region(buf, reg, region, reg_one, false);
                self.finish_dot();
            }
            Op::Change => self.change_region(buf, reg, region, reg_one),
            Op::Yank => self.yank_region(buf, reg, region),
            Op::ShiftLeft | Op::ShiftRight => {
                let amount = if region.visual { count } else { 1 };
                self.cursor = region.start;
                if let Shape::Block { left, .. } = region.shape {
                    self.shift_block(buf, region, left, op == Op::ShiftRight, amount);
                } else {
                    self.shift_lines(buf, region.start.line, region.end.line, op == Op::ShiftRight, amount);
                }
                self.finish_dot();
            }
            Op::Lower | Op::Upper | Op::Tilde => {
                self.case_region(buf, region, op);
                self.finish_dot();
            }
            Op::Join | Op::JoinNoSpace => {
                let lines = region.lines().max(2);
                let doc = Doc::new(buf.rope());
                if region.start.line + lines - 1 > doc.last_line() {
                    self.fail();
                } else {
                    self.cursor = Pos::new(region.start.line, self.cursor.col);
                    self.join_lines(buf, region.start.line, lines, op == Op::Join);
                }
                self.finish_dot();
            }
        }
        if !matches!(self.state, State::Insert | State::Replace) {
            self.curswant = self.cursor.col;
        }
        // '[ and '] around what was operated on (a delete leaves both where the text was).
        let doc = Doc::new(buf.rope());
        let clamp = |p: Pos| Pos::new(p.line.min(doc.last_line()), p.col);
        let end = if matches!(op, Op::Delete | Op::Change) { region.start } else { region.end };
        self.marks.insert('[', clamp(region.start));
        self.marks.insert(']', clamp(end));
    }

    /// The text of a region and the register kind it is yanked as.
    pub(super) fn region_text(&self, doc: &Doc, r: &Region) -> Register {
        match r.shape {
            Shape::Line => {
                let mut text = String::new();
                for l in r.start.line..=r.end.line {
                    text.push_str(&doc.line(l));
                    text.push('\n');
                }
                Register::new(text, RegKind::Line)
            }
            Shape::Char { inclusive } => {
                let (from, to) = char_span(doc, r.start, r.end, inclusive);
                Register::new(doc.text(from, to), RegKind::Char)
            }
            Shape::Block { left, right } => {
                let mut rows = Vec::new();
                let mut width = 0;
                for l in r.start.line..=r.end.line {
                    let chars = doc.line_chars(l);
                    let to = if right == usize::MAX { chars.len() } else { (right + 1).min(chars.len()) };
                    let row: String =
                        if left < to { chars[left..to].iter().collect() } else { String::new() };
                    width = width.max(row.chars().count());
                    rows.push(row);
                }
                let width = if right == usize::MAX { width } else { right + 1 - left };
                Register::new(rows.join("\n"), RegKind::Block(width))
            }
        }
    }

    pub(super) fn delete_region(
        &mut self,
        buf: &mut dyn Buffer,
        reg: Option<char>,
        r: Region,
        reg_one: bool,
        change: bool,
    ) {
        let doc = Doc::new(buf.rope());
        if let Shape::Char { inclusive } = r.shape {
            // `D` on an empty line: nothing, and no register is written.
            if r.start.line == r.end.line && doc.is_empty_line(r.start.line) && !change {
                return;
            }
            let (from, to) = char_span(&doc, r.start, r.end, inclusive);
            if from == to {
                // Nothing to delete; vim still saves the line for undo, which ends the redo list.
                self.cursor = r.start;
                self.apply_empty(buf);
                return;
            }
        }
        let text = self.region_text(&doc, &r);
        let multiline = matches!(r.shape, Shape::Line) || r.lines() > 1;
        self.regs.delete(reg, text, multiline, reg_one);
        match r.shape {
            Shape::Char { inclusive } => {
                let (from, to) = char_span(&doc, r.start, r.end, inclusive);
                self.cursor = r.start;
                self.apply(buf, vec![Edit::new(from, to - from, "")]);
                if !change {
                    let doc = Doc::new(buf.rope());
                    self.clamp_cursor(&doc);
                }
            }
            Shape::Line => {
                let (l1, l2) = (r.start.line, r.end.line);
                if change {
                    // Keep the first line, emptied (its indent kept with autoindent).
                    let indent: String = if self.options.autoindent {
                        doc.line_chars(l1).into_iter().take_while(|c| is_blank(*c)).collect()
                    } else {
                        String::new()
                    };
                    let from = doc.line_start(l1);
                    let to = doc.line_start(l2) + doc.len(l2);
                    self.cursor = r.start;
                    let col = indent.chars().count();
                    self.apply(buf, vec![Edit::new(from, to - from, indent)]);
                    self.cursor = Pos::new(l1, col);
                    return;
                }
                let total = buf.rope().len_chars();
                let (from, to) = if l2 < doc.last_line() {
                    (doc.line_start(l1), doc.line_start(l2 + 1))
                } else if l1 > 0 {
                    (doc.line_start(l1) - 1, total)
                } else {
                    (0, total)
                };
                self.cursor = r.start;
                self.apply(buf, vec![Edit::new(from, to - from, "")]);
                let doc = Doc::new(buf.rope());
                let line = l1.min(doc.last_line());
                self.cursor = Pos::new(line, first_non_blank_fix(&doc, line));
                self.curswant = self.cursor.col;
            }
            Shape::Block { left, right } => {
                let mut edits = Vec::new();
                for l in (r.start.line..=r.end.line).rev() {
                    let len = doc.len(l);
                    if left >= len {
                        continue;
                    }
                    let to = if right == usize::MAX { len } else { (right + 1).min(len) };
                    edits.push(Edit::new(doc.line_start(l) + left, to - left, ""));
                }
                self.cursor = Pos::new(r.start.line, left);
                self.apply(buf, edits);
                if !change {
                    let doc = Doc::new(buf.rope());
                    self.clamp_cursor(&doc);
                    self.curswant = self.cursor.col;
                }
            }
        }
    }

    fn change_region(&mut self, buf: &mut dyn Buffer, reg: Option<char>, r: Region, reg_one: bool) {
        let doc = Doc::new(buf.rope());
        let indent_line = matches!(r.shape, Shape::Line).then_some(r.start.line);
        let had_indent = indent_line.is_some_and(|l| self.options.autoindent && doc.first_non_blank(l) > 0);
        if let Shape::Block { left, right } = r.shape {
            self.delete_region(buf, reg, r, reg_one, true);
            self.cursor = Pos::new(r.start.line, left);
            self.begin_insert_at(self.cursor, 1, false);
            if let Some(ins) = &mut self.insert {
                ins.block = Some((r.start.line + 1, r.end.line, left, false, left));
            }
            let _ = right;
            return;
        }
        self.delete_region(buf, reg, r, reg_one, true);
        let at = self.cursor;
        self.begin_insert_at(at, 1, false);
        if had_indent && let Some(ins) = &mut self.insert {
            ins.ai_line = Some(at.line);
        }
    }

    pub(super) fn yank_region(&mut self, buf: &mut dyn Buffer, reg: Option<char>, r: Region) {
        let doc = Doc::new(buf.rope());
        let text = self.region_text(&doc, &r);
        self.regs.yank(reg, text);
        self.cursor = match r.shape {
            Shape::Block { left, .. } => Pos::new(r.start.line, left),
            _ => r.start,
        };
        self.clamp_cursor(&doc);
        if !matches!(r.shape, Shape::Line) || r.visual {
            self.curswant = self.cursor.col;
        }
    }

    pub(super) fn shift_lines(
        &mut self,
        buf: &mut dyn Buffer,
        l1: usize,
        l2: usize,
        right: bool,
        amount: usize,
    ) {
        let doc = Doc::new(buf.rope());
        let sw = self.options.shiftwidth.max(1);
        let mut edits = Vec::new();
        for l in (l1..=l2).rev() {
            let chars = doc.line_chars(l);
            if chars.is_empty() {
                continue;
            }
            let ws = chars.iter().take_while(|c| is_blank(**c)).count();
            let width = indent_width(&chars[..ws], self.options.tabstop);
            let new = if right { width + sw * amount } else { width.saturating_sub(sw * amount) };
            if new == width && !(right && ws == chars.len()) {
                continue;
            }
            edits.push(Edit::new(doc.line_start(l), ws, self.indent_string(new)));
        }
        if self.cursor.line != l1 {
            self.cursor = Pos::new(l1, self.cursor.col);
        }
        self.apply(buf, edits);
        let doc = Doc::new(buf.rope());
        self.cursor = Pos::new(l1, first_non_blank_fix(&doc, l1));
        self.curswant = self.cursor.col;
    }

    /// `>` / `<` on a Visual block: blanks go in (or out) at the block's left column.
    fn shift_block(&mut self, buf: &mut dyn Buffer, r: Region, left: usize, right: bool, amount: usize) {
        let doc = Doc::new(buf.rope());
        let n = self.options.shiftwidth.max(1) * amount;
        let mut edits = Vec::new();
        for l in (r.start.line..=r.end.line).rev() {
            let chars = doc.line_chars(l);
            if chars.len() <= left {
                continue;
            }
            let at = doc.line_start(l) + left;
            if right {
                edits.push(Edit::new(at, 0, " ".repeat(n)));
            } else {
                let blanks = chars[left..].iter().take_while(|c| is_blank(**c)).count().min(n);
                if blanks > 0 {
                    edits.push(Edit::new(at, blanks, ""));
                }
            }
        }
        self.apply(buf, edits);
        self.cursor = Pos::new(r.start.line, left);
        let doc = Doc::new(buf.rope());
        self.clamp_cursor(&doc);
        self.curswant = self.cursor.col;
    }

    pub(super) fn indent_string(&self, width: usize) -> String {
        if self.options.expandtab {
            " ".repeat(width)
        } else {
            let ts = self.options.tabstop.max(1);
            "\t".repeat(width / ts) + &" ".repeat(width % ts)
        }
    }

    fn case_region(&mut self, buf: &mut dyn Buffer, r: Region, op: Op) {
        let doc = Doc::new(buf.rope());
        let convert = |c: char| -> char {
            let one = |mut it: std::iter::Peekable<std::vec::IntoIter<char>>| {
                let first = it.next().unwrap_or(c);
                if it.peek().is_some() { c } else { first }
            };
            match op {
                Op::Upper => one(c.to_uppercase().collect::<Vec<_>>().into_iter().peekable()),
                Op::Lower => one(c.to_lowercase().collect::<Vec<_>>().into_iter().peekable()),
                _ => {
                    if c.is_lowercase() {
                        one(c.to_uppercase().collect::<Vec<_>>().into_iter().peekable())
                    } else if c.is_uppercase() {
                        one(c.to_lowercase().collect::<Vec<_>>().into_iter().peekable())
                    } else {
                        c
                    }
                }
            }
        };
        let mut edits = Vec::new();
        let push_span = |from: usize, to: usize, edits: &mut Vec<Edit>| {
            if from >= to {
                return;
            }
            let old = doc.text(from, to);
            let new: String = old.chars().map(convert).collect();
            if new != old {
                edits.push(Edit::new(from, to - from, new));
            }
        };
        match r.shape {
            Shape::Char { inclusive } => {
                let (from, to) = char_span(&doc, r.start, r.end, inclusive);
                push_span(from, to, &mut edits);
            }
            Shape::Line => {
                let from = doc.line_start(r.start.line);
                let to = doc.line_start(r.end.line) + doc.len(r.end.line);
                push_span(from, to, &mut edits);
            }
            Shape::Block { left, right } => {
                for l in (r.start.line..=r.end.line).rev() {
                    let len = doc.len(l);
                    let to = if right == usize::MAX { len } else { (right + 1).min(len) };
                    if left < to {
                        push_span(doc.line_start(l) + left, doc.line_start(l) + to, &mut edits);
                    }
                }
            }
        }
        // Edits from the back so earlier offsets stay valid.
        edits.sort_by_key(|e| std::cmp::Reverse(e.at));
        self.cursor = match r.shape {
            Shape::Block { left, .. } => Pos::new(r.start.line, left),
            _ => r.start,
        };
        self.apply(buf, edits);
        let doc = Doc::new(buf.rope());
        self.clamp_cursor(&doc);
        self.curswant = self.cursor.col;
    }

    /// `J` / `gJ` over `count` lines from `line` (vim's `do_join`).
    pub(super) fn join_lines(&mut self, buf: &mut dyn Buffer, line: usize, count: usize, spaces: bool) {
        let doc = Doc::new(buf.rope());
        let mut result: Vec<char> = doc.line_chars(line);
        let mut col = 0;
        for l in line + 1..line + count {
            let next = doc.line_chars(l);
            let mut rest: &[char] = &next;
            let mut sp = 0;
            if spaces {
                let skip = rest.iter().take_while(|c| is_blank(**c)).count();
                rest = &rest[skip..];
                let end1 = result.last().copied();
                if !rest.is_empty() && rest[0] != ')' && !result.is_empty() && end1 != Some('\t') {
                    if end1 != Some(' ') {
                        sp += 1;
                    }
                    if self.options.joinspaces && matches!(end1, Some('.' | '!' | '?')) {
                        sp += 1;
                    }
                }
            }
            col = result.len();
            result.extend(std::iter::repeat_n(' ', sp));
            result.extend_from_slice(rest);
        }
        let from = doc.line_start(line);
        let to = doc.line_start(line + count - 1) + doc.len(line + count - 1);
        let text: String = result.iter().collect();
        self.apply(buf, vec![Edit::new(from, to - from, text)]);
        let doc = Doc::new(buf.rope());
        self.cursor = Pos::new(line, col.min(doc.max_col(line)));
        self.curswant = self.cursor.col;
    }

    pub(super) fn join_cmd(&mut self, buf: &mut dyn Buffer, count: Option<usize>, spaces: bool) {
        let doc = Doc::new(buf.rope());
        let mut n = count.unwrap_or(2).max(2);
        if self.cursor.line + n - 1 > doc.last_line() {
            if n <= 2 {
                self.cancel_dot();
                self.fail();
                return;
            }
            n = doc.last_line() - self.cursor.line + 1;
        }
        let line = self.cursor.line;
        self.join_lines(buf, line, n, spaces);
    }

    /// `x X D C Y s S` in normal mode.
    pub(super) fn shorthand(
        &mut self,
        buf: &mut dyn Buffer,
        action: &Action,
        reg: Option<char>,
        count: Option<usize>,
    ) {
        let (op, target) = match action {
            Action::DeleteChar => (Op::Delete, Target::Motion(Motion::Right)),
            Action::DeleteCharBack => (Op::Delete, Target::Motion(Motion::Left)),
            Action::DeleteToEnd => (Op::Delete, Target::Motion(Motion::LineEnd)),
            Action::ChangeToEnd => (Op::Change, Target::Motion(Motion::LineEnd)),
            Action::YankLine => (Op::Yank, Target::Line),
            Action::SubstChar => (Op::Change, Target::Motion(Motion::Right)),
            _ => (Op::Change, Target::Line),
        };
        self.operator(buf, op, None, &target, reg, count);
        if op == Op::Delete {
            self.finish_dot();
        }
    }

    // ------------------------------------------------------------------ Visual mode operators

    /// The selection as a region, as vim's `do_pending_operator` reads it.
    pub(super) fn visual_region(&self, doc: &Doc, op_on_lines: bool) -> Region {
        let mode = match self.state {
            State::Visual(m) => m,
            _ => VisualMode::Char,
        };
        let (a, b) =
            if self.anchor <= self.cursor { (self.anchor, self.cursor) } else { (self.cursor, self.anchor) };
        match mode {
            VisualMode::Line => {
                let start = if self.anchor <= self.cursor { Pos::new(a.line, 0) } else { a };
                Region { start, end: b, shape: Shape::Line, visual: true }
            }
            VisualMode::Block => {
                let left = self.anchor.col.min(self.cursor.col);
                let mut right = self.anchor.col.max(self.cursor.col);
                if self.curswant == usize::MAX {
                    right = usize::MAX;
                }
                Region {
                    start: Pos::new(a.line, left),
                    end: Pos::new(b.line, right),
                    shape: Shape::Block { left, right },
                    visual: true,
                }
            }
            VisualMode::Char => {
                let mut end = b;
                let mut inclusive = true;
                if end.col >= doc.len(end.line) {
                    inclusive = false;
                    if !op_on_lines && end.line < doc.last_line() {
                        end = Pos::new(end.line + 1, 0);
                    }
                }
                Region { start: a, end, shape: Shape::Char { inclusive }, visual: true }
            }
        }
    }

    pub(super) fn visual_operator(
        &mut self,
        buf: &mut dyn Buffer,
        op: Op,
        reg: Option<char>,
        count: Option<usize>,
    ) {
        let doc = Doc::new(buf.rope());
        let on_lines = matches!(op, Op::ShiftLeft | Op::ShiftRight | Op::Join | Op::JoinNoSpace);
        let region = self.visual_region(&doc, on_lines);
        let n = count.unwrap_or(1);
        self.leave_visual(buf);
        if op == Op::Yank {
            self.cancel_dot();
        }
        self.do_operator(buf, op, reg, region, n, false);
    }

    /// `X D C S Y R` in Visual mode: linewise (`D` / `X` in block mode: to the end of lines).
    pub(super) fn visual_shorthand(
        &mut self,
        buf: &mut dyn Buffer,
        action: &Action,
        reg: Option<char>,
        count: Option<usize>,
    ) {
        let block = self.state == State::Visual(VisualMode::Block);
        if block && matches!(action, Action::DeleteToEnd | Action::ChangeToEnd) {
            self.curswant = usize::MAX;
            let op = if *action == Action::DeleteToEnd { Op::Delete } else { Op::Change };
            self.visual_operator(buf, op, reg, count);
            return;
        }
        self.state = State::Visual(VisualMode::Line);
        let op = match action {
            Action::YankLine => Op::Yank,
            Action::DeleteToEnd => Op::Delete,
            _ => Op::Change,
        };
        self.visual_operator(buf, op, reg, count);
    }

    pub(super) fn visual_replace(&mut self, buf: &mut dyn Buffer, c: char) {
        let doc = Doc::new(buf.rope());
        let r = self.visual_region(&doc, true);
        self.leave_visual(buf);
        let mut edits = Vec::new();
        let mut replace = |from: usize, to: usize| {
            if from < to {
                let old = doc.text(from, to);
                let new: String = old.chars().map(|ch| if ch == '\n' { ch } else { c }).collect();
                edits.push(Edit::new(from, to - from, new));
            }
        };
        match r.shape {
            Shape::Char { inclusive } => {
                let (from, to) = char_span(&doc, r.start, r.end, inclusive);
                replace(from, to);
            }
            Shape::Line => {
                replace(doc.line_start(r.start.line), doc.line_start(r.end.line) + doc.len(r.end.line))
            }
            Shape::Block { left, right } => {
                for l in (r.start.line..=r.end.line).rev() {
                    let len = doc.len(l);
                    let to = if right == usize::MAX { len } else { (right + 1).min(len) };
                    if left < to {
                        replace(doc.line_start(l) + left, doc.line_start(l) + to);
                    }
                }
            }
        }
        edits.sort_by_key(|e| std::cmp::Reverse(e.at));
        self.cursor = match r.shape {
            Shape::Block { left, .. } => Pos::new(r.start.line, left),
            Shape::Line => Pos::new(r.start.line, 0),
            _ => r.start,
        };
        self.apply(buf, edits);
        let doc = Doc::new(buf.rope());
        self.clamp_cursor(&doc);
        self.curswant = self.cursor.col;
    }

    /// `I` / `A` in Visual mode: block insert on every line; charwise / linewise like `i` / `A`.
    pub(super) fn visual_insert(&mut self, buf: &mut dyn Buffer, kind: InsertCmd) {
        let doc = Doc::new(buf.rope());
        let block = self.state == State::Visual(VisualMode::Block);
        let r = self.visual_region(&doc, true);
        let to_end = self.curswant == usize::MAX;
        self.leave_visual(buf);
        self.dot_building = None;
        if !block {
            if kind == InsertCmd::LineStart {
                self.cursor = r.start;
                self.begin_insert_at(r.start, 1, false);
            } else {
                let end = if matches!(r.shape, Shape::Line) {
                    Pos::new(r.end.line, doc.len(r.end.line))
                } else {
                    Pos::new(r.end.line, (r.end.col + 1).min(doc.len(r.end.line)))
                };
                self.begin_insert_at(end, 1, false);
            }
            return;
        }
        let Shape::Block { left, right } = r.shape else { return };
        let (col, append) = if kind == InsertCmd::LineStart {
            (left, false)
        } else if to_end {
            (usize::MAX, true)
        } else {
            (right + 1, true)
        };
        let line = r.start.line;
        let at_col = if col == usize::MAX { doc.len(line) } else { col };
        // Pad a short first line for `A`.
        let len = doc.len(line);
        if append && at_col > len {
            let pad = " ".repeat(at_col - len);
            let at = doc.line_start(line) + len;
            self.apply(buf, vec![Edit::new(at, 0, pad)]);
        }
        self.begin_insert_at(Pos::new(line, at_col), 1, false);
        if let Some(ins) = &mut self.insert {
            ins.block = Some((line + 1, r.end.line, col, append, left));
        }
    }

    // ------------------------------------------------------------------ put

    pub(super) fn put(
        &mut self,
        buf: &mut dyn Buffer,
        reg: Option<char>,
        count: usize,
        before: bool,
        cursor_after: bool,
        indent: bool,
    ) {
        let Some(r) = self.regs.get(reg) else {
            self.message("E353: Nothing in register");
            self.fail();
            return;
        };
        self.put_reg(buf, r, count, before, cursor_after, indent);
    }

    pub(super) fn put_reg(
        &mut self,
        buf: &mut dyn Buffer,
        r: Register,
        count: usize,
        before: bool,
        cursor_after: bool,
        indent: bool,
    ) {
        let doc = Doc::new(buf.rope());
        let cur = self.cursor;
        match r.kind {
            RegKind::Char => {
                let text = r.text.repeat(count);
                if text.is_empty() {
                    return;
                }
                let len = doc.len(cur.line);
                let col = if before || len == 0 { cur.col.min(len) } else { (cur.col + 1).min(len) };
                let at = doc.line_start(cur.line) + col;
                self.apply(buf, vec![Edit::new(at, 0, text.clone())]);
                let doc = Doc::new(buf.rope());
                let n = text.chars().count();
                let end = doc.pos(at + n);
                self.marks.insert('[', Pos::new(cur.line, col));
                self.marks.insert(']', doc.pos(at + n - 1));
                if cursor_after {
                    self.cursor = end;
                } else if text.contains('\n') {
                    self.cursor = Pos::new(cur.line, col);
                } else {
                    self.cursor = doc.pos(at + n - 1);
                }
                if !cursor_after {
                    self.clamp_cursor(&doc);
                } else {
                    self.cursor.col = self.cursor.col.min(doc.len(self.cursor.line));
                }
                self.curswant = self.cursor.col;
            }
            RegKind::Line => {
                let mut lines: Vec<String> =
                    r.text.strip_suffix('\n').unwrap_or(&r.text).split('\n').map(str::to_string).collect();
                if indent {
                    let target = doc.first_non_blank(cur.line);
                    let target_w = indent_width(&doc.line_chars(cur.line)[..target], self.options.tabstop);
                    let first: Vec<char> = lines.first().map(|l| l.chars().collect()).unwrap_or_default();
                    let fws = first.iter().take_while(|c| is_blank(**c)).count();
                    let first_w = indent_width(&first[..fws], self.options.tabstop) as i64;
                    let delta = target_w as i64 - first_w;
                    lines = lines
                        .into_iter()
                        .map(|l| {
                            let cs: Vec<char> = l.chars().collect();
                            let ws = cs.iter().take_while(|c| is_blank(**c)).count();
                            let w = indent_width(&cs[..ws], self.options.tabstop) as i64;
                            let new = (w + delta).max(0) as usize;
                            self.indent_string(new) + &cs[ws..].iter().collect::<String>()
                        })
                        .collect();
                }
                let one = lines.join("\n");
                let mut block = String::new();
                for i in 0..count {
                    if i > 0 {
                        block.push('\n');
                    }
                    block.push_str(&one);
                }
                let added = lines.len() * count;
                let (at, text, first_line) = if before {
                    (doc.line_start(cur.line), format!("{block}\n"), cur.line)
                } else if cur.line < doc.last_line() {
                    (doc.line_start(cur.line + 1), format!("{block}\n"), cur.line + 1)
                } else {
                    (buf.rope().len_chars(), format!("\n{block}"), cur.line + 1)
                };
                self.apply(buf, vec![Edit::new(at, 0, text)]);
                let doc = Doc::new(buf.rope());
                self.marks.insert('[', Pos::new(first_line, 0));
                self.marks.insert(']', Pos::new(first_line + added - 1, 0));
                if cursor_after {
                    let l = first_line + added;
                    self.cursor =
                        if l > doc.last_line() { Pos::new(doc.last_line(), 0) } else { Pos::new(l, 0) };
                } else {
                    self.cursor = Pos::new(first_line, first_non_blank_fix(&doc, first_line));
                }
                self.curswant = self.cursor.col;
            }
            RegKind::Block(width) => {
                let rows: Vec<Vec<char>> = r.text.split('\n').map(|s| s.chars().collect()).collect();
                let len = doc.len(cur.line);
                let col = if before || len == 0 { cur.col } else { cur.col + 1 };
                let mut edits = Vec::new();
                let mut append_lines = String::new();
                for (i, row) in rows.iter().enumerate() {
                    let mut piece = String::new();
                    for k in 0..count {
                        piece.extend(row.iter());
                        // pad every row to the block's width, except after the last copy
                        if k + 1 < count || i + 1 < rows.len() || true {
                            let pad = width.saturating_sub(row.len());
                            if k + 1 < count {
                                piece.push_str(&" ".repeat(pad));
                            }
                        }
                    }
                    let l = cur.line + i;
                    if l > doc.last_line() {
                        append_lines.push('\n');
                        append_lines.push_str(&" ".repeat(col));
                        append_lines.push_str(&piece);
                        continue;
                    }
                    let llen = doc.len(l);
                    let mut text = String::new();
                    if llen < col {
                        text.push_str(&" ".repeat(col - llen));
                    }
                    // Rows put inside a line keep the block aligned: pad to the width.
                    if col < llen {
                        let pad = width * count - piece.chars().count().min(width * count);
                        piece.push_str(&" ".repeat(pad));
                    }
                    text.push_str(&piece);
                    edits.push(Edit::new(doc.line_start(l) + col.min(llen), 0, text));
                }
                edits.reverse();
                if !append_lines.is_empty() {
                    edits.insert(0, Edit::new(buf.rope().len_chars(), 0, append_lines));
                }
                self.apply(buf, edits);
                let doc = Doc::new(buf.rope());
                self.cursor = Pos::new(cur.line, col);
                self.clamp_cursor(&doc);
                self.curswant = self.cursor.col;
            }
        }
    }

    /// `p` / `P` in Visual mode (vim's `nv_put`): the selection is deleted (into the registers
    /// for `p`, the black hole for `P`), then the register as it was before is put in its place.
    pub(super) fn visual_put(
        &mut self,
        buf: &mut dyn Buffer,
        reg: Option<char>,
        count: usize,
        keep_unnamed: bool,
    ) {
        let saved = self.regs.get(reg);
        let doc = Doc::new(buf.rope());
        let mode = match self.state {
            State::Visual(m) => m,
            _ => VisualMode::Char,
        };
        let region = self.visual_region(&doc, false);
        self.leave_visual(buf);
        let del_reg = if keep_unnamed { Some('_') } else { None };
        self.delete_region(buf, del_reg, region, false, false);
        let Some(saved) = saved else {
            self.message("E353: Nothing in register");
            self.fail();
            return;
        };
        let doc = Doc::new(buf.rope());
        let emptied = buf.rope().len_chars() == 0;
        match mode {
            VisualMode::Line => {
                let forward = self.cursor.line < region.start.line;
                let lines = match saved.kind {
                    RegKind::Line => saved,
                    _ => Register::new(format!("{}\n", saved.text), RegKind::Line),
                };
                self.put_reg(buf, lines, count, !forward, false, false);
                if emptied {
                    // Deleting every line left one empty line; it goes.
                    let doc = Doc::new(buf.rope());
                    let last = doc.last_line();
                    if last > 0 && doc.is_empty_line(last) {
                        let at = doc.line_start(last) - 1;
                        let cursor = self.cursor;
                        self.apply(buf, vec![Edit::new(at, 1, "")]);
                        self.cursor = cursor;
                    }
                }
            }
            _ if saved.kind == RegKind::Line => {
                // Split the line at the cursor and put the lines in between.
                let forward = self.cursor.col < region.start.col;
                let mut at = doc.offset(self.cursor);
                if forward && self.cursor.col < doc.len(self.cursor.line) {
                    at += 1;
                }
                self.apply(buf, vec![Edit::new(at, 0, "\n")]);
                self.put_reg(buf, saved, count, false, false, false);
            }
            _ => {
                let forward = self.cursor.col < region.start.col;
                self.put_reg(buf, saved, count, !forward, false, false);
            }
        }
    }

    // ------------------------------------------------------------------ small changes

    pub(super) fn tilde(&mut self, buf: &mut dyn Buffer, count: usize) {
        let doc = Doc::new(buf.rope());
        let cur = self.cursor;
        let len = doc.len(cur.line);
        if len == 0 {
            self.cancel_dot();
            self.fail();
            return;
        }
        let end = (cur.col + count).min(len);
        let r = Region {
            start: cur,
            end: Pos::new(cur.line, end - 1),
            shape: Shape::Char { inclusive: true },
            visual: false,
        };
        self.case_region(buf, r, Op::Tilde);
        let doc = Doc::new(buf.rope());
        self.cursor = Pos::new(cur.line, end.min(doc.max_col(cur.line)));
        self.curswant = self.cursor.col;
    }

    pub(super) fn replace_chars(&mut self, buf: &mut dyn Buffer, c: char, count: usize) {
        let doc = Doc::new(buf.rope());
        let cur = self.cursor;
        let len = doc.len(cur.line);
        if cur.col + count > len {
            self.cancel_dot();
            self.fail();
            return;
        }
        let at = doc.offset(cur);
        if c == '\n' {
            // r<CR>: the chars become one line break (autoindent applies).
            let indent: String = if self.options.autoindent {
                doc.line_chars(cur.line).into_iter().take_while(|c| is_blank(*c)).collect()
            } else {
                String::new()
            };
            let rest: Vec<char> = doc.line_chars(cur.line)[cur.col + count..].to_vec();
            let skip =
                if self.options.autoindent { rest.iter().take_while(|c| is_blank(**c)).count() } else { 0 };
            self.apply(buf, vec![Edit::new(at, count + skip, format!("\n{indent}"))]);
            // Typed as Insert-mode Enter then Esc: the cursor steps back off the indent.
            self.cursor = Pos::new(cur.line + 1, indent.chars().count().saturating_sub(1));
            let doc = Doc::new(buf.rope());
            self.clamp_cursor(&doc);
            self.curswant = self.cursor.col;
            return;
        }
        self.apply(buf, vec![Edit::new(at, count, c.to_string().repeat(count))]);
        self.cursor = Pos::new(cur.line, cur.col + count - 1);
        self.curswant = self.cursor.col;
    }

    /// Ctrl-A / Ctrl-X: the number at or after the cursor (decimal, `0x` hex, `0b` binary).
    pub(super) fn increment(&mut self, buf: &mut dyn Buffer, delta: i64) {
        let doc = Doc::new(buf.rope());
        let line = self.cursor.line;
        let chars = doc.line_chars(line);
        match find_number(&chars, self.cursor.col) {
            Some((from, to, text)) => {
                let at = doc.line_start(line) + from;
                let new = add_to_number(&text, delta);
                let n = new.chars().count();
                self.cursor = Pos::new(line, self.cursor.col);
                self.apply(buf, vec![Edit::new(at, to - from, new)]);
                self.cursor = Pos::new(line, from + n - 1);
                self.curswant = self.cursor.col;
            }
            None => {
                self.cancel_dot();
                self.fail();
            }
        }
    }

    pub(super) fn visual_increment(&mut self, buf: &mut dyn Buffer, delta: i64) {
        let doc = Doc::new(buf.rope());
        let r = self.visual_region(&doc, true);
        self.leave_visual(buf);
        let mut edits = Vec::new();
        for l in r.start.line..=r.end.line {
            let chars = doc.line_chars(l);
            let from_col = match r.shape {
                Shape::Char { .. } if l == r.start.line => r.start.col,
                Shape::Block { left, .. } => left,
                _ => 0,
            };
            if let Some((from, to, text)) = find_number(&chars, from_col) {
                edits.push(Edit::new(doc.line_start(l) + from, to - from, add_to_number(&text, delta)));
            }
        }
        edits.reverse();
        self.cursor = Pos::new(r.start.line, if matches!(r.shape, Shape::Line) { 0 } else { r.start.col });
        self.apply(buf, edits);
        let doc = Doc::new(buf.rope());
        self.clamp_cursor(&doc);
    }
}

/// Char offsets `[from, to)` of a charwise region.
pub(super) fn char_span(doc: &Doc, start: Pos, end: Pos, inclusive: bool) -> (usize, usize) {
    let from = doc.offset(start);
    let mut to = doc.line_start(end.line) + end.col.min(doc.len(end.line));
    if inclusive && end.col < doc.len(end.line) {
        to += 1;
    }
    (from, to.max(from))
}

/// `beginline(BL_WHITE | BL_FIX)`: the first non-blank, not past the last char.
pub(super) fn first_non_blank_fix(doc: &Doc, line: usize) -> usize {
    let first = doc.first_non_blank(line);
    let len = doc.len(line);
    if first >= len && len > 0 { len - 1 } else { first }
}

pub(super) fn indent_width(ws: &[char], tabstop: usize) -> usize {
    let ts = tabstop.max(1);
    ws.iter().fold(0, |w, c| if *c == '\t' { (w / ts + 1) * ts } else { w + 1 })
}

/// The number Ctrl-A works on: `(from, to, text)` in columns.
fn find_number(chars: &[char], col: usize) -> Option<(usize, usize, String)> {
    if chars.is_empty() {
        return None;
    }
    let is_hex = |c: char| c.is_ascii_hexdigit();
    // A hex or binary literal covering the cursor.
    for start in (0..=col.min(chars.len().saturating_sub(1))).rev() {
        if chars[start] == '0' && matches!(chars.get(start + 1), Some('x' | 'X' | 'b' | 'B')) {
            let hex = matches!(chars[start + 1], 'x' | 'X');
            let digit = |c: char| if hex { is_hex(c) } else { c == '0' || c == '1' };
            let mut end = start + 2;
            while end < chars.len() && digit(chars[end]) {
                end += 1;
            }
            if end > start + 2 && col < end {
                return Some((start, end, chars[start..end].iter().collect()));
            }
            break;
        }
        if !(is_hex(chars[start]) || matches!(chars[start], 'x' | 'X')) {
            break;
        }
    }
    let mut k = col;
    if k < chars.len() && chars[k].is_ascii_digit() {
        while k > 0 && chars[k - 1].is_ascii_digit() {
            k -= 1;
        }
    } else {
        while k < chars.len() && !chars[k].is_ascii_digit() {
            k += 1;
        }
        if k >= chars.len() {
            return None;
        }
        // A literal starting after the cursor.
        if chars[k] == '0'
            && matches!(chars.get(k + 1), Some('x' | 'X'))
            && chars.get(k + 2).is_some_and(|c| is_hex(*c))
        {
            let mut end = k + 2;
            while end < chars.len() && is_hex(chars[end]) {
                end += 1;
            }
            return Some((k, end, chars[k..end].iter().collect()));
        }
        if chars[k] == '0'
            && matches!(chars.get(k + 1), Some('b' | 'B'))
            && chars.get(k + 2).is_some_and(|c| *c == '0' || *c == '1')
        {
            let mut end = k + 2;
            while end < chars.len() && matches!(chars[end], '0' | '1') {
                end += 1;
            }
            return Some((k, end, chars[k..end].iter().collect()));
        }
    }
    let mut end = k;
    while end < chars.len() && chars[end].is_ascii_digit() {
        end += 1;
    }
    let from = if k > 0 && chars[k - 1] == '-' { k - 1 } else { k };
    Some((from, end, chars[from..end].iter().collect()))
}

fn add_to_number(text: &str, delta: i64) -> String {
    let lower = text.to_ascii_lowercase();
    if let Some(hex) = lower.strip_prefix("0x") {
        let width = hex.len();
        let v = u64::from_str_radix(hex, 16).unwrap_or(0).wrapping_add(delta as u64);
        let upper =
            text[2..].chars().rev().find(|c| c.is_ascii_alphabetic()).is_some_and(|c| c.is_ascii_uppercase());
        let digits = if upper { format!("{v:0width$X}") } else { format!("{v:0width$x}") };
        return format!("{}{digits}", &text[..2]);
    }
    if let Some(bin) = lower.strip_prefix("0b") {
        let width = bin.len();
        let v = u64::from_str_radix(bin, 2).unwrap_or(0).wrapping_add(delta as u64);
        return format!("{}{v:0width$b}", &text[..2]);
    }
    let negative = text.starts_with('-');
    let digits = text.trim_start_matches('-');
    let width = digits.len();
    let v: i64 = digits.parse::<i64>().unwrap_or(0) * if negative { -1 } else { 1 };
    let new = v.saturating_add(delta);
    let padded = digits.starts_with('0') && width > 1;
    if padded {
        let s = format!("{:0width$}", new.unsigned_abs());
        if new < 0 { format!("-{s}") } else { s }
    } else {
        new.to_string()
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn numbers() {
        let c: Vec<char> = "x 0x0f y".chars().collect();
        assert_eq!(find_number(&c, 0), Some((2, 6, "0x0f".into())));
        assert_eq!(add_to_number("0x0f", 1), "0x10");
        assert_eq!(add_to_number("0xFF", 1), "0x100");
        assert_eq!(add_to_number("007", 1), "008");
        assert_eq!(add_to_number("-1", 2), "1");
        assert_eq!(add_to_number("9", -10), "-1");
        let c: Vec<char> = "abc-5".chars().collect();
        assert_eq!(find_number(&c, 0), Some((3, 5, "-5".into())));
        assert_eq!(find_number(&"none".chars().collect::<Vec<_>>(), 0), None);
    }
}
