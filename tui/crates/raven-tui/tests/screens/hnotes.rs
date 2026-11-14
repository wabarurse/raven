//! Phase 9: the handwritten list with a note open (a page in half-blocks, a page without a
//! preview), the link picker over it, and settings with Google connected. The server's answers
//! are handed to the app as the remote thread would, so no port number is on screen.

use raven_net::remote::{Connection, Hnote, HnotePage, Link};
use raven_store::BlobDir;
use raven_tui::Event;
use raven_tui::remote_worker::RemoteEvent;

use crate::snapshot_at_both_sizes;
use crate::support::Harness;

/// A page of 61×79 pixels (US Letter's proportions): pale green paper with a dark band of ink.
fn page_png() -> Vec<u8> {
    let image = image::RgbImage::from_fn(61, 79, |_, y| {
        if (8..12).contains(&y) { image::Rgb([23, 43, 77]) } else { image::Rgb([225, 236, 228]) }
    });
    let mut png = Vec::new();
    image.write_to(&mut std::io::Cursor::new(&mut png), image::ImageFormat::Png).expect("encoded");
    png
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
    harness.alt('2');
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
fn the_link_picker() {
    snapshot_at_both_sizes("hnotes_link_picker", &[("Linked note", ""), ("Groceries", "")], |harness| {
        whiteboard(harness);
        let note =
            harness.app.notes.iter().find(|note| note.title == "Linked note").expect("seeded").id.clone();
        harness.key(crossterm::event::KeyCode::Char('l'));
        let link = Link {
            id: "l1".to_owned(),
            entity_a_type: "hnote".to_owned(),
            entity_a_id: "hn-a".to_owned(),
            entity_b_type: "note".to_owned(),
            entity_b_id: note,
            created_at: String::new(),
        };
        let answer = Ok(vec![link]);
        harness.event(Event::Remote(RemoteEvent::LinksFor {
            kind: "hnote".into(),
            id: "hn-a".into(),
            answer,
        }));
        harness.draw();
    });
}

#[test]
fn settings_with_google_connected() {
    snapshot_at_both_sizes("settings_google_connected", &[], |harness| {
        harness.key(crossterm::event::KeyCode::F(2));
        let google = Connection {
            id: "c1".to_owned(),
            application: "google".to_owned(),
            scopes: vec!["calendar".to_owned(), "tasks".to_owned()],
            display_name: Some("wab179@example.com".to_owned()),
            token_expires_at: None,
            workspace: None,
            created_at: String::new(),
            updated_at: String::new(),
        };
        harness.event(Event::Remote(RemoteEvent::Connections(Ok(vec![google]))));
        // Down to the connections section.
        while harness.app.settings.focus != raven_tui::screens::settings::Item::Disconnect {
            harness.key(crossterm::event::KeyCode::Tab);
        }
    });
}
