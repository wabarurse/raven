//! Text objects. `iw aw iW aW is as ip ap`, the quote and bracket objects follow vim's
//! `textobject.c` (`current_word`, `current_sent`, `current_par`, `current_quote`,
//! `current_block`), in operator-pending and in Visual mode. The markdown objects (`il al`,
//! `i* a*`, `ic ac`) are raven's own and have no vim original.

use super::doc::{Doc, NUL, Pos, is_blank};
use super::motion::{bck_word, bckend_word, end_word, find_unmatched, findsent, fwd_word, start_ps};

/// The Visual selection a text object starts from: the anchor (vim's `VIsual`) and whether it
/// is linewise.
#[derive(Clone, Copy, Debug)]
pub struct VisualIn {
    pub anchor: Pos,
    pub linewise: bool,
}

/// What a text object selected.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Selected {
    /// Operator: the start of the region. Visual: the new anchor, `None` to keep it.
    pub start: Option<Pos>,
    /// The end of the region, where the cursor goes.
    pub cursor: Pos,
    pub inclusive: bool,
    pub linewise: bool,
}

/// `inindent(extra)`: the cursor is at or before the first non-blank (`extra` 0) / within the
/// indent (`extra` 1).
fn inindent(doc: &Doc, p: Pos, extra: usize) -> bool {
    doc.first_non_blank(p.line) >= p.col + extra
}

fn oneleft(p: &mut Pos) -> bool {
    if p.col == 0 {
        return false;
    }
    p.col -= 1;
    true
}

/// `back_in_line`: back to the start of the word or blank run under `p`.
fn back_in_line(doc: &Doc, p: &mut Pos, big: bool) {
    let sclass = doc.cls(*p, big);
    loop {
        if p.col == 0 {
            break;
        }
        doc.dec(p);
        if doc.cls(*p, big) != sclass {
            doc.inc(p);
            break;
        }
    }
}

pub fn current_word(
    doc: &Doc,
    cur: Pos,
    visual: Option<VisualIn>,
    count: usize,
    include: bool,
    big: bool,
) -> Option<Selected> {
    let mut cur = cur;
    let mut count = count as i64;
    let mut inclusive = true;
    let mut include_white = false;
    let mut start_pos = Pos::default();
    let mut new_anchor = None;
    let vis_active = visual.is_some();
    let anchor = visual.map(|v| v.anchor);

    if !vis_active || anchor == Some(cur) {
        back_in_line(doc, &mut cur, big);
        start_pos = cur;
        if (doc.cls(cur, big) == 0) == include {
            if !end_word(doc, &mut cur, 1, big, true, true) {
                return None;
            }
        } else {
            fwd_word(doc, &mut cur, 1, big, true);
            if cur.col == 0 {
                doc.decl(&mut cur);
            } else {
                oneleft(&mut cur);
            }
            if include {
                include_white = true;
            }
        }
        new_anchor = Some(start_pos);
        count -= 1;
    }

    while count > 0 {
        inclusive = true;
        if vis_active && anchor.is_some_and(|a| cur < a) {
            if doc.decl(&mut cur) == -1 {
                return None;
            }
            if include != (doc.cls(cur, big) != 0) {
                if !bck_word(doc, &mut cur, 1, big, true) {
                    return None;
                }
            } else {
                if !bckend_word(doc, &mut cur, 1, big, true) {
                    return None;
                }
                doc.incl(&mut cur);
            }
        } else {
            if doc.incl(&mut cur) == -1 {
                return None;
            }
            if include != (doc.cls(cur, big) == 0) {
                if !fwd_word(doc, &mut cur, 1, big, true) && count > 1 {
                    return None;
                }
                if !oneleft(&mut cur) {
                    inclusive = false;
                }
            } else if !end_word(doc, &mut cur, 1, big, true, true) {
                return None;
            }
        }
        count -= 1;
    }

    if include_white && (doc.cls(cur, big) != 0 || (cur.col == 0 && !inclusive)) {
        let mut p = start_pos;
        if oneleft(&mut p) {
            back_in_line(doc, &mut p, big);
            if doc.cls(p, big) == 0 && p.col > 0 {
                new_anchor = Some(p);
            }
        }
    }
    Some(Selected { start: new_anchor, cursor: cur, inclusive, linewise: false })
}

/// `find_first_blank`: back over the blanks before `p`.
fn find_first_blank(doc: &Doc, p: &mut Pos) {
    while doc.decl(p) != -1 {
        if !is_blank(doc.ch(*p)) {
            doc.incl(p);
            break;
        }
    }
}

fn findsent_forward(doc: &Doc, cur: &mut Pos, count: usize, mut at_start_sent: bool) {
    let mut count = count;
    while count > 0 {
        count -= 1;
        if let Some(p) = findsent(doc, *cur, true, 1) {
            *cur = p;
        }
        if at_start_sent {
            find_first_blank(doc, cur);
        }
        if count == 0 || at_start_sent {
            doc.decl(cur);
        }
        at_start_sent = !at_start_sent;
    }
}

pub fn current_sent(
    doc: &Doc,
    cur: Pos,
    visual: Option<VisualIn>,
    count: usize,
    include: bool,
) -> Option<Selected> {
    let mut start_pos = cur;
    let mut pos = start_pos;
    let mut cur = findsent(doc, cur, true, 1).unwrap_or(cur);
    let anchor = visual.map(|v| v.anchor);

    let extend = |cur: &mut Pos, start_pos: Pos, mut pos: Pos, anchor: Pos| -> Selected {
        let mut count = count;
        if start_pos < anchor {
            let mut at_start_sent = true;
            doc.decl(&mut pos);
            while pos < *cur {
                if !is_blank(doc.ch(pos)) {
                    at_start_sent = false;
                    break;
                }
                doc.incl(&mut pos);
            }
            if !at_start_sent {
                *cur = findsent(doc, start_pos, false, 1).unwrap_or(start_pos);
                if *cur == start_pos {
                    at_start_sent = true;
                } else {
                    *cur = findsent(doc, *cur, true, 1).unwrap_or(*cur);
                }
            }
            if include {
                count *= 2;
            }
            while count > 0 {
                count -= 1;
                if at_start_sent {
                    find_first_blank(doc, cur);
                }
                let c = doc.ch(*cur);
                if !at_start_sent || (!include && !is_blank(c)) {
                    *cur = findsent(doc, *cur, false, 1).unwrap_or(*cur);
                }
                at_start_sent = !at_start_sent;
            }
        } else {
            doc.incl(&mut pos);
            let mut at_start_sent = true;
            if pos != *cur {
                at_start_sent = false;
                while pos < *cur {
                    if !is_blank(doc.ch(pos)) {
                        at_start_sent = true;
                        break;
                    }
                    doc.incl(&mut pos);
                }
                if at_start_sent {
                    *cur = findsent(doc, *cur, false, 1).unwrap_or(*cur);
                } else {
                    *cur = start_pos;
                }
            }
            if include {
                count *= 2;
            }
            findsent_forward(doc, cur, count, at_start_sent);
        }
        Selected { start: None, cursor: *cur, inclusive: true, linewise: false }
    };

    if let Some(a) = anchor
        && start_pos != a
    {
        return Some(extend(&mut cur, start_pos, pos, a));
    }

    while is_blank(doc.ch(pos)) {
        doc.incl(&mut pos);
    }
    let start_blank;
    if pos == cur {
        start_blank = true;
        find_first_blank(doc, &mut start_pos);
    } else {
        start_blank = false;
        cur = findsent(doc, cur, false, 1).unwrap_or(cur);
        start_pos = cur;
    }
    let ncount = if include { count * 2 } else { count - usize::from(start_blank) };
    if ncount > 0 {
        findsent_forward(doc, &mut cur, ncount, true);
    } else {
        doc.decl(&mut cur);
    }
    if include {
        if start_blank {
            find_first_blank(doc, &mut cur);
            if is_blank(doc.ch(cur)) {
                doc.decl(&mut cur);
            }
        } else if !is_blank(doc.ch(cur)) {
            find_first_blank(doc, &mut start_pos);
        }
    }
    if let Some(a) = anchor {
        if start_pos == cur {
            return Some(extend(&mut cur, start_pos, start_pos, a));
        }
        return Some(Selected { start: Some(start_pos), cursor: cur, inclusive: true, linewise: false });
    }
    let inclusive = doc.incl(&mut cur) == -1;
    Some(Selected { start: Some(start_pos), cursor: cur, inclusive, linewise: false })
}

pub fn current_par(
    doc: &Doc,
    cur: Pos,
    visual: Option<VisualIn>,
    count: usize,
    include: bool,
) -> Option<Selected> {
    let last = doc.last_line();
    let mut start_lnum = cur.line;
    let white = |l: usize| doc.is_white(l);

    let extend = |mut start_lnum: usize, anchor_line: usize| -> Option<Selected> {
        let backward = start_lnum < anchor_line;
        let limit = if backward { 0 } else { last };
        let mut ok = true;
        for _ in 0..count {
            if start_lnum == limit {
                ok = false;
                break;
            }
            let mut prev_start_is_white: Option<bool> = None;
            for _ in 0..2 {
                start_lnum = if backward { start_lnum - 1 } else { start_lnum + 1 };
                let start_is_white = white(start_lnum);
                if prev_start_is_white == Some(start_is_white) {
                    start_lnum = if backward { start_lnum + 1 } else { start_lnum - 1 };
                    break;
                }
                loop {
                    if start_lnum == limit {
                        break;
                    }
                    let next = if backward { start_lnum - 1 } else { start_lnum + 1 };
                    if start_is_white != white(next)
                        || (!start_is_white
                            && start_ps(doc, if backward { start_lnum } else { start_lnum + 1 }, NUL, false))
                    {
                        break;
                    }
                    start_lnum = next;
                }
                if !include || start_lnum == limit {
                    break;
                }
                prev_start_is_white = Some(start_is_white);
            }
        }
        let sel = Selected { start: None, cursor: Pos::new(start_lnum, 0), inclusive: true, linewise: true };
        if ok { Some(sel) } else { None }
    };

    if let Some(v) = visual
        && start_lnum != v.anchor.line
    {
        return extend(start_lnum, v.anchor.line);
    }

    let white_in_front = white(start_lnum);
    while start_lnum > 0 {
        if white_in_front {
            if !white(start_lnum - 1) {
                break;
            }
        } else if white(start_lnum - 1) || start_ps(doc, start_lnum, NUL, false) {
            break;
        }
        start_lnum -= 1;
    }
    let mut end_lnum = start_lnum;
    while end_lnum <= last && white(end_lnum) {
        end_lnum += 1;
    }
    end_lnum = end_lnum.wrapping_sub(1);
    // `end_lnum` may now be "line -1" (one before the first): keep it as a signed walk.
    let mut end = end_lnum as i64;
    if end_lnum == usize::MAX {
        end = -1;
    }
    let mut i = count as i64;
    if !include && white_in_front {
        i -= 1;
    }
    let last_i = last as i64;
    let w = |l: i64| l >= 0 && l <= last_i && white(l as usize);
    while i > 0 {
        i -= 1;
        if end == last_i {
            return None;
        }
        let mut do_white = false;
        if !include {
            do_white = w(end + 1);
        }
        if include || !do_white {
            end += 1;
            while end < last_i && !w(end + 1) && !start_ps(doc, (end + 1) as usize, NUL, false) {
                end += 1;
            }
        }
        if i == 0 && white_in_front && include {
            break;
        }
        if include || do_white {
            while end < last_i && w(end + 1) {
                end += 1;
            }
        }
    }
    let end_lnum = end.max(0) as usize;
    if !white_in_front && !white(end_lnum) && include {
        while start_lnum > 0 && white(start_lnum - 1) {
            start_lnum -= 1;
        }
    }
    if let Some(v) = visual {
        if v.linewise && start_lnum == cur.line {
            return extend(start_lnum, v.anchor.line);
        }
        let anchor = if v.anchor.line != start_lnum { Pos::new(start_lnum, 0) } else { v.anchor };
        return Some(Selected {
            start: Some(anchor),
            cursor: Pos::new(end_lnum, 0),
            inclusive: true,
            linewise: true,
        });
    }
    Some(Selected {
        start: Some(Pos::new(start_lnum, 0)),
        cursor: Pos::new(end_lnum, 0),
        inclusive: true,
        linewise: true,
    })
}

fn find_next_quote(line: &[char], mut col: usize, quote: char, escape: bool) -> Option<usize> {
    loop {
        let c = *line.get(col)?;
        if escape && c == '\\' {
            col += 1;
            if col >= line.len() {
                return None;
            }
        } else if c == quote {
            return Some(col);
        }
        col += 1;
    }
}

fn find_prev_quote(line: &[char], mut col: usize, quote: char, escape: bool) -> usize {
    while col > 0 {
        col -= 1;
        let mut n = 0;
        if escape {
            while col > n && line[col - n - 1] == '\\' {
                n += 1;
            }
        }
        if n % 2 == 1 {
            col -= n;
        } else if line[col] == quote {
            break;
        }
    }
    col
}

pub fn current_quote(
    doc: &Doc,
    cur: Pos,
    visual: Option<VisualIn>,
    count: usize,
    include: bool,
    quote: char,
) -> Option<Selected> {
    let line = doc.line_chars(cur.line);
    let at = |i: usize| line.get(i).copied().unwrap_or(NUL);
    let mut col_start = cur.col;
    let mut col_end;
    let mut vis_empty = true;
    let mut vis_bef_curs = false;
    let mut inside_quotes = false;
    let mut selected_quote = false;
    let vis_anchor = visual.map(|v| v.anchor);
    if let Some(a) = vis_anchor {
        if a.line != cur.line {
            return None;
        }
        vis_bef_curs = a < cur;
        vis_empty = a == cur;
    }
    if !vis_empty {
        let a = vis_anchor.expect("visual");
        let mut i;
        if vis_bef_curs {
            inside_quotes =
                a.col > 0 && at(a.col - 1) == quote && at(cur.col) != NUL && at(cur.col + 1) == quote;
            i = a.col;
            col_end = cur.col;
        } else {
            inside_quotes =
                cur.col > 0 && at(cur.col - 1) == quote && at(a.col) != NUL && at(a.col + 1) == quote;
            i = cur.col;
            col_end = a.col;
        }
        while i <= col_end {
            if at(i) == NUL {
                break;
            }
            i += 1;
            if at(i - 1) == quote {
                selected_quote = true;
                break;
            }
        }
    }

    if !vis_empty && at(col_start) == quote {
        if vis_bef_curs {
            col_start = find_next_quote(&line, col_start + 1, quote, false)?;
            match find_next_quote(&line, col_start + 1, quote, true) {
                Some(e) => col_end = e,
                None => {
                    col_end = col_start;
                    col_start = cur.col;
                }
            }
        } else {
            col_end = find_prev_quote(&line, col_start, quote, false);
            if at(col_end) != quote {
                return None;
            }
            col_start = find_prev_quote(&line, col_end, quote, true);
            if at(col_start) != quote {
                col_start = col_end;
                col_end = cur.col;
            }
        }
    } else if at(col_start) == quote || !vis_empty {
        let mut first_col = col_start;
        if !vis_empty {
            first_col = if vis_bef_curs {
                find_next_quote(&line, col_start, quote, false)?
            } else {
                find_prev_quote(&line, col_start, quote, false)
            };
        }
        col_start = 0;
        loop {
            col_start = find_next_quote(&line, col_start, quote, false)?;
            if col_start > first_col {
                return None;
            }
            col_end = find_next_quote(&line, col_start + 1, quote, true)?;
            if col_start <= first_col && first_col <= col_end {
                break;
            }
            col_start = col_end + 1;
        }
    } else {
        col_start = find_prev_quote(&line, col_start, quote, true);
        if at(col_start) != quote {
            col_start = find_next_quote(&line, col_start, quote, false)?;
        }
        col_end = find_next_quote(&line, col_start + 1, quote, true)?;
    }

    if include {
        if is_blank(at(col_end + 1)) {
            while is_blank(at(col_end + 1)) {
                col_end += 1;
            }
        } else {
            while col_start > 0 && is_blank(at(col_start - 1)) {
                col_start -= 1;
            }
        }
    }
    if !include && count < 2 && (vis_empty || !inside_quotes) {
        col_start += 1;
    }
    let start = Pos::new(cur.line, col_start);
    let mut new_anchor = None;
    if let Some(a) = vis_anchor
        && (vis_empty
            || (vis_bef_curs
                && !selected_quote
                && (inside_quotes || (at(a.col) != quote && (a.col == 0 || at(a.col - 1) != quote)))))
    {
        new_anchor = Some(start);
    }
    let mut end = Pos::new(cur.line, col_end);
    let mut inclusive = false;
    if (include || count > 1 || (!vis_empty && inside_quotes)) && doc.inc(&mut end) == 2 {
        inclusive = true;
    }
    if let Some(a) = vis_anchor {
        if vis_empty || vis_bef_curs {
            doc.dec(&mut end);
            return Some(Selected { start: new_anchor, cursor: end, inclusive: true, linewise: false });
        }
        let mut anchor = None;
        if inside_quotes
            || (!selected_quote && at(a.col) != quote && (at(a.col) == NUL || at(a.col + 1) != quote))
        {
            doc.dec(&mut end);
            anchor = Some(end);
        }
        return Some(Selected { start: anchor, cursor: start, inclusive: true, linewise: false });
    }
    Some(Selected { start: Some(start), cursor: end, inclusive, linewise: false })
}

pub fn current_block(
    doc: &Doc,
    cur: Pos,
    visual: Option<VisualIn>,
    count: usize,
    include: bool,
    what: char,
    other: char,
) -> Option<Selected> {
    let old_pos = cur;
    let mut cur = cur;
    let mut old_start = cur;
    let mut old_end = cur;
    let vis_anchor = visual.map(|v| v.anchor);
    if vis_anchor.is_none_or(|a| a == cur) {
        if what == '{' {
            while inindent(doc, cur, 1) {
                if doc.inc(&mut cur) != 0 {
                    break;
                }
            }
        }
        if doc.ch(cur) == what {
            cur.col += 1;
        }
    } else if let Some(a) = vis_anchor {
        if a < cur {
            old_start = a;
            cur = a;
        } else {
            old_end = a;
        }
    }

    let mut start_pos = None;
    let back = |p: Pos| find_unmatched(doc, p, what, other, false, false);
    if let Some(first) = back(cur) {
        // The first enclosing block is already found; look further out for a count.
        cur = first;
        start_pos = Some(first);
        for _ in 1..count {
            match back(cur) {
                Some(p) => {
                    cur = p;
                    start_pos = Some(p);
                }
                None => break,
            }
        }
    } else {
        for _ in 0..count {
            match find_unmatched(doc, cur, what, other, true, false) {
                Some(p) => {
                    cur = p;
                    start_pos = Some(p);
                }
                None => break,
            }
        }
    }
    let mut start_pos = start_pos?;
    let fwd = |p: Pos| find_unmatched(doc, p, other, what, true, false);
    let Some(mut end_pos) = fwd(cur) else {
        let _ = old_pos;
        return None;
    };
    cur = end_pos;
    let mut sol = false;
    // vim's `while (!include)`: runs until a `break`.
    if !include {
        loop {
            doc.incl(&mut start_pos);
            sol = cur.col == 0;
            doc.decl(&mut cur);
            while inindent(doc, cur, 1) {
                sol = true;
                if doc.decl(&mut cur) != 0 {
                    break;
                }
            }
            if start_pos == end_pos && vis_anchor.is_some() {
                return None;
            }
            if vis_anchor.is_some() && start_pos >= old_start && old_end >= cur && start_pos != cur {
                cur = old_start;
                doc.decl(&mut cur);
                let p = back(cur)?;
                start_pos = p;
                cur = p;
                end_pos = fwd(cur)?;
                cur = end_pos;
            } else {
                break;
            }
        }
    }
    if vis_anchor.is_some() {
        if sol && doc.ch(cur) != NUL {
            doc.inc(&mut cur);
        }
        return Some(Selected { start: Some(start_pos), cursor: cur, inclusive: true, linewise: false });
    }
    let mut inclusive = false;
    if sol {
        doc.incl(&mut cur);
    } else if start_pos <= cur {
        inclusive = true;
    } else {
        cur = start_pos;
    }
    Some(Selected { start: Some(start_pos), cursor: cur, inclusive, linewise: false })
}

/// `it` / `at`: the `count`-th tag pair around the cursor (`<b>…</b>`; `<br/>` has no inside).
pub fn tag_block(doc: &Doc, cur: Pos, count: usize, include: bool) -> Option<Selected> {
    let text: Vec<char> = doc.rope().chars().collect();
    let at = doc.offset(cur);
    // Every tag: (start, end exclusive, name, closing).
    let mut tags = Vec::new();
    let mut i = 0;
    while i < text.len() {
        if text[i] == '<' {
            let closing = text.get(i + 1) == Some(&'/');
            let name_from = i + 1 + usize::from(closing);
            let mut k = name_from;
            while k < text.len() && (text[k].is_alphanumeric() || "-_:.".contains(text[k])) {
                k += 1;
            }
            if k > name_from
                && let Some(close) = (k..text.len()).find(|&j| text[j] == '>' || text[j] == '<')
                && text[close] == '>'
            {
                let name: String = text[name_from..k].iter().collect();
                if text[close - 1] != '/' {
                    tags.push((i, close + 1, name, closing));
                }
                i = close + 1;
                continue;
            }
        }
        i += 1;
    }
    let mut stack: Vec<(usize, usize, String)> = Vec::new();
    let mut pairs = Vec::new();
    for (start, end, name, closing) in tags {
        if !closing {
            stack.push((start, end, name));
        } else if let Some(k) = stack.iter().rposition(|t| t.2 == name) {
            let (os, oe, _) = stack[k].clone();
            stack.truncate(k);
            pairs.push((os, oe, start, end));
        }
    }
    let mut around: Vec<_> = pairs.into_iter().filter(|&(os, _, _, ce)| os <= at && at < ce).collect();
    around.sort_by_key(|p| std::cmp::Reverse(p.0));
    let &(os, oe, cs, ce) = around.get(count.max(1) - 1)?;
    let (a, b) = if include { (os, ce) } else { (oe, cs) };
    if b <= a {
        return Some(Selected {
            start: Some(doc.pos(a)),
            cursor: doc.pos(a),
            inclusive: false,
            linewise: false,
        });
    }
    Some(Selected { start: Some(doc.pos(a)), cursor: doc.pos(b - 1), inclusive: true, linewise: false })
}

// ---------------------------------------------------------------- markdown (raven's own)

/// Finds the span `[from, to)` of a markdown construct on the cursor's line that contains the
/// cursor, and the inner span. Spans are columns.
type Span = (usize, usize, usize, usize);

fn spans_on_line(line: &[char], col: usize, find: impl Fn(&[char]) -> Vec<Span>) -> Option<Span> {
    find(line).into_iter().find(|&(from, to, _, _)| from <= col && col < to)
}

/// `[[target]]`, `[[target|alias]]`, `[text](url)`, `![alt](url)`. Inner: the text a reader
/// sees (the alias when there is one, the link text).
fn links(line: &[char]) -> Vec<Span> {
    let mut out = Vec::new();
    let mut i = 0;
    while i < line.len() {
        if line[i] == '[' && line.get(i + 1) == Some(&'[') {
            if let Some(close) =
                (i + 2..line.len().saturating_sub(1)).find(|&k| line[k] == ']' && line[k + 1] == ']')
            {
                let bar = (i + 2..close).find(|&k| line[k] == '|');
                let inner_from = bar.map_or(i + 2, |b| b + 1);
                let from = if i > 0 && line[i - 1] == '!' { i - 1 } else { i };
                out.push((from, close + 2, inner_from, close));
                i = close + 2;
                continue;
            }
        } else if line[i] == '['
            && let Some(close) = (i + 1..line.len()).find(|&k| line[k] == ']')
            && line.get(close + 1) == Some(&'(')
            && let Some(paren) = (close + 2..line.len()).find(|&k| line[k] == ')')
        {
            let from = if i > 0 && line[i - 1] == '!' { i - 1 } else { i };
            out.push((from, paren + 1, i + 1, close));
            i = paren + 1;
            continue;
        }
        i += 1;
    }
    out
}

/// `*x*`, `_x_`, `**x**`, `__x__`, `~~x~~`, `==x==`: the innermost run around the cursor is
/// found by the caller trying the longest markers first.
fn emphasis(line: &[char]) -> Vec<Span> {
    let mut out = Vec::new();
    for marker in ["**", "__", "~~", "==", "*", "_"] {
        let m: Vec<char> = marker.chars().collect();
        let n = m.len();
        let mut i = 0;
        while i + n <= line.len() {
            let single_ok =
                |at: usize| n > 1 || ((at == 0 || line[at - 1] != m[0]) && line.get(at + 1) != Some(&m[0]));
            if line[i..i + n] == m[..]
                && single_ok(i)
                && line.get(i + n).is_some_and(|c| !c.is_whitespace() && *c != m[0])
            {
                let mut k = i + n;
                let mut found = None;
                while k + n <= line.len() {
                    if line[k..k + n] == m[..]
                        && single_ok(k)
                        && k > i + n
                        && !line[k - 1].is_whitespace()
                        && line.get(k + n) != Some(&m[0])
                    {
                        found = Some(k);
                        break;
                    }
                    k += 1;
                }
                if let Some(k) = found {
                    out.push((i, k + n, i + n, k));
                    i = k + n;
                    continue;
                }
            }
            i += 1;
        }
    }
    out
}

/// `` `code` `` spans (any run length of backticks).
fn code_spans(line: &[char]) -> Vec<Span> {
    let mut out = Vec::new();
    let mut i = 0;
    while i < line.len() {
        if line[i] == '`' {
            let mut n = 0;
            while line.get(i + n) == Some(&'`') {
                n += 1;
            }
            let mut k = i + n;
            let mut found = None;
            while k < line.len() {
                if line[k] == '`' {
                    let mut m = 0;
                    while line.get(k + m) == Some(&'`') {
                        m += 1;
                    }
                    if m == n {
                        found = Some(k);
                        break;
                    }
                    k += m;
                } else {
                    k += 1;
                }
            }
            if let Some(k) = found {
                out.push((i, k + n, i + n, k));
                i = k + n;
                continue;
            }
            i += n;
            continue;
        }
        i += 1;
    }
    out
}

fn char_span(cur: Pos, span: Span, include: bool) -> Option<Selected> {
    let (from, to, inner_from, inner_to) = span;
    let (a, b) = if include { (from, to) } else { (inner_from, inner_to) };
    if b <= a {
        // An empty inner part: nothing to operate on, but the cursor goes inside.
        return Some(Selected {
            start: Some(Pos::new(cur.line, a)),
            cursor: Pos::new(cur.line, a),
            inclusive: false,
            linewise: false,
        });
    }
    Some(Selected {
        start: Some(Pos::new(cur.line, a)),
        cursor: Pos::new(cur.line, b - 1),
        inclusive: true,
        linewise: false,
    })
}

/// `il` / `al`: the link under the cursor (`[[…]]` or `[…](…)`).
pub fn md_link(doc: &Doc, cur: Pos, include: bool) -> Option<Selected> {
    let line = doc.line_chars(cur.line);
    char_span(cur, spans_on_line(&line, cur.col, links)?, include)
}

/// `i*` / `a*`: the innermost emphasis (bold, italic, strike, highlight) around the cursor.
pub fn md_emphasis(doc: &Doc, cur: Pos, include: bool) -> Option<Selected> {
    let line = doc.line_chars(cur.line);
    let span = emphasis(&line)
        .into_iter()
        .filter(|&(f, t, _, _)| f <= cur.col && cur.col < t)
        .min_by_key(|&(f, t, _, _)| t - f)?;
    char_span(cur, span, include)
}

fn is_fence(line: &str) -> bool {
    let t = line.trim_start();
    t.starts_with("```") || t.starts_with("~~~")
}

/// `ic` / `ac`: the code span under the cursor, else the fenced block around it (`ic` its
/// lines, `ac` with the fences).
pub fn md_code(doc: &Doc, cur: Pos, include: bool) -> Option<Selected> {
    let line = doc.line_chars(cur.line);
    if !is_fence(&doc.line(cur.line))
        && let Some(span) = spans_on_line(&line, cur.col, code_spans)
    {
        return char_span(cur, span, include);
    }
    // A fenced block: fences are paired from the top of the note.
    let mut open: Option<usize> = None;
    for l in 0..doc.lines() {
        if is_fence(&doc.line(l)) {
            match open {
                None => open = Some(l),
                Some(o) => {
                    if (o..=l).contains(&cur.line) {
                        let (from, to) = if include { (o, l) } else { (o + 1, l.checked_sub(1)?) };
                        if to < from {
                            return None;
                        }
                        return Some(Selected {
                            start: Some(Pos::new(from, 0)),
                            cursor: Pos::new(to, 0),
                            inclusive: true,
                            linewise: true,
                        });
                    }
                    open = None;
                }
            }
        }
        if l > cur.line && open.is_none() {
            break;
        }
    }
    None
}

#[cfg(test)]
mod tests {
    use super::*;
    use ropey::Rope;

    fn sel(text: &str, cur: Pos, f: impl Fn(&Doc, Pos) -> Option<Selected>) -> Option<(Pos, Pos, bool)> {
        let rope = Rope::from_str(text);
        let doc = Doc::new(&rope);
        f(&doc, cur).map(|s| (s.start.expect("start"), s.cursor, s.inclusive))
    }

    #[test]
    fn markdown_links() {
        let t = "see [[Some note|alias]] and [text](http://x) end";
        assert_eq!(
            sel(t, Pos::new(0, 8), |d, c| md_link(d, c, false)),
            Some((Pos::new(0, 16), Pos::new(0, 20), true))
        );
        assert_eq!(
            sel(t, Pos::new(0, 8), |d, c| md_link(d, c, true)),
            Some((Pos::new(0, 4), Pos::new(0, 22), true))
        );
        assert_eq!(
            sel(t, Pos::new(0, 30), |d, c| md_link(d, c, false)),
            Some((Pos::new(0, 29), Pos::new(0, 32), true))
        );
        assert_eq!(sel(t, Pos::new(0, 1), |d, c| md_link(d, c, false)), None);
    }

    #[test]
    fn markdown_emphasis_and_code() {
        let t = "a **bold *it* x** `co de` b";
        assert_eq!(
            sel(t, Pos::new(0, 11), |d, c| md_emphasis(d, c, false)),
            Some((Pos::new(0, 10), Pos::new(0, 11), true))
        );
        assert_eq!(
            sel(t, Pos::new(0, 5), |d, c| md_emphasis(d, c, false)),
            Some((Pos::new(0, 4), Pos::new(0, 14), true))
        );
        assert_eq!(
            sel(t, Pos::new(0, 20), |d, c| md_code(d, c, false)),
            Some((Pos::new(0, 19), Pos::new(0, 23), true))
        );
        assert_eq!(
            sel(t, Pos::new(0, 20), |d, c| md_code(d, c, true)),
            Some((Pos::new(0, 18), Pos::new(0, 24), true))
        );
        let f = "x\n```rust\nlet a;\nlet b;\n```\ny";
        let rope = Rope::from_str(f);
        let doc = Doc::new(&rope);
        let s = md_code(&doc, Pos::new(2, 1), false).expect("block");
        assert_eq!((s.start, s.cursor, s.linewise), (Some(Pos::new(2, 0)), Pos::new(3, 0), true));
        let s = md_code(&doc, Pos::new(2, 1), true).expect("block");
        assert_eq!((s.start, s.cursor), (Some(Pos::new(1, 0)), Pos::new(4, 0)));
        assert!(md_code(&doc, Pos::new(5, 0), true).is_none());
    }
}
