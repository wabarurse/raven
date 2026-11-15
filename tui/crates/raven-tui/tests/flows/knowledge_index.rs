//! The knowledge index behind the app (plan §3, "index worker"): it follows the notes without a
//! frame or a wait on the UI thread, and an answer to a question that has been asked again —
//! an older list, a shorter query — is dropped.

use std::sync::Arc;

use raven_tui::app::AUTOSAVE_MS;
use raven_tui::index_worker::{self, IndexRequest};

use crate::support::Harness;

fn id_of(harness: &Harness, title: &str) -> String {
    let note = harness.app.notes.iter().find(|note| note.title == title);
    note.unwrap_or_else(|| panic!("{title:?} is not a note")).id.clone()
}

/// Answers one waiting request as the index thread would have, and hands the answer to the app.
fn deliver(harness: &mut Harness, request: IndexRequest) {
    let event = index_worker::answer(&mut harness.index, request);
    harness.event(event);
}

#[test]
fn the_index_follows_the_notes_as_they_are_saved() {
    let mut harness =
        Harness::with_notes(120, 40, &[("Alpha", "see [[Beta]]"), ("Beta", "# Top\ntext"), ("Gamma", "")]);
    let (alpha, beta) = (id_of(&harness, "Alpha"), id_of(&harness, "Beta"));
    assert_eq!(harness.app.index.len(), 3, "indexed at launch");
    assert!(Arc::ptr_eq(harness.app.index.snapshot(), &harness.app.notes), "of the list the app shows");
    assert_eq!((harness.app.index.backlinks(&alpha), harness.app.index.backlinks(&beta)), (0, 1));

    harness.open("Gamma");
    harness.paste("back to [[alpha]] and [[Beta#top]]");
    assert_eq!(harness.app.index.backlinks(&alpha), 0, "the draft is not indexed until it is saved");
    harness.advance(AUTOSAVE_MS);
    assert_eq!((harness.app.index.backlinks(&alpha), harness.app.index.backlinks(&beta)), (1, 2));
    assert!(Arc::ptr_eq(harness.app.index.snapshot(), &harness.app.notes));

    // A new note joins the index too.
    harness.new_note();
    assert_eq!(harness.app.index.len(), 4);
}

#[test]
fn an_answer_from_the_index_asks_for_no_frame() {
    let mut harness = Harness::with_notes(120, 40, &[("Alpha", "see [[Beta]]"), ("Beta", "")]);
    harness.settle();
    assert_eq!(harness.frames, 1);
    let search = harness.app.ask_search("beta");
    harness.run(search);
    let switch = harness.app.ask_quick_switch("al");
    harness.run(switch);
    assert!(harness.app.search.answer().is_some() && harness.app.quick_switch.answer().is_some());
    harness.settle();
    assert_eq!(harness.frames, 1, "nothing on screen shows these yet");
    assert_eq!(harness.app.next_deadline(), None, "and no timer is left running");
}

#[test]
fn search_and_quick_switch_answer_through_the_app() {
    let mut harness = Harness::with_notes(
        120,
        40,
        &[("Alpha", "a needle in the text"), ("Needle", "nothing"), ("Gamma", "no match")],
    );
    let search = harness.app.ask_search("needle");
    harness.run(search);
    let answer = harness.app.search.answer().expect("the search is answered");
    let found: Vec<(&str, u32, String)> = answer
        .found
        .iter()
        .map(|hit| (answer.index.note(hit.position).title.as_str(), hit.score, hit.excerpt(&answer.index)))
        .collect();
    assert_eq!(
        found,
        [("Needle", 100, "nothing".to_owned()), ("Alpha", 10, "a needle in the text".to_owned())]
    );

    let switch = harness.app.ask_quick_switch("gm");
    harness.run(switch);
    let answer = harness.app.quick_switch.answer().expect("the quick switch is answered");
    let titles: Vec<&str> = answer.found.iter().map(|&at| answer.index.note(at).title.as_str()).collect();
    assert_eq!(titles, ["Gamma"]);
}

#[test]
fn an_answer_to_an_earlier_query_is_dropped() {
    let mut harness = Harness::with_notes(120, 40, &[("Alpha", ""), ("Alps", ""), ("Beta", "")]);
    harness.hold_index();
    for query in ["a", "al", "alph"] {
        let commands = harness.app.ask_search(query);
        harness.run(commands);
    }
    let waiting = harness.index_held.take().expect("the requests waited");
    let [first, second, third] = waiting.as_slice() else { panic!("three queries were asked: {waiting:?}") };

    // The thread was slow and answers every one, oldest first; then one arrives out of order.
    deliver(&mut harness, first.clone());
    assert!(harness.app.search.answer().is_none(), "\"a\" was asked two queries ago");
    deliver(&mut harness, second.clone());
    assert!(harness.app.search.answer().is_none());
    deliver(&mut harness, third.clone());
    let titles = |harness: &Harness| -> Vec<String> {
        let answer = harness.app.search.answer().expect("the last query is answered");
        answer.found.iter().map(|hit| answer.index.note(hit.position).title.clone()).collect()
    };
    assert_eq!(titles(&harness), ["Alpha"]);
    deliver(&mut harness, first.clone());
    assert_eq!(titles(&harness), ["Alpha"], "a late answer to \"a\" does not replace it");

    // The real thread does not even run the stale ones.
    assert_eq!(index_worker::newest(waiting.clone()).as_slice(), std::slice::from_ref(third));
}

#[test]
fn an_index_of_an_older_list_is_dropped() {
    let mut harness = Harness::with_notes(120, 40, &[("Alpha", ""), ("Beta", "")]);
    let alpha = id_of(&harness, "Alpha");
    let at_launch = harness.app.index.clone();
    harness.open("Beta");
    harness.hold_index();
    harness.paste("[[Alpha]]");
    harness.advance(AUTOSAVE_MS);
    harness.paste(" and [[alpha]] again");
    harness.advance(AUTOSAVE_MS);
    let waiting = harness.index_held.take().expect("the requests waited");
    let [first, second] = waiting.as_slice() else { panic!("two lists were sent: {waiting:?}") };

    deliver(&mut harness, first.clone());
    assert!(Arc::ptr_eq(&harness.app.index, &at_launch), "a newer list is already out");
    deliver(&mut harness, second.clone());
    assert_eq!(harness.app.index.backlinks(&alpha), 2);
    assert!(Arc::ptr_eq(harness.app.index.snapshot(), &harness.app.notes));
    deliver(&mut harness, first.clone());
    assert_eq!(harness.app.index.backlinks(&alpha), 2, "a late index of the older list does not replace it");
}

#[test]
fn the_waiting_requests_are_answered_newest_only_when_the_thread_comes_round() {
    let mut harness = Harness::with_notes(120, 40, &[("Alpha", ""), ("Beta", "")]);
    let alpha = id_of(&harness, "Alpha");
    harness.open("Beta");
    harness.hold_index();
    harness.paste("[[Alpha]]");
    harness.advance(AUTOSAVE_MS);
    for query in ["b", "be"] {
        let commands = harness.app.ask_search(query);
        harness.run(commands);
    }
    assert_eq!(harness.app.index.backlinks(&alpha), 0);
    harness.answer_index();
    assert_eq!(harness.app.index.backlinks(&alpha), 1);
    let answer = harness.app.search.answer().expect("the last query is answered");
    assert!(Arc::ptr_eq(&answer.index, &harness.app.index), "over the newest index");
    assert_eq!(answer.found.len(), 1);
}
