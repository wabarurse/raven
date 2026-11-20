//! Paste of one app URL (K6, K7): `appLinkExtension` of `shared/notesEngine/src/appLinks.ts`.
//! A Notion, Slack, Linear or GitHub address pasted on its own is written as `[label](url)`;
//! a Linear one then picks up the issue's title, when the server can tell it.

use super::history::EditKind;
use super::inline::{self, Face, LinkKind};
use super::{Editor, LineKind, Selection};
use crate::app_links::{LinearIssueRef, format_app_link, match_app_link};

/// What a paste wrote instead of the address.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct PastedLink {
    /// The markdown link as written.
    pub link: String,
    /// A Linear issue: what to ask the server the title of.
    pub linear: Option<LinearIssueRef>,
}

impl Editor {
    /// `pasteMustStayRaw`: inside code, or a link or image being written, an address is pasted
    /// as it is.
    fn paste_stays_raw(&self, at: usize) -> bool {
        let line = self.rope.char_to_line(at);
        let record = self.lines[line];
        if matches!(record.kind, LineKind::FenceOpen | LineKind::FenceBody | LineKind::FenceClose) {
            return true;
        }
        let before = at - self.line_start(line);
        if before == 0 {
            return false;
        }
        let text = self.line_text(line);
        let chars: Vec<char> = text.chars().collect();
        if before >= 2 && chars[before - 2] == ']' && chars[before - 1] == '(' {
            return true;
        }
        // What the character before the caret is part of.
        let left = (before - 1) as u32;
        let in_comment = line > 0 && self.lines[line - 1].carry.comment;
        let (spans, links) = inline::spans_and_links(&text, record.kind, record.depth, in_comment);
        spans.iter().any(|span| span.start <= left && left < span.end && span.face.has(Face::CODE))
            || links.iter().any(|link| {
                link.start <= left
                    && left < link.end
                    && matches!(link.kind, LinkKind::External | LinkKind::Internal)
            })
    }

    /// The paste of `text`, when it is one app URL: the selection becomes `[label](url)` and
    /// the caret ends after it. `None` when the text is anything else — it is then pasted as
    /// it is.
    pub(super) fn paste_app_link(&mut self, text: &str, now: u64) -> Option<PastedLink> {
        let found = match_app_link(text)?;
        if self.paste_stays_raw(self.sel.from()) {
            return None;
        }
        let link = format_app_link(&found, None);
        self.replace_selection(&link, EditKind::Other, now);
        let linear = found.linear.map(|issue| LinearIssueRef {
            workspace: issue.workspace,
            identifier: issue.identifier,
            url: found.url,
        });
        Some(PastedLink { link, linear })
    }

    /// The title of a pasted Linear issue arrived: the first `old` in the note becomes `new`
    /// (the note may have been edited since — the link is looked for where it is now). The
    /// selection stays on the text it was on. Returns whether anything changed.
    pub fn replace_link(&mut self, old: &str, new: &str, now: u64) -> bool {
        if old == new || old.is_empty() {
            return false;
        }
        let text = self.text();
        let Some(byte) = text.find(old) else { return false };
        let at = text[..byte].chars().count();
        let (was, is) = (old.chars().count(), new.chars().count());
        // CodeMirror's `mapPos`: a position inside what was replaced goes to its start.
        let map = |position: usize| {
            if position <= at {
                position
            } else if position < at + was {
                at
            } else {
                position + is - was
            }
        };
        let after = Selection { anchor: map(self.sel.anchor), head: map(self.sel.head) };
        self.pending_closers.clear();
        self.edit(vec![(at, was, new.to_owned())], after, EditKind::Other, now);
        self.history.seal();
        self.ensure_caret_visible();
        true
    }
}
