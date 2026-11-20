//! The note index — a port of `shared/notesEngine/src/knowledge.ts`: what a note contains
//! (headings, blocks, tags, aliases, references), where a `[[link]]` leads, what an embed shows,
//! how a rename rewrites the links that point at a note, and what search and the quick switcher
//! answer.
//!
//! Two things differ from the TypeScript by design, and nothing else:
//!
//! * **Positions are byte offsets** into the note (`from`, `to`, `destination`), always on a
//!   character boundary, where JavaScript counts UTF-16 units. [`unit_of_byte`] converts when a
//!   number has to match the desktop's. The lengths that shape an excerpt (150 units, 40 back,
//!   20 for a word) stay in JavaScript's units, so the text is the same.
//! * **The index is kept, not rebuilt.** `buildNoteIndex` parses every note and resolves every
//!   reference against every note on each call. [`Indexer`] replaces the parse of the notes that
//!   changed and re-resolves only the references a change can reach; a [`NoteIndex`] is the
//!   read-only result, cheap to clone and hand to another thread.
//!
//! The golden tests (`tui/golden/knowledge.ts`) hold every function here to the original.

mod chars;
#[cfg(test)]
mod golden;
mod index;
mod parse;
mod search;
mod strip;

pub use chars::{compare_titles, normalize, title_sort_key, unit_of_byte};
pub use index::{
    EMBED_NOT_FOUND, EMBED_SECTION_NOT_FOUND, Embedded, IndexChanges, Indexer, NoteIndex, ReferenceUpdate,
    Resolved, ResolvedReference, embedded_content, rename_references,
};
pub use parse::{heading_text, parse_note, prose_mask};
pub use search::{
    AttachmentReference, EXCERPT_LENGTH, NoteFile, SearchHit, note_attachment_references, quick_switch_notes,
    search_notes,
};
pub use strip::{note_excerpt, strip_markdown};

/// `# A heading`: what it reads as, how deep it is, and the line it is on.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Heading {
    pub title: String,
    pub level: u8,
    pub from: usize,
    pub to: usize,
}

/// A paragraph that ends in `^id`: `[[Note#^id]]` leads to its first line.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Block {
    pub id: String,
    pub from: usize,
    pub to: usize,
}

/// `[[target]]`, `[[target|alias]]`, `![[target]]`, or a markdown link to a note
/// (`[alias](Note.md#part)`, `[alias](#part)`), as written.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Reference {
    pub from: usize,
    pub to: usize,
    pub target: String,
    pub alias: Option<String>,
    pub embed: bool,
}

/// What one note contains, outside its code and comments.
#[derive(Clone, Debug, Default, PartialEq, Eq)]
pub struct NoteMetadata {
    pub headings: Vec<Heading>,
    pub blocks: Vec<Block>,
    pub tags: Vec<String>,
    pub aliases: Vec<String>,
    pub references: Vec<Reference>,
}
