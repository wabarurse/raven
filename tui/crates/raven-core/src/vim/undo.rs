//! Where the cursor goes after `u` and `Ctrl-R`: vim's `u_undoredo`. Vim keeps undo entries as
//! line ranges; the buffer keeps char replacements, so each [`Change`] is read back as the line
//! entry vim would have saved for it, and vim's rule runs over those entries in vim's order
//! (newest first on undo, oldest first on redo).

use ropey::Rope;

use super::buffer::{Change, Undone};
use super::doc::{Doc, Pos};

/// One change seen as a vim undo entry, in 1-based line numbers: `top` is the line before the
/// range, `oldsize` the lines it spans now, `newsize` the lines it will span once swapped.
struct Entry {
    top: usize,
    oldsize: usize,
    newsize: usize,
}

/// Reads the change `(at, now, then)` — `now` the text in the buffer at `at`, `then` what it
/// becomes — as a line entry of the rope it applies to.
fn entry(rope: &Rope, at: usize, now: &str, then: &str) -> Entry {
    let doc = Doc::new(rope);
    let p = doc.pos(at);
    let lines = |s: &str| s.matches('\n').count();
    let whole =
        p.col == 0 && (now.is_empty() || now.ends_with('\n')) && (then.is_empty() || then.ends_with('\n'));
    if whole {
        Entry { top: p.line, oldsize: lines(now), newsize: lines(then) }
    } else {
        Entry { top: p.line, oldsize: lines(now) + 1, newsize: lines(then) + 1 }
    }
}

fn replace(rope: &mut Rope, at: usize, remove: usize, insert: &str) {
    rope.remove(at..at + remove);
    rope.insert(at, insert);
}

/// The cursor after `undone` was undone (`undo`) or redone. `rope` is the text after it, and
/// `before` the cursor when `u` / `Ctrl-R` was pressed.
pub fn cursor_after(rope: &Rope, undone: &Undone, undo: bool, before: Pos, startofline: bool) -> Pos {
    // Rebuild the text as it was before the undo (or redo), then swap the changes back one by
    // one in vim's order, watching each entry.
    let mut text = rope.clone();
    let changes: Vec<&Change> = undone.changes.iter().collect();
    if undo {
        for c in &changes {
            replace(&mut text, c.at, c.removed.chars().count(), &c.inserted);
        }
    } else {
        for c in changes.iter().rev() {
            replace(&mut text, c.at, c.inserted.chars().count(), &c.removed);
        }
    }
    let uh = {
        // vim's uh_cursor, 1-based line; the offset is in the text before the step.
        let mut before_step = text.clone();
        if undo {
            for c in changes.iter().rev() {
                replace(&mut before_step, c.at, c.inserted.chars().count(), &c.removed);
            }
        }
        let doc = Doc::new(&before_step);
        let p = doc.pos(undone.cursor);
        (p.line + 1, p.col)
    };

    let mut newlnum = usize::MAX;
    let mut cur = (before.line + 1, before.col);
    let order: Vec<&Change> = if undo { changes.iter().rev().copied().collect() } else { changes.clone() };
    let count = order.len();
    for (k, c) in order.iter().enumerate() {
        let (now, then) = if undo { (&c.inserted, &c.removed) } else { (&c.removed, &c.inserted) };
        let e = entry(&text, c.at, now, then);
        if e.top < newlnum {
            let lnum = uh.0;
            if lnum >= e.top && lnum <= e.top + e.newsize + 1 {
                cur = uh;
                newlnum = lnum - 1;
            } else {
                // The first line that actually differs.
                let doc = Doc::new(&text);
                let mut after = text.clone();
                replace(&mut after, c.at, now.chars().count(), then);
                let adoc = Doc::new(&after);
                let mut i = 0;
                while i < e.newsize && i < e.oldsize {
                    let l = e.top + i;
                    if l >= doc.lines() || l >= adoc.lines() || doc.line(l) != adoc.line(l) {
                        break;
                    }
                    i += 1;
                }
                if i == e.newsize && newlnum == usize::MAX && k + 1 == count {
                    newlnum = e.top;
                    cur.0 = newlnum + 1;
                } else if i < e.newsize {
                    newlnum = e.top + i;
                    cur.0 = newlnum + 1;
                }
            }
        }
        replace(&mut text, c.at, now.chars().count(), then);
    }
    let doc = Doc::new(rope);
    let line_count = doc.lines();
    if cur.0 > line_count {
        cur.0 = line_count;
    }
    if uh.0 + 1 == cur.0 && cur.0 > 1 {
        cur.0 -= 1;
    }
    let line = cur.0 - 1;
    let col = if uh.0 == cur.0 {
        uh.1
    } else if startofline {
        // beginline(BL_SOL | BL_FIX)
        let first = doc.first_non_blank(line);
        let len = doc.len(line);
        if first >= len && len > 0 { len - 1 } else { first }
    } else {
        cur.1
    };
    Pos::new(line, col.min(doc.max_col(line)))
}
