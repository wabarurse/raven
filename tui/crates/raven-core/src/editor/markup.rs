//! Enter and Backspace in lists and quotes (E6): `insertNewlineContinueMarkup` and
//! `deleteMarkupBackward` of `@codemirror/lang-markdown`, which the desktop editor binds ahead
//! of the plain commands.
//!
//! CodeMirror reads the list structure from its syntax tree. Here it comes from the block
//! scanner's records — the same nesting rule — and from the markup on the caret's own line.
//! `golden/expected/editor.json` holds what CodeMirror does for the cases a notes editor meets;
//! what the line-based reading cannot follow (a list inside a quote counting its items, markup
//! continued from a line above) falls back to the plain command and is listed in the plan.

use super::format::Changes;
use super::scan::LineKind;
use super::{Editor, Selection};

#[derive(Clone, Copy, PartialEq, Eq, Debug)]
enum CtxKind {
    Quote,
    Bullet,
    Ordered,
}

/// One level of markup around the caret: a quote or a list item (`Context` in lang-markdown).
#[derive(Clone, Debug)]
struct Ctx {
    kind: CtxKind,
    /// Where the markup starts and ends, in chars of its line.
    from: usize,
    to: usize,
    space_after: String,
    /// `>`, `-` (or `- [ ]`), or the delimiter after a number.
    mark: String,
    /// The line the list item starts on.
    item: Option<usize>,
    number: u64,
}

impl Ctx {
    /// The markup as blanks: `>` kept for a quote, spaces for a list marker.
    fn blank(&self, max_width: Option<usize>, trailing: bool) -> String {
        let mut result = String::from(if self.kind == CtxKind::Quote { ">" } else { "" });
        match max_width {
            Some(width) => {
                while result.chars().count() < width {
                    result.push(' ');
                }
                result
            }
            None => {
                let width = (self.to - self.from).saturating_sub(self.space_after.len());
                while result.chars().count() < width {
                    result.push(' ');
                }
                if trailing {
                    result.push_str(&self.space_after);
                }
                result
            }
        }
    }

    /// The markup of the next item: the number goes up by `add` in a numbered list.
    fn marker(&self, add: u64) -> String {
        let number = if self.kind == CtxKind::Ordered { (self.number + add).to_string() } else { String::new() };
        format!("{number}{}{}", self.mark, self.space_after)
    }
}

/// `countColumn(text, 4, to)`: the column of char `to`, a tab reaching the next multiple of four.
fn column(chars: &[char], to: usize) -> usize {
    chars[..to.min(chars.len())].iter().fold(0, |col, c| if *c == '\t' { col + 4 - col % 4 } else { col + 1 })
}

/// The list item whose marker starts at char `at` of `chars`, if one does.
fn list_ctx(chars: &[char], at: usize, item: Option<usize>) -> Option<Ctx> {
    let spaces = |from: usize| chars[from.min(chars.len())..].iter().take_while(|c| **c == ' ').count();
    match chars.get(at)? {
        '-' | '+' | '*' => {
            // `([-+*])( {1,4}\[[ xX]\])?( +)`
            let mut end = at + 1;
            let mut mark = chars[at].to_string();
            let gap = spaces(end);
            if (1..=4).contains(&gap)
                && chars.get(end + gap) == Some(&'[')
                && matches!(chars.get(end + gap + 1), Some(' ' | 'x' | 'X'))
                && chars.get(end + gap + 2) == Some(&']')
                && spaces(end + gap + 3) > 0
            {
                mark.extend(std::iter::repeat_n(' ', gap));
                mark.push_str("[ ]");
                end += gap + 3;
            }
            let mut after = spaces(end);
            if after == 0 {
                return None;
            }
            let mut len = end - at + after;
            if after > 4 {
                after -= 4;
                len -= 4;
            }
            Some(Ctx { kind: CtxKind::Bullet, from: at, to: at + len, space_after: " ".repeat(after), mark, item, number: 0 })
        }
        c if c.is_ascii_digit() => {
            // `\d+([.)])( *)`
            let digits = chars[at..].iter().take_while(|c| c.is_ascii_digit()).count();
            let delimiter = *chars.get(at + digits).filter(|c| matches!(c, '.' | ')'))?;
            let mut after = spaces(at + digits + 1);
            let mut len = digits + 1 + after;
            if after >= 4 {
                after -= 4;
                len -= 4;
            }
            let number = chars[at..at + digits].iter().collect::<String>().parse().ok()?;
            Some(Ctx {
                kind: CtxKind::Ordered,
                from: at,
                to: at + len,
                space_after: " ".repeat(after),
                mark: delimiter.to_string(),
                item,
                number,
            })
        }
        _ => None,
    }
}

impl Editor {
    fn line_chars(&self, line: usize) -> Vec<char> {
        self.line_text(line).chars().collect()
    }

    /// The items of the list that the item on `line` belongs to, in order, and its place in them.
    fn list_items(&self, line: usize) -> (Vec<usize>, usize) {
        let depth = self.lines[line].depth;
        let class = |editor: &Self, at: usize| -> Option<char> {
            // A different bullet character or number delimiter starts another list.
            let chars = editor.line_chars(at);
            let start = chars.iter().take_while(|c| matches!(c, ' ' | '\t')).count();
            list_ctx(&chars, start, None).and_then(|ctx| ctx.mark.chars().next())
        };
        let own = class(self, line);
        let mut items = vec![line];
        let mut at = line;
        while at > 0 {
            at -= 1;
            let record = &self.lines[at];
            if record.carry.lists.depth() < usize::from(depth) {
                break;
            }
            if record.depth == depth {
                if class(self, at) != own {
                    break;
                }
                items.push(at);
            }
        }
        items.reverse();
        let index = items.len() - 1;
        for at in line + 1..self.lines.len() {
            let record = &self.lines[at];
            if record.carry.lists.depth() < usize::from(depth) {
                break;
            }
            if record.depth == depth {
                if class(self, at) != own {
                    break;
                }
                items.push(at);
            }
        }
        (items, index)
    }

    /// The markup around the caret on `line`, outermost first.
    fn contexts(&self, line: usize) -> Vec<Ctx> {
        let chars = self.line_chars(line);
        let indent = chars.iter().take_while(|c| matches!(c, ' ' | '\t')).count();
        let mut contexts = Vec::new();
        match self.lines[line].kind {
            LineKind::ListItem { .. } | LineKind::Task { .. } => {
                // The items this one is nested in, nearest last.
                let mut parents = Vec::new();
                let mut want = self.lines[line].depth.saturating_sub(1);
                let mut at = line;
                while want > 0 && at > 0 {
                    at -= 1;
                    let depth = self.lines[at].depth;
                    if depth == want {
                        parents.push(at);
                        want -= 1;
                    } else if depth != 0 && depth < want {
                        break;
                    }
                }
                for parent in parents.into_iter().rev() {
                    let text = self.line_chars(parent);
                    let start = text.iter().take_while(|c| matches!(c, ' ' | '\t')).count();
                    contexts.extend(list_ctx(&text, start, Some(parent)));
                }
                contexts.extend(list_ctx(&chars, indent, Some(line)));
            }
            LineKind::Quote => {
                let mut at = indent;
                while chars.get(at) == Some(&'>') {
                    let space = usize::from(chars.get(at + 1) == Some(&' '));
                    contexts.push(Ctx {
                        kind: CtxKind::Quote,
                        from: at,
                        to: at + 1 + space,
                        space_after: " ".repeat(space),
                        mark: ">".to_owned(),
                        item: None,
                        number: 0,
                    });
                    at += 1 + space;
                    let gap = chars[at.min(chars.len())..].iter().take(3).take_while(|c| **c == ' ').count();
                    if chars.get(at + gap) == Some(&'>') {
                        at += gap;
                    }
                }
                // A list inside the quote: its marker is on this line, its siblings are not known.
                let start = at + chars[at.min(chars.len())..].iter().take_while(|c| **c == ' ').count();
                contexts.extend(list_ctx(&chars, start, None));
            }
            _ => {}
        }
        contexts
    }

    /// `renumberList`: the numbers of the items after `item` follow it, while they were in sequence.
    fn renumber(&self, item: usize, offset: i64, changes: &mut Changes) {
        let (items, index) = self.list_items(item);
        let mut previous: Option<u64> = None;
        for &line in &items[index..] {
            let chars = self.line_chars(line);
            let indent = chars.iter().take_while(|c| matches!(c, ' ' | '\t')).count();
            let digits = chars[indent..].iter().take_while(|c| c.is_ascii_digit()).count();
            let Ok(number) = chars[indent..indent + digits].iter().collect::<String>().parse::<u64>() else { return };
            if let Some(previous) = previous {
                if number != previous + 1 {
                    return;
                }
                let start = self.line_start(line) + indent;
                changes.push(start, start + digits, (previous as i64 + 2 + offset).to_string());
            }
            previous = Some(number);
        }
    }

    /// Whether the list `item` is in has a blank line between its first two items.
    fn is_loose(&self, item: usize) -> bool {
        let (items, _) = self.list_items(item);
        items.get(1).is_some_and(|&second| second > 0 && self.lines[second - 1].kind == LineKind::Blank)
    }

    /// `insertNewlineContinueMarkup`. Returns false when the caret is not in list or quote
    /// markup, so the plain newline runs instead.
    pub(crate) fn newline_continue_markup(&mut self, now: u64) -> bool {
        if !self.sel.is_empty() {
            return false;
        }
        let pos = self.sel.head;
        let line = self.rope.char_to_line(pos);
        let line_from = self.line_start(line);
        let col = pos - line_from;
        let chars = self.line_chars(line);
        let mut contexts = self.contexts(line);
        while contexts.last().is_some_and(|ctx| ctx.from > col) {
            contexts.pop();
        }
        let Some(inner) = contexts.last().cloned() else { return false };
        let markup_end = inner.to - inner.space_after.len();
        if markup_end > col {
            return false;
        }
        let rest_is_blank = chars[inner.to.min(chars.len())..].iter().all(|c| c.is_whitespace());
        let empty_line = col >= markup_end && rest_is_blank;
        let outer = contexts.len().checked_sub(2).map(|index| contexts[index].clone());
        let mut changes = Changes::default();

        // An empty item: Enter leaves the list (or goes one level out).
        if let Some(item) = inner.item.filter(|_| empty_line && inner.kind != CtxKind::Quote) {
            let (_, index) = self.list_items(item);
            let after_blank =
                line > 0 && self.line_text(line - 1).chars().all(|c| c.is_whitespace() || c == '>');
            if index != 1 || after_blank {
                let (delete_to, insert) = match &outer {
                    Some(next) if next.item.is_some() => (line_from + next.from, next.marker(1)),
                    Some(next) => (line_from + next.to, String::new()),
                    None => (line_from, String::new()),
                };
                let caret = delete_to + insert.chars().count();
                changes.push(delete_to, pos, insert);
                if inner.kind == CtxKind::Ordered {
                    self.renumber(item, -2, &mut changes);
                }
                if let Some(next) = &outer
                    && next.kind == CtxKind::Ordered
                    && let Some(next_item) = next.item
                {
                    self.renumber(next_item, 0, &mut changes);
                }
                self.change(changes, Selection::caret(caret), now);
            } else {
                // The second item of a tight list: a blank line goes in above it.
                let insert = self.blank_line(&contexts, &chars);
                let caret = pos + insert.chars().count() + 1;
                changes.push(line_from, line_from, format!("{insert}\n"));
                self.change(changes, Selection::caret(caret), now);
            }
            return true;
        }
        // An empty item of a list inside a quote, or anything else with no item line: one level out.
        if inner.kind != CtxKind::Quote && inner.item.is_none() && empty_line {
            let delete_to = line_from + outer.as_ref().map_or(0, |next| next.to);
            changes.push(delete_to, pos, "");
            self.change(changes, Selection::caret(delete_to), now);
            return true;
        }
        // Two empty quoted lines in a row end the quote.
        if inner.kind == CtxKind::Quote && empty_line && line > 0 {
            let previous = self.line_chars(line - 1);
            let trimmed = previous.iter().rposition(|c| !c.is_whitespace()).map_or(0, |at| at + 1);
            if trimmed > 0 && previous[trimmed - 1] == '>' && trimmed - 1 == inner.from {
                let previous_from = self.line_start(line - 1);
                changes.push(previous_from + inner.from, previous_from + previous.len(), "");
                changes.push(line_from + inner.from, line_from + chars.len(), "");
                let selection = changes.map_selection(self.sel, -1);
                self.change(changes, selection, now);
                return true;
            }
        }

        if inner.kind == CtxKind::Ordered
            && let Some(item) = inner.item
        {
            self.renumber(item, 0, &mut changes);
        }
        let mut insert = String::new();
        let last = contexts.len() - 1;
        for (index, ctx) in contexts.iter().enumerate() {
            if index == last {
                insert.push_str(&ctx.marker(1));
            } else {
                let width = column(&chars, contexts[index + 1].from).saturating_sub(insert.chars().count());
                insert.push_str(&ctx.blank(Some(width), true));
            }
        }
        let mut from = col;
        while from > 0 && chars[from - 1].is_whitespace() {
            from -= 1;
        }
        if inner.item.is_some_and(|item| self.is_loose(item)) {
            insert = format!("{}\n{insert}", self.blank_line(&contexts, &chars));
        }
        let caret = line_from + from + insert.chars().count() + 1;
        changes.push(line_from + from, pos, format!("\n{insert}"));
        self.change(changes, Selection::caret(caret), now);
        true
    }

    /// `blankLine`: the markup of the levels outside the innermost one, as blanks.
    fn blank_line(&self, contexts: &[Ctx], chars: &[char]) -> String {
        let mut insert = String::new();
        let Some(last) = contexts.len().checked_sub(2) else { return insert };
        for index in 0..=last {
            let width =
                (index < last).then(|| column(chars, contexts[index + 1].from).saturating_sub(insert.chars().count()));
            insert.push_str(&contexts[index].blank(width, index < last));
        }
        insert
    }

    /// `deleteMarkupBackward`: directly behind list or quote markup, Backspace takes one level of
    /// it away — a list marker first turns into blanks, so the text stays aligned with its list.
    /// Returns false when the caret is somewhere else.
    pub(crate) fn delete_markup_backward(&mut self, now: u64) -> bool {
        if !self.sel.is_empty() {
            return false;
        }
        let pos = self.sel.head;
        let line = self.rope.char_to_line(pos);
        let line_from = self.line_start(line);
        let col = pos - line_from;
        let chars = self.line_chars(line);
        let mut contexts = self.contexts(line);
        if contexts.is_empty() && col > 0 && chars[..col].iter().all(|c| *c == ' ') && line > 0 {
            // Blanks under a list item: the item is the markup the blanks stand for.
            let open = self.lines[line - 1].carry.lists.depth();
            let item = (0..line).rev().find(|&at| open > 0 && usize::from(self.lines[at].depth) == open);
            if let Some(item) = item {
                let text = self.line_chars(item);
                let start = text.iter().take_while(|c| matches!(c, ' ' | '\t')).count();
                contexts.extend(list_ctx(&text, start, Some(item)));
            }
        }
        let Some(inner) = contexts.last() else { return false };
        let space_end = inner.to - inner.space_after.len() + usize::from(!inner.space_after.is_empty());
        let mut changes = Changes::default();
        // Extra blanks behind the markup go first.
        if col > space_end && chars[space_end.min(col)..col].iter().all(|c| c.is_whitespace()) {
            changes.push(line_from + space_end, pos, "");
            self.change(changes, Selection::caret(line_from + space_end), now);
            return true;
        }
        let on_own_line = inner.item.is_none_or(|item| item >= line);
        let only_blanks = chars[..inner.to.min(chars.len())].iter().all(|c| c.is_whitespace());
        if col == space_end && (on_own_line || only_blanks) {
            let start = line_from + inner.from;
            let has_markup = chars[inner.from.min(chars.len())..inner.to.min(chars.len())].iter().any(|c| !c.is_whitespace());
            let later_item = inner.item.is_some_and(|item| item == line && self.list_items(item).1 > 0);
            if later_item && has_markup {
                let width = column(&chars, inner.to) - column(&chars, inner.from);
                let insert = inner.blank(Some(width), true);
                let caret = start + insert.chars().count();
                changes.push(start, line_from + inner.to, insert);
                self.change(changes, Selection::caret(caret), now);
                return true;
            }
            if start < pos {
                changes.push(start, pos, "");
                self.change(changes, Selection::caret(start), now);
                return true;
            }
        }
        false
    }
}
