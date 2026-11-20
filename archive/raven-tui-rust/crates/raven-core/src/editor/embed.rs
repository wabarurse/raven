//! Note embeds (K8): a line that holds nothing but `![[note]]` (or `![text](note.md)`) shows the
//! note — `noteEmbeds.ts`. Out of source mode the line is replaced by a block: a bar down its
//! left side, the note's title (a click opens the note) and the note itself in reading view, at
//! most [`MAX_ROWS`] rows of it. On the caret's line the source stays and the block follows it.
//! An embed of a note already on the way here, or four deep, says "circular note embed: title";
//! one that leads nowhere says what `embeddedContent` says.
//!
//! The block is built from a second editor in reading mode, so everything a note shows (tables,
//! lists, code, links) looks the same inside an embed. Its rows are virtual: the caret never
//! rests on them and a click on them does nothing, as the desktop's widget ignores the editor's
//! events.

use std::sync::Arc;

use super::inline::Face;
use super::layout::{EmbedBlock, Fill, Form, Layout, RowSpec, Seg};
use super::{Editor, Mode};
use crate::knowledge::{NoteIndex, embedded_content, parse_note};

/// The desktop caps an embed at 400 px (`.notes-transclusion .cm-editor`): about twenty rows.
pub const MAX_ROWS: u16 = 20;
/// The bar and the blank after it.
const INSET: u16 = 2;
/// Embeds nest at most this deep (`trail.length >= 4`).
const MAX_TRAIL: usize = 4;

/// The face of the bar and the title (`.notes-transclusion`: the accent colour, no underline).
const ACCENT: Face = Face::of(Face::LINK | Face::BADGE);

/// The target of the note embed `text` holds on its own, if it does (`noteEmbedExtension`:
/// an embed reference that is not a `file:` and has only blanks around it).
pub fn embed_target(text: &str) -> Option<String> {
    if !text.contains("![") {
        return None;
    }
    parse_note(text)
        .references
        .into_iter()
        .find(|reference| {
            reference.embed
                && !reference.target.starts_with("file:")
                && text[..reference.from].trim().is_empty()
                && text[reference.to..].trim().is_empty()
        })
        .map(|reference| reference.target)
}

/// What the block of an embed shows.
struct Content {
    /// The note a click on the title opens; `None` for a single line of text.
    note: Option<(String, String)>,
    rows: Vec<RowSpec>,
}

fn seg(x: u16, text: &str, face: Face, at: u32) -> Seg {
    let width = unicode_width::UnicodeWidthStr::width(text) as u16;
    Seg { start: at, end: at, x, width, text: text.into(), face, unit: false, glyph: None }
}

/// One row of the block: the bar, then `segs` moved right of it.
fn row(segs: Vec<Seg>, at: u32) -> RowSpec {
    let mut all = Vec::with_capacity(segs.len() + 1);
    all.push(seg(0, "│", ACCENT, at));
    all.extend(segs.into_iter().map(|seg| Seg { x: seg.x + INSET, start: at, end: at, ..seg }));
    RowSpec { segs: all, virt: true, rule: false, lead: 0 }
}

/// The rows of `editor`'s view, flattened into segments for a block (`at`: the source offset
/// they all stand for).
fn view_rows(editor: &mut Editor, width: u16, at: u32) -> Vec<RowSpec> {
    let view = editor.view();
    view.rows
        .iter()
        .map(|view_row| {
            let layout = &view_row.layout;
            let info = layout.rows[view_row.row];
            let mut segs = Vec::new();
            let fill = |text: &str| seg(0, &text.repeat(usize::from(width)), Face::of(Face::RULE), at);
            if info.rule {
                segs.push(fill("─"));
            } else if layout.table.is_some() {
                // The grid first, the cells' text over it.
                segs.push(seg(0, &layout.row_text(view_row.row), Face::of(Face::RULE), at));
            } else if !info.virt && layout.fill == Fill::Rule {
                segs.push(fill("─"));
            } else if info.lead > 0 && !info.virt {
                segs.push(seg(0, &layout.lead_text, Face::of(Face::LIST_MARK), at));
            }
            // A nested embed's block is itself virtual rows with text.
            let grid = layout.table.is_some() && info.virt;
            if !info.rule && !grid && (info.virt || layout.fill != Fill::Rule) {
                segs.extend(view_row.segs().iter().cloned());
            }
            row(segs, at)
        })
        .collect()
}

impl Editor {
    /// Lays the block of the embed of `target` out under, or instead of, the line `layout` is
    /// for. Nothing happens without a note index.
    pub(crate) fn embed_block(&self, layout: &mut Layout, target: &str) {
        let Some(links) = &self.links else { return };
        let width = (self.wrap_width() as u16).saturating_sub(INSET).max(2);
        let mut trail = self.embed_trail.clone();
        if trail.is_empty() {
            trail.push(links.note_id.clone());
        }
        let content = embed_content(&links.index, &links.note_id, target, &trail, width, layout.len);
        let rendered = layout.form == Form::Rendered;
        let mut rows = content.rows;
        if rendered {
            // The block stands in for the line: its first row holds the line's source, so the
            // caret can arrive on it (and the line then shows its source).
            let mut first = rows.remove(0);
            first.virt = false;
            for (n, seg) in first.segs.iter_mut().enumerate() {
                seg.start = 0;
                seg.end = if n == 0 { 0 } else { layout.len };
                seg.unit = n > 0;
            }
            let mut block = Layout::assemble(layout.form, layout.len, "", vec![first]);
            block.embed = Some(EmbedBlock { note: content.note.map(|(id, _)| id), head: 0 });
            for row in rows {
                block.push_spec(row);
            }
            *layout = block;
        } else {
            let head = layout.rows.len();
            for row in rows {
                layout.push_spec(row);
            }
            layout.embed = Some(EmbedBlock { note: content.note.map(|(id, _)| id), head });
        }
        layout.block = true;
    }
}

/// The rows of an embed's block: the title, then the note, or the one line saying why not.
fn embed_content(
    index: &Arc<NoteIndex>,
    source: &str,
    target: &str,
    trail: &[String],
    width: u16,
    at: u32,
) -> Content {
    let found = embedded_content(index, source, target);
    let Some(note) = found.note else {
        return Content { note: None, rows: vec![row(vec![seg(0, &found.content, Face::plain(), at)], at)] };
    };
    if trail.contains(&note.id) || trail.len() >= MAX_TRAIL {
        let text = format!("circular note embed: {}", note.title);
        return Content { note: None, rows: vec![row(vec![seg(0, &text, Face::plain(), at)], at)] };
    }
    let mut rows = vec![row(vec![seg(0, &note.title, ACCENT, at)], at)];
    let mut inner = Editor::new(&found.content);
    inner.embed_trail = trail.iter().cloned().chain([note.id.clone()]).collect();
    inner.set_index(Arc::clone(index), &note.id);
    inner.set_mode(Mode::Reading);
    inner.set_viewport(width, MAX_ROWS);
    rows.extend(view_rows(&mut inner, width, at));
    Content { note: Some((note.id.clone(), note.title.clone())), rows }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn only_a_whole_line_embed_of_a_note_is_one() {
        assert_eq!(embed_target("![[Target]]").as_deref(), Some("Target"));
        assert_eq!(embed_target("  ![[Target#Part|shown]]  ").as_deref(), Some("Target#Part"));
        assert_eq!(embed_target("![see](Other%20note.md)").as_deref(), Some("Other note"));
        for text in [
            "see ![[Target]]",
            "![[Target]] after",
            "![[file:abc]]",
            "![pic](pic.png)",
            "[[Target]]",
            "`![[x]]`",
        ] {
            assert_eq!(embed_target(text), None, "{text}");
        }
    }
}
