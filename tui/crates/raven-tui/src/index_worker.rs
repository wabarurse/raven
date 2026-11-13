//! The index thread: the only place a note is parsed, a link resolved or a search run. The UI
//! thread sends the note list when it changes and a query when one is typed, and carries on; the
//! answer arrives as an event.
//!
//! Every request carries a **generation** — a number the asker counts up — and the answer
//! carries it back, so an answer to a question that has since been asked again is told apart
//! and dropped. The thread drops them earlier still: of the requests waiting when it comes
//! round, only the newest list and the newest query of each kind are worth the work.
//!
//! The index is kept, not rebuilt ([`raven_core::knowledge::Indexer`]): a new list costs a
//! comparison per note and a parse per changed note. What is handed out is an
//! `Arc<NoteIndex>` — one snapshot per update, shared by every answer until the next one.

use std::sync::Arc;
use std::thread::JoinHandle;

use crossbeam_channel::{Receiver, Sender};
use raven_core::Note;
use raven_core::knowledge::{IndexChanges, Indexer, NoteIndex, SearchHit, quick_switch_notes, search_notes};

use crate::event::Event;

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum IndexRequest {
    /// The note list changed (the store's snapshot).
    Notes { generation: u64, notes: Arc<Vec<Note>> },
    /// The search section's query, as typed.
    Search { generation: u64, query: String },
    /// The quick switcher's query, as typed.
    QuickSwitch { generation: u64, query: String },
}

#[derive(Clone, Debug)]
pub enum IndexEvent {
    /// The index of the list sent with this generation.
    Indexed { generation: u64, index: Arc<NoteIndex>, changes: IndexChanges },
    /// What a search found, best first. The hits are positions in `index` — the one the search
    /// ran over, which may be older or newer than the one the asker holds.
    Found { generation: u64, index: Arc<NoteIndex>, hits: Vec<SearchHit> },
    /// The quick switcher's notes, best first, as positions in `index`.
    Switched { generation: u64, index: Arc<NoteIndex>, positions: Vec<usize> },
}

/// One kind of question the UI asks the index thread, and the newest answer to it. Asking
/// counts the generation up; an answer is kept only if it is to the last question asked.
#[derive(Clone, Debug)]
pub struct Asked<T> {
    generation: u64,
    answer: Option<Answer<T>>,
}

/// What the index thread found, and the index it looked in — positions in `found` are positions
/// in this index, not in whatever list the app has moved on to.
#[derive(Clone, Debug)]
pub struct Answer<T> {
    pub index: Arc<NoteIndex>,
    pub found: T,
}

impl<T> Default for Asked<T> {
    fn default() -> Self {
        Self { generation: 0, answer: None }
    }
}

impl<T> Asked<T> {
    /// The generation to send with a new question. Whatever is still on its way for an earlier
    /// one is now stale; the answer on screen stays until the new one arrives.
    pub fn ask(&mut self) -> u64 {
        self.generation += 1;
        self.generation
    }

    /// Keeps an answer if it is to the last question asked. Says whether it was kept.
    pub fn accept(&mut self, generation: u64, index: Arc<NoteIndex>, found: T) -> bool {
        let current = generation == self.generation;
        if current {
            self.answer = Some(Answer { index, found });
        }
        current
    }

    pub fn answer(&self) -> Option<&Answer<T>> {
        self.answer.as_ref()
    }

    /// Forgets the answer and outdates whatever is on its way (the popup closed).
    pub fn clear(&mut self) {
        self.generation += 1;
        self.answer = None;
    }
}

/// The thread's state. Pure, so tests and the scripted harness call [`Worker::handle`] directly.
#[derive(Default)]
pub struct Worker {
    indexer: Indexer,
    published: Arc<NoteIndex>,
    /// The index the last list replaced, until [`Worker::tidy`].
    retired: Option<Arc<NoteIndex>>,
}

impl Worker {
    pub fn new() -> Self {
        Self::default()
    }

    /// The index as of the last list handled.
    pub fn index(&self) -> &Arc<NoteIndex> {
        &self.published
    }

    /// Carries out one request.
    pub fn handle(&mut self, request: IndexRequest) -> IndexEvent {
        match request {
            IndexRequest::Notes { generation, notes } => {
                let changes = self.indexer.update(notes);
                let published = Arc::new(self.indexer.index().clone());
                self.retired = Some(std::mem::replace(&mut self.published, published));
                IndexEvent::Indexed { generation, index: self.published.clone(), changes }
            }
            IndexRequest::Search { generation, query } => IndexEvent::Found {
                generation,
                hits: search_notes(&self.published, &query),
                index: self.published.clone(),
            },
            IndexRequest::QuickSwitch { generation, query } => IndexEvent::Switched {
                generation,
                positions: quick_switch_notes(&self.published, &query),
                index: self.published.clone(),
            },
        }
    }
}

impl Worker {
    /// Lets go of the index the last list replaced — and, when nobody else still reads it, of
    /// every note of the list it was made from. Freeing thousands of texts takes a good part of
    /// what indexing a change does, so the thread does it after the answer is on its way.
    pub fn tidy(&mut self) {
        self.retired = None;
    }
}

/// Of a batch of waiting requests, the ones still worth answering: the newest list, then the
/// newest search and the newest quick-switch query — in that order, so both run over the
/// newest index.
pub fn newest(batch: impl IntoIterator<Item = IndexRequest>) -> Vec<IndexRequest> {
    let (mut notes, mut search, mut switch) = (None, None, None);
    for request in batch {
        match request {
            IndexRequest::Notes { .. } => notes = Some(request),
            IndexRequest::Search { .. } => search = Some(request),
            IndexRequest::QuickSwitch { .. } => switch = Some(request),
        }
    }
    [notes, search, switch].into_iter().flatten().collect()
}

/// The thread's name. The panic hook (`terminal::install_panic_hook`) leaves a panic on this
/// thread to [`answer`]: the index is derived data, and losing it must not end the app.
pub const THREAD: &str = "index";

/// What the status bar says when a request could not be answered.
pub const FAILED: &str = "links and search are out of date: the index failed";

/// Carries out one request; a panic in it becomes a notice and a fresh worker. A note the
/// index cannot digest then costs the links and the search, not the app and the text being
/// typed — and the next list is indexed from nothing, so removing the note mends it.
pub fn answer(worker: &mut Worker, request: IndexRequest) -> Event {
    guarded(worker, |worker| worker.handle(request))
}

fn guarded(worker: &mut Worker, work: impl FnOnce(&mut Worker) -> IndexEvent) -> Event {
    let handled = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| work(worker)));
    match handled {
        Ok(event) => Event::Index(event),
        Err(_) => {
            // Whatever the panic left half-done is thrown away with the worker.
            *worker = Worker::new();
            Event::Notice(FAILED.to_owned())
        }
    }
}

/// Starts the thread. It sleeps until a request arrives, answers what is still worth answering
/// and ends when the request sender is dropped.
pub fn spawn(requests: Receiver<IndexRequest>, events: Sender<Event>) -> JoinHandle<()> {
    std::thread::Builder::new()
        .name(THREAD.to_owned())
        .spawn(move || {
            let mut worker = Worker::new();
            while let Ok(first) = requests.recv() {
                let waiting: Vec<IndexRequest> = std::iter::once(first).chain(requests.try_iter()).collect();
                for request in newest(waiting) {
                    // The UI may already be gone (quit).
                    if events.send(answer(&mut worker, request)).is_err() {
                        return;
                    }
                    worker.tidy();
                }
            }
        })
        .expect("the index thread starts")
}

#[cfg(test)]
mod tests {
    use crossbeam_channel::unbounded;

    use super::*;

    fn note(id: &str, title: &str, content: &str) -> Note {
        Note {
            id: id.to_owned(),
            title: title.to_owned(),
            content: content.to_owned(),
            is_bookmarked: false,
            is_public: false,
            created_at: String::new(),
            updated_at: String::new(),
        }
    }

    fn list(notes: &[(&str, &str, &str)]) -> Arc<Vec<Note>> {
        Arc::new(notes.iter().map(|(id, title, content)| note(id, title, content)).collect())
    }

    #[test]
    fn a_list_is_indexed_and_a_change_reparses_one_note() {
        let mut worker = Worker::new();
        let first = list(&[("a", "Alpha", "see [[Beta]]"), ("b", "Beta", "# Top\ntext"), ("c", "Gamma", "")]);
        let IndexEvent::Indexed { generation, index, changes } =
            worker.handle(IndexRequest::Notes { generation: 1, notes: first })
        else {
            panic!("a list is answered with an index");
        };
        assert_eq!((generation, changes.parsed, index.len()), (1, 3, 3));
        assert_eq!(index.backlinks("b"), 1);

        let second = list(&[
            ("a", "Alpha", "see [[Beta]]"),
            ("b", "Beta", "# Top\ntext"),
            ("c", "Gamma", "now [[beta#top]]"),
        ]);
        let IndexEvent::Indexed { index: updated, changes, .. } =
            worker.handle(IndexRequest::Notes { generation: 2, notes: second })
        else {
            panic!("a list is answered with an index");
        };
        assert_eq!((changes.parsed, changes.relinked, changes.removed), (1, 0, 0));
        assert_eq!(updated.backlinks("b"), 2);
        // The snapshot handed out before is untouched: the UI can read it while the next is made.
        assert_eq!(index.backlinks("b"), 1);
    }

    #[test]
    fn the_replaced_index_is_let_go_of_after_the_answer() {
        let mut worker = Worker::new();
        let first = list(&[("a", "Alpha", "")]);
        worker.handle(IndexRequest::Notes { generation: 1, notes: first.clone() });
        worker.tidy();
        let held = |list: &Arc<Vec<Note>>| Arc::strong_count(list) - 1;
        assert_eq!(held(&first), 2, "the indexer and the index it published");
        let second = list(&[("a", "Alpha", "changed")]);
        let answer = worker.handle(IndexRequest::Notes { generation: 2, notes: second.clone() });
        assert_eq!(held(&first), 1, "kept while the answer is made and sent");
        worker.tidy();
        assert_eq!(held(&first), 0, "then freed here, not by whoever reads the answer");
        drop(answer);
        assert_eq!(held(&second), 2);
        // Without a tidy the next list lets go of it all the same.
        worker.handle(IndexRequest::Notes { generation: 3, notes: list(&[]) });
        worker.handle(IndexRequest::Notes { generation: 4, notes: list(&[]) });
        assert_eq!(held(&second), 0);
    }

    #[test]
    fn a_rename_reaches_the_notes_that_link_to_it() {
        let mut worker = Worker::new();
        worker.handle(IndexRequest::Notes {
            generation: 1,
            notes: list(&[("a", "Alpha", "[[Beta]] and [[Delta]]"), ("b", "Beta", "")]),
        });
        assert_eq!(worker.index().backlinks("b"), 1);
        let IndexEvent::Indexed { index, changes, .. } = worker.handle(IndexRequest::Notes {
            generation: 2,
            notes: list(&[("a", "Alpha", "[[Beta]] and [[Delta]]"), ("b", "Delta", "")]),
        }) else {
            panic!("a list is answered with an index");
        };
        assert_eq!((changes.parsed, changes.relinked), (1, 1), "b is parsed; a's links are asked again");
        assert_eq!(index.backlinks("b"), 1);
        let targets: Vec<Option<&str>> =
            index.references().map(|found| found.target.map(|note| note.title.as_str())).collect();
        assert_eq!(targets, [None, Some("Delta")]);
    }

    #[test]
    fn queries_run_over_the_latest_index_and_carry_their_generation() {
        let mut worker = Worker::new();
        worker.handle(IndexRequest::Notes {
            generation: 1,
            notes: list(&[("a", "Alpha", "a needle here"), ("b", "Needle", "nothing"), ("c", "Gamma", "")]),
        });
        let IndexEvent::Found { generation, index, hits } =
            worker.handle(IndexRequest::Search { generation: 7, query: "needle".to_owned() })
        else {
            panic!("a search is answered with hits");
        };
        assert_eq!(generation, 7);
        let found: Vec<(&str, u32, usize)> =
            hits.iter().map(|hit| (index.note(hit.position).id.as_str(), hit.score, hit.offset)).collect();
        assert_eq!(found, [("b", 100, 0), ("a", 10, 2)]);
        assert_eq!(hits[1].excerpt(&index), "a needle here");

        let IndexEvent::Switched { generation, index, positions } =
            worker.handle(IndexRequest::QuickSwitch { generation: 3, query: "gm".to_owned() })
        else {
            panic!("a quick switch is answered with positions");
        };
        assert_eq!(generation, 3);
        let ids: Vec<&str> = positions.iter().map(|&at| index.note(at).id.as_str()).collect();
        assert_eq!(ids, ["c"]);
    }

    #[test]
    fn only_the_newest_of_each_kind_is_worth_answering() {
        let notes = |generation| IndexRequest::Notes { generation, notes: Arc::new(Vec::new()) };
        let search = |generation, query: &str| IndexRequest::Search { generation, query: query.to_owned() };
        let switch = |generation| IndexRequest::QuickSwitch { generation, query: String::new() };
        let kept = newest([search(1, "a"), notes(1), search(2, "ab"), switch(1), notes(2), search(3, "abc")]);
        assert_eq!(kept, [notes(2), search(3, "abc"), switch(1)]);
        assert!(newest([]).is_empty());
    }

    #[test]
    fn an_answer_is_kept_only_if_it_is_to_the_last_question() {
        let index = Arc::new(NoteIndex::default());
        let mut asked: Asked<Vec<usize>> = Asked::default();
        assert!(asked.answer().is_none());
        let first = asked.ask();
        let second = asked.ask();
        assert!(!asked.accept(first, index.clone(), vec![1]), "a newer question is out");
        assert!(asked.answer().is_none());
        assert!(asked.accept(second, index.clone(), vec![2]));
        let third = asked.ask();
        assert_eq!(
            asked.answer().map(|answer| answer.found.as_slice()),
            Some(&[2][..]),
            "shown until replaced"
        );
        asked.clear();
        assert!(!asked.accept(third, index, vec![3]), "the popup closed before the answer came");
        assert!(asked.answer().is_none());
    }

    #[test]
    fn a_panic_costs_the_index_and_not_the_thread() {
        let mut worker = Worker::new();
        worker.handle(IndexRequest::Notes { generation: 1, notes: list(&[("a", "Alpha", "")]) });
        let event =
            guarded(&mut worker, |_| panic!("a note the index cannot digest (expected in this test)"));
        assert!(matches!(event, Event::Notice(ref message) if message == FAILED));
        assert!(worker.index().is_empty(), "the worker starts again from nothing");
        let event = answer(
            &mut worker,
            IndexRequest::Notes { generation: 2, notes: list(&[("a", "Alpha", "[[Alpha]]")]) },
        );
        let Event::Index(IndexEvent::Indexed { generation: 2, index, changes }) = event else {
            panic!("the next list is indexed");
        };
        assert_eq!((index.len(), changes.parsed, index.backlinks("a")), (1, 1, 1));
    }

    #[test]
    fn the_thread_answers_in_order_and_ends_with_its_sender() {
        let (requests_tx, requests) = unbounded();
        let (events_tx, events) = unbounded();
        let thread = spawn(requests, events_tx);
        requests_tx
            .send(IndexRequest::Notes { generation: 1, notes: list(&[("a", "Alpha", "[[Alpha]]")]) })
            .expect("the thread listens");
        let Ok(Event::Index(IndexEvent::Indexed { generation: 1, index, .. })) = events.recv() else {
            panic!("the list is indexed");
        };
        assert_eq!(index.backlinks("a"), 1);
        requests_tx
            .send(IndexRequest::Search { generation: 1, query: "alpha".to_owned() })
            .expect("the thread listens");
        let Ok(Event::Index(IndexEvent::Found { generation: 1, hits, .. })) = events.recv() else {
            panic!("the search is answered");
        };
        assert_eq!(hits.len(), 1);
        drop(requests_tx);
        thread.join().expect("the thread ends");
        assert!(events.recv().is_err(), "nothing more is sent");
    }
}
