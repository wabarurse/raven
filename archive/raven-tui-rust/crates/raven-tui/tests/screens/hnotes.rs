//! Phase 9 on the v2 pages: the hnote viewer page (a page in half-blocks, a page without a
//! preview) and the list page showing hnotes. The server's answers
//! are handed to the app as the remote thread would, so no port number is on screen.

use raven_net::remote::{Hnote, HnotePage};
use raven_store::BlobDir;
use raven_tui::Event;
use raven_tui::remote_worker::RemoteEvent;

use crate::snapshot_at_both_sizes;
use crate::support::Harness;

/// A US Letter page at 2× (1224×1584), ruled, with thin strokes of writing
/// (`raven_testkit::pages`): the snapshot shows the strokes, not bands.
fn page_png() -> Vec<u8> {
    raven_testkit::pages::written_page_png(1224, 1584)
}

fn hnote(id: &str, title: Option<&str>, pinned: bool) -> Hnote {
    Hnote {
        id: id.to_owned(),
        title: title.map(str::to_owned),
        preview_url: None,
        is_pinned: pinned,
        layout: "pages".to_owned(),
        created_at: "2025-11-12T09:00:00.000Z".to_owned(),
        updated_at: "2025-11-12T09:00:00.000Z".to_owned(),
    }
}

fn page(id: &str, position: i64, preview: Option<&str>) -> HnotePage {
    HnotePage {
        id: id.to_owned(),
        hnote_id: "hn-a".to_owned(),
        position,
        preview_url: preview.map(str::to_owned),
        drawing_url: None,
        background_url: None,
        template: "blank".to_owned(),
        created_at: "2025-11-12T09:00:00.000Z".to_owned(),
        updated_at: "2025-11-12T09:00:00.000Z".to_owned(),
    }
}

/// The handwritten view with "Whiteboard" open: its first page fetched, its second without one.
fn whiteboard(harness: &mut Harness) {
    let list = vec![
        hnote("hn-a", Some("Whiteboard"), true),
        hnote("hn-b", None, false),
        hnote("hn-c", Some("Sketches"), false),
    ];
    harness.event(Event::Remote(RemoteEvent::Hnotes(Ok(list))));
    harness.key(crossterm::event::KeyCode::Tab);
    let commands = raven_tui::hnotes::open(&mut harness.app, "hn-a");
    harness.run(commands);
    let url = "http://127.0.0.1:9/api/hnotes/hn-a/pages/p1/blobs/preview?v=1";
    let pages = vec![page("p1", 0, Some(url)), page("p2", 1, None)];
    harness.event(Event::Remote(RemoteEvent::Pages { id: "hn-a".to_owned(), answer: Ok(pages) }));
    let stem = raven_tui::hnotes::preview_stem("hn-a", &page("p1", 0, Some(url)), 0).expect("a stem");
    let rel = format!("{stem}.png");
    BlobDir::new(harness.data.path().join("blobs")).write(&rel, &page_png()).expect("cached");
    harness.event(Event::Remote(RemoteEvent::Preview { key: stem, answer: Ok(rel) }));
    harness.draw();
}

#[test]
fn a_handwritten_note_with_its_pages() {
    snapshot_at_both_sizes("hnotes_pane", &[], whiteboard);
}

#[test]
fn the_list_of_hnotes() {
    snapshot_at_both_sizes("list_hnotes", &[("A note", "")], |harness| {
        let list = vec![
            hnote("hn-a", Some("Whiteboard"), true),
            hnote("hn-b", None, false),
            hnote("hn-c", Some("Sketches"), false),
        ];
        harness.event(Event::Remote(RemoteEvent::Hnotes(Ok(list))));
        harness.key(crossterm::event::KeyCode::Tab);
        // Whiteboard's pages are known: its row says how many.
        let url = "http://127.0.0.1:9/p1";
        let pages = vec![page("p1", 0, Some(url)), page("p2", 1, None)];
        harness.event(Event::Remote(RemoteEvent::Pages { id: "hn-a".to_owned(), answer: Ok(pages) }));
        harness.key(crossterm::event::KeyCode::Char('j'));
    });
}
