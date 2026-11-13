//! `[[` completion (K2): `wikiLinkSource` of `shared/ui/src/lib/editor/wikiLinkExtension.ts`
//! with the targets `surface.ts` gives it — the notes, their headings and blocks, the open
//! note's own headings — and the "create new note" entry at the end.
//!
//! The editor says what is being completed and with what ([`Editor::completions`]) and puts the
//! chosen link in ([`Editor::complete`]); the popup that shows the options is the app's.

use std::collections::HashMap;

use super::history::EditKind;
use super::inline::{self, Face};
use super::{Editor, LineKind, LinkContext, Selection};
use crate::knowledge::normalize;

/// CodeMirror draws at most this many options (`maxRenderedOptions`).
pub const MAX_OPTIONS: usize = 100;

/// What choosing an option does.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Choice {
    /// Write `[[target]]`.
    Link(String),
    /// Make a note with this title first, then link to it by the title it got.
    Create(String),
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Completion {
    pub label: String,
    /// `heading 2` or `block`, for a part of a note.
    pub detail: Option<String>,
    pub choice: Choice,
}

/// The options for the `[[…` before the caret.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Completions {
    /// Where the `[[` starts, in chars of the document.
    pub from: usize,
    /// What was typed after `[[`.
    pub query: String,
    pub options: Vec<Completion>,
}

impl LinkContext {
    /// The options for `query`, in the order the desktop lists them.
    pub fn completions(&self, query: &str) -> Vec<Completion> {
        let index = &self.index;
        let hash = query.find('#');
        let mut options = Vec::new();
        // `surface.ts` `targets`: a note is linked by its title when no other note has it.
        let mut titles: HashMap<String, u32> = HashMap::new();
        let target_of = |title: &str, id: &str, titles: &mut HashMap<String, u32>| {
            if titles.is_empty() {
                for note in index.notes() {
                    *titles.entry(note.title.to_lowercase()).or_default() += 1;
                }
            }
            if titles.get(&title.to_lowercase()) == Some(&1) {
                title.to_owned()
            } else {
                format!("note:{id}")
            }
        };
        match hash {
            None => {
                let wanted = normalize(query);
                for position in 0..index.len() {
                    if options.len() >= MAX_OPTIONS {
                        break;
                    }
                    let note = index.note(position);
                    let aliases = &index.metadata_at(position).aliases;
                    let named = std::iter::once(&note.title).chain(aliases);
                    if !named.into_iter().any(|name| normalize(name).contains(&wanted)) {
                        continue;
                    }
                    options.push(Completion {
                        label: note.title.clone(),
                        detail: None,
                        choice: Choice::Link(target_of(&note.title, &note.id, &mut titles)),
                    });
                }
                let name = query.trim();
                options.push(Completion {
                    label: if name.is_empty() {
                        "create new note".to_owned()
                    } else {
                        format!("create new note: {name}")
                    },
                    detail: None,
                    choice: Choice::Create(name.to_owned()),
                });
            }
            Some(hash) => {
                let (wanted_note, wanted_section) =
                    (normalize(&query[..hash]), normalize(&query[hash + 1..]));
                for position in 0..index.len() {
                    let note = index.note(position);
                    let metadata = index.metadata_at(position);
                    let own = note.id == self.note_id;
                    if wanted_note.is_empty() && !own {
                        continue;
                    }
                    let target = target_of(&note.title, &note.id, &mut titles);
                    // With a name before `#`: the parts of the notes called exactly that (by
                    // title, by what a link to them is written as, or by an alias).
                    let named = wanted_note.is_empty()
                        || [&note.title, &target]
                            .into_iter()
                            .map(|name| name.split('#').next().unwrap_or(""))
                            .chain(metadata.aliases.iter().map(String::as_str))
                            .any(|name| normalize(name) == wanted_note);
                    if !named {
                        continue;
                    }
                    let headings = metadata
                        .headings
                        .iter()
                        .filter(|heading| normalize(&heading.title).contains(&wanted_section));
                    if !wanted_note.is_empty() {
                        for heading in headings.clone() {
                            options.push(Completion {
                                label: format!("{}#{}", note.title, heading.title),
                                detail: Some(format!("heading {}", heading.level)),
                                choice: Choice::Link(format!("{target}#{}", heading.title)),
                            });
                        }
                        for block in &metadata.blocks {
                            if normalize(&format!("^{}", block.id)).contains(&wanted_section) {
                                options.push(Completion {
                                    label: format!("{}#^{}", note.title, block.id),
                                    detail: Some("block".to_owned()),
                                    choice: Choice::Link(format!("{target}#^{}", block.id)),
                                });
                            }
                        }
                    }
                    if own && wanted_note.is_empty() {
                        for heading in headings {
                            options.push(Completion {
                                label: format!("#{}", heading.title),
                                detail: Some(format!("heading {}", heading.level)),
                                choice: Choice::Link(format!("#{}", heading.title)),
                            });
                        }
                    }
                    if options.len() >= MAX_OPTIONS {
                        options.truncate(MAX_OPTIONS);
                        break;
                    }
                }
            }
        }
        options
    }
}

impl Editor {
    /// Where the `[[…` being typed starts and what follows it: `matchBefore(/\[\[[^\[\]\n|]*$/)`
    /// with `isLiteral` — nothing inside code, a comment, or after a backslash.
    fn completion_query(&self) -> Option<(usize, String)> {
        if !self.sel.is_empty() || self.mode == super::Mode::Reading {
            return None;
        }
        let head = self.sel.head;
        let line = self.rope.char_to_line(head);
        let record = self.lines[line];
        if matches!(record.kind, LineKind::FenceOpen | LineKind::FenceBody | LineKind::FenceClose) {
            return None;
        }
        let start = self.line_start(line);
        let before: Vec<char> = self.rope.slice(start..head).chars().collect();
        let typed = before.iter().rev().take_while(|c| !matches!(c, '[' | ']' | '|')).count();
        let open = before.len().checked_sub(typed + 2)?;
        if before[open] != '[' || before[open + 1] != '[' {
            return None;
        }
        let slashes = before[..open].iter().rev().take_while(|&&c| c == '\\').count();
        if slashes % 2 == 1 {
            return None;
        }
        // Code and comments, as the inline pass sees the line.
        let in_comment = line > 0 && self.lines[line - 1].carry.comment;
        let text = self.line_text(line);
        let (spans, _) = inline::spans_and_links(&text, record.kind, record.depth, in_comment);
        let at = (open + 1) as u32;
        let literal = spans
            .iter()
            .any(|span| span.start <= at && at < span.end && span.face.has(Face::CODE | Face::COMMENT));
        if literal {
            return None;
        }
        Some((start + open, before[open + 2..].iter().collect()))
    }

    /// K2: what the `[[…` before the caret can be completed to, if the caret is in one.
    pub fn completions(&self) -> Option<Completions> {
        let (from, query) = self.completion_query()?;
        let options = self.links.as_ref()?.completions(&query);
        Some(Completions { from, query, options })
    }

    /// `insertLink`: replaces everything from the `[[` at `from` to the caret, and the closing
    /// brackets already after it, with `[[target]]`. The caret ends after the link.
    pub fn complete(&mut self, from: usize, target: &str, now: u64) {
        let head = self.sel.head;
        if from > head {
            return;
        }
        let closers = (0..2).take_while(|&i| self.char_at(head + i) == Some(']')).count();
        let link = format!("[[{target}]]");
        let after = Selection::caret(from + link.chars().count());
        self.edit(vec![(from, head + closers - from, link)], after, EditKind::Other, now);
        self.pending_closers.clear();
        self.history.seal();
        self.ensure_caret_visible();
    }
}
