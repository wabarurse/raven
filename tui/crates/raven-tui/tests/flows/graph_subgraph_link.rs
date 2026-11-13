//! `desktop/e2e/graph-subgraph-link.spec.ts` (WAB-251): right-click a note's node on the graph
//! for "copy link" — the link to that note's local graph on the web (`/share/graph/{id}`).
//! The page exists only for a published note, so a private one gets an explanation instead of
//! a dead link. A node is named only once it has more than one link, so each note that is
//! right-clicked has two.

use crossterm::event::KeyCode;
use raven_core::share_links::{LINK_COPIED, SUBGRAPH_NOT_PUBLIC};
use raven_testkit::FakeApi;
use raven_tui::shell::toast::ToastKind;

use crate::support::{Env, Harness};

const NOTES: &[(&str, &str)] = &[
    ("Shared hub", "see [[Hidden hub]] and [[Spoke]]"),
    ("Hidden hub", "see [[Shared hub]] and [[Spoke]]"),
    ("Spoke", ""),
];

fn launch(api: &FakeApi) -> (Harness, String) {
    let mut harness = Harness::with_notes(120, 40, NOTES);
    harness.connect(&Env::pinned(api));
    // The first one is already published.
    harness
        .store
        .connection()
        .execute("UPDATE notes SET is_public = 1 WHERE title = 'Shared hub'", [])
        .expect("the note is published");
    harness.reload();
    let shared = harness.app.notes.iter().find(|note| note.title == "Shared hub").expect("seeded");
    assert!(shared.is_public);
    let id = shared.id.clone();
    (harness, id)
}

#[test]
fn right_click_a_graph_node_to_copy_the_link_to_its_subgraph_page() {
    let api = FakeApi::start();
    let (mut harness, shared_id) = launch(&api);
    harness.alt('3');
    assert!(!harness.app.graph.settling);
    let labels = harness.graph_labels();
    assert!(
        labels.contains(&"Shared hub".to_owned()) && labels.contains(&"Hidden hub".to_owned()),
        "{labels:?}"
    );

    // A public note: the menu offers "copy link", and it copies the subgraph address.
    let (column, row) = harness.graph_cell("Shared hub");
    harness.right_click(column, row);
    assert_eq!(harness.menu(), ["copy link"]);
    harness.choose("copy link");
    let link = format!("{}/share/graph/{shared_id}", api.url());
    assert_eq!(harness.copied, std::slice::from_ref(&link));
    let toast = harness.app.shell.toasts.last().expect("a toast");
    assert_eq!((toast.kind, toast.text.as_str()), (ToastKind::Success, LINK_COPIED));
    assert!(harness.screen().contains("link copied"));

    // A private note: the menu appears, but choosing it explains instead of copying.
    let (column, row) = harness.graph_cell("Hidden hub");
    harness.right_click(column, row);
    assert_eq!(harness.menu(), ["copy link"]);
    harness.choose("copy link");
    let toast = harness.app.shell.toasts.last().expect("a toast");
    assert_eq!((toast.kind, toast.text.as_str()), (ToastKind::Error, SUBGRAPH_NOT_PUBLIC));
    assert!(toast.text.contains("private") && toast.text.contains("make it public"));
    assert_eq!(harness.copied, [link], "nothing more was copied");
    assert!(harness.blocked().is_empty(), "nothing left this machine");
}

#[test]
fn y_copies_the_focused_nodes_link_and_only_a_note_has_a_menu() {
    let api = FakeApi::start();
    let mut harness = Harness::with_notes(
        120,
        40,
        &[("Shared hub", "see [[Hidden hub]] and [[Nowhere]] #topic"), ("Hidden hub", "see [[Shared hub]]")],
    );
    harness.connect(&Env::pinned(&api));
    harness
        .store
        .connection()
        .execute("UPDATE notes SET is_public = 1 WHERE title = 'Shared hub'", [])
        .unwrap();
    harness.reload();
    let shared_id = harness.app.notes.iter().find(|note| note.title == "Shared hub").unwrap().id.clone();
    harness.alt('3');

    // The keyboard: Tab puts the focus on the most linked node, `y` copies its link.
    harness.key(KeyCode::Tab);
    assert_eq!(harness.app.graph.focused.as_deref(), Some(format!("note:{shared_id}").as_str()));
    harness.key(KeyCode::Char('y'));
    assert_eq!(harness.copied, [format!("{}/share/graph/{shared_id}", api.url())]);
    assert_eq!(harness.last_toast().as_deref(), Some(LINK_COPIED));
    // `m` is the menu from the keyboard.
    harness.key(KeyCode::Char('m'));
    assert_eq!(harness.menu(), ["copy link"]);
    harness.key(KeyCode::Esc);

    // A target that does not exist yet is no note: no menu, and `y` copies nothing.
    let (column, row) = harness.graph_cell("Nowhere");
    harness.right_click(column, row);
    assert!(harness.app.shell.popup.is_none(), "an unresolved target has no menu");
    harness.app.graph.focused = Some("missing:Nowhere".to_owned());
    harness.key(KeyCode::Char('y'));
    assert_eq!(harness.copied.len(), 1);
}
