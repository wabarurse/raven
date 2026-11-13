//! Find in note (E11): the matches of a query, the one the selection is on, next and previous.
//! The behaviour is `shared/notesEngine/src/simpleSearchPanel.ts` over CodeMirror's search:
//! case-insensitive, literal, wrapping around at either end.

use super::{Editor, Selection};

pub(crate) struct Find {
    query: String,
    /// The query, case-folded.
    needle: Vec<char>,
    /// Every match as a char range, in document order.
    matches: Vec<(usize, usize)>,
    /// The document revision the matches are for.
    revision: u64,
}

/// CodeMirror folds case with `toLowerCase`; one char to one char keeps offsets aligned.
fn fold(c: char) -> char {
    if c.is_ascii() { c.to_ascii_lowercase() } else { c.to_lowercase().next().unwrap_or(c) }
}

impl Find {
    /// The matches that overlap chars `from..to`.
    pub(crate) fn matches_in(&self, from: usize, to: usize) -> &[(usize, usize)] {
        let first = self.matches.partition_point(|range| range.1 <= from);
        let last = self.matches.partition_point(|range| range.0 < to);
        &self.matches[first..last.max(first)]
    }
}

impl Editor {
    /// Opens the find bar's search or changes its query. The selection does not move.
    pub fn find_set(&mut self, query: &str) {
        let needle: Vec<char> = query.chars().map(fold).collect();
        self.find = Some(Find { query: query.to_owned(), needle, matches: Vec::new(), revision: u64::MAX });
        self.refresh_find();
    }

    pub fn find_close(&mut self) {
        self.find = None;
    }

    /// The query, while the search is open.
    pub fn find_query(&self) -> Option<&str> {
        self.find.as_ref().map(|find| find.query.as_str())
    }

    /// `(current, total)`: the 1-based index of the match the selection starts in (0 when it is
    /// in none) and the number of matches.
    pub fn find_status(&self) -> Option<(usize, usize)> {
        let find = self.find.as_ref()?;
        let from = self.sel.from();
        let current = find.matches.iter().rposition(|&(start, end)| start <= from && end >= from);
        Some((current.map_or(0, |index| index + 1), find.matches.len()))
    }

    /// Selects the next match after the selection, wrapping to the first. Returns whether there is one.
    pub fn find_next(&mut self) -> bool {
        self.refresh_find();
        let Some(find) = &self.find else { return false };
        let to = self.sel.to();
        let next = find.matches.iter().find(|range| range.0 >= to).or(find.matches.first()).copied();
        self.select_match(next)
    }

    /// Selects the match before the selection, wrapping to the last.
    pub fn find_prev(&mut self) -> bool {
        self.refresh_find();
        let Some(find) = &self.find else { return false };
        let from = self.sel.from();
        let previous =
            find.matches.iter().rev().find(|range| range.1 <= from).or(find.matches.last()).copied();
        self.select_match(previous)
    }

    fn select_match(&mut self, range: Option<(usize, usize)>) -> bool {
        let Some((from, to)) = range else { return false };
        self.sel = Selection { anchor: from, head: to };
        self.stick_end = false;
        self.after_motion(false);
        self.ensure_caret_visible();
        true
    }

    /// Recomputes the matches when the document has changed since they were found.
    pub(crate) fn refresh_find(&mut self) {
        let revision = self.revision;
        let Some(find) = &mut self.find else { return };
        if find.revision == revision {
            return;
        }
        find.revision = revision;
        find.matches.clear();
        if find.needle.is_empty() {
            return;
        }
        let needle = &find.needle;
        let first = needle[0];
        let mut line_start = 0;
        let mut folded: Vec<char> = Vec::new();
        for line in self.rope.lines() {
            folded.clear();
            for chunk in line.chunks() {
                folded.extend(chunk.chars().map(fold));
            }
            let last_start = folded.len().saturating_sub(needle.len());
            let mut at = 0;
            while at <= last_start && at + needle.len() <= folded.len() {
                if folded[at] == first && folded[at..at + needle.len()] == needle[..] {
                    find.matches.push((line_start + at, line_start + at + needle.len()));
                    at += needle.len();
                } else {
                    at += 1;
                }
            }
            line_start += folded.len();
        }
    }
}
