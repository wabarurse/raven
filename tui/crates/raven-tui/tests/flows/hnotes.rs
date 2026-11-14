//! `desktop/e2e/hnotes.spec.ts` (H1–H3): the handwritten notes are a view-only mirror of the
//! iPad — list, selection, page previews in position order, the empty states, ⌘J (Ctrl-J)
//! hiding the list, "link…" opening the link picker, which POSTs `/api/links`; bookmarks and
//! search on their own list; the preview refreshing while open and retrying a failed image.
//! Everything is served by the fake API on loopback; the previews are drawn by phase 8's
//! picture path (half-blocks in this harness).

use crossterm::event::KeyCode;
use raven_testkit::FakeApi;
use raven_testkit::fake_api::{Call, Reply};
use raven_tui::Event;
use raven_tui::hnotes::{Row, Section};
use raven_tui::screens::{EXPLORER, HNOTE, HNOTE_SEARCH};
use raven_tui::shell::{Popup, View};
use serde_json::{Value, json};

use crate::support::{Env, Harness};

pub const PREVIEW_PATH: &str = "/api/hnotes/hn-a/pages/p1/blobs/preview";
/// The page's paper colour, to find the picture on screen.
pub const PAPER: (u8, u8, u8) = (225, 236, 228);

/// The ink's colour, to find the writing on screen.
pub const INK: (u8, u8, u8) = (24, 28, 40);

/// A 612×792 page (US Letter, as ravenh draws) on the spec's pale green, ruled, with thin
/// strokes of writing in near-black ink (`raven_testkit::pages`).
pub fn page_png() -> Vec<u8> {
    raven_testkit::pages::written_page_png(612, 792)
}

/// The page's strokes are on screen as strokes: ink on at least 8 rows, and no row inked across
/// (nearly) the whole picture's width — a band of colour is not writing (the strokes span 10–88 %).
pub fn assert_writing(harness: &mut Harness, where_: &str) {
    let paper = harness.coloured(PAPER);
    let width = paper.iter().map(|(_, _, cells)| *cells).max().unwrap_or(0);
    let ink = harness.coloured(INK);
    assert!(ink.len() >= 8, "{where_}: the writing is on {} rows only:\n{}", ink.len(), harness.screen());
    assert!(
        ink.iter().all(|(_, _, cells)| *cells * 100 < width.max(2) * 85),
        "{where_}: a row of ink as wide as the page is a band, not writing: {ink:?} (page {width} wide)"
    );
}

fn hnote(id: &str, title: Option<&str>, created: &str, updated: &str) -> Value {
    json!({ "id": id, "title": title, "previewUrl": null, "isPinned": false, "createdAt": created, "updatedAt": updated })
}

pub fn page(id: &str, position: i64, preview: Option<&str>) -> Value {
    json!({
        "id": id, "hnoteId": "hn-a", "position": position, "previewUrl": preview, "drawingUrl": null,
        "backgroundUrl": null, "template": "blank", "images": [],
        "createdAt": "2026-09-01T00:00:00Z", "updatedAt": "2026-09-03T00:00:00Z",
    })
}

/// The spec's server: "Whiteboard" with two pages (the second without a preview, listed
/// first), and an untitled note without pages.
pub fn seed(api: &FakeApi) {
    api.remote(|remote| {
        remote.set_hnotes(vec![
            hnote("hn-a", Some("Whiteboard"), "2026-09-01T00:00:00Z", "2026-09-03T00:00:00Z"),
            hnote("hn-b", None, "2026-09-01T00:00:00Z", "2026-09-04T00:00:00Z"),
        ]);
        let preview = format!("{{origin}}{PREVIEW_PATH}?v=2026-09-03");
        remote.set_pages("hn-a", vec![page("p2", 1, None), page("p1", 0, Some(&preview))]);
        remote.set_pages("hn-b", Vec::new());
        remote.set_blob(PREVIEW_PATH, "image/png", page_png());
    });
}

pub fn launch(api: &FakeApi, notes: &[(&str, &str)]) -> Harness {
    let mut harness = Harness::with_notes(120, 40, notes);
    harness.connect(&Env::pinned(api));
    harness
}

/// The handwritten notes the list shows, top to bottom (headings left out).
pub fn rows(harness: &Harness) -> Vec<String> {
    let state = &harness.app.hnotes;
    (0..state.rows.len())
        .filter(|&row| matches!(state.rows[row], Row::Hnote(_)))
        .filter_map(|row| state.at(row).map(|h| h.label().to_owned()))
        .collect()
}

/// Clicks the row of the handwritten note labelled `label`.
pub fn click_row(harness: &mut Harness, label: &str) {
    let area = harness.app.layout().explorer.expect("the explorer is shown");
    let (x, y) = harness.cell_in(area, label);
    harness.click(x, y);
}

fn calls(api: &FakeApi, method: &str, path: &str) -> Vec<Call> {
    api.api_calls().into_iter().filter(|call| call.method == method && call.path() == path).collect()
}

#[test]
fn list_select_pages_ctrl_j_and_the_link_picker() {
    let api = FakeApi::start();
    seed(&api);
    let mut harness = launch(&api, &[("Linked note", "body")]);
    let note_id = harness.app.notes[0].id.clone();

    // The ribbon's "handwritten".
    let (x, y) = harness.cell_of("✎");
    harness.click(x, y);
    assert_eq!(harness.app.shell.view, View::Hnotes);
    assert_eq!(rows(&harness), ["untitled", "Whiteboard"]);
    let list = harness.explorer_text();
    assert!(list.contains("Whiteboard") && list.contains("untitled"), "{list}");
    assert!(harness.screen().contains("select a handwritten note"));

    click_row(&mut harness, "Whiteboard");
    // It opens as a tab in the shared strip, the same strip notes and the graph use.
    assert_eq!(harness.tabs(), ["Whiteboard"]);
    assert_eq!(harness.active_tab().as_deref(), Some("Whiteboard"));
    let pane = harness.app.layout().note;
    let title_row = harness.region(ratatui::layout::Rect { height: 1, ..pane });
    assert!(title_row.contains("Whiteboard") && title_row.contains("link..."), "{title_row}");
    // Page 1 is drawn (its paper's colour is on screen) and fills the pane, as a page fills
    // the desktop's column.
    assert!(!harness.coloured(PAPER).is_empty(), "the preview is on screen");
    // The writing shows in half-blocks: ink on many rows, and on none as a full-width band.
    assert_writing(&mut harness, "the pane");
    let screen = harness.screen();
    assert!(screen.contains("2 pages") && screen.contains("2 handwritten notes"), "{screen}");
    // Further down the column, page 2 has no preview yet. Pages are in position order: page
    // 1's caption comes first.
    harness.key(KeyCode::End);
    let screen = harness.screen();
    assert!(screen.contains("page 2 — no preview yet"), "{screen}");
    let (_, caption) = harness.cell_of("page 1");
    let (_, second) = harness.cell_of("page 2 — no preview yet");
    assert!(caption < second, "{screen}");
    harness.key(KeyCode::Home);

    click_row(&mut harness, "untitled");
    assert!(harness.screen().contains("no drawing yet"));
    assert!(harness.screen().contains("open this note on your ipad to add a drawing."));

    // ⌘J is Ctrl-J (with the kitty protocol; Ctrl-\ everywhere).
    harness.ctrl('j');
    assert!(harness.app.layout().explorer.is_none());
    assert_eq!(harness.app.focus, HNOTE);
    harness.ctrl('j');
    assert!(harness.app.layout().explorer.is_some());

    click_row(&mut harness, "Whiteboard");
    let (x, y) = harness.cell_of("link...");
    harness.click(x, y);
    assert!(matches!(harness.app.shell.popup, Some(Popup::LinkPicker(_))));
    assert!(harness.screen().contains("link picker"));
    harness.type_text("Linked");
    let (x, y) = harness.cell_of("Linked note");
    harness.click(x, y);
    let posted: Vec<Value> = calls(&api, "POST", "/api/links").iter().map(Call::json).collect();
    assert_eq!(
        posted,
        [
            json!({ "entity_a_type": "hnote", "entity_a_id": "hn-a", "entity_b_type": "note", "entity_b_id": note_id })
        ]
    );
    harness.key(KeyCode::Esc);
    assert!(harness.app.shell.popup.is_none());
    assert!(harness.blocked().is_empty(), "nothing left the machine");
}

#[test]
fn an_empty_mirror_says_where_handwritten_notes_come_from() {
    let api = FakeApi::start();
    let mut harness = launch(&api, &[]);
    harness.alt('2');
    assert!(harness.explorer_text().contains("no handwritten notes yet. create one on your ipad."));
}

#[test]
fn handwritten_bookmarks_and_search_use_their_own_list_separate_from_notes() {
    let api = FakeApi::start();
    seed(&api);
    let mut harness = launch(&api, &[("Text notebook", "body")]);
    harness.alt('2');
    // "actions for Whiteboard" → "bookmark".
    let area = harness.app.layout().explorer.expect("shown");
    let (x, y) = harness.cell_in(area, "Whiteboard");
    harness.mouse(crossterm::event::MouseEventKind::Down(crossterm::event::MouseButton::Right), x, y);
    assert_eq!(harness.menu(), ["bookmark"]);
    harness.choose("bookmark");
    assert_eq!(calls(&api, "PATCH", "/api/hnotes/hn-a")[0].json(), json!({ "is_pinned": true }));
    // The list is asked for again and the row wears its mark.
    assert!(harness.app.hnotes.find("hn-a").is_some_and(|h| h.is_pinned));
    assert!(harness.explorer_text().contains("★"));

    // The bookmarks tab.
    harness.app.set_focus(EXPLORER);
    harness.key(KeyCode::Tab);
    assert_eq!(harness.app.hnotes.section, Section::Bookmarks);
    assert_eq!(rows(&harness), ["Whiteboard"]);
    // The search tab: the keyboard is in its field.
    harness.key(KeyCode::Tab);
    assert_eq!(harness.app.hnotes.section, Section::Search);
    assert_eq!(harness.app.focus, HNOTE_SEARCH);
    harness.type_text("Text notebook");
    assert!(rows(&harness).is_empty());
    assert!(harness.explorer_text().contains("no handwritten notes match that search."));
    for _ in 0.."Text notebook".len() {
        harness.key(KeyCode::Backspace);
    }
    harness.type_text("white");
    assert_eq!(rows(&harness), ["Whiteboard"]);
    // Letters are text in the field, not the list's keys (`s` sort, `m` menu).
    assert!(harness.app.shell.popup.is_none());

    // The notes view lists notes only.
    harness.alt('1');
    let notes = harness.explorer_text();
    assert!(notes.contains("Text notebook") && !notes.contains("Whiteboard"), "{notes}");
    assert!(harness.blocked().is_empty());
}

#[test]
fn the_preview_refreshes_while_open_and_retries_a_failed_image() {
    let api = FakeApi::start();
    seed(&api);
    let mut harness = launch(&api, &[]);
    // The first fetch of the picture fails, as an `<img>` error does on the desktop.
    let failures = std::sync::Arc::new(std::sync::atomic::AtomicUsize::new(1));
    let left = failures.clone();
    api.script(move |call| {
        (call.path() == PREVIEW_PATH && left.fetch_sub(1, std::sync::atomic::Ordering::SeqCst) == 1)
            .then(|| Reply::error(500, "INTERNAL", "boom"))
    });
    harness.alt('2');
    click_row(&mut harness, "Whiteboard");
    let screen = harness.screen();
    assert!(screen.contains("page 1 — preview could not load"), "{screen}");
    assert!(screen.contains("[ retry page 1 ]"));
    let (x, y) = harness.cell_of("[ retry page 1 ]");
    harness.click(x, y);
    assert!(!harness.coloured(PAPER).is_empty(), "the retry drew the picture");
    let previews = calls(&api, "GET", PREVIEW_PATH);
    assert_eq!(previews.len(), 2);
    assert!(previews[1].url.contains("retry=1"), "a retry is a fresh request: {}", previews[1].url);

    // The window gets the focus back: the pages are asked for again.
    let pages = |api: &FakeApi| calls(api, "GET", "/api/hnotes/hn-a/pages").len();
    let before = pages(&api);
    harness.event(Event::FocusGained);
    assert_eq!(pages(&api), before + 1);
    // And every 15 s while the note is shown.
    harness.advance(15_000);
    assert_eq!(pages(&api), before + 2);
    // Not once it is no longer shown: polling stops with its screen.
    harness.alt('1');
    harness.ctrl('w');
    harness.advance(60_000);
    assert_eq!(pages(&api), before + 2);
    assert!(harness.app.hnotes.pane.is_none(), "no note is shown, so none is polled");
}

#[test]
fn the_keyboard_walks_the_list_and_the_pages() {
    let api = FakeApi::start();
    seed(&api);
    let mut harness = launch(&api, &[]);
    harness.alt('2');
    assert_eq!(harness.app.focus, EXPLORER);
    // Down to the Whiteboard row (headings are rows too), Enter opens it with the keyboard there.
    while harness.app.hnotes.at(harness.app.hnotes.selected).map(|h| h.label().to_owned()).as_deref()
        != Some("Whiteboard")
    {
        harness.key(KeyCode::Down);
    }
    harness.key(KeyCode::Enter);
    assert_eq!(harness.app.focus, HNOTE);
    assert_eq!(harness.active_tab().as_deref(), Some("Whiteboard"));
    // PageDown brings page 2 to the top; Home goes back.
    harness.key(KeyCode::PageDown);
    assert!(harness.app.hnotes.pane.as_ref().is_some_and(|pane| pane.scroll > 0));
    harness.key(KeyCode::Home);
    assert_eq!(harness.app.hnotes.pane.as_ref().map(|pane| pane.scroll), Some(0));
    // Enter (or `p`) previews page 1 full-screen in the attachment viewer, the writing bigger
    // than the column; Esc comes back.
    harness.key(KeyCode::Enter);
    assert_eq!(harness.app.full_screen, Some(raven_tui::screens::ATTACH_VIEWER));
    assert_writing(&mut harness, "the preview");
    harness.key(KeyCode::Esc);
    assert_eq!(harness.app.focus, HNOTE);
    harness.key(KeyCode::Char('p'));
    assert_eq!(harness.app.full_screen, Some(raven_tui::screens::ATTACH_VIEWER));
    harness.key(KeyCode::Esc);
    // `o` writes the page to a temp .png and hands that to the system viewer (recorded by the
    // files thread here, never run).
    harness.key(KeyCode::Char('o'));
    assert_eq!(harness.files.opened.len(), 1);
    let opened = harness.files.opened[0].clone();
    assert!(opened.extension().is_some_and(|ext| ext == "png"), "{opened:?}");
    assert!(opened.starts_with(std::env::temp_dir()), "{opened:?}");
    assert_eq!(std::fs::read(&opened).ok(), Some(page_png()), "the copy is the page's picture");
    // The note menu (Alt-M) of a handwritten tab: preview, open externally, link, retry.
    harness.alt('m');
    assert_eq!(harness.menu(), ["preview page", "open page externally", "link...", "retry page"]);
    harness.choose("preview page");
    assert_eq!(harness.app.full_screen, Some(raven_tui::screens::ATTACH_VIEWER));
    harness.key(KeyCode::Esc);
    harness.alt('m');
    harness.choose("open page externally");
    assert_eq!(harness.files.opened.len(), 2);
    assert_eq!(harness.app.focus, HNOTE);
    // `l` is "link…".
    harness.key(KeyCode::Char('l'));
    assert!(matches!(harness.app.shell.popup, Some(Popup::LinkPicker(_))));
    harness.key(KeyCode::Esc);
    // F6 goes to the list and back; Esc from the pane goes to the list.
    harness.key(KeyCode::F(6));
    assert_eq!(harness.app.focus, EXPLORER);
    harness.key(KeyCode::F(6));
    assert_eq!(harness.app.focus, HNOTE);
    harness.key(KeyCode::Esc);
    assert_eq!(harness.app.focus, EXPLORER);
}

/// Plan P7 → P9: in the graph's "everything" scope the handwritten notes are nodes and the
/// authored links (`/api/links`) are edges, as `GraphPane.svelte` builds them; "notes only"
/// leaves both out. A handwritten node opens its tab.
#[test]
fn the_graph_shows_handwritten_notes_and_authored_links_in_everything() {
    let api = FakeApi::start();
    seed(&api);
    let mut harness = launch(&api, &[("Linked note", "body"), ("Other", "[[Linked note]]")]);
    let note_id =
        harness.app.notes.iter().find(|note| note.title == "Linked note").expect("seeded").id.clone();
    api.remote(|remote| {
        remote.add_link(
            json!({ "id": "l1", "entityAType": "hnote", "entityAId": "hn-a", "entityBType": "note",
            "entityBId": note_id, "createdAt": "2026-09-05T00:00:00Z" }),
        );
    });
    harness.alt('3');
    assert!(calls(&api, "GET", "/api/links").len() == 1, "the links are asked for in everything");
    let nodes = harness.graph_nodes();
    assert!(
        nodes.contains(&"Whiteboard".to_owned()) && nodes.contains(&"Linked note".to_owned()),
        "{nodes:?}"
    );
    let model = &harness.app.graph.model.graph;
    let (hnote, note) = ("hnote:hn-a".to_owned(), format!("note:{note_id}"));
    let linked = model.links.iter().any(|link| {
        (link.source == hnote && link.target == note) || (link.source == note && link.target == hnote)
    });
    assert!(linked, "the authored link is an edge: {:?}", model.links);

    // A click on the handwritten node opens it.
    let (column, row) = harness.graph_cell("Whiteboard");
    harness.click(column, row);
    assert_eq!(harness.active_tab().as_deref(), Some("Whiteboard"));
    assert_eq!(harness.app.shell.view, View::Hnotes);
    assert!(harness.blocked().is_empty());
}

/// `LinkPicker.svelte` beyond the spec: the links the note has, each with its remove button;
/// suggestions without the note itself and without what is linked already, the most linked
/// first; a pick clears the query and keeps the picker open.
#[test]
fn the_link_picker_lists_removes_and_orders_by_degree() {
    let api = FakeApi::start();
    seed(&api);
    let mut harness = launch(&api, &[("Alpha", ""), ("Beta", ""), ("Gamma", "")]);
    let id = |harness: &Harness, title: &str| {
        harness.app.notes.iter().find(|note| note.title == title).expect("seeded").id.clone()
    };
    let (alpha, gamma) = (id(&harness, "Alpha"), id(&harness, "Gamma"));
    api.remote(|remote| {
        // Gamma is the most linked; the Whiteboard is already linked to Alpha.
        for (n, (a, b)) in [("hn-b", gamma.as_str()), ("hn-a", alpha.as_str())].into_iter().enumerate() {
            remote.add_link(json!({ "id": format!("seed-{n}"), "entityAType": "hnote", "entityAId": a,
                "entityBType": "note", "entityBId": b, "createdAt": "2026-09-05T00:00:00Z" }));
        }
    });
    harness.alt('2');
    click_row(&mut harness, "Whiteboard");
    harness.key(KeyCode::Char('l'));
    let rows = |harness: &Harness| match &harness.app.shell.popup {
        Some(Popup::LinkPicker(picker)) => raven_tui::links::rows(&harness.app, picker),
        _ => panic!("the picker is not open"),
    };
    let screen = harness.screen();
    assert!(screen.contains("linked") && screen.contains("add a link"), "{screen}");
    let shown: Vec<String> = rows(&harness)
        .iter()
        .map(|row| match row {
            raven_tui::links::Row::Linked { label, .. } => format!("linked {label}"),
            raven_tui::links::Row::Suggestion { label, kind, .. } => format!("{kind} {label}"),
        })
        .collect();
    // The note itself is not offered; Alpha is linked; Gamma and the untitled note (one link
    // each, notes first) before Beta (none).
    assert_eq!(shown, ["linked Alpha", "note Gamma", "hnote untitled", "note Beta"]);

    // Enter on a suggestion links it, clears the query and keeps the picker open.
    harness.type_text("bet");
    harness.key(KeyCode::Enter);
    assert!(matches!(harness.app.shell.popup, Some(Popup::LinkPicker(_))));
    assert_eq!(calls(&api, "POST", "/api/links").len(), 1);
    assert!(
        rows(&harness)
            .iter()
            .any(|row| matches!(row, raven_tui::links::Row::Linked { label, .. } if label == "Beta"))
    );

    // Enter on a linked row removes that link (the desktop's `×`): the arrows go up to it.
    let first = rows(&harness).into_iter().next();
    assert!(matches!(first, Some(raven_tui::links::Row::Linked { .. })));
    for _ in 0..8 {
        harness.key(KeyCode::Up);
    }
    assert!(matches!(&harness.app.shell.popup, Some(Popup::LinkPicker(picker)) if picker.active == 0));
    harness.key(KeyCode::Enter);
    assert_eq!(
        calls(&api, "DELETE", "/api/links/seed-1").len() + calls(&api, "DELETE", "/api/links/link-1").len(),
        1
    );
    assert_eq!(
        rows(&harness).iter().filter(|row| matches!(row, raven_tui::links::Row::Linked { .. })).count(),
        1
    );
    harness.key(KeyCode::Esc);
    assert!(harness.app.shell.popup.is_none());
}
