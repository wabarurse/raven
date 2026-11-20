//! Cursor motions. Word, sentence and paragraph motions follow vim's `textobject.c` step for step
//! (`fwd_word`, `bck_word`, `end_word`, `bckend_word`, `findsent`, `findpar`), `%` its
//! `findmatchlimit` for brackets; the golden holds them to the real thing.

use super::doc::{Doc, NUL, Pos, is_blank};

/// Whether a motion takes its last char along when an operator uses it (`:help inclusive`).
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum MotionKind {
    Exclusive,
    Inclusive,
    Linewise,
}

/// `fwd_word`: `count` words forward. With `eol` (an operator is pending) the last word stops at
/// the end of its line. `false` when the cursor started at the end of the buffer.
pub fn fwd_word(doc: &Doc, cur: &mut Pos, count: usize, big: bool, eol: bool) -> bool {
    let mut count = count as i64;
    while {
        count -= 1;
        count >= 0
    } {
        let sclass = doc.cls(*cur, big);
        let last_line = cur.line == doc.last_line();
        let mut i = doc.inc(cur);
        if i == -1 || (i >= 1 && last_line) {
            return false;
        }
        if i >= 1 && eol && count == 0 {
            return true;
        }
        if sclass != 0 {
            while doc.cls(*cur, big) == sclass {
                i = doc.inc(cur);
                if i == -1 || (i >= 1 && eol && count == 0) {
                    return true;
                }
            }
        }
        while doc.cls(*cur, big) == 0 {
            if cur.col == 0 && doc.is_empty_line(cur.line) {
                break;
            }
            i = doc.inc(cur);
            if i == -1 || (i >= 1 && eol && count == 0) {
                return true;
            }
        }
    }
    true
}

/// `skip_chars`: true when the end of the buffer was reached.
fn skip_chars(doc: &Doc, cur: &mut Pos, class: u32, big: bool, forward: bool) -> bool {
    while doc.cls(*cur, big) == class {
        let r = if forward { doc.inc(cur) } else { doc.dec(cur) };
        if r == -1 {
            return true;
        }
    }
    false
}

/// `bck_word`. With `stop`, a cursor already on the start of a word moves one word less.
pub fn bck_word(doc: &Doc, cur: &mut Pos, count: usize, big: bool, mut stop: bool) -> bool {
    for _ in 0..count {
        let sclass = doc.cls(*cur, big);
        if doc.dec(cur) == -1 {
            return false;
        }
        let mut finished = false;
        if !stop || sclass == doc.cls(*cur, big) || sclass == 0 {
            while doc.cls(*cur, big) == 0 {
                if cur.col == 0 && doc.is_empty_line(cur.line) {
                    finished = true;
                    break;
                }
                if doc.dec(cur) == -1 {
                    return true;
                }
            }
            if !finished && skip_chars(doc, cur, doc.cls(*cur, big), big, false) {
                return true;
            }
        }
        if !finished {
            doc.inc(cur);
        }
        stop = false;
    }
    true
}

/// `end_word`. With `stop`, a cursor already on the end of a word moves one word less; with
/// `empty`, an empty line stops it.
pub fn end_word(doc: &Doc, cur: &mut Pos, count: usize, big: bool, mut stop: bool, empty: bool) -> bool {
    for _ in 0..count {
        let sclass = doc.cls(*cur, big);
        if doc.inc(cur) == -1 {
            return false;
        }
        let mut finished = false;
        if doc.cls(*cur, big) == sclass && sclass != 0 {
            if skip_chars(doc, cur, sclass, big, true) {
                return false;
            }
        } else if !stop || sclass == 0 {
            while doc.cls(*cur, big) == 0 {
                if empty && cur.col == 0 && doc.is_empty_line(cur.line) {
                    finished = true;
                    break;
                }
                if doc.inc(cur) == -1 {
                    return false;
                }
            }
            if !finished && skip_chars(doc, cur, doc.cls(*cur, big), big, true) {
                return false;
            }
        }
        if !finished {
            doc.dec(cur);
        }
        stop = false;
    }
    true
}

/// `bckend_word` (`ge`, `gE`).
pub fn bckend_word(doc: &Doc, cur: &mut Pos, count: usize, big: bool, eol: bool) -> bool {
    for _ in 0..count {
        let sclass = doc.cls(*cur, big);
        let mut i = doc.dec(cur);
        if i == -1 {
            return false;
        }
        if eol && i == 1 {
            return true;
        }
        if sclass != 0 {
            while doc.cls(*cur, big) == sclass {
                i = doc.dec(cur);
                if i == -1 || (eol && i == 1) {
                    return true;
                }
            }
        }
        while doc.cls(*cur, big) == 0 {
            if cur.col == 0 && doc.is_empty_line(cur.line) {
                break;
            }
            i = doc.dec(cur);
            if i == -1 || (eol && i == 1) {
                return true;
            }
        }
    }
    true
}

/// `startPS` with vim's default 'paragraphs' and 'sections' (nroff macros) and the form feed.
pub fn start_ps(doc: &Doc, line: usize, para: char, both: bool) -> bool {
    let first = doc.ch(Pos::new(line, 0));
    // `para` NUL matches an empty line: that is what makes blank lines paragraph boundaries.
    if first == para || first == '\x0c' || (both && first == '}') {
        return true;
    }
    if first == '.' {
        let a = doc.ch(Pos::new(line, 1));
        let b = if a == NUL { NUL } else { doc.ch(Pos::new(line, 2)) };
        let sections = "SHNHH HUnhsh";
        let paragraphs = "IPLPPPQPP TPHPLIPpLpItpplpipbp";
        if in_macro(sections, a, b) || (para == NUL && in_macro(paragraphs, a, b)) {
            return true;
        }
    }
    false
}

fn in_macro(opt: &str, s0: char, s1: char) -> bool {
    let m: Vec<char> = opt.chars().collect();
    let mut i = 0;
    while i < m.len() {
        let m0 = m[i];
        let m1 = m.get(i + 1).copied().unwrap_or(NUL);
        if (m0 == s0 || (m0 == ' ' && (s0 == NUL || s0 == ' ')))
            && (m1 == s1 || ((m1 == NUL || m1 == ' ') && (s0 == NUL || s1 == NUL || s1 == ' ')))
        {
            return true;
        }
        i += 2;
    }
    false
}

/// `findpar`: `{` / `}`. Returns the new cursor and whether the motion became inclusive (the
/// last line of the buffer), or `None` when it could not move `count` paragraphs.
pub fn findpar(
    doc: &Doc,
    cur: Pos,
    forward: bool,
    count: usize,
    what: char,
    both: bool,
) -> Option<(Pos, bool)> {
    let mut curr = cur.line as i64;
    let last = doc.last_line() as i64;
    let dir: i64 = if forward { 1 } else { -1 };
    let mut count = count as i64;
    while {
        count -= 1;
        count >= 0
    } {
        let mut did_skip = false;
        let mut first = true;
        loop {
            if !doc.is_empty_line(curr as usize) {
                did_skip = true;
            }
            if !first && did_skip && start_ps(doc, curr as usize, what, both) {
                break;
            }
            curr += dir;
            if curr < 0 || curr > last {
                if count > 0 {
                    return None;
                }
                curr -= dir;
                break;
            }
            first = false;
        }
    }
    let mut curr = curr as usize;
    if both && doc.ch(Pos::new(curr, 0)) == '}' {
        curr += 1;
    }
    if curr == doc.last_line() && what != '}' && forward {
        let len = doc.len(curr);
        if len != 0 {
            return Some((Pos::new(curr, len - 1), true));
        }
        return Some((Pos::new(curr, 0), false));
    }
    Some((Pos::new(curr, 0), false))
}

/// `findsent`: `(` / `)`.
pub fn findsent(doc: &Doc, start: Pos, forward: bool, count: usize) -> Option<Pos> {
    let mut pos = start;
    let step = |p: &mut Pos| if forward { doc.incl(p) } else { doc.decl(p) };
    let mut count = count as i64;
    while {
        count -= 1;
        count >= 0
    } {
        let prev_pos = pos;
        let mut noskip = false;
        let mut goto_found = false;
        if doc.ch(pos) == NUL {
            loop {
                if step(&mut pos) == -1 {
                    break;
                }
                if doc.ch(pos) != NUL {
                    break;
                }
            }
            if forward {
                goto_found = true;
            }
        } else if forward && pos.col == 0 && start_ps(doc, pos.line, NUL, false) {
            if pos.line == doc.last_line() {
                return None;
            }
            pos.line += 1;
            goto_found = true;
        } else if !forward {
            doc.decl(&mut pos);
        }

        if !goto_found {
            let mut found_dot = false;
            loop {
                let c = doc.ch(pos);
                if !(is_blank(c) || ".!?)]\"'".contains(c) && c != NUL) {
                    break;
                }
                let mut tpos = pos;
                if doc.decl(&mut tpos) == -1 || (doc.is_empty_line(tpos.line) && forward) {
                    break;
                }
                if found_dot {
                    break;
                }
                if ".!?".contains(c) {
                    found_dot = true;
                }
                let tc = doc.ch(tpos);
                if ")]\"'".contains(c) && !(tc != NUL && ".!?)]\"'".contains(tc)) {
                    break;
                }
                doc.decl(&mut pos);
            }
            let startlnum = pos.line;
            loop {
                let c = doc.ch(pos);
                if c == NUL || (pos.col == 0 && start_ps(doc, pos.line, NUL, false)) {
                    if !forward && pos.line != startlnum {
                        pos.line += 1;
                        pos.col = 0;
                    }
                    break;
                }
                if c == '.' || c == '!' || c == '?' {
                    let mut tpos = pos;
                    let mut r;
                    let mut c2;
                    loop {
                        r = doc.inc(&mut tpos);
                        if r == -1 {
                            break;
                        }
                        c2 = doc.ch(tpos);
                        if !(c2 != NUL && ")]\"'".contains(c2)) {
                            break;
                        }
                    }
                    c2 = doc.ch(tpos);
                    if r == -1 || c2 == ' ' || c2 == '\t' || c2 == NUL {
                        pos = tpos;
                        if doc.ch(pos) == NUL {
                            doc.inc(&mut pos);
                        }
                        break;
                    }
                }
                if step(&mut pos) == -1 {
                    if count > 0 {
                        return None;
                    }
                    noskip = true;
                    break;
                }
            }
        }
        // found:
        if !noskip {
            while matches!(doc.ch(pos), ' ' | '\t') {
                if doc.incl(&mut pos) == -1 {
                    break;
                }
            }
        }
        if prev_pos == pos {
            if step(&mut pos) == -1 {
                if count > 0 {
                    return None;
                }
                break;
            }
            count += 1;
        }
    }
    Some(pos)
}

/// `f`, `F`, `t`, `T` within the line. `till_skip`: `;` after `t` does not stick on the char it
/// stopped before (vim's `cpo-;` is off, so a repeated `t` jumps past it).
pub fn find_char(
    doc: &Doc,
    cur: Pos,
    c: char,
    forward: bool,
    till: bool,
    count: usize,
    repeat: bool,
) -> Option<Pos> {
    let line = doc.line_chars(cur.line);
    let mut col = cur.col as i64;
    let mut count = count;
    let mut first = true;
    while count > 0 {
        loop {
            col += if forward { 1 } else { -1 };
            if col < 0 || col as usize >= line.len() {
                return None;
            }
            if line[col as usize] == c {
                // A repeated `t`/`T` from right before the char does not count that char.
                if till && repeat && first && count == 1 && (col - cur.col as i64).abs() == 1 {
                    continue;
                }
                break;
            }
        }
        first = false;
        count -= 1;
    }
    if till {
        col += if forward { -1 } else { 1 };
    }
    Some(Pos::new(cur.line, col as usize))
}

/// The bracket pairs `%` knows.
const PAIRS: &[(char, char)] = &[('(', ')'), ('[', ']'), ('{', '}')];

/// Whether `col` of `line` sits inside a double-quoted string, counting unescaped quotes before
/// it. `None` when the line has an odd number of quotes (vim then ignores quotes on it).
fn in_quotes(line: &[char], col: usize) -> Option<bool> {
    let mut total = 0;
    let mut before = 0;
    let mut i = 0;
    while i < line.len() {
        if line[i] == '\\' {
            i += 2;
            continue;
        }
        if line[i] == '"' {
            total += 1;
            if i < col {
                before += 1;
            }
        }
        i += 1;
    }
    if total % 2 == 1 { None } else { Some(before % 2 == 1) }
}

/// `%` without a count: the first bracket at or after the cursor on its line, then its match.
pub fn match_pair(doc: &Doc, cur: Pos) -> Option<Pos> {
    let line = doc.line_chars(cur.line);
    let mut col = cur.col;
    let (open, close, on) = loop {
        let c = *line.get(col)?;
        if let Some(&(o, cl)) = PAIRS.iter().find(|(o, cl)| *o == c || *cl == c) {
            break (o, cl, c);
        }
        col += 1;
    };
    let start = Pos::new(cur.line, col);
    let forward = on == open;
    let start_in_quotes = in_quotes(&line, col) == Some(true);
    find_unmatched(
        doc,
        start,
        if forward { close } else { open },
        if forward { open } else { close },
        forward,
        !start_in_quotes,
    )
}

/// From `start` (exclusive), the first `find` not balanced by an `other` in between. With
/// `skip_quoted`, brackets inside double quotes on a line with balanced quotes do not count.
/// Walks a line's chars at a time (a long note is scanned in one pass, not char by char through
/// the rope).
pub fn find_unmatched(
    doc: &Doc,
    start: Pos,
    find: char,
    other: char,
    forward: bool,
    skip_quoted: bool,
) -> Option<Pos> {
    if !skip_quoted {
        return find_unmatched_fast(doc, start, find, other, forward);
    }
    let mut line = start.line;
    let mut chars = doc.line_chars(line);
    let mut col = start.col as i64;
    let mut depth = 0usize;
    let last = doc.last_line();
    loop {
        if forward {
            col += 1;
            while col >= chars.len() as i64 {
                if line == last {
                    return None;
                }
                line += 1;
                chars = doc.line_chars(line);
                col = 0;
                if !chars.is_empty() {
                    break;
                }
            }
        } else {
            col -= 1;
            while col < 0 {
                if line == 0 {
                    return None;
                }
                line -= 1;
                chars = doc.line_chars(line);
                col = chars.len() as i64 - 1;
            }
        }
        let k = col as usize;
        let c = chars[k];
        if c != find && c != other {
            continue;
        }
        if skip_quoted && in_quotes(&chars, k) == Some(true) {
            continue;
        }
        // An escaped bracket does not count.
        let backslashes = chars[..k].iter().rev().take_while(|c| **c == '\\').count();
        if backslashes % 2 == 1 {
            continue;
        }
        if c == other {
            depth += 1;
        } else if depth == 0 {
            return Some(Pos::new(line, k));
        } else {
            depth -= 1;
        }
    }
}

/// `find_unmatched` without quote rules, scanning the rope's chunks as bytes (the brackets are
/// ASCII): a text object with the cursor in no block scans the whole note, as vim's does.
fn find_unmatched_fast(doc: &Doc, start: Pos, find: char, other: char, forward: bool) -> Option<Pos> {
    let rope = doc.rope();
    let (fb, ob) = (find as u8, other as u8);
    let at = doc.offset(start);
    let escaped = |byte: usize| {
        let o = rope.byte_to_char(byte);
        rope.chars_at(o).reversed().take_while(|c| *c == '\\').count() % 2 == 1
    };
    let mut depth = 0usize;
    let mut hit = |byte: usize, b: u8| -> bool {
        if (b != fb && b != ob) || escaped(byte) {
            return false;
        }
        if b == ob {
            depth += 1;
            false
        } else if depth == 0 {
            true
        } else {
            depth -= 1;
            false
        }
    };
    if forward {
        let from = rope.char_to_byte((at + 1).min(rope.len_chars()));
        if from >= rope.len_bytes() {
            return None;
        }
        let (chunks, mut base, _, _) = rope.chunks_at_byte(from);
        let mut skip = from - base;
        for chunk in chunks {
            for (k, &b) in chunk.as_bytes().iter().enumerate().skip(skip) {
                if hit(base + k, b) {
                    return Some(doc.pos(rope.byte_to_char(base + k)));
                }
            }
            base += chunk.len();
            skip = 0;
        }
    } else {
        let to = rope.char_to_byte(at.min(rope.len_chars()));
        if to == 0 {
            return None;
        }
        // The chunk holding the byte before `to`, then every chunk before it.
        let (chunk, base, _, _) = rope.chunk_at_byte(to - 1);
        for k in (0..to - base).rev() {
            if hit(base + k, chunk.as_bytes()[k]) {
                return Some(doc.pos(rope.byte_to_char(base + k)));
            }
        }
        let mut end = base;
        for chunk in rope.chunks_at_byte(base).0.reversed() {
            let start = end - chunk.len();
            for (k, &b) in chunk.as_bytes().iter().enumerate().rev() {
                if hit(start + k, b) {
                    return Some(doc.pos(rope.byte_to_char(start + k)));
                }
            }
            end = start;
        }
    }
    None
}

#[cfg(test)]
mod tests {
    use super::*;
    use ropey::Rope;

    fn walk(text: &str, from: Pos, f: impl Fn(&Doc, &mut Pos) -> bool) -> (Pos, bool) {
        let rope = Rope::from_str(text);
        let doc = Doc::new(&rope);
        let mut p = from;
        let ok = f(&doc, &mut p);
        (p, ok)
    }

    #[test]
    fn words() {
        assert_eq!(walk("foo bar", Pos::new(0, 0), |d, p| fwd_word(d, p, 1, false, false)).0, Pos::new(0, 4));
        assert_eq!(walk("foo.bar", Pos::new(0, 0), |d, p| fwd_word(d, p, 1, false, false)).0, Pos::new(0, 3));
        assert_eq!(
            walk("foo.bar x", Pos::new(0, 0), |d, p| fwd_word(d, p, 1, true, false)).0,
            Pos::new(0, 8)
        );
        assert_eq!(walk("foo\nbar", Pos::new(0, 0), |d, p| fwd_word(d, p, 1, false, true)).0, Pos::new(0, 3));
        assert_eq!(walk("foo bar", Pos::new(0, 5), |d, p| bck_word(d, p, 1, false, false)).0, Pos::new(0, 4));
        assert_eq!(
            walk("foo bar", Pos::new(0, 0), |d, p| end_word(d, p, 1, false, false, false)).0,
            Pos::new(0, 2)
        );
        assert_eq!(
            walk("foo bar", Pos::new(0, 5), |d, p| bckend_word(d, p, 1, false, false)).0,
            Pos::new(0, 2)
        );
    }

    #[test]
    fn pairs() {
        let rope = Rope::from_str("a (b [c] \")\" d) e");
        let doc = Doc::new(&rope);
        assert_eq!(match_pair(&doc, Pos::new(0, 0)), Some(Pos::new(0, 14)));
        assert_eq!(match_pair(&doc, Pos::new(0, 14)), Some(Pos::new(0, 2)));
        assert_eq!(match_pair(&doc, Pos::new(0, 15)), None);
    }
}
