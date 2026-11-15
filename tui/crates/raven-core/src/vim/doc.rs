//! The buffer as vim walks it: lines of chars, a position past the last char of a line (where vim
//! reads a NUL), and the `inc` / `dec` / `cls` primitives every motion is written in. The motion
//! and text-object code follows vim's own (`textobject.c`, `search.c`, `normal.c`) so that the
//! golden against real vim can hold it, corner cases included.

use ropey::{Rope, RopeSlice};

/// A position: line and column, both 0-based, in chars. `col == len` is the NUL past the end.
#[derive(Clone, Copy, Debug, PartialEq, Eq, PartialOrd, Ord, Default, Hash)]
pub struct Pos {
    pub line: usize,
    pub col: usize,
}

impl Pos {
    pub const fn new(line: usize, col: usize) -> Self {
        Self { line, col }
    }
}

/// Stands for vim's NUL: the char at the end of a line.
pub const NUL: char = '\0';

#[derive(Clone, Copy)]
pub struct Doc<'a> {
    rope: &'a Rope,
}

impl<'a> Doc<'a> {
    pub fn new(rope: &'a Rope) -> Self {
        Self { rope }
    }

    pub fn rope(&self) -> &'a Rope {
        self.rope
    }

    /// Lines, as vim counts them: a text ending in `\n` has an empty last line.
    pub fn lines(&self) -> usize {
        self.rope.len_lines()
    }

    pub fn last_line(&self) -> usize {
        self.lines() - 1
    }

    fn slice(&self, line: usize) -> RopeSlice<'a> {
        let s = self.rope.line(line);
        let n = s.len_chars();
        if n > 0 && s.char(n - 1) == '\n' { s.slice(..n - 1) } else { s }
    }

    /// Chars in the line, without its line break.
    pub fn len(&self, line: usize) -> usize {
        self.slice(line).len_chars()
    }

    pub fn is_empty_line(&self, line: usize) -> bool {
        self.len(line) == 0
    }

    pub fn line(&self, line: usize) -> String {
        self.slice(line).to_string()
    }

    pub fn line_chars(&self, line: usize) -> Vec<char> {
        self.slice(line).chars().collect()
    }

    /// The char at `p`, or [`NUL`] at or past the end of its line.
    pub fn ch(&self, p: Pos) -> char {
        let s = self.slice(p.line);
        if p.col < s.len_chars() { s.char(p.col) } else { NUL }
    }

    pub fn line_start(&self, line: usize) -> usize {
        self.rope.line_to_char(line)
    }

    pub fn offset(&self, p: Pos) -> usize {
        self.line_start(p.line) + p.col.min(self.len(p.line))
    }

    pub fn pos(&self, offset: usize) -> Pos {
        let offset = offset.min(self.rope.len_chars());
        let line = self.rope.char_to_line(offset);
        Pos::new(line, offset - self.line_start(line))
    }

    /// The offset just past the line's break (or the end of the text on the last line).
    pub fn line_end_with_break(&self, line: usize) -> usize {
        if line + 1 < self.lines() { self.line_start(line + 1) } else { self.rope.len_chars() }
    }

    pub fn text(&self, from: usize, to: usize) -> String {
        self.rope.slice(from..to).to_string()
    }

    /// The column of the first non-blank (or the end of a blank line).
    pub fn first_non_blank(&self, line: usize) -> usize {
        self.slice(line).chars().take_while(|c| *c == ' ' || *c == '\t').count()
    }

    /// The last column a normal-mode cursor may sit on.
    pub fn max_col(&self, line: usize) -> usize {
        self.len(line).saturating_sub(1)
    }

    /// The line holds only blanks (vim's `linewhite`).
    pub fn is_white(&self, line: usize) -> bool {
        self.slice(line).chars().all(|c| c == ' ' || c == '\t')
    }

    /// Vim's `inc`: 0 within the line, 2 onto the NUL at its end, 1 onto the next line, -1 at the
    /// end of the buffer.
    pub fn inc(&self, p: &mut Pos) -> i32 {
        let len = self.len(p.line);
        if p.col < len {
            p.col += 1;
            return if p.col < len { 0 } else { 2 };
        }
        if p.line < self.last_line() {
            p.line += 1;
            p.col = 0;
            return 1;
        }
        -1
    }

    /// `inc` that skips the NUL at the end of a non-empty line.
    pub fn incl(&self, p: &mut Pos) -> i32 {
        let r = self.inc(p);
        if r >= 1 && p.col > 0 { self.inc(p) } else { r }
    }

    /// Vim's `dec`: 0 within the line, 1 onto the previous line (its NUL), -1 at the start.
    pub fn dec(&self, p: &mut Pos) -> i32 {
        if p.col > 0 {
            let len = self.len(p.line);
            p.col = p.col.min(len) - 1;
            return 0;
        }
        if p.line > 0 {
            p.line -= 1;
            p.col = self.len(p.line);
            return 1;
        }
        -1
    }

    /// `dec` that skips the NUL at the end of a non-empty line.
    pub fn decl(&self, p: &mut Pos) -> i32 {
        let r = self.dec(p);
        if r == 1 && p.col > 0 { self.dec(p) } else { r }
    }

    /// Vim's `cls`: 0 blank, 1 punctuation, 2 and up word characters (one class per script for
    /// the ideographic ones, 3 for emoji). For `W` / `B` / `E` every non-blank is 1.
    pub fn cls(&self, p: Pos, bigword: bool) -> u32 {
        let class = char_class(self.ch(p));
        if class != 0 && bigword { 1 } else { class }
    }
}

/// Vim's default `iskeyword` (`@,48-57,_,192-255`).
pub fn is_word_char(c: char) -> bool {
    c.is_ascii_alphanumeric() || c == '_' || (('\u{c0}'..='\u{ff}').contains(&c)) || (c as u32 >= 0x100 && char_class(c) >= 2)
}

pub fn is_blank(c: char) -> bool {
    c == ' ' || c == '\t'
}

/// `utf_class` of vim's `mbyte.c` for the ranges that matter in notes.
pub fn char_class(c: char) -> u32 {
    let u = c as u32;
    if u < 0x100 {
        if c == ' ' || c == '\t' || c == NUL || u == 0xa0 {
            return 0;
        }
        if c.is_ascii_alphanumeric() || c == '_' || u >= 0xc0 {
            return 2;
        }
        return 1;
    }
    if (0x1f300..=0x1faff).contains(&u) || (0x2600..=0x27bf).contains(&u) {
        return 3;
    }
    const CLASSES: &[(u32, u32, u32)] = &[
        (0x037e, 0x037e, 1),
        (0x0387, 0x0387, 1),
        (0x055a, 0x055f, 1),
        (0x0589, 0x0589, 1),
        (0x05be, 0x05be, 1),
        (0x05c0, 0x05c0, 1),
        (0x05c3, 0x05c3, 1),
        (0x05f3, 0x05f4, 1),
        (0x060c, 0x060c, 1),
        (0x061b, 0x061b, 1),
        (0x061f, 0x061f, 1),
        (0x066a, 0x066d, 1),
        (0x06d4, 0x06d4, 1),
        (0x0700, 0x070d, 1),
        (0x0964, 0x0965, 1),
        (0x0970, 0x0970, 1),
        (0x1680, 0x1680, 0),
        (0x2000, 0x200b, 0),
        (0x200c, 0x2027, 1),
        (0x2028, 0x2029, 0),
        (0x202a, 0x202e, 1),
        (0x202f, 0x202f, 0),
        (0x2030, 0x205e, 1),
        (0x205f, 0x205f, 0),
        (0x2060, 0x206f, 1),
        (0x2070, 0x207f, 0x2070),
        (0x2080, 0x2094, 0x2080),
        (0x20a0, 0x27ff, 1),
        (0x2800, 0x28ff, 0x2800),
        (0x2900, 0x2998, 1),
        (0x29d8, 0x29db, 1),
        (0x29fc, 0x29fd, 1),
        (0x2e00, 0x2e7f, 1),
        (0x3000, 0x3000, 0),
        (0x3001, 0x3020, 1),
        (0x3030, 0x3030, 1),
        (0x303d, 0x303d, 1),
        (0x3040, 0x309f, 0x3040),
        (0x30a0, 0x30ff, 0x30a0),
        (0x3300, 0x9fff, 0x4e00),
        (0xac00, 0xd7a3, 0xac00),
        (0xf900, 0xfaff, 0x4e00),
        (0xfd3e, 0xfd3f, 1),
        (0xfe30, 0xfe6b, 1),
        (0xff00, 0xff0f, 1),
        (0xff1a, 0xff20, 1),
        (0xff3b, 0xff40, 1),
        (0xff5b, 0xff65, 1),
        (0x1d000, 0x1d24f, 1),
        (0x1d400, 0x1d7ff, 1),
        (0x1f000, 0x1f2ff, 1),
        (0x20000, 0x2fa1f, 0x4e00),
    ];
    match CLASSES.binary_search_by(|(first, last, _)| {
        if *last < u {
            std::cmp::Ordering::Less
        } else if *first > u {
            std::cmp::Ordering::Greater
        } else {
            std::cmp::Ordering::Equal
        }
    }) {
        Ok(i) => CLASSES[i].2,
        Err(_) => 2,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn inc_and_dec_walk_like_vim() {
        let rope = Rope::from_str("ab\n\nc");
        let doc = Doc::new(&rope);
        let mut p = Pos::new(0, 0);
        assert_eq!(doc.inc(&mut p), 0);
        assert_eq!(doc.inc(&mut p), 2);
        assert_eq!(p, Pos::new(0, 2));
        assert_eq!(doc.inc(&mut p), 1);
        assert_eq!(p, Pos::new(1, 0));
        assert_eq!(doc.inc(&mut p), 1);
        assert_eq!(doc.inc(&mut p), 2);
        assert_eq!(doc.inc(&mut p), -1);
        let mut p = Pos::new(2, 0);
        assert_eq!(doc.dec(&mut p), 1);
        assert_eq!(p, Pos::new(1, 0));
        assert_eq!(doc.decl(&mut p), 0);
        assert_eq!(p, Pos::new(0, 1));
        let mut p = Pos::new(1, 0);
        assert_eq!(doc.incl(&mut p), 1);
        assert_eq!(p, Pos::new(2, 0));
    }

    #[test]
    fn classes() {
        assert_eq!(char_class('a'), 2);
        assert_eq!(char_class('-'), 1);
        assert_eq!(char_class(' '), 0);
        assert_eq!(char_class('é'), 2);
        assert_eq!(char_class('日'), 0x4e00);
        assert_eq!(char_class('—'), 1);
        assert!(is_word_char('ü'));
        assert!(!is_word_char('.'));
    }
}
