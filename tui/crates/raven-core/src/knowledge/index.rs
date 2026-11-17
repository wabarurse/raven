//! `resolveTarget`, `buildNoteIndex`, `embeddedContent`, `renameReferences` — and the index
//! kept up to date instead of rebuilt.
//!
//! The TypeScript resolves a reference by filtering every note, normalizing every title and
//! alias as it goes: notes × references on each build, and a build on every change. Here the
//! names live in a map, so a reference resolves in one lookup; and [`Indexer::update`] works out
//! which notes a new list changed, reparses those, and re-resolves only the references that can
//! see the difference — the changed notes' own, and the ones that name a title, alias or id that
//! was added, dropped or belongs to a changed note. Backlink counts move with them.
//!
//! [`NoteIndex`] is the read-only side. Everything per note is behind an `Arc`, so cloning one
//! costs a few reference counts per note: the worker that owns the [`Indexer`] hands a clone to
//! the UI thread after each update, and neither waits on the other.

use std::borrow::Cow;
use std::collections::HashMap;
use std::sync::Arc;

use super::chars::{
    byte_of_unit, char_before, encode_uri, is_line_terminator, is_word_byte, normalize, replace_range,
    title_sort_key, unit_of_byte,
};
use super::parse::{heading_text, parse_note};
use super::{NoteMetadata, Reference};
use crate::Note;
use crate::graph::NoteGraphReference;
use crate::text::is_js_space;

/// Shown in place of an embed whose note cannot be told.
pub const EMBED_NOT_FOUND: &str = "note not found or title is ambiguous.";
/// Shown in place of an embed whose heading or block is not in the note.
pub const EMBED_SECTION_NOT_FOUND: &str = "section not found.";

const VACANT: u32 = u32::MAX;

/// Where one reference leads.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
struct Link {
    target: Option<u32>,
    destination: Option<usize>,
    ambiguous: bool,
}

/// What the index derives from one note's own title and text.
struct Parsed {
    metadata: NoteMetadata,
    /// The title, then each alias, as [`normalize`] leaves them.
    names: Vec<Arc<str>>,
    /// The text in lower case: what search looks through.
    lower: Box<str>,
    /// The title's collation key (`localeCompare` order).
    sort_key: Box<[u8]>,
}

impl Parsed {
    fn of(note: &Note) -> Self {
        let metadata = parse_note(&note.content);
        let names = std::iter::once(note.title.as_str())
            .chain(metadata.aliases.iter().map(String::as_str))
            .map(|name| Arc::from(normalize(name)))
            .collect();
        let lower = if note.content.is_ascii() {
            note.content.to_ascii_lowercase()
        } else {
            note.content.to_lowercase()
        };
        Parsed { metadata, names, lower: lower.into(), sort_key: title_sort_key(&note.title) }
    }

    /// Each name once: a note whose alias repeats its title is one match, not two.
    fn distinct_names(&self) -> impl Iterator<Item = &Arc<str>> {
        self.names
            .iter()
            .enumerate()
            .filter(|(at, name)| !self.names[..*at].contains(name))
            .map(|(_, name)| name)
    }
}

#[derive(Clone)]
struct Entry {
    /// Where the note is in the current list; [`VACANT`] for a free slot.
    at: u32,
    backlinks: u32,
    parsed: Arc<Parsed>,
    /// One per reference in `parsed.metadata.references`.
    links: Arc<[Link]>,
}

/// The notes a name leads to. Almost always one.
#[derive(Clone)]
enum Named {
    One(u32),
    Many(Arc<[u32]>),
}

impl Named {
    fn slots(&self) -> &[u32] {
        match self {
            Named::One(slot) => std::slice::from_ref(slot),
            Named::Many(slots) => slots,
        }
    }
}

/// How a reference names its note.
enum TargetKey<'a> {
    /// `[[#Heading]]`: the note it is written in.
    Own,
    /// `[[note:<id>]]`.
    Id(&'a str),
    /// A title or an alias, normalized.
    Name(String),
}

/// `target` → how it names a note, and the section after `#`.
fn split_target(target: &str) -> (TargetKey<'_>, &str) {
    let (name, section) = target.split_once('#').unwrap_or((target, ""));
    // `/\.md$/i`
    let name = match name.len().checked_sub(3) {
        Some(at) if name.as_bytes()[at..].eq_ignore_ascii_case(b".md") => &name[..at],
        _ => name,
    };
    let key = if name.is_empty() {
        TargetKey::Own
    } else {
        // `/^note:(.+)$/`: `.` stops at a line break, so an id with one in it is a title.
        match name.strip_prefix("note:").filter(|id| !id.is_empty() && !id.contains(is_line_terminator)) {
            Some(id) => TargetKey::Id(id),
            None => TargetKey::Name(normalize(name)),
        }
    };
    (key, section)
}

/// [`NoteIndex::resolve_target`]'s answer.
#[derive(Clone, Copy, Debug)]
pub struct Resolved<'a> {
    /// The note, when exactly one answers to the name.
    pub note: Option<&'a Note>,
    /// Where in the note: `0` without a section, `None` when the heading or block is not there
    /// (or the note is not).
    pub destination: Option<usize>,
    /// More than one note answers to the name.
    pub ambiguous: bool,
    /// What followed `#` in the target.
    pub section: &'a str,
}

/// A reference in a note, and where the index says it leads.
#[derive(Clone, Copy, Debug)]
pub struct ResolvedReference<'a> {
    pub reference: &'a Reference,
    pub source: &'a Note,
    pub target: Option<&'a Note>,
    pub destination: Option<usize>,
    pub ambiguous: bool,
}

/// Every note's metadata and where every reference leads: `buildNoteIndex`'s result, read-only.
#[derive(Clone, Default)]
pub struct NoteIndex {
    notes: Arc<Vec<Note>>,
    /// The slot of each indexed note, in the list's order.
    order: Vec<u32>,
    slots: Vec<Entry>,
    by_id: HashMap<Arc<str>, u32>,
    names: HashMap<Arc<str>, Named>,
}

impl std::fmt::Debug for NoteIndex {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("NoteIndex").field("notes", &self.order.len()).finish_non_exhaustive()
    }
}

impl NoteIndex {
    /// The index of a list of notes, from nothing.
    pub fn build(notes: Arc<Vec<Note>>) -> Self {
        let mut indexer = Indexer::default();
        indexer.update(notes);
        indexer.index
    }

    pub fn len(&self) -> usize {
        self.order.len()
    }

    pub fn is_empty(&self) -> bool {
        self.order.is_empty()
    }

    /// The list this index was built from.
    pub fn snapshot(&self) -> &Arc<Vec<Note>> {
        &self.notes
    }

    fn entry(&self, position: usize) -> &Entry {
        &self.slots[self.order[position] as usize]
    }

    fn note_in(&self, slot: u32) -> &Note {
        &self.notes[self.slots[slot as usize].at as usize]
    }

    /// The note at `position`, in the list's order (`0..len()`).
    pub fn note(&self, position: usize) -> &Note {
        self.note_in(self.order[position])
    }

    /// The notes, in the list's order.
    pub fn notes(&self) -> impl ExactSizeIterator<Item = &Note> + Clone {
        self.order.iter().map(|&slot| self.note_in(slot))
    }

    /// Where the note with this id is in the list.
    pub fn position(&self, id: &str) -> Option<usize> {
        let slot = *self.by_id.get(id)?;
        let at = self.slots[slot as usize].at as usize;
        // Positions and list indexes agree unless the list repeats an id.
        if self.order.get(at) == Some(&slot) { Some(at) } else { self.order.iter().position(|&s| s == slot) }
    }

    pub fn get(&self, id: &str) -> Option<&Note> {
        self.by_id.get(id).map(|&slot| self.note_in(slot))
    }

    /// What the note with this id contains.
    pub fn metadata(&self, id: &str) -> Option<&NoteMetadata> {
        self.by_id.get(id).map(|&slot| &self.slots[slot as usize].parsed.metadata)
    }

    pub fn metadata_at(&self, position: usize) -> &NoteMetadata {
        &self.entry(position).parsed.metadata
    }

    /// The names the note at `position` answers to, normalized: its title, then its aliases.
    pub(super) fn names_at(&self, position: usize) -> &[Arc<str>] {
        &self.entry(position).parsed.names
    }

    /// The text of the note at `position`, in lower case.
    pub(super) fn lower_at(&self, position: usize) -> &str {
        &self.entry(position).parsed.lower
    }

    /// Bytes that order the note at `position` by title the way the desktop's `localeCompare` does.
    pub fn title_sort_key_at(&self, position: usize) -> &[u8] {
        &self.entry(position).parsed.sort_key
    }

    /// How many references lead to this note, its own included: the status bar's "backlinks".
    pub fn backlinks(&self, id: &str) -> usize {
        self.by_id.get(id).map_or(0, |&slot| self.slots[slot as usize].backlinks as usize)
    }

    fn resolve(&self, source: Option<u32>, key: &TargetKey<'_>, section: &str) -> Link {
        let own;
        let matches: &[u32] = match key {
            TargetKey::Own => {
                own = source;
                own.as_slice()
            }
            TargetKey::Id(id) => self.by_id.get(*id).map_or(&[], std::slice::from_ref),
            TargetKey::Name(name) => self.names.get(name.as_str()).map_or(&[], Named::slots),
        };
        let target = if let [only] = matches { Some(*only) } else { None };
        let metadata = target.map(|slot| &self.slots[slot as usize].parsed.metadata);
        let destination = if let Some(block) = section.strip_prefix('^') {
            metadata.and_then(|found| found.blocks.iter().find(|b| b.id == block)).map(|b| b.from)
        } else if section.is_empty() {
            Some(0)
        } else {
            metadata.and_then(|found| {
                let wanted = normalize(&heading_text(section));
                found
                    .headings
                    .iter()
                    .find(|heading| normalize(&heading.title) == wanted)
                    .map(|heading| heading.from)
            })
        };
        Link { target, destination, ambiguous: matches.len() > 1 }
    }

    /// `resolveTarget`: the note and place `target` leads to from the note `source_id`. A title
    /// or alias, compared without case; `note:<id>`; nothing before `#` for the note itself;
    /// then `#Heading` or `#^block`.
    pub fn resolve_target<'a>(&'a self, source_id: &str, target: &'a str) -> Resolved<'a> {
        let (key, section) = split_target(target);
        let link = self.resolve(self.by_id.get(source_id).copied(), &key, section);
        Resolved {
            note: link.target.map(|slot| self.note_in(slot)),
            destination: link.destination,
            ambiguous: link.ambiguous,
            section,
        }
    }

    fn links_of(&self, slot: u32) -> Vec<Link> {
        let references = &self.slots[slot as usize].parsed.metadata.references;
        references
            .iter()
            .map(|reference| {
                let (key, section) = split_target(&reference.target);
                self.resolve(Some(slot), &key, section)
            })
            .collect()
    }

    fn resolved(&self, slot: u32) -> impl Iterator<Item = ResolvedReference<'_>> {
        let entry = &self.slots[slot as usize];
        let source = self.note_in(slot);
        entry.parsed.metadata.references.iter().zip(entry.links.iter()).map(move |(reference, link)| {
            ResolvedReference {
                reference,
                source,
                target: link.target.map(|target| self.note_in(target)),
                destination: link.destination,
                ambiguous: link.ambiguous,
            }
        })
    }

    /// The references of the note at `position`, in the order they are written.
    pub fn references_at(&self, position: usize) -> impl Iterator<Item = ResolvedReference<'_>> {
        self.resolved(self.order[position])
    }

    /// Every reference: note by note in the list's order, then in the order written.
    pub fn references(&self) -> impl Iterator<Item = ResolvedReference<'_>> {
        self.order.iter().flat_map(|&slot| self.resolved(slot))
    }

    /// The references as the graph takes them (`build_graph`).
    pub fn graph_references(&self) -> Vec<NoteGraphReference> {
        self.references()
            .map(|found| NoteGraphReference {
                source_id: found.source.id.clone(),
                target_id: found.target.map(|note| note.id.clone()),
                target: found.reference.target.clone(),
            })
            .collect()
    }
}

/// What an update did, for the figures and the tests.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct IndexChanges {
    /// Notes parsed: new ones, and ones whose title or text changed.
    pub parsed: usize,
    /// Unchanged notes whose references were resolved again because a name they use changed hands.
    pub relinked: usize,
    /// Notes that left the list.
    pub removed: usize,
}

/// Owns a [`NoteIndex`] and keeps it in step with the note list.
#[derive(Default)]
pub struct Indexer {
    index: NoteIndex,
    /// Which notes have a reference to a name / to an id: who to ask again when it changes hands.
    wanted_names: HashMap<Box<str>, Vec<u32>>,
    wanted_ids: HashMap<Box<str>, Vec<u32>>,
    free: Vec<u32>,
    /// The update that last saw each slot.
    seen: Vec<u64>,
    update: u64,
}

fn empty_entry() -> Entry {
    static EMPTY: std::sync::LazyLock<(Arc<Parsed>, Arc<[Link]>)> = std::sync::LazyLock::new(|| {
        let parsed = Parsed {
            metadata: NoteMetadata::default(),
            names: Vec::new(),
            lower: "".into(),
            sort_key: Box::default(),
        };
        (Arc::new(parsed), Arc::from([]))
    });
    Entry { at: VACANT, backlinks: 0, parsed: EMPTY.0.clone(), links: EMPTY.1.clone() }
}

fn forget(list: &mut HashMap<Box<str>, Vec<u32>>, key: &str, slot: u32) {
    if let Some(sources) = list.get_mut(key) {
        if let Some(at) = sources.iter().position(|&source| source == slot) {
            sources.swap_remove(at);
        }
        if sources.is_empty() {
            list.remove(key);
        }
    }
}

fn remember(list: &mut HashMap<Box<str>, Vec<u32>>, key: &str, slot: u32) {
    match list.get_mut(key) {
        // One note's references are registered together, so a repeat is the last entry.
        Some(sources) if sources.last() == Some(&slot) => {}
        Some(sources) => sources.push(slot),
        None => {
            list.insert(key.into(), vec![slot]);
        }
    }
}

/// Text below which comparing two lists is not worth another thread: starting one costs about
/// what comparing this much does.
const COMPARED_PER_THREAD: usize = 1 << 20;
const COMPARING_THREADS: usize = 4;

/// `listed` cut into at most `parts` stretches of about as much text each, in order. `listed`
/// has an entry per note of the list, in the list's order (fewer only when the list repeats an
/// id), so the note beside an entry stands in for it.
fn stretches<'a, T>(listed: &'a [T], notes: &[Note], parts: usize) -> Vec<&'a [T]> {
    let text: usize = notes.iter().map(|note| note.content.len()).sum();
    let share = text / parts.max(1);
    let mut cut = Vec::with_capacity(parts);
    let (mut from, mut read) = (0, 0);
    for (at, note) in notes.iter().enumerate().take(listed.len()) {
        read += note.content.len();
        if read >= share && cut.len() + 1 < parts {
            cut.push(&listed[from..=at]);
            (from, read) = (at + 1, 0);
        }
    }
    cut.push(&listed[from..]);
    cut
}

/// The entries of `listed` that `differs` picks, in order. Telling whether a note changed means
/// reading its text and the text it had — every byte of both lists when nothing changed, which
/// is the common case and, at thousands of notes, most of what an update costs. The lists are
/// only read, so a large one is compared a few stretches at a time, side by side.
fn compared<T: Copy + Send + Sync>(
    listed: &[T],
    notes: &[Note],
    differs: &(impl Fn(&T) -> bool + Sync),
) -> Vec<T> {
    let pick = |stretch: &[T]| stretch.iter().copied().filter(|entry| differs(entry)).collect::<Vec<T>>();
    let text: usize = notes.iter().map(|note| note.content.len()).sum();
    let threads = (text / COMPARED_PER_THREAD)
        .min(COMPARING_THREADS)
        .min(std::thread::available_parallelism().map_or(1, usize::from));
    if threads < 2 {
        return pick(listed);
    }
    let stretches = stretches(listed, notes, threads);
    let (mine, others) = stretches.split_last().unwrap_or((&listed, &[]));
    std::thread::scope(|scope| {
        let pick = &pick;
        let others: Vec<_> = others.iter().map(|&stretch| scope.spawn(move || pick(stretch))).collect();
        let last = pick(mine);
        let mut picked = Vec::new();
        for other in others {
            match other.join() {
                Ok(found) => picked.extend(found),
                Err(panic) => std::panic::resume_unwind(panic),
            }
        }
        picked.extend(last);
        picked
    })
}

impl Indexer {
    pub fn new() -> Self {
        Self::default()
    }

    pub fn index(&self) -> &NoteIndex {
        &self.index
    }

    fn allocate(&mut self) -> u32 {
        if let Some(slot) = self.free.pop() {
            return slot;
        }
        self.index.slots.push(empty_entry());
        self.seen.push(0);
        (self.index.slots.len() - 1) as u32
    }

    /// Takes down what a note's references registered and counted.
    fn unlink(&mut self, slot: u32) {
        let entry = self.index.slots[slot as usize].clone();
        for link in entry.links.iter() {
            if let Some(target) = link.target {
                let target = &mut self.index.slots[target as usize];
                target.backlinks = target.backlinks.saturating_sub(1);
            }
        }
        for reference in &entry.parsed.metadata.references {
            match split_target(&reference.target).0 {
                TargetKey::Own => {}
                TargetKey::Id(id) => forget(&mut self.wanted_ids, id, slot),
                TargetKey::Name(name) => forget(&mut self.wanted_names, &name, slot),
            }
        }
    }

    /// Resolves a parsed note's references, registers what they ask for, counts where they lead.
    fn link(&mut self, slot: u32) {
        let entry = &self.index.slots[slot as usize];
        let parsed = entry.parsed.clone();
        let mut links = Vec::with_capacity(parsed.metadata.references.len());
        for reference in &parsed.metadata.references {
            let (key, section) = split_target(&reference.target);
            match &key {
                TargetKey::Own => {}
                TargetKey::Id(id) => remember(&mut self.wanted_ids, id, slot),
                TargetKey::Name(name) => remember(&mut self.wanted_names, name, slot),
            }
            let link = self.index.resolve(Some(slot), &key, section);
            if let Some(target) = link.target {
                self.index.slots[target as usize].backlinks += 1;
            }
            links.push(link);
        }
        self.index.slots[slot as usize].links = links.into();
    }

    /// Resolves an unchanged note's references again and moves the counts that differ.
    fn relink(&mut self, slot: u32) {
        let links = self.index.links_of(slot);
        let before = self.index.slots[slot as usize].links.clone();
        if *before == *links {
            return;
        }
        for (old, new) in before.iter().zip(&links) {
            if old.target == new.target {
                continue;
            }
            if let Some(target) = old.target {
                // A note that left the list has no count to keep.
                let target = &mut self.index.slots[target as usize];
                target.backlinks = target.backlinks.saturating_sub(1);
            }
            if let Some(target) = new.target {
                self.index.slots[target as usize].backlinks += 1;
            }
        }
        self.index.slots[slot as usize].links = links.into();
    }

    fn drop_names(&mut self, parsed: &Parsed, slot: u32, dirty: &mut Vec<Arc<str>>) {
        for name in parsed.distinct_names() {
            let emptied = match self.index.names.get_mut(&**name) {
                Some(Named::Many(slots)) => {
                    let rest: Vec<u32> = slots.iter().copied().filter(|&other| other != slot).collect();
                    match rest[..] {
                        [] => true,
                        [only] => {
                            self.index.names.insert(name.clone(), Named::One(only));
                            false
                        }
                        _ => {
                            *slots = rest.into();
                            false
                        }
                    }
                }
                Some(Named::One(only)) => *only == slot,
                None => false,
            };
            if emptied {
                self.index.names.remove(&**name);
            }
            dirty.push(name.clone());
        }
    }

    fn add_names(&mut self, parsed: &Parsed, slot: u32, dirty: &mut Vec<Arc<str>>) {
        for name in parsed.distinct_names() {
            match self.index.names.get_mut(&**name) {
                Some(named) => {
                    let mut slots = named.slots().to_vec();
                    slots.push(slot);
                    *named = Named::Many(slots.into());
                }
                None => {
                    self.index.names.insert(name.clone(), Named::One(slot));
                }
            }
            dirty.push(name.clone());
        }
    }

    /// Brings the index in step with `notes`. Costs a comparison per note (of its whole text:
    /// nothing but the text says whether it changed), a parse per changed note, and a lookup per
    /// reference a change can reach. A list that repeats an id keeps the first note with it (the
    /// store's ids are a primary key).
    pub fn update(&mut self, notes: Arc<Vec<Note>>) -> IndexChanges {
        self.update += 1;
        let update = self.update;
        let before = std::mem::replace(&mut self.index.notes, notes.clone());
        let was = std::mem::take(&mut self.index.order);
        let mut order = Vec::with_capacity(notes.len());
        // The notes the index already has, to be compared with what they were: (slot, where it
        // was in `before`). A new note is `(slot, VACANT)`.
        let mut listed: Vec<(u32, u32)> = Vec::with_capacity(notes.len());
        for (at, note) in notes.iter().enumerate() {
            // A list is nearly always the last one with a note changed: the note at the same
            // place has the same id, and there is nothing to look up.
            let here = was.get(at).copied().filter(|&slot| {
                self.index.slots[slot as usize].at as usize == at
                    && before.get(at).is_some_and(|old| old.id == note.id)
            });
            let known = here.or_else(|| self.index.by_id.get(note.id.as_str()).copied());
            let slot = match known {
                Some(slot) if self.seen[slot as usize] == update => continue,
                Some(slot) => {
                    listed.push((slot, self.index.slots[slot as usize].at));
                    slot
                }
                None => {
                    let slot = self.allocate();
                    self.index.by_id.insert(Arc::from(note.id.as_str()), slot);
                    listed.push((slot, VACANT));
                    slot
                }
            };
            self.seen[slot as usize] = update;
            self.index.slots[slot as usize].at = at as u32;
            order.push(slot);
        }
        // (slot, new)
        let changed: Vec<(u32, bool)> = {
            let slots = &self.index.slots;
            let differs = |&(slot, old): &(u32, u32)| {
                old == VACANT || {
                    let (old, new) = (&before[old as usize], &notes[slots[slot as usize].at as usize]);
                    old.title != new.title || old.content != new.content
                }
            };
            compared(&listed, &notes, &differs).into_iter().map(|(slot, old)| (slot, old == VACANT)).collect()
        };
        self.index.order = order;
        let live = self.index.slots.len() - self.free.len();
        let removed: Vec<u32> = if live == self.index.order.len() {
            Vec::new()
        } else {
            let gone = |slot: &u32| {
                self.index.slots[*slot as usize].at != VACANT && self.seen[*slot as usize] != update
            };
            (0..self.index.slots.len() as u32).filter(gone).collect()
        };

        // Take down what the removed and the changed notes put up…
        let mut dirty_names: Vec<Arc<str>> = Vec::new();
        let mut dirty_ids: Vec<Arc<str>> = Vec::new();
        for &slot in &removed {
            let parsed = self.index.slots[slot as usize].parsed.clone();
            self.unlink(slot);
            self.drop_names(&parsed, slot, &mut dirty_names);
            let id = before[self.index.slots[slot as usize].at as usize].id.as_str();
            if let Some((id, _)) = self.index.by_id.remove_entry(id) {
                dirty_ids.push(id);
            }
        }
        for &(slot, new) in &changed {
            if new {
                continue;
            }
            let parsed = self.index.slots[slot as usize].parsed.clone();
            self.unlink(slot);
            self.drop_names(&parsed, slot, &mut dirty_names);
        }
        for &slot in &removed {
            self.index.slots[slot as usize] = empty_entry();
            self.free.push(slot);
        }

        // …parse the changed and the new, and put their names up…
        for &(slot, _) in &changed {
            let note = &notes[self.index.slots[slot as usize].at as usize];
            let parsed = Arc::new(Parsed::of(note));
            self.add_names(&parsed, slot, &mut dirty_names);
            if let Some((id, _)) = self.index.by_id.get_key_value(note.id.as_str()) {
                dirty_ids.push(id.clone());
            }
            self.index.slots[slot as usize].parsed = parsed;
        }

        // …then ask again whoever refers to a name or an id that changed hands. The changed
        // notes took their registrations down above, so these are all unchanged notes.
        let mut affected: Vec<u32> = Vec::new();
        for name in &dirty_names {
            affected.extend(self.wanted_names.get(&**name).into_iter().flatten());
        }
        for id in &dirty_ids {
            affected.extend(self.wanted_ids.get(&**id).into_iter().flatten());
        }
        affected.sort_unstable();
        affected.dedup();
        for &(slot, _) in &changed {
            self.link(slot);
        }
        for &slot in &affected {
            self.relink(slot);
        }
        IndexChanges { parsed: changed.len(), relinked: affected.len(), removed: removed.len() }
    }
}

/// [`embedded_content`]'s answer: the note, when there is one, and the text to show.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct Embedded<'a> {
    pub note: Option<&'a Note>,
    pub content: Cow<'a, str>,
}

/// `text.replace(/\s\^[\w-]+\s*$/, '')`: the block's own `^id` is not part of what it says.
fn without_block_id(text: &str) -> &str {
    let bytes = text.as_bytes();
    let mut from = 0;
    while let Some(found) = memchr::memchr(b'^', &bytes[from..]) {
        let caret = from + found;
        from = caret + 1;
        let Some((before, start)) = char_before(text, caret) else { continue };
        let id = bytes[caret + 1..].iter().take_while(|&&b| is_word_byte(b) || b == b'-').count();
        if is_js_space(before) && id > 0 && text[caret + 1 + id..].chars().all(is_js_space) {
            return &text[..start];
        }
    }
    text
}

/// `embeddedContent`: what `![[target]]` shows — the whole note, a heading's section (up to
/// the next heading of its level or above), or a block.
pub fn embedded_content<'a>(index: &'a NoteIndex, source_id: &str, target: &'a str) -> Embedded<'a> {
    let Resolved { note, destination, section, .. } = index.resolve_target(source_id, target);
    let Some(note) = note else { return Embedded { note: None, content: Cow::Borrowed(EMBED_NOT_FOUND) } };
    let content = note.content.as_str();
    if section.is_empty() {
        return Embedded { note: Some(note), content: Cow::Borrowed(content) };
    }
    let (Some(from), Some(metadata)) = (destination, index.metadata(&note.id)) else {
        return Embedded { note: Some(note), content: Cow::Borrowed(EMBED_SECTION_NOT_FOUND) };
    };
    let text = if section.starts_with('^') {
        // The first block that starts there, as the original finds it — two ids in one
        // paragraph share a start.
        let to =
            metadata.blocks.iter().find(|block| block.from == from).map_or(content.len(), |block| block.to);
        without_block_id(&content[from..to])
    } else {
        let level = metadata.headings.iter().find(|heading| heading.from == from).map_or(0, |h| h.level);
        let next = metadata.headings.iter().find(|heading| heading.from > from && heading.level <= level);
        &content[from..next.map_or(content.len(), |heading| heading.from)]
    };
    Embedded { note: Some(note), content: Cow::Borrowed(text) }
}

/// A note whose links were rewritten, and its new text.
#[derive(Clone, Debug, PartialEq, Eq)]
pub struct ReferenceUpdate {
    pub id: String,
    pub content: String,
}

/// `/\]\([^)]+\)/`: the first `](…)` with something between the brackets.
fn href_span(link: &str) -> Option<std::ops::Range<usize>> {
    let bytes = link.as_bytes();
    let mut from = 0;
    loop {
        let open = from + memchr::memmem::find(&bytes[from..], b"](")?;
        let close = open + 2 + memchr::memchr(b')', &bytes[open + 2..])?;
        if close > open + 2 {
            return Some(open..close + 1);
        }
        from = open + 1;
    }
}

/// One reference, rewritten to name `title`.
fn renamed(original: &str, reference: &Reference, title: &str) -> Option<String> {
    let hash = reference.target.find('#');
    let target = format!("{title}{}", hash.map_or("", |at| &reference.target[at..]));
    if original.contains("[[") {
        let at = original.find(reference.target.as_str())?;
        return Some(replace_range(original, at..at + reference.target.len(), &target));
    }
    // `[text](Old.md#part)`: the path is the title, percent-encoded, `.md` before the section.
    let mut path = target.replacen('#', ".md#", 1);
    if hash.is_none() {
        path.push_str(".md");
    }
    let span = href_span(original)?;
    Some(replace_range(original, span, &format!("]({})", encode_uri(&path))))
}

/// `renameReferences`: the notes whose links to `target_id` have to change for it to be called
/// `title`, with their new text. Only resolved references are rewritten; an explicit alias, a
/// `note:<id>` link and a link within the note itself (`#Heading`) stay as written.
pub fn rename_references(index: &NoteIndex, target_id: &str, title: &str) -> Vec<ReferenceUpdate> {
    let Some(&target) = index.by_id.get(target_id) else { return Vec::new() };
    if index.slots[target as usize].backlinks == 0 {
        return Vec::new();
    }
    let mut updates = Vec::new();
    for &slot in &index.order {
        let entry = &index.slots[slot as usize];
        if !entry.links.iter().any(|link| link.target == Some(target)) {
            continue;
        }
        let note = index.note_in(slot);
        let references = &entry.parsed.metadata.references;
        let mut content = Cow::Borrowed(note.content.as_str());
        // Last first, so the positions of the ones before stay good.
        for (reference, _) in
            references.iter().zip(entry.links.iter()).rev().filter(|(_, link)| link.target == Some(target))
        {
            if reference.target.starts_with("note:") || reference.target.starts_with('#') {
                continue;
            }
            // The original cuts the text as it stands by the positions it had; counted in its
            // units, so that a link inside a link comes out the same.
            let from = byte_of_unit(&content, unit_of_byte(&note.content, reference.from)).0;
            let to = byte_of_unit(&content, unit_of_byte(&note.content, reference.to)).0.max(from);
            if let Some(replacement) = renamed(&content[from..to], reference, title) {
                content = Cow::Owned(format!("{}{replacement}{}", &content[..from], &content[to..]));
            }
        }
        if content != note.content {
            updates.push(ReferenceUpdate { id: note.id.clone(), content: content.into_owned() });
        }
    }
    updates
}

#[cfg(test)]
mod tests {
    use super::*;

    fn note(n: usize, title: &str, content: String) -> Note {
        Note {
            id: format!("id-{n}"),
            title: title.to_owned(),
            content,
            is_bookmarked: false,
            is_public: false,
            created_at: String::new(),
            updated_at: String::new(),
        }
    }

    /// Enough text that an update compares it on several threads: 400 notes, about 6 MB.
    fn large() -> Vec<Note> {
        (0..400)
            .map(|n| {
                let filler = format!("line {n} of filler\n").repeat(1000);
                let content = format!(
                    "---\naliases: [also {n}]\n---\n## part\n[[note {}]] [[also {}#part]] [[note:id-{}]]\n{filler}",
                    (n + 1) % 400,
                    (n * 7) % 400,
                    (n + 200) % 400
                );
                note(n, &format!("note {n}"), content)
            })
            .collect()
    }

    /// Everything an index answers, so that two can be held against each other.
    fn told(index: &NoteIndex) -> Vec<String> {
        (0..index.len())
            .map(|at| {
                let note = index.note(at);
                let links: Vec<String> = index
                    .references_at(at)
                    .map(|found| {
                        format!(
                            "{}→{:?}@{:?}{}",
                            found.reference.target,
                            found.target.map(|target| &target.id),
                            found.destination,
                            if found.ambiguous { "?" } else { "" }
                        )
                    })
                    .collect();
                format!(
                    "{} {:?} {:?} back={} at={:?} {:?} {links:?}",
                    note.id,
                    note.title,
                    index.names_at(at),
                    index.backlinks(&note.id),
                    index.position(&note.id),
                    index.metadata_at(at).headings,
                )
            })
            .collect()
    }

    fn step(indexer: &mut Indexer, notes: &[Note], what: &str) -> IndexChanges {
        let list = Arc::new(notes.to_vec());
        let changes = indexer.update(list.clone());
        assert_eq!(told(indexer.index()), told(&NoteIndex::build(list)), "{what}");
        changes
    }

    #[test]
    fn a_large_list_is_compared_in_stretches_and_nothing_is_missed() {
        let mut notes = large();
        let text: usize = notes.iter().map(|note| note.content.len()).sum();
        assert!(text >= COMPARING_THREADS * COMPARED_PER_THREAD, "large enough for every thread: {text}");
        let mut indexer = Indexer::new();
        assert_eq!(step(&mut indexer, &notes, "built").parsed, 400);
        assert_eq!(step(&mut indexer, &notes, "the same again"), IndexChanges::default());

        // One change in each stretch, and at both ends of the list.
        for at in [0, 1, 99, 100, 150, 199, 200, 250, 300, 398, 399] {
            notes[at].content.push_str(&format!("\n[[note {}]] changed", (at + 3) % 400));
            let changes = step(&mut indexer, &notes, "one text changed");
            assert_eq!((changes.parsed, changes.removed), (1, 0), "note {at}");
        }
        // The same length, one byte different, at the very end of the text.
        for at in [0, 133, 266, 399] {
            let content = &mut notes[at].content;
            content.pop();
            content.push('D');
            assert_eq!(step(&mut indexer, &notes, "one byte changed").parsed, 1, "note {at}");
        }
        // A rename: only the title differs; the notes that link to it are resolved again.
        notes[250].title = "renamed".to_owned();
        let changes = step(&mut indexer, &notes, "renamed");
        assert_eq!(changes.parsed, 1);
        assert!(changes.relinked >= 1, "{changes:?}");
        // Several at once, in different stretches.
        for at in [5, 105, 205, 305, 395] {
            notes[at].content.insert_str(0, "#tag ");
        }
        assert_eq!(step(&mut indexer, &notes, "five changed").parsed, 5);
        // The list in another order: nothing to parse, every note found again.
        notes.reverse();
        assert_eq!(step(&mut indexer, &notes, "reversed"), IndexChanges::default());
        notes.swap(10, 300);
        notes[10].content.push('x');
        assert_eq!(step(&mut indexer, &notes, "moved and changed").parsed, 1);
        // Notes leave and arrive in the middle, shifting everything after them.
        notes.remove(120);
        notes.remove(0);
        let changes = step(&mut indexer, &notes, "two removed");
        assert_eq!((changes.parsed, changes.removed), (0, 2));
        notes.insert(40, note(1000, "arrived", "[[note 3]] and [[renamed]]".to_owned()));
        notes[41].content.push('y');
        let changes = step(&mut indexer, &notes, "one arrived, the next changed");
        assert_eq!((changes.parsed, changes.removed), (2, 0));
        // An id twice: the first one is the note; the second is not compared or counted.
        let mut again = notes[7].clone();
        again.content = "another text under the same id".to_owned();
        notes.insert(300, again);
        assert_eq!(step(&mut indexer, &notes, "an id twice"), IndexChanges::default());
        notes[7].content.push('z');
        assert_eq!(step(&mut indexer, &notes, "the first of the two changed").parsed, 1);
    }

    #[test]
    fn stretches_cover_the_list_once_in_order() {
        let sized = |sizes: &[usize]| -> Vec<Note> {
            sizes.iter().enumerate().map(|(n, &size)| note(n, "t", "x".repeat(size))).collect()
        };
        let lists: [&[usize]; 7] = [
            &[],
            &[5],
            &[0, 0, 0, 0],
            &[1, 1, 1, 1, 1, 1, 1, 1],
            // One note with nearly all the text, first, in the middle, last.
            &[1000, 1, 1, 1, 1],
            &[1, 1, 1000, 1, 1],
            &[1, 1, 1, 1, 1000],
        ];
        for sizes in lists {
            let notes = sized(sizes);
            for parts in 1..=6 {
                // As many entries as notes, and fewer (a list that repeats ids).
                for listed in [notes.len(), notes.len().saturating_sub(2)] {
                    let listed: Vec<usize> = (0..listed).collect();
                    let cut = stretches(&listed, &notes, parts);
                    assert!((1..=parts).contains(&cut.len()), "{sizes:?} in {parts}: {cut:?}");
                    assert_eq!(cut.concat(), listed, "{sizes:?} in {parts}");
                }
            }
        }
        let even = stretches(&[0, 1, 2, 3, 4, 5, 6, 7], &sized(&[10; 8]), 4);
        assert_eq!(even, [[0, 1], [2, 3], [4, 5], [6, 7]]);
    }

    #[test]
    fn compared_keeps_the_order_whatever_the_size() {
        for (count, size) in [(0, 0), (3, 10), (40, 200_000), (9, 1_500_000)] {
            let notes: Vec<Note> = (0..count).map(|n| note(n, "t", "x".repeat(size))).collect();
            let listed: Vec<usize> = (0..count).collect();
            assert_eq!(compared(&listed, &notes, &|_| true), listed);
            let odd: Vec<usize> = listed.iter().copied().filter(|n| n % 2 == 1).collect();
            assert_eq!(compared(&listed, &notes, &|n| n % 2 == 1), odd);
            assert_eq!(compared(&listed, &notes, &|_| false), Vec::<usize>::new());
        }
    }
}
