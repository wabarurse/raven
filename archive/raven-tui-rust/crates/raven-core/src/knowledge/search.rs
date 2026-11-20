//! `searchNotes`, `quickSwitchNotes`, `noteAttachmentReferences`: what the search section, the
//! quick switcher and the graph's attachment edges ask of the index.
//!
//! The answers are the TypeScript's; the work is not. The lower-cased text and the normalized
//! names are kept by the index instead of being made again for every note on every keystroke,
//! a search token is compiled once and run over each note with `memmem`, results are ordered by
//! collation keys the index already holds, and the excerpt of a result is made when a row asks
//! for it ([`SearchHit::excerpt`]) rather than for every match.

use memchr::memmem;

use super::chars::{byte_of_unit, normalize, unit_of_byte, unquote};
use super::index::NoteIndex;
use super::parse::js_prose_mask;
use super::strip::note_excerpt;
use crate::Note;
use crate::graph::NoteGraphReference;
use crate::text::is_js_space;

/// How long a search result's excerpt is, in JavaScript's units (`noteExcerpt`'s default).
pub const EXCERPT_LENGTH: usize = 150;

/// One note a search found.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct SearchHit {
    /// Which note: its position in the index (`NoteIndex::note`).
    pub position: usize,
    /// Where the last word of the query that is in the text was found — a byte offset into the
    /// note, on a character boundary; `0` when the match is in the title or a filter.
    pub offset: usize,
    /// `100` for a title that is the word, `30` for a title or alias that has it, `10` for the
    /// text alone; summed over the query's words.
    pub score: u32,
    /// The offset as the desktop has it: JavaScript's units, counted in the lower-cased text.
    unit: usize,
}

impl SearchHit {
    /// The line the result shows: the text around the match, markdown stripped.
    pub fn excerpt(&self, index: &NoteIndex) -> String {
        note_excerpt(&index.note(self.position).content, self.unit, EXCERPT_LENGTH)
    }

    /// [`SearchHit::offset`] in JavaScript's units.
    pub fn unit_offset(&self) -> usize {
        self.unit
    }
}

/// `query.match(/(?:[^\s"]+|"[^"]*")+/g)`: words, with `"quoted phrases"` kept whole wherever
/// they sit in a word. A quote that never closes belongs to no word.
fn tokens(query: &str) -> Vec<&str> {
    let bytes = query.as_bytes();
    let mut found = Vec::new();
    let mut at = 0;
    while at < query.len() {
        let start = at;
        while let Some(c) = query[at..].chars().next() {
            if c == '"' {
                match memchr::memchr(b'"', &bytes[at + 1..]) {
                    Some(close) => at += close + 2,
                    None => break,
                }
            } else if is_js_space(c) {
                break;
            } else {
                at += c.len_utf8();
            }
        }
        if at > start {
            found.push(&query[start..at]);
        } else {
            at += query[at..].chars().next().map_or(1, char::len_utf8);
        }
    }
    found
}

/// One word of a query, ready to be asked of every note.
enum Term<'a> {
    /// `tag:work`, `tag:#work`.
    Tag(&'a str),
    /// `path:part of a title`.
    Path(&'a str),
    /// `task:todo` — an unticked box; `task:done` — a ticked one.
    Task { done: bool },
    /// Anything else: in the title, an alias or the text.
    Text { word: &'a str, finder: memmem::Finder<'a> },
}

impl<'a> Term<'a> {
    fn of(word: &'a str) -> Self {
        if let Some(tag) = word.strip_prefix("tag:") {
            Term::Tag(tag.strip_prefix('#').unwrap_or(tag))
        } else if let Some(path) = word.strip_prefix("path:") {
            Term::Path(path)
        } else if word == "task:todo" || word == "task:done" {
            Term::Task { done: word == "task:done" }
        } else {
            Term::Text { word, finder: memmem::Finder::new(word) }
        }
    }
}

/// `searchNotes`: the notes that have every word of `query`, best first, ties in title order.
///
/// A word is looked for in the title, the aliases and the text, without case. `"two words"` is
/// one word; `tag:`, `path:`, `task:todo` and `task:done` filter instead of scoring. An empty
/// query is every note, by title.
pub fn search_notes(index: &NoteIndex, query: &str) -> Vec<SearchHit> {
    let words: Vec<String> = tokens(query).into_iter().map(|raw| normalize(unquote(raw))).collect();
    let terms: Vec<Term<'_>> = words.iter().map(|word| Term::of(word)).collect();
    let mut hits: Vec<SearchHit> =
        (0..index.len()).filter_map(|position| hit(index, position, &terms)).collect();
    hits.sort_by(|a, b| {
        b.score
            .cmp(&a.score)
            .then_with(|| index.title_sort_key_at(a.position).cmp(index.title_sort_key_at(b.position)))
    });
    hits
}

fn hit(index: &NoteIndex, position: usize, terms: &[Term<'_>]) -> Option<SearchHit> {
    let names = index.names_at(position);
    let mut score = 0;
    // A byte offset into the lower-cased text.
    let mut found_at = None;
    for term in terms {
        match term {
            Term::Tag(tag) => {
                if !index.metadata_at(position).tags.iter().any(|have| normalize(have) == *tag) {
                    return None;
                }
            }
            Term::Path(part) => {
                if !names[0].contains(part) {
                    return None;
                }
            }
            Term::Task { done } => {
                // `/- \[ \]/` and `/- \[x\]/i`. Nothing but `X` lowers to `x`, so the lower-cased
                // text answers both.
                let needle: &[u8] = if *done { b"- [x]" } else { b"- [ ]" };
                memmem::find(index.lower_at(position).as_bytes(), needle)?;
            }
            Term::Text { word, finder } => {
                let in_text = finder.find(index.lower_at(position).as_bytes());
                let in_name = names.iter().any(|name| name.contains(word));
                if !in_name && in_text.is_none() {
                    return None;
                }
                score += if &*names[0] == *word {
                    100
                } else if in_name {
                    30
                } else {
                    10
                };
                found_at = in_text.or(found_at);
            }
        }
    }
    // The desktop takes the position it found in the lower-cased text for a position in the
    // note. They differ only where lower-casing changes a character's length; kept as it is,
    // so the excerpt is the same one.
    let unit = found_at.map_or(0, |byte| unit_of_byte(index.lower_at(position), byte));
    let offset = match found_at {
        None | Some(0) => 0,
        Some(_) => byte_of_unit(&index.note(position).content, unit).0,
    };
    Some(SearchHit { position, offset, score, unit })
}

/// How well one name answers a quick-switch query; `None` when it does not.
fn quick_score(name: &str, query: &str) -> Option<i64> {
    if query.is_empty() {
        return Some(0);
    }
    if name == query {
        return Some(1000);
    }
    if let Some(at) = name.find(query) {
        return Some(500 - unit_of_byte(name, at) as i64);
    }
    // The query's letters in order, anywhere: the fewer letters skipped, the better. Positions
    // are JavaScript's — one past the start of the letter found, even when it is two units long.
    let (mut byte, mut unit, mut gap) = (0, 0, 0);
    for letter in query.chars() {
        let next = byte + name[byte..].find(letter)?;
        let next_unit = unit_of_byte(name, next);
        gap += next_unit as i64 - unit;
        unit = next_unit as i64 + 1;
        byte = next + letter.len_utf8();
    }
    Some(100 - gap)
}

/// `quickSwitchNotes`: the notes whose title or an alias answers `query`, best first, as
/// positions in the index. The name itself beats a name that contains the query (earlier is
/// better), which beats the query's letters scattered through a name; an empty query is every
/// note in the list's order.
pub fn quick_switch_notes(index: &NoteIndex, query: &str) -> Vec<usize> {
    let query = normalize(query);
    let mut found: Vec<(i64, usize)> = (0..index.len())
        .filter_map(|position| {
            let best = index.names_at(position).iter().filter_map(|name| quick_score(name, &query)).max()?;
            (best >= 0).then_some((best, position))
        })
        .collect();
    found.sort_by_key(|&(score, _)| std::cmp::Reverse(score));
    found.into_iter().map(|(_, position)| position).collect()
}

/// A stored file a note can show: its id, and the address a note would link it by.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct NoteFile<'a> {
    pub id: &'a str,
    pub url: &'a str,
}

/// A note that shows a file: an edge of the graph, `target` being `file:<id>`.
pub type AttachmentReference = NoteGraphReference;

fn starts_with_ignore_case(bytes: &[u8], prefix: &[u8]) -> bool {
    bytes.len() >= prefix.len() && bytes[..prefix.len()].eq_ignore_ascii_case(prefix)
}

/// `/\/(?:api\/)?files\/([^/\s]+)\/(?:content|thumbnail|original\.[a-z0-9]+)/gi`: the ids of
/// the files whose content addresses are written in `prose`.
fn linked_file_ids(prose: &str) -> Vec<&str> {
    let bytes = prose.as_bytes();
    let mut ids = Vec::new();
    let mut at = 0;
    while let Some(found) = memchr::memchr(b'/', &bytes[at..]) {
        let slash = at + found;
        at = slash + 1;
        let mut id = slash + 1;
        if starts_with_ignore_case(&bytes[id..], b"api/files/") {
            id += 4;
        }
        if !starts_with_ignore_case(&bytes[id..], b"files/") {
            continue;
        }
        id += 6;
        let length = prose[id..].find(|c: char| c == '/' || is_js_space(c)).unwrap_or(prose.len() - id);
        let rest = &bytes[id + length..];
        if length == 0 || rest.first() != Some(&b'/') {
            continue;
        }
        let rest = &rest[1..];
        let part = if starts_with_ignore_case(rest, b"content") {
            7
        } else if starts_with_ignore_case(rest, b"thumbnail") {
            9
        } else if starts_with_ignore_case(rest, b"original.") {
            match rest[9..].iter().take_while(|b| b.is_ascii_alphanumeric()).count() {
                0 => continue,
                extension => 9 + extension,
            }
        } else {
            continue;
        };
        ids.push(&prose[id..id + length]);
        at = id + length + 1 + part;
    }
    ids
}

/// `noteAttachmentReferences`: which notes show which stored files — by the file's own address,
/// or by an API content address with its id — outside code and comments. Note by note, then in
/// the files' order.
pub fn note_attachment_references<'a>(
    notes: impl IntoIterator<Item = &'a Note>,
    files: &[NoteFile<'_>],
) -> Vec<AttachmentReference> {
    let mut references = Vec::new();
    if files.is_empty() {
        return references;
    }
    for note in notes {
        // A file cannot be named in fewer characters than the shortest address has.
        if !files.iter().any(|file| file.url.is_empty()) && !note.content.contains('/') {
            continue;
        }
        let prose = js_prose_mask(&note.content);
        let ids = linked_file_ids(&prose);
        for file in files {
            if prose.contains(file.url) || ids.contains(&file.id) {
                references.push(NoteGraphReference {
                    source_id: note.id.clone(),
                    target_id: None,
                    target: format!("file:{}", file.id),
                });
            }
        }
    }
    references
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn a_query_splits_into_words_and_phrases() {
        assert_eq!(tokens("  one  two\tthree "), ["one", "two", "three"]);
        assert_eq!(tokens(r#""a phrase" tag:x"#), [r#""a phrase""#, "tag:x"]);
        assert_eq!(tokens(r#"pre"in side"post"#), [r#"pre"in side"post"#]);
        assert_eq!(tokens(r#"open "never closed"#), ["open", "never", "closed"]);
        assert_eq!(tokens(r#"a"b c"d"e"#), [r#"a"b c"d"#, "e"]);
        assert!(tokens(" \u{a0} ").is_empty());
    }

    #[test]
    fn file_addresses_are_found_once_each() {
        assert_eq!(linked_file_ids("see /api/files/abc/content and /FILES/d-1/Original.PNG"), ["abc", "d-1"]);
        assert_eq!(linked_file_ids("/files/files/content/thumbnail"), ["files"]);
        assert!(
            linked_file_ids("/files//content /files/a b/content /files/a/original. /files/a/other")
                .is_empty()
        );
    }

    #[test]
    fn scattered_letters_score_by_what_they_skip() {
        assert_eq!(quick_score("first note", "frstnt"), Some(100 - 3));
        assert_eq!(quick_score("alpha", "alpha"), Some(1000));
        assert_eq!(quick_score("beta", "eta"), Some(499));
        assert_eq!(quick_score("beta", "ab"), None);
        assert_eq!(quick_score("anything", ""), Some(0));
    }
}
