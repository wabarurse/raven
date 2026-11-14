//! Links as the note index sees them (K1, K3, K5, K6): which note a `[[link]]` leads to, what a
//! rendered link is labelled, which ones lead nowhere, and what following one means.
//!
//! The editor finds the links of a line in the inline pass ([`inline::Link`]); the index says
//! where they lead. The app hands the index in with [`Editor::set_index`] whenever it changes.

use std::sync::Arc;

use super::inline::{self, Link, LinkKind};
use super::layout::LinkDecor;
use super::{Editor, Form, LineKind};
use crate::app_links::{AppLinkId, match_app_link};
use crate::knowledge::NoteIndex;

/// The note index and the note being edited: what links are resolved against.
#[derive(Clone)]
pub struct LinkContext {
    pub index: Arc<NoteIndex>,
    pub note_id: String,
}

/// What following a link asks of the app (`surface.ts` `open` and its `click` handler).
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Follow {
    /// Open the note, at a byte offset of its text when the link names a heading or a block.
    Note { id: String, offset: Option<usize> },
    /// No note has the name: make one with this title and open it.
    Create { title: String },
    /// A web address, for the system's browser.
    External { url: String },
    /// The link cannot be followed; the text is what the note pane says about it.
    Error(String),
    /// Nothing to do (several notes share the name; a `scheme:` target).
    Nothing,
}

/// The two-letter tag of an app link and its colour (K6: a terminal has no logos).
pub fn app_badge(app: AppLinkId) -> (&'static str, (u8, u8, u8)) {
    match app {
        AppLinkId::Notion => ("NO", (0x9b, 0x9a, 0x97)),
        AppLinkId::Slack => ("SL", (0xe0, 0x1e, 0x5a)),
        AppLinkId::Linear => ("LI", (0x5e, 0x6a, 0xd2)),
        AppLinkId::Github => ("GH", (0x8b, 0x94, 0x9e)),
    }
}

impl LinkContext {
    /// `open` of `surface.ts`: where `target` leads from the note being edited.
    pub fn follow(&self, target: &str) -> Follow {
        let resolved = self.index.resolve_target(&self.note_id, target);
        match resolved.note {
            Some(note) if !resolved.section.is_empty() && resolved.destination.is_none() => {
                Follow::Error(format!("section “{}” was not found in “{}”.", resolved.section, note.title))
            }
            Some(note) => {
                Follow::Note { id: note.id.clone(), offset: resolved.destination.filter(|&at| at > 0) }
            }
            None if !resolved.ambiguous && !has_scheme(target) => {
                let title = target.split('#').next().unwrap_or("").trim();
                if title.is_empty() { Follow::Nothing } else { Follow::Create { title: title.to_owned() } }
            }
            None => Follow::Nothing,
        }
    }

    /// How a link is shown: `refreshLabels` of `surface.ts` for links to notes, the app tag for
    /// links to the web.
    pub fn decor(&self, link: &Link) -> LinkDecor {
        let mut decor =
            LinkDecor { start: link.start, end: link.end, text: link.text, ..LinkDecor::default() };
        match link.kind {
            LinkKind::External => {
                if let Some(found) = match_app_link(&link.target) {
                    decor.badge = Some(app_badge(found.app));
                    // A bare address of an app reads as its label ("WAB-217", "owner/repo#41").
                    if link.text == (link.start, link.end) {
                        decor.label = Some(found.label.into());
                    }
                }
            }
            LinkKind::Embed => {}
            LinkKind::Wiki | LinkKind::Internal => {
                // A link to a file or another kind of thing is not the note index's to judge.
                if has_scheme(&link.target) && !link.target.starts_with("note:") {
                    return decor;
                }
                let resolved = self.index.resolve_target(&self.note_id, &link.target);
                let section = resolved.section;
                decor.missing =
                    resolved.note.is_none() || (!section.is_empty() && resolved.destination.is_none());
                if link.kind == LinkKind::Wiki
                    && !link.alias
                    && let Some(note) = resolved.note
                {
                    let label = if link.target.starts_with('#') {
                        section.to_owned()
                    } else if section.is_empty() {
                        note.title.clone()
                    } else {
                        format!("{} › {section}", note.title)
                    };
                    decor.label = Some(label.into());
                }
            }
        }
        decor
    }
}

/// `/^[a-z]+:/`.
fn has_scheme(target: &str) -> bool {
    let letters = target.bytes().take_while(u8::is_ascii_lowercase).count();
    letters > 0 && target.as_bytes().get(letters) == Some(&b':')
}

impl Editor {
    /// The note index changed, or another note is being edited: links are resolved afresh.
    pub fn set_index(&mut self, index: Arc<NoteIndex>, note_id: &str) {
        let current = |links: &LinkContext| Arc::ptr_eq(&links.index, &index) && links.note_id == note_id;
        if self.links.as_ref().is_some_and(current) {
            return;
        }
        self.links = Some(LinkContext { index, note_id: note_id.to_owned() });
        self.layouts.iter_mut().for_each(|layout| *layout = None);
        // A link's label can be another width than its source.
        self.cell_widths.iter_mut().for_each(|widths| *widths = None);
        self.grids.1.clear();
    }

    pub fn link_context(&self) -> Option<&LinkContext> {
        self.links.as_ref()
    }

    /// The links of a line, in chars of the line. Lines of a code block have none.
    pub(crate) fn line_links(&self, line: usize) -> Vec<Link> {
        let record = self.lines[line];
        if matches!(record.kind, LineKind::FenceOpen | LineKind::FenceBody | LineKind::FenceClose) {
            return Vec::new();
        }
        let in_comment = line > 0 && self.lines[line - 1].carry.comment;
        inline::spans_and_links(&self.line_text(line), record.kind, record.depth, in_comment).1
    }

    /// The link holding document offset `at` (either end included), as written.
    pub fn link_at(&self, at: usize) -> Option<Link> {
        let line = self.rope.char_to_line(at.min(self.rope.len_chars()));
        let offset = (at - self.line_start(line)) as u32;
        self.line_links(line).into_iter().find(|link| link.start <= offset && offset <= link.end)
    }

    /// What following `link` means. Without an index (no note list yet) nothing is followed.
    pub fn follow(&self, link: &Link) -> Follow {
        match link.kind {
            LinkKind::External => Follow::External { url: link.target.clone() },
            LinkKind::Wiki | LinkKind::Internal | LinkKind::Embed => {
                self.links.as_ref().map_or(Follow::Nothing, |context| context.follow(&link.target))
            }
        }
    }

    /// K3: follow the link under the caret (Alt-Enter).
    pub fn follow_at_caret(&self) -> Option<Follow> {
        self.link_at(self.sel.head).map(|link| self.follow(&link))
    }

    /// The link drawn under a cell of a rendered line — a click there follows it; on the line
    /// being edited a click places the caret instead.
    pub(crate) fn rendered_link(&mut self, line: usize, offset: u32) -> Option<Link> {
        let rendered = match self.grid_of(line) {
            // In a table every cell is rendered but the one being edited.
            Some(_) => self.editing_cell().is_none_or(|(cell, _)| {
                cell.line != line || !(cell.span.start..=cell.span.limit).contains(&offset)
            }),
            None => self.form_of(line) == Form::Rendered,
        };
        if !rendered {
            return None;
        }
        self.line_links(line)
            .into_iter()
            .find(|link| link.kind != LinkKind::Embed && link.start <= offset && offset < link.end)
    }
}
