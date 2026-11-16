//! Insert and Replace mode, the `:` / `/` / `?` command line, and the ex commands the engine
//! runs itself.

use super::buffer::{Buffer, Edit};
use super::doc::{Doc, Pos, is_blank};
use super::engine::{CmdLine, Effect, InsertState, State, Vim};
use super::ex::{self, Address, Base, ExCommand, Range};
use super::key::Key;
use super::ops::{Region, Shape, first_non_blank_fix};
use super::parse::{Cmd, InsertCmd, Motion};
use super::registers::{RegKind, Register};
use super::search;

impl Vim {
    pub(super) fn begin_insert(&mut self, buf: &mut dyn Buffer, kind: InsertCmd, count: usize) {
        let doc = Doc::new(buf.rope());
        let cur = self.cursor;
        let len = doc.len(cur.line);
        match kind {
            InsertCmd::Before => self.begin_insert_at(cur, count, false),
            InsertCmd::After => {
                let col = if len == 0 { 0 } else { (cur.col + 1).min(len) };
                self.begin_insert_at(Pos::new(cur.line, col), count, false);
            }
            InsertCmd::LineStart => {
                self.begin_insert_at(Pos::new(cur.line, doc.first_non_blank(cur.line)), count, false)
            }
            InsertCmd::LineStartCol0 => self.begin_insert_at(Pos::new(cur.line, 0), count, false),
            InsertCmd::LineEnd => self.begin_insert_at(Pos::new(cur.line, len), count, false),
            InsertCmd::LastInsert => {
                let p = self.marks.get(&'^').copied().unwrap_or(cur);
                let line = p.line.min(doc.last_line());
                self.begin_insert_at(Pos::new(line, p.col.min(doc.len(line))), count, false);
            }
            InsertCmd::OpenBelow | InsertCmd::OpenAbove => {
                self.begin_insert_at(cur, count, true);
                self.open_line(buf, kind == InsertCmd::OpenAbove);
            }
        }
    }

    /// Insert mode at `at`. `open_line`: `o` / `O`, whose repeats open lines too.
    pub(super) fn begin_insert_at(&mut self, at: Pos, repeat: usize, open_line: bool) {
        self.cursor = at;
        self.state = State::Insert;
        self.insert = Some(InsertState {
            start: at,
            repeat: repeat.max(1),
            open_line,
            keys: Vec::new(),
            ai_line: None,
            replaced: Vec::new(),
            block: None,
            ctrl_r: false,
            one_shot: false,
        });
    }

    pub(super) fn begin_replace(&mut self, count: usize) {
        let at = self.cursor;
        self.begin_insert_at(at, count, false);
        self.state = State::Replace;
    }

    /// Opens a line below (`above`: above) the cursor with autoindent and puts the cursor on it.
    fn open_line(&mut self, buf: &mut dyn Buffer, above: bool) {
        let doc = Doc::new(buf.rope());
        let line = self.cursor.line;
        let indent: String = if self.options.autoindent {
            doc.line_chars(line).into_iter().take_while(|c| is_blank(*c)).collect()
        } else {
            String::new()
        };
        let n = indent.chars().count();
        if above {
            let at = doc.line_start(line);
            self.apply(buf, vec![Edit::new(at, 0, format!("{indent}\n"))]);
            self.cursor = Pos::new(line, n);
        } else {
            let at = doc.line_start(line) + doc.len(line);
            self.apply(buf, vec![Edit::new(at, 0, format!("\n{indent}"))]);
            self.cursor = Pos::new(line + 1, n);
        }
        if let Some(ins) = &mut self.insert {
            ins.ai_line = (n > 0).then_some(self.cursor.line);
            ins.start = self.cursor;
        }
    }

    fn offset(&self, buf: &dyn Buffer) -> usize {
        Doc::new(buf.rope()).offset(self.cursor)
    }

    fn insert_text(&mut self, buf: &mut dyn Buffer, text: &str) {
        let at = self.offset(buf);
        self.apply(buf, vec![Edit::new(at, 0, text)]);
        let doc = Doc::new(buf.rope());
        self.cursor = doc.pos(at + text.chars().count());
    }

    /// Removes the indent autoindent left on a line nothing was typed on.
    fn drop_ai(&mut self, buf: &mut dyn Buffer) {
        let Some(line) = self.insert.as_ref().and_then(|i| i.ai_line) else { return };
        if let Some(ins) = &mut self.insert {
            ins.ai_line = None;
        }
        let doc = Doc::new(buf.rope());
        if line > doc.last_line() || !doc.is_white(line) || doc.len(line) == 0 {
            return;
        }
        let (start, len) = (doc.line_start(line), doc.len(line));
        self.apply(buf, vec![Edit::new(start, len, "")]);
        if self.cursor.line == line {
            self.cursor.col = 0;
        }
    }

    pub(super) fn insert_key(&mut self, buf: &mut dyn Buffer, key: Key) {
        let replace = self.state == State::Replace;
        if self.insert.as_ref().is_some_and(|i| i.ctrl_r) {
            if let Some(ins) = &mut self.insert {
                ins.ctrl_r = false;
            }
            if let Key::Char(name) = key {
                let reg = self.regs.get(if name == '"' { None } else { Some(name) });
                if let Some(r) = reg {
                    // Recorded for `.` as the text itself, as vim does.
                    for c in r.text.chars() {
                        self.dot_push(if c == '\n' { Key::Enter } else { Key::Char(c) });
                        if let Some(ins) = &mut self.insert {
                            ins.keys.push(if c == '\n' { Key::Enter } else { Key::Char(c) });
                        }
                    }
                    self.insert_text(buf, &r.text);
                }
            }
            return;
        }
        let record = |v: &mut Vim, k: Key| {
            v.dot_push(k);
            if let Some(ins) = &mut v.insert {
                ins.keys.push(k);
            }
        };
        match key {
            Key::Esc | Key::Ctrl('c') => {
                record(self, Key::Esc);
                self.end_insert(buf);
            }
            Key::Char(c) => {
                record(self, key);
                if !is_blank(c)
                    && let Some(ins) = &mut self.insert
                {
                    ins.ai_line = None;
                }
                let doc = Doc::new(buf.rope());
                let at = doc.offset(self.cursor);
                if replace && self.cursor.col < doc.len(self.cursor.line) {
                    let old = doc.ch(self.cursor);
                    self.apply(buf, vec![Edit::new(at, 1, c.to_string())]);
                    if let Some(ins) = &mut self.insert {
                        ins.replaced.push(Some(old));
                    }
                } else {
                    self.apply(buf, vec![Edit::new(at, 0, c.to_string())]);
                    if replace && let Some(ins) = &mut self.insert {
                        ins.replaced.push(None);
                    }
                }
                self.cursor.col += 1;
            }
            Key::Tab => {
                record(self, key);
                let text = if self.options.expandtab {
                    let ts = self.options.tabstop.max(1);
                    let doc = Doc::new(buf.rope());
                    let w =
                        super::ops::indent_width(&doc.line_chars(self.cursor.line)[..self.cursor.col], ts);
                    " ".repeat(ts - w % ts)
                } else {
                    "\t".to_string()
                };
                self.insert_text(buf, &text);
            }
            Key::Enter => {
                record(self, key);
                self.newline(buf);
            }
            Key::Backspace => {
                record(self, key);
                self.backspace(buf, replace);
            }
            Key::Delete => {
                record(self, key);
                let doc = Doc::new(buf.rope());
                let at = doc.offset(self.cursor);
                if at < buf.rope().len_chars() {
                    self.apply(buf, vec![Edit::new(at, 1, "")]);
                }
            }
            Key::Ctrl('w') => {
                record(self, key);
                self.delete_word_before(buf);
            }
            Key::Ctrl('u') => {
                record(self, key);
                self.delete_line_before(buf);
            }
            Key::Ctrl('r') => {
                if let Some(ins) = &mut self.insert {
                    ins.ctrl_r = true;
                }
            }
            Key::Ctrl('t') | Key::Ctrl('d') => {
                record(self, key);
                let line = self.cursor.line;
                let doc = Doc::new(buf.rope());
                let before_len = doc.len(line);
                let col = self.cursor.col;
                let saved = self.cursor;
                self.shift_lines_keep(buf, line, key == Key::Ctrl('t'));
                let doc = Doc::new(buf.rope());
                let after_len = doc.len(line);
                let new_col = (col as i64 + after_len as i64 - before_len as i64).max(0) as usize;
                self.cursor = Pos::new(saved.line, new_col.min(after_len));
            }
            Key::Ctrl('o') => {
                // One normal command, then back to Insert.
                if let Some(ins) = &mut self.insert {
                    ins.one_shot = true;
                }
                self.state = State::Normal;
            }
            Key::Ctrl('z') => {
                // Desktop habit: undo the insert run so far, stay in Insert mode.
                let before = self.cursor;
                if let Some(step) = buf.undo() {
                    self.cursor = super::undo::cursor_after(buf.rope(), &step, true, before, false);
                    let doc = Doc::new(buf.rope());
                    self.cursor.col = self.cursor.col.min(doc.len(self.cursor.line));
                }
                self.step_open = false;
                self.restart_insert_here();
            }
            Key::Ctrl('y') => {
                let before = self.cursor;
                if let Some(step) = buf.redo() {
                    self.cursor = super::undo::cursor_after(buf.rope(), &step, false, before, false);
                }
                self.step_open = false;
                self.restart_insert_here();
            }
            Key::WordLeft | Key::WordRight => {
                // As a cursor key: the undo step ends, a new insert starts where it lands.
                let doc = Doc::new(buf.rope());
                let rope = buf.rope();
                let at = doc.offset(self.cursor);
                let to = if key == Key::WordLeft { word_left(rope, at) } else { word_right(rope, at) };
                self.drop_ai(buf);
                let doc = Doc::new(buf.rope());
                self.cursor = doc.pos(to.min(buf.rope().len_chars()));
                self.step_open = false;
                self.restart_insert_here();
            }
            Key::Left | Key::Right | Key::Up | Key::Down | Key::Home | Key::End => {
                // Moving the cursor ends the undo step and the text `.` repeats starts over.
                let doc = Doc::new(buf.rope());
                let mut p = self.cursor;
                match key {
                    Key::Left => p.col = p.col.saturating_sub(1),
                    Key::Right => p.col = (p.col + 1).min(doc.len(p.line)),
                    Key::Up if p.line > 0 => {
                        p.line -= 1;
                        p.col = p.col.min(doc.len(p.line));
                    }
                    Key::Down if p.line < doc.last_line() => {
                        p.line += 1;
                        p.col = p.col.min(doc.len(p.line));
                    }
                    Key::Home => p.col = 0,
                    Key::End => p.col = doc.len(p.line),
                    _ => {}
                }
                self.drop_ai(buf);
                self.cursor = p;
                self.step_open = false;
                self.restart_insert_here();
            }
            _ => {}
        }
    }

    /// [`Vim::cursor_moved`]'s part: as a cursor key does.
    pub(super) fn restart_insert_here_host(&mut self) {
        self.restart_insert_here();
    }

    /// After a cursor key or Ctrl-Z in Insert mode: a new insert starts where the cursor is.
    fn restart_insert_here(&mut self) {
        let at = self.cursor;
        if let Some(ins) = &mut self.insert {
            ins.start = at;
            ins.keys.clear();
            ins.repeat = 1;
            ins.open_line = false;
        }
        // `.` would now repeat an `i` of what comes next.
        self.dot_building =
            Some(super::engine::Dot { reg: None, count: None, keys: vec![Key::Char('i')], visual: None });
    }

    fn shift_lines_keep(&mut self, buf: &mut dyn Buffer, line: usize, right: bool) {
        let saved = self.cursor;
        self.shift_lines(buf, line, line, right, 1);
        self.cursor = saved;
    }

    fn newline(&mut self, buf: &mut dyn Buffer) {
        let doc = Doc::new(buf.rope());
        let cur = self.cursor;
        let chars = doc.line_chars(cur.line);
        // Enter on a line holding only autoindent empties it first.
        // (the new line still gets the indent).
        if self.insert.as_ref().and_then(|i| i.ai_line) == Some(cur.line)
            && chars.iter().all(|c| is_blank(*c))
        {
            let (start, len) = (doc.line_start(cur.line), chars.len());
            let indent: String = chars.iter().collect();
            self.apply(buf, vec![Edit::new(start, len, format!("\n{indent}"))]);
            self.cursor = Pos::new(cur.line + 1, len);
            if let Some(ins) = &mut self.insert {
                ins.ai_line = Some(cur.line + 1);
            }
            return;
        }
        let indent: String = if self.options.autoindent {
            chars.iter().take_while(|c| is_blank(**c)).collect()
        } else {
            String::new()
        };
        // With autoindent the blanks after the cursor go (they would double the indent).
        let after: Vec<char> = chars[cur.col.min(chars.len())..].to_vec();
        let skip =
            if self.options.autoindent { after.iter().take_while(|c| is_blank(**c)).count() } else { 0 };
        let at = doc.offset(cur);
        let n = indent.chars().count();
        self.apply(buf, vec![Edit::new(at, skip, format!("\n{indent}"))]);
        self.cursor = Pos::new(cur.line + 1, n);
        if let Some(ins) = &mut self.insert {
            ins.ai_line = (n > 0).then_some(cur.line + 1);
        }
    }

    fn backspace(&mut self, buf: &mut dyn Buffer, replace: bool) {
        let doc = Doc::new(buf.rope());
        let cur = self.cursor;
        if replace {
            let restored = self.insert.as_mut().and_then(|i| i.replaced.pop());
            match restored {
                Some(Some(old)) if cur.col > 0 => {
                    let at = doc.offset(cur) - 1;
                    self.apply(buf, vec![Edit::new(at, 1, old.to_string())]);
                    self.cursor.col -= 1;
                }
                Some(None) if cur.col > 0 => {
                    let at = doc.offset(cur) - 1;
                    self.apply(buf, vec![Edit::new(at, 1, "")]);
                    self.cursor.col -= 1;
                }
                _ => {
                    // Before the replaced text: just move left.
                    if cur.col > 0 {
                        self.cursor.col -= 1;
                    } else if cur.line > 0 {
                        self.cursor = Pos::new(cur.line - 1, doc.len(cur.line - 1));
                    }
                }
            }
            return;
        }
        let at = doc.offset(cur);
        if at == 0 {
            return;
        }
        if cur.col == 0 {
            let prev = doc.len(cur.line - 1);
            self.apply(buf, vec![Edit::new(at - 1, 1, "")]);
            self.cursor = Pos::new(cur.line - 1, prev);
        } else {
            self.apply(buf, vec![Edit::new(at - 1, 1, "")]);
            self.cursor.col -= 1;
        }
        if let Some(ins) = &mut self.insert
            && (self.cursor.line < ins.start.line
                || (self.cursor.line == ins.start.line && self.cursor.col < ins.start.col))
        {
            ins.start = self.cursor;
        }
    }

    /// Ctrl-W: the word before the cursor (stopping once where typing began).
    fn delete_word_before(&mut self, buf: &mut dyn Buffer) {
        let doc = Doc::new(buf.rope());
        let cur = self.cursor;
        if cur.col == 0 {
            self.backspace(buf, false);
            return;
        }
        let chars = doc.line_chars(cur.line);
        let mut col = cur.col;
        while col > 0 && is_blank(chars[col - 1]) {
            col -= 1;
        }
        if col > 0 {
            let word = super::doc::is_word_char(chars[col - 1]);
            while col > 0 && !is_blank(chars[col - 1]) && super::doc::is_word_char(chars[col - 1]) == word {
                col -= 1;
            }
        }
        let start = self.insert.as_ref().map(|i| i.start).unwrap_or_default();
        if start.line == cur.line && start.col < cur.col && start.col > col {
            col = start.col;
        }
        let at = doc.line_start(cur.line) + col;
        self.apply(buf, vec![Edit::new(at, cur.col - col, "")]);
        self.cursor.col = col;
        if let Some(ins) = &mut self.insert
            && ins.start.line == cur.line
            && ins.start.col > col
        {
            ins.start.col = col;
        }
    }

    /// Ctrl-U: everything typed before the cursor on this line, then the rest of the line.
    fn delete_line_before(&mut self, buf: &mut dyn Buffer) {
        let doc = Doc::new(buf.rope());
        let cur = self.cursor;
        if cur.col == 0 {
            self.backspace(buf, false);
            return;
        }
        let start = self.insert.as_ref().map(|i| i.start).unwrap_or_default();
        let indent = doc.first_non_blank(cur.line);
        let col = if start.line == cur.line && start.col < cur.col {
            start.col
        } else if cur.col > indent {
            indent
        } else {
            0
        };
        let at = doc.line_start(cur.line) + col;
        self.apply(buf, vec![Edit::new(at, cur.col - col, "")]);
        self.cursor.col = col;
        if let Some(ins) = &mut self.insert
            && ins.start.line == cur.line
            && ins.start.col > col
        {
            ins.start.col = col;
        }
    }

    /// Esc: the count repeats, the block insert spreads, the cursor steps back.
    fn end_insert(&mut self, buf: &mut dyn Buffer) {
        let Some(ins) = self.insert.clone() else {
            self.state = State::Normal;
            return;
        };
        let typed: Vec<Key> = ins.keys.iter().copied().filter(|k| *k != Key::Esc).collect();
        if ins.repeat > 1 && !typed.is_empty() {
            let replace = self.state == State::Replace;
            for _ in 1..ins.repeat {
                if ins.open_line {
                    self.drop_ai(buf);
                    self.open_line(buf, false);
                }
                for &k in &typed {
                    // Keys replayed here are not recorded again.
                    let saved = self.dot_building.take();
                    if let Some(i) = &mut self.insert {
                        i.repeat = 1;
                    }
                    if replace {
                        self.state = State::Replace;
                    }
                    self.insert_key_raw(buf, k);
                    self.dot_building = saved;
                }
            }
        }
        if let Some((from, to, col, append, _)) = ins.block {
            // Visual-block I / A / c: the text typed on the first line goes on every line.
            let text: String =
                typed.iter().filter_map(|k| if let Key::Char(c) = k { Some(*c) } else { None }).collect();
            if !text.is_empty()
                && !typed.iter().any(|k| matches!(k, Key::Enter | Key::Backspace))
                && to >= from
            {
                let doc = Doc::new(buf.rope());
                let mut edits = Vec::new();
                for l in (from..=to).rev() {
                    let len = doc.len(l);
                    let c = if col == usize::MAX { len } else { col };
                    if !append && len < c {
                        continue;
                    }
                    let pad = if c > len { " ".repeat(c - len) } else { String::new() };
                    edits.push(Edit::new(doc.line_start(l) + c.min(len), 0, format!("{pad}{text}")));
                }
                let saved = self.cursor;
                self.apply(buf, edits);
                self.cursor = saved;
            }
        }
        self.drop_ai(buf);
        // The text inserted, for `".` and Ctrl-R .
        let inserted: String = typed
            .iter()
            .filter_map(|k| match k {
                Key::Char(c) => Some(*c),
                Key::Enter => Some('\n'),
                _ => None,
            })
            .collect();
        self.regs.inserted = Some(inserted);
        self.marks.insert('^', self.cursor);
        self.marks.insert('.', ins.start);
        self.state = State::Normal;
        self.insert = None;
        if self.cursor.col > 0 {
            self.cursor.col -= 1;
        }
        if let Some((from, _, _, _, left)) = ins.block {
            // After a block insert the cursor is at the block's top left.
            self.cursor = Pos::new(from.saturating_sub(1), left);
        }
        let doc = Doc::new(buf.rope());
        self.clamp_cursor(&doc);
        self.curswant = self.cursor.col;
        self.finish_dot();
    }

    /// A key in Insert mode without recording it (the count repeat of an insert).
    fn insert_key_raw(&mut self, buf: &mut dyn Buffer, key: Key) {
        let saved_keys = self.insert.as_ref().map(|i| i.keys.clone());
        self.insert_key(buf, key);
        if let (Some(ins), Some(k)) = (&mut self.insert, saved_keys) {
            ins.keys = k;
        }
    }

    // ------------------------------------------------------------------ command line

    pub(super) fn open_cmdline(&mut self, kind: char, prefix: Option<Cmd>, from_visual: bool) {
        self.state = State::CmdLine;
        self.cmdline = Some(CmdLine {
            kind,
            text: if from_visual { "'<,'>".into() } else { String::new() },
            prefix,
            ctrl_r: false,
            history_at: None,
            at: if from_visual { 5 } else { 0 },
        });
    }

    pub(super) fn cmdline_key(&mut self, buf: &mut dyn Buffer, key: Key) {
        let Some(mut line) = self.cmdline.take() else {
            self.state = State::Normal;
            return;
        };
        if line.ctrl_r {
            line.ctrl_r = false;
            match key {
                Key::Ctrl('w') => {
                    let doc = Doc::new(buf.rope());
                    let chars = doc.line_chars(self.cursor.line);
                    let mut a = self.cursor.col.min(chars.len());
                    let mut b = a;
                    while a > 0 && super::doc::is_word_char(chars[a - 1]) {
                        a -= 1;
                    }
                    while b < chars.len() && super::doc::is_word_char(chars[b]) {
                        b += 1;
                    }
                    let word: String = chars[a..b].iter().collect();
                    insert_at(&mut line, &word);
                }
                Key::Char(name) => {
                    if let Some(r) = self.regs.get(if name == '"' { None } else { Some(name) }) {
                        let text = r.text.trim_end_matches('\n').to_owned();
                        insert_at(&mut line, &text);
                    }
                }
                _ => {}
            }
            self.cmdline = Some(line);
            return;
        }
        match key {
            Key::Esc | Key::Ctrl('c') => {
                self.state = State::Normal;
                self.cancel_dot();
            }
            Key::Enter => {
                self.state = State::Normal;
                let text = line.text.clone();
                if !text.is_empty() {
                    let h = self.history.entry(line.kind).or_default();
                    h.retain(|t| *t != text);
                    h.push(text.clone());
                }
                self.finish_cmdline(buf, line.kind, text, line.prefix);
                if self.state == State::Normal {
                    let doc = Doc::new(buf.rope());
                    self.clamp_cursor(&doc);
                }
            }
            Key::Backspace => {
                if line.text.is_empty() {
                    self.state = State::Normal;
                    self.cancel_dot();
                    return;
                }
                let mut t: Vec<char> = line.text.chars().collect();
                let at = line.at.min(t.len());
                if at > 0 {
                    t.remove(at - 1);
                    line.at = at - 1;
                }
                line.text = t.into_iter().collect();
                self.cmdline = Some(line);
            }
            Key::Ctrl('u') => {
                // vim: everything before the cursor.
                let t: Vec<char> = line.text.chars().collect();
                let at = line.at.min(t.len());
                line.text = t[at..].iter().collect();
                line.at = 0;
                self.cmdline = Some(line);
            }
            Key::Ctrl('w') => {
                let t: Vec<char> = line.text.chars().collect();
                let end = line.at.min(t.len());
                let mut i = end;
                while i > 0 && t[i - 1] == ' ' {
                    i -= 1;
                }
                let word = i > 0 && super::doc::is_word_char(t[i - 1]);
                while i > 0 && t[i - 1] != ' ' && super::doc::is_word_char(t[i - 1]) == word {
                    i -= 1;
                }
                line.text = t[..i].iter().chain(&t[end..]).collect();
                line.at = i;
                self.cmdline = Some(line);
            }
            Key::Left | Key::Right | Key::Home | Key::End | Key::WordLeft | Key::WordRight => {
                let t: Vec<char> = line.text.chars().collect();
                let at = line.at.min(t.len());
                line.at = match key {
                    Key::Left => at.saturating_sub(1),
                    Key::Right => (at + 1).min(t.len()),
                    Key::Home => 0,
                    Key::End => t.len(),
                    Key::WordLeft => word_left_in(&t, at),
                    _ => word_right_in(&t, at),
                };
                self.cmdline = Some(line);
            }
            Key::Ctrl('r') => {
                line.ctrl_r = true;
                self.cmdline = Some(line);
            }
            Key::Up | Key::Down => {
                let h = self.history.get(&line.kind).cloned().unwrap_or_default();
                if !h.is_empty() {
                    let at = match (line.history_at, key) {
                        (None, Key::Up) => Some(h.len() - 1),
                        (Some(i), Key::Up) => Some(i.saturating_sub(1)),
                        (Some(i), _) if i + 1 < h.len() => Some(i + 1),
                        _ => None,
                    };
                    line.history_at = at;
                    line.text = at.map(|i| h[i].clone()).unwrap_or_default();
                    line.at = line.text.chars().count();
                }
                self.cmdline = Some(line);
            }
            Key::Char(c) => {
                insert_at(&mut line, &c.to_string());
                self.cmdline = Some(line);
            }
            Key::Tab => {
                insert_at(&mut line, "\t");
                self.cmdline = Some(line);
            }
            _ => self.cmdline = Some(line),
        }
    }

    fn finish_cmdline(&mut self, buf: &mut dyn Buffer, kind: char, text: String, prefix: Option<Cmd>) {
        if kind == ':' {
            self.regs.command = Some(text.clone());
            self.run_ex(buf, &text);
            return;
        }
        // A search: `/pat` (the trailing `/` and an offset are dropped), empty = last pattern.
        let mut pattern = text.clone();
        if let Some(i) = unescaped_delim(&pattern, kind) {
            pattern.truncate(i);
        }
        let forward = kind == '/';
        let Some(mut cmd) = prefix else { return };
        cmd.keys.extend(text.chars().map(Key::Char));
        cmd.keys.push(Key::Enter);
        let m = Motion::Search { pattern, forward };
        match &mut cmd.action {
            super::parse::Action::Move(mm) => *mm = m,
            super::parse::Action::Operate { target, .. } => *target = super::parse::Target::Motion(m),
            _ => {}
        }
        self.run_from_cmdline(buf, cmd);
    }

    fn run_from_cmdline(&mut self, buf: &mut dyn Buffer, cmd: Cmd) {
        // A search opened from Visual mode keeps the selection.
        match cmd.action.clone() {
            super::parse::Action::Move(m) => {
                let doc = Doc::new(buf.rope());
                let visual = matches!(self.state, State::Visual(_));
                match self.eval_motion_in(&doc, &m, cmd.count, false, visual) {
                    Some(r) => {
                        self.set_pcmark();
                        self.cursor = r.pos;
                        self.clamp_cursor(&doc);
                        self.curswant = self.cursor.col;
                    }
                    None => self.fail(),
                }
            }
            super::parse::Action::Operate { op, force, target } => {
                self.start_dot(&cmd);
                self.operator(buf, op, force, &target, cmd.reg, cmd.count);
            }
            _ => {}
        }
    }

    // ------------------------------------------------------------------ ex commands

    /// Runs one `:` line.
    pub(super) fn run_ex(&mut self, buf: &mut dyn Buffer, text: &str) {
        let cmd = match ex::parse(text) {
            Ok(c) => c,
            Err(_) => {
                self.message(format!("E492: Not an editor command: {text}"));
                self.fail();
                return;
            }
        };
        let doc = Doc::new(buf.rope());
        let range = match self.resolve_range(&doc, &cmd.range) {
            Ok(r) => r,
            Err(e) => {
                self.message(e);
                self.fail();
                return;
            }
        };
        let cur_line = self.cursor.line;
        let (l1, l2) = range.unwrap_or((cur_line, cur_line));
        if cmd.name.is_empty() {
            // `:12`, `:'a`, `:$`: go to the (last) line.
            if let Some((_, l)) = range {
                self.set_pcmark();
                let l = l.min(doc.last_line());
                self.cursor = Pos::new(l, first_non_blank_fix(&doc, l));
                self.curswant = self.cursor.col;
            }
            return;
        }
        if cmd.is("substitute", 1) || cmd.name == "&" || cmd.name == "&&" || cmd.name == "~" {
            let args = if cmd.name == "&&" { format!("&{}", cmd.args) } else { cmd.args.clone() };
            let use_last_pattern = cmd.name == "~";
            self.substitute(buf, l1, l2, &args, use_last_pattern);
            return;
        }
        let count_arg = |args: &str| -> (Option<char>, Option<usize>) {
            let mut it = args.trim();
            let mut reg = None;
            if let Some(c) = it.chars().next()
                && !c.is_ascii_digit()
            {
                reg = Some(c);
                it = it[c.len_utf8()..].trim();
            }
            (reg, it.parse().ok())
        };
        let span = |l1: usize, l2: usize, count: Option<usize>| -> (usize, usize) {
            match count {
                Some(n) => (l2, (l2 + n.max(1) - 1).min(doc.last_line())),
                None => (l1, l2),
            }
        };
        if cmd.is("delete", 1) {
            let (reg, count) = count_arg(&cmd.args);
            let (a, b) = span(l1, l2, count);
            let r = Region { start: Pos::new(a, 0), end: Pos::new(b, 0), shape: Shape::Line, visual: false };
            self.delete_region(buf, reg, r, false, false);
        } else if cmd.is("yank", 1) {
            let (reg, count) = count_arg(&cmd.args);
            let (a, b) = span(l1, l2, count);
            let saved = self.cursor;
            let r = Region { start: Pos::new(a, 0), end: Pos::new(b, 0), shape: Shape::Line, visual: false };
            self.yank_region(buf, reg, r);
            self.cursor = saved;
        } else if cmd.is("join", 1) {
            let (_, count) = count_arg(&cmd.args);
            let (a, b) = match count {
                Some(n) => (l2, l2 + n.max(1) - 1),
                None if range.is_some_and(|(x, y)| x != y) => (l1, l2),
                None => (l1, l1 + 1),
            };
            if b > doc.last_line() || a == b {
                if a == b {
                    return;
                }
                self.fail();
                return;
            }
            self.join_lines(buf, a, b - a + 1, !cmd.bang);
            let doc = Doc::new(buf.rope());
            self.cursor = Pos::new(a, first_non_blank_fix(&doc, a));
            self.curswant = self.cursor.col;
        } else if cmd.name.starts_with('>') || cmd.name.starts_with('<') {
            let amount = cmd.name.len();
            let (_, count) = count_arg(&cmd.args);
            let (a, b) = span(l1, l2, count);
            self.shift_lines(buf, a, b, cmd.name.starts_with('>'), amount);
            self.cursor = Pos::new(b, first_non_blank_fix(&Doc::new(buf.rope()), b));
        } else if cmd.is("move", 1) || cmd.is("copy", 2) || cmd.name == "t" {
            let target = match ex::parse(&cmd.args).ok().map(|c| self.resolve_range(&doc, &c.range)) {
                _ if cmd.args.trim() == "0" => None,
                Some(Ok(Some((_, t)))) => Some(t),
                _ => {
                    self.message("E14: Invalid address");
                    self.fail();
                    return;
                }
            };
            self.move_copy(buf, l1, l2, target, cmd.is("move", 1));
        } else if cmd.is("nohlsearch", 3) {
            self.effects.push(Effect::Highlight(false));
        } else if cmd.is("undo", 1) {
            self.replay(buf, &[Key::Char('u')], false);
        } else if cmd.is("redo", 3) {
            self.replay(buf, &[Key::Ctrl('r')], false);
        } else if cmd.is("normal", 4) {
            let keys = super::key::parse_keys(&cmd.args);
            let lines = if range.is_some() { (l1..=l2).collect::<Vec<_>>() } else { vec![self.cursor.line] };
            for l in lines {
                if range.is_some() {
                    self.cursor = Pos::new(l, 0);
                }
                self.replay(buf, &keys, true);
                if self.insert.is_some() {
                    self.replay(buf, &[Key::Esc], false);
                }
                if matches!(self.state, State::Visual(_) | State::CmdLine) {
                    self.state = State::Normal;
                    self.cmdline = None;
                }
            }
        } else if cmd.is("refine", 3) {
            self.effects.push(Effect::App(super::parse::AppKey::Refine));
        } else {
            self.effects.push(Effect::Ex(ExCommand { ..cmd }));
        }
    }

    fn move_copy(&mut self, buf: &mut dyn Buffer, l1: usize, l2: usize, target: Option<usize>, mv: bool) {
        let doc = Doc::new(buf.rope());
        if mv
            && let Some(t) = target
            && t >= l1
            && t < l2
        {
            self.message("E134: Cannot move a range of lines into itself");
            self.fail();
            return;
        }
        let mut text = String::new();
        for l in l1..=l2 {
            text.push_str(&doc.line(l));
            text.push('\n');
        }
        let n = l2 - l1 + 1;
        // Insert below `target` (`None`: above the first line).
        let insert_at = |doc: &Doc, t: Option<usize>, text: &str| -> Edit {
            match t {
                None => Edit::new(0, 0, text.to_string()),
                Some(t) if t < doc.last_line() => Edit::new(doc.line_start(t + 1), 0, text.to_string()),
                Some(_) => Edit::new(doc.rope().len_chars(), 0, format!("\n{}", text.trim_end_matches('\n'))),
            }
        };
        if mv {
            let after_removal = |t: Option<usize>| t.map(|t| if t > l2 { t - n } else { t });
            let r =
                Region { start: Pos::new(l1, 0), end: Pos::new(l2, 0), shape: Shape::Line, visual: false };
            let saved = self.regs.peek('"');
            let _ = saved;
            self.delete_lines_silent(buf, r);
            let doc = Doc::new(buf.rope());
            let t = after_removal(target);
            let e = insert_at(&doc, t, &text);
            self.apply(buf, vec![e]);
            let last = t.map_or(0, |t| t + 1) + n - 1;
            let doc = Doc::new(buf.rope());
            self.cursor =
                Pos::new(last.min(doc.last_line()), first_non_blank_fix(&doc, last.min(doc.last_line())));
        } else {
            let e = insert_at(&doc, target, &text);
            self.apply(buf, vec![e]);
            let last = target.map_or(0, |t| t + 1) + n - 1;
            let doc = Doc::new(buf.rope());
            self.cursor =
                Pos::new(last.min(doc.last_line()), first_non_blank_fix(&doc, last.min(doc.last_line())));
        }
        self.curswant = self.cursor.col;
    }

    fn delete_lines_silent(&mut self, buf: &mut dyn Buffer, r: Region) {
        let doc = Doc::new(buf.rope());
        let (l1, l2) = (r.start.line, r.end.line);
        let total = buf.rope().len_chars();
        let (from, to) = if l2 < doc.last_line() {
            (doc.line_start(l1), doc.line_start(l2 + 1))
        } else if l1 > 0 {
            (doc.line_start(l1) - 1, total)
        } else {
            (0, total)
        };
        self.apply(buf, vec![Edit::new(from, to - from, "")]);
    }

    /// The lines a range names, 0-based; `None` without a range.
    fn resolve_range(&mut self, doc: &Doc, range: &Range) -> Result<Option<(usize, usize)>, String> {
        let last = doc.last_line();
        let one = |v: &mut Vim, a: &Address, base_line: usize| -> Result<usize, String> {
            let line: i64 = match &a.base {
                None => base_line as i64,
                Some(Base::Current) => base_line as i64,
                Some(Base::Last) => last as i64,
                Some(Base::Number(0)) => -1,
                Some(Base::Number(n)) => *n as i64 - 1,
                Some(Base::Mark(m)) => {
                    v.get_mark(doc, *m).ok_or_else(|| "E20: Mark not set".to_string())?.line as i64
                }
                Some(Base::Search { pattern, forward }) => {
                    let pattern = if pattern.is_empty() {
                        v.regs.search.clone().ok_or("E35: No previous regular expression")?
                    } else {
                        pattern.clone()
                    };
                    v.regs.search = Some(pattern.clone());
                    let from = if *forward {
                        Pos::new(base_line, doc.len(base_line))
                    } else {
                        Pos::new(base_line, 0)
                    };
                    let p = v
                        .search_from(doc, &pattern, from, *forward, 1, true)
                        .ok_or_else(|| format!("E486: Pattern not found: {pattern}"))?;
                    p.line as i64
                }
            };
            let line = line + a.offset;
            if line < -1 || line > last as i64 {
                return Err("E16: Invalid range".into());
            }
            Ok(line.max(0) as usize)
        };
        let cur = self.cursor.line;
        Ok(match range {
            Range::None => None,
            Range::Whole => Some((0, last)),
            Range::One(a) => {
                let l = one(self, a, cur)?;
                Some((l, l))
            }
            Range::Two(a, b, semi) => {
                let x = one(self, a, cur)?;
                let y = one(self, b, if *semi { x } else { cur })?;
                if x > y { Some((y, x)) } else { Some((x, y)) }
            }
        })
    }

    /// `:s/pat/rep/flags count`. One undo step; the cursor ends on the last line changed.
    fn substitute(&mut self, buf: &mut dyn Buffer, l1: usize, l2: usize, args: &str, last_pattern: bool) {
        let sub = ex::parse_substitute(args);
        let (pattern, replacement, global) = match (&sub.pattern, &self.last_sub) {
            (Some(p), _) => {
                let p = if p.is_empty() || last_pattern {
                    self.regs.search.clone().unwrap_or_default()
                } else {
                    p.clone()
                };
                let mut rep = sub.replacement.clone().unwrap_or_default();
                if rep == "~" || rep.contains('~') {
                    let prev = self.last_sub.as_ref().map(|s| s.1.clone()).unwrap_or_default();
                    rep = replace_tilde(&rep, &prev);
                }
                (p, rep, sub.global)
            }
            (None, Some((p, r, g))) => {
                let p = if last_pattern {
                    self.regs.search.clone().unwrap_or_else(|| p.clone())
                } else {
                    p.clone()
                };
                (p, r.clone(), if sub.keep_flags { *g ^ sub.global } else { sub.global })
            }
            (None, None) => {
                self.message("E35: No previous regular expression");
                self.fail();
                return;
            }
        };
        if pattern.is_empty() {
            self.message("E35: No previous regular expression");
            self.fail();
            return;
        }
        self.last_sub = Some((pattern.clone(), replacement.clone(), global));
        self.regs.search = Some(pattern.clone());
        let doc = Doc::new(buf.rope());
        let (l1, l2) = match sub.count {
            Some(n) => (l2, (l2 + n.max(1) - 1).min(doc.last_line())),
            None => (l1, l2),
        };
        let ignore = sub.ignore_case.unwrap_or(self.options.ignorecase);
        let Some(pat) =
            search::compile(&pattern, ignore, self.options.smartcase && sub.ignore_case.is_none(), true)
        else {
            self.message(format!("E486: Pattern not found: {pattern}"));
            self.fail();
            return;
        };
        let mut edits = Vec::new();
        let mut last_changed = None;
        let mut count = 0;
        for l in (l1..=l2).rev() {
            let line = doc.line(l);
            let mut out = String::new();
            let mut last = 0;
            let mut changed = false;
            for caps in pat.regex.captures_iter(&line) {
                let m = caps.get(0).expect("match");
                out.push_str(&line[last..m.start()]);
                out.push_str(&search::expand_replacement(&replacement, &caps));
                last = m.end();
                changed = true;
                count += 1;
                if !global {
                    break;
                }
            }
            if !changed {
                continue;
            }
            out.push_str(&line[last..]);
            if last_changed.is_none() {
                last_changed = Some(l);
            }
            if !sub.count_only {
                edits.push(Edit::new(doc.line_start(l), doc.len(l), out));
            }
        }
        let Some(mut last_line) = last_changed else {
            if !sub.no_error {
                self.message(format!("E486: Pattern not found: {pattern}"));
                self.fail();
            }
            return;
        };
        if sub.count_only {
            self.message(format!("{count} match{} on lines", if count == 1 { "" } else { "es" }));
            return;
        }
        // Replacements with line breaks push the last changed line down.
        let added: usize = edits.iter().map(|e| e.insert.matches('\n').count()).sum();
        last_line += added;
        self.cursor = Pos::new(l1, 0);
        self.apply(buf, edits);
        let doc = Doc::new(buf.rope());
        let last_line = last_line.min(doc.last_line());
        self.cursor = Pos::new(last_line, first_non_blank_fix(&doc, last_line));
        self.curswant = self.cursor.col;
        self.effects.push(Effect::Highlight(true));
    }
}

fn replace_tilde(rep: &str, prev: &str) -> String {
    let mut out = String::new();
    let mut chars = rep.chars().peekable();
    while let Some(c) = chars.next() {
        if c == '\\' {
            out.push(c);
            if let Some(n) = chars.next() {
                out.push(n);
            }
        } else if c == '~' {
            out.push_str(prev);
        } else {
            out.push(c);
        }
    }
    out
}

/// Where a search line's pattern ends (`/pat/e`): the first unescaped delimiter.
fn unescaped_delim(text: &str, delim: char) -> Option<usize> {
    let mut escaped = false;
    for (i, c) in text.char_indices() {
        if escaped {
            escaped = false;
            continue;
        }
        if c == '\\' {
            escaped = true;
        } else if c == delim {
            return Some(i);
        }
    }
    None
}

#[allow(dead_code)]
fn reg_text(r: &Register) -> &str {
    let _ = RegKind::Char;
    &r.text
}

/// macOS's Option+←: back over anything that is not a word char (spaces, punctuation, line
/// breaks), then over the word before it, landing on its first char.
pub(super) fn word_left_in(chars: &[char], at: usize) -> usize {
    let mut i = at.min(chars.len());
    while i > 0 && !super::doc::is_word_char(chars[i - 1]) {
        i -= 1;
    }
    while i > 0 && super::doc::is_word_char(chars[i - 1]) {
        i -= 1;
    }
    i
}

/// macOS's Option+→: over anything that is not a word char, then to the end of the word.
pub(super) fn word_right_in(chars: &[char], at: usize) -> usize {
    let mut i = at.min(chars.len());
    while i < chars.len() && !super::doc::is_word_char(chars[i]) {
        i += 1;
    }
    while i < chars.len() && super::doc::is_word_char(chars[i]) {
        i += 1;
    }
    i
}

/// [`word_left_in`] over the buffer, in chars; it looks at most a few lines back.
fn word_left(rope: &ropey::Rope, at: usize) -> usize {
    let from = rope.line_to_char(rope.char_to_line(at).saturating_sub(4));
    let chars: Vec<char> = rope.slice(from..at).chars().collect();
    from + word_left_in(&chars, chars.len())
}

/// [`word_right_in`] over the buffer, in chars; it looks at most a few lines ahead.
fn word_right(rope: &ropey::Rope, at: usize) -> usize {
    let line = (rope.char_to_line(at) + 5).min(rope.len_lines());
    let to = if line >= rope.len_lines() { rope.len_chars() } else { rope.line_to_char(line) };
    let chars: Vec<char> = rope.slice(at..to).chars().collect();
    at + word_right_in(&chars, 0)
}

/// Types `text` at the command line's cursor.
fn insert_at(line: &mut CmdLine, text: &str) {
    let mut t: Vec<char> = line.text.chars().collect();
    let at = line.at.min(t.len());
    let typed: Vec<char> = text.chars().collect();
    let n = typed.len();
    t.splice(at..at, typed);
    line.text = t.into_iter().collect();
    line.at = at + n;
}
