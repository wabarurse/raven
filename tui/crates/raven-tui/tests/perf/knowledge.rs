//! The knowledge index's budgets (plan §2, §6 P2), on 5 000 generated notes:
//! rebuild ≤ 50 ms, one changed note ≤ 1 ms, a search ≤ 30 ms per query — all on the index
//! thread, so what is measured is that thread's work: [`Worker::handle`], publish included.
//! What the thread does after its answer is sent ([`Worker::tidy`]: freeing the list the new
//! one replaced) is measured and printed beside it.

use std::sync::Arc;
use std::time::Instant;

use crossbeam_channel::unbounded;
use raven_core::Note;
use raven_core::knowledge::NoteIndex;
use raven_tui::Event;
use raven_tui::index_worker::{self, IndexEvent, IndexRequest, Worker};

use super::{HEADROOM, Timings, ms, release_only};

const NOTES: usize = 5000;

const WORDS: &[&str] = &[
    "raven",
    "note",
    "graph",
    "link",
    "editor",
    "table",
    "search",
    "index",
    "terminal",
    "frame",
    "cursor",
    "margin",
    "letter",
    "kitchen",
    "garden",
    "window",
    "morning",
    "evening",
    "river",
    "mountain",
    "library",
    "project",
    "meeting",
    "budget",
    "review",
    "release",
    "ticket",
    "branch",
    "merge",
    "deploy",
    "server",
    "client",
    "sync",
    "offline",
    "local",
    "remote",
    "draft",
    "outline",
    "heading",
    "section",
    "paragraph",
    "quote",
    "list",
    "task",
    "done",
    "todo",
    "idea",
    "question",
    "answer",
    "reason",
    "example",
    "result",
    "figure",
    "number",
    "average",
    "median",
    "worst",
    "better",
    "faster",
    "slower",
    "simple",
    "plain",
    "quiet",
    "bright",
    "yellow",
    "purple",
    "Zürich",
    "café",
    "naïve",
    "日本語",
    "über",
    "straße",
];

/// A small fixed-seed generator, so every run measures the same notes.
struct Random(u64);

impl Random {
    fn next(&mut self) -> usize {
        // SplitMix64.
        self.0 = self.0.wrapping_add(0x9E37_79B9_7F4A_7C15);
        let mut z = self.0;
        z = (z ^ (z >> 30)).wrapping_mul(0xBF58_476D_1CE4_E5B9);
        z = (z ^ (z >> 27)).wrapping_mul(0x94D0_49BB_1331_11EB);
        ((z ^ (z >> 31)) >> 16) as usize
    }
    fn below(&mut self, bound: usize) -> usize {
        self.next() % bound
    }
    fn word(&mut self) -> &'static str {
        WORDS[self.below(WORDS.len())]
    }
    fn sentence(&mut self, words: usize) -> String {
        (0..words).map(|_| self.word()).collect::<Vec<_>>().join(" ")
    }
}

fn title_of(n: usize) -> String {
    format!("{} {} {n:04}", WORDS[n % WORDS.len()], WORDS[(n / WORDS.len()) % WORDS.len()])
}

fn id_of(n: usize) -> String {
    format!("00000000-0000-4000-8000-{n:012}")
}

/// One note shaped like a real one: front matter on some, headings, prose with tags and links
/// (by title, by alias, by id, to a heading, to a block, embedded, to nothing), tasks, a fence.
fn body_of(n: usize, random: &mut Random) -> String {
    let mut text = String::new();
    if n.is_multiple_of(7) {
        text.push_str(&format!(
            "---\naliases: [alias {n}, \"second {n}\"]\ntags: [{}, area]\n---\n",
            random.word()
        ));
    }
    let sections = 2 + random.below(4);
    for section in 0..sections {
        text.push_str(&format!("## {} {section}\n\n", random.sentence(2)));
        for paragraph in 0..1 + random.below(3) {
            let words = 12 + random.below(30);
            text.push_str(&random.sentence(words));
            let other = random.below(NOTES);
            let link = match random.below(8) {
                0 => format!(" [[{}#{} 0]]", title_of(other), WORDS[0]),
                1 => format!(" [[{}|shown as]]", title_of(other).to_uppercase()),
                2 => format!(" [[note:{}]]", id_of(other)),
                3 => format!(" ![[{}]]", title_of(other)),
                4 => format!(" [[alias {}]]", other - other % 7),
                5 => " [[a note nobody wrote]]".to_owned(),
                6 => format!(" [[{}#^block-{other}]]", title_of(other)),
                _ => format!(" [[{}]]", title_of(other)),
            };
            text.push_str(&link);
            text.push_str(&format!(" #{} and {}.", random.word(), random.sentence(4)));
            if paragraph == 0 && section == 0 {
                text.push_str(&format!(" ^block-{n}"));
            }
            text.push_str("\n\n");
        }
        if section % 2 == 1 {
            text.push_str(&format!(
                "- [ ] {}\n- [x] {}\n\n```rust\nlet text = \"[[not a link]] #{}\";\n```\n\n",
                random.sentence(5),
                random.sentence(4),
                random.word()
            ));
        }
    }
    text
}

pub(crate) fn generated_notes() -> Vec<Note> {
    let mut random = Random(20_261_113);
    (0..NOTES)
        .map(|n| Note {
            id: id_of(n),
            title: title_of(n),
            content: body_of(n, &mut random),
            is_bookmarked: false,
            is_public: false,
            created_at: "2026-11-13T00:00:00.000Z".to_owned(),
            updated_at: "2026-11-13T00:00:00.000Z".to_owned(),
        })
        .collect()
}

fn line(what: &str, timings: &Timings, budget: f64) {
    println!(
        "  {what:<52} median {:>7.3} ms, p99 {:>7.3} ms, worst {:>7.3} ms   (budget {budget} ms)",
        timings.median(),
        timings.percentile(0.99),
        timings.worst()
    );
}

fn indexed(worker: &mut Worker, generation: u64, notes: Arc<Vec<Note>>) -> (Arc<NoteIndex>, usize, usize) {
    match worker.handle(IndexRequest::Notes { generation, notes }) {
        IndexEvent::Indexed { index, changes, .. } => (index, changes.parsed, changes.relinked),
        other => panic!("a list is answered with an index, not {other:?}"),
    }
}

#[test]
#[ignore = "perf: npm run test:tui:perf"]
fn index_rebuild_of_5_000_notes() {
    release_only();
    let notes = Arc::new(generated_notes());
    let bytes: usize = notes.iter().map(|note| note.content.len()).sum();
    let mut samples = Vec::new();
    let mut facts = (0, 0, 0);
    for _ in 0..25 {
        let mut worker = Worker::new();
        let began = Instant::now();
        let (index, parsed, _) = indexed(&mut worker, 1, notes.clone());
        samples.push(ms(began.elapsed()));
        assert_eq!((index.len(), parsed), (NOTES, NOTES));
        let references = index.references().count();
        let resolved = index.references().filter(|found| found.target.is_some()).count();
        facts = (references, resolved, index.notes().map(|note| index.backlinks(&note.id)).sum::<usize>());
    }
    let timings = Timings::of(samples);
    println!(
        "knowledge index, {NOTES} generated notes ({:.1} MB of text, {} references, {} resolved, {} backlinks):",
        bytes as f64 / 1e6,
        facts.0,
        facts.1,
        facts.2
    );
    line("rebuild from nothing (parse, resolve, publish)", &timings, 50.0);
    assert!(facts.1 > NOTES, "the generated notes link to each other: {facts:?}");
    assert!(timings.median() <= 50.0 * HEADROOM);
}

#[test]
#[ignore = "perf: npm run test:tui:perf"]
fn one_changed_note_among_5_000() {
    release_only();
    let mut notes = generated_notes();
    let mut worker = Worker::new();
    indexed(&mut worker, 1, Arc::new(notes.clone()));
    let mut random = Random(7);
    let mut generation = 1;
    let mut tidied = Vec::new();
    // Each case changes one note and hands the index thread the whole new list, as the store does.
    let mut measure =
        |notes: &mut Vec<Note>, worker: &mut Worker, change: &mut dyn FnMut(&mut Note, usize)| {
            let mut samples = Vec::new();
            let mut relinked = 0;
            for round in 0..200 {
                let at = random.below(NOTES);
                change(&mut notes[at], round);
                let list = Arc::new(notes.clone());
                generation += 1;
                let began = Instant::now();
                let (index, parsed, again) = indexed(worker, generation, list);
                samples.push(ms(began.elapsed()));
                assert_eq!((index.len(), parsed), (NOTES, 1));
                relinked += again;
                // Nobody else reads the replaced list here, so the worker is the one to free it.
                drop(index);
                let began = Instant::now();
                worker.tidy();
                tidied.push(ms(began.elapsed()));
            }
            (Timings::of(samples), relinked)
        };

    println!("knowledge index, one note of {NOTES} changed (compare the lists, parse, relink, publish):");
    let (typed, _) = measure(&mut notes, &mut worker, &mut |note, round| {
        note.content.push_str(&format!(" typed {round}"));
    });
    line("a note's text changed", &typed, 1.0);
    let (linked, _) = measure(&mut notes, &mut worker, &mut |note, round| {
        note.content.push_str(&format!(
            "\n[[{}]] and [[{}#^block-{round}]]\n",
            title_of(round),
            title_of(round * 3)
        ));
    });
    line("a note gained two links", &linked, 1.0);
    let (renamed, relinked) = measure(&mut notes, &mut worker, &mut |note, round| {
        note.title = format!("renamed {round} {}", note.title);
    });
    line("a note was renamed (its backlinks resolved again)", &renamed, 1.0);
    assert!(relinked > 0, "the renamed notes had links pointing at them");
    let tidied = Timings::of(tidied);
    println!(
        "  {:<52} median {:>7.3} ms, p99 {:>7.3} ms, worst {:>7.3} ms   (after the answer; no budget)",
        "…then freeing the list it replaced",
        tidied.median(),
        tidied.percentile(0.99),
        tidied.worst()
    );

    // The same through the thread and its channels, as the app sees it.
    let (requests_tx, requests) = unbounded();
    let (events_tx, events) = unbounded();
    let thread = index_worker::spawn(requests, events_tx);
    let send = |generation: u64, list: Arc<Vec<Note>>| {
        requests_tx.send(IndexRequest::Notes { generation, notes: list }).expect("the thread listens");
        match events.recv().expect("the thread answers") {
            Event::Index(IndexEvent::Indexed { generation: answered, .. }) => {
                assert_eq!(answered, generation)
            }
            other => panic!("a list is answered with an index, not {other:?}"),
        }
    };
    send(1, Arc::new(notes.clone()));
    let mut samples = Vec::new();
    for round in 0..200u64 {
        let at = random.below(NOTES);
        notes[at].content.push_str(" typed");
        let list = Arc::new(notes.clone());
        let began = Instant::now();
        send(round + 2, list);
        samples.push(ms(began.elapsed()));
    }
    drop(requests_tx);
    thread.join().expect("the thread ends");
    let threaded = Timings::of(samples);
    line("…sent to the index thread until its answer is back", &threaded, 1.0);

    for timings in [&typed, &linked, &renamed, &threaded] {
        assert!(timings.median() <= 1.0 * HEADROOM);
    }
}

#[test]
#[ignore = "perf: npm run test:tui:perf"]
fn search_as_you_type_over_5_000_notes() {
    release_only();
    let mut worker = Worker::new();
    indexed(&mut worker, 1, Arc::new(generated_notes()));
    println!("search, {NOTES} generated notes (the query, then the excerpts of the 50 best hits):");
    let mut generation = 0;
    let mut worst: f64 = 0.0;
    let mut search = |what: &str, queries: &[&str]| {
        let mut samples = Vec::new();
        let mut hits_of_last = 0;
        for _ in 0..20 {
            for query in queries {
                generation += 1;
                let began = Instant::now();
                let event = worker.handle(IndexRequest::Search { generation, query: (*query).to_owned() });
                let IndexEvent::Found { index, hits, .. } = event else {
                    panic!("a search is answered with hits")
                };
                let shown: usize = hits.iter().take(50).map(|hit| hit.excerpt(&index).len()).sum();
                samples.push(ms(began.elapsed()));
                std::hint::black_box(shown);
                hits_of_last = hits.len();
            }
        }
        let timings = Timings::of(samples);
        line(&format!("{what} ({hits_of_last} hits)"), &timings, 30.0);
        worst = worst.max(timings.median());
    };
    search(
        "typing \"mountain\" letter by letter",
        &["m", "mo", "mou", "moun", "mount", "mounta", "mountai", "mountain"],
    );
    search("a word in most notes: \"note\"", &["note"]);
    search("three words: \"river garden library\"", &["river garden library"]);
    search("a phrase: \"\\\"quiet bright\\\"\"", &["\"quiet bright\""]);
    search("a title: \"raven raven 0000\"", &["raven raven 0000"]);
    search("not ASCII: \"ZÜRICH 日本語\"", &["ZÜRICH 日本語"]);
    search("filters: \"tag:area task:todo path:garden\"", &["tag:area task:todo path:garden"]);
    search("nothing matches: \"xyzzy\"", &["xyzzy"]);
    search("the empty query (every note, by title)", &[""]);

    let mut samples = Vec::new();
    for _ in 0..20 {
        for query in ["g", "ga", "gar", "gard", "grdn", "alias 49", "zz"] {
            generation += 1;
            let began = Instant::now();
            let event = worker.handle(IndexRequest::QuickSwitch { generation, query: query.to_owned() });
            samples.push(ms(began.elapsed()));
            let IndexEvent::Switched { positions, .. } = event else { panic!("a quick switch is answered") };
            std::hint::black_box(positions);
        }
    }
    let switched = Timings::of(samples);
    line("quick switcher, typing \"gard\", \"grdn\", an alias", &switched, 30.0);
    assert!(worst.max(switched.median()) <= 30.0 * HEADROOM);
}
