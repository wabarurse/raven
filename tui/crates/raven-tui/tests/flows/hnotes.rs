//! `desktop/e2e/hnotes.spec.ts` (H1, H2) on the v2 pages: the handwritten notes are a view-only
//! mirror of the iPad — `Tab` on the list shows them newest first, Enter opens their pages
//! (previews in position order), `q` / `Esc` come back, `/` filters them by title; the preview
//! refreshes while open and retries a failed image. Nothing writes `/api/links` any more (the
//! link picker, H3, went with the v2 redesign).
//! Everything is served by the fake API on loopback; the previews are drawn by phase 8's
//! picture path (half-blocks in this harness).

use crossterm::event::KeyCode;
use raven_testkit::FakeApi;
use raven_testkit::fake_api::{Call, Reply};
use raven_tui::Event;
use raven_tui::screens::list::ListMode;
use raven_tui::screens::{ATTACH_VIEWER, HNOTE, LIST};
use raven_tui::shell::{self, Page};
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

/// The handwritten notes the list shows, top to bottom.
pub fn rows(harness: &Harness) -> Vec<String> {
    (0..harness.app.list_len())
        .filter_map(|row| raven_tui::screens::list::hnote_at(&harness.app, row).map(|h| h.label().to_owned()))
        .collect()
}

/// `Tab` on the list: the hnotes.
pub fn show_hnotes(harness: &mut Harness) {
    harness.back_to_list();
    if harness.app.list.mode != ListMode::Hnotes {
        harness.key(KeyCode::Tab);
    }
    assert_eq!(harness.app.list.mode, ListMode::Hnotes);
}

/// Opens the hnote labelled `label` from the list with the keyboard.
pub fn open_hnote(harness: &mut Harness, label: &str) {
    show_hnotes(harness);
    harness.key(KeyCode::Char('g'));
    harness.key(KeyCode::Char('g'));
    for _ in 0..rows(harness).len() {
        let at = harness.app.list.selected;
        if raven_tui::screens::list::hnote_at(&harness.app, at).is_some_and(|h| h.label() == label) {
            break;
        }
        harness.key(KeyCode::Char('j'));
    }
    harness.key(KeyCode::Enter);
    assert_eq!(*shell::top(&harness.app), Page::Hnote(id_of(harness, label)));
}

fn id_of(harness: &Harness, label: &str) -> String {
    harness.app.hnotes.listed().iter().find(|h| h.label() == label).map(|h| h.id.clone()).expect("listed")
}

fn calls(api: &FakeApi, method: &str, path: &str) -> Vec<Call> {
    api.api_calls().into_iter().filter(|call| call.method == method && call.path() == path).collect()
}

#[test]
fn tab_lists_the_hnotes_newest_first_and_enter_opens_their_pages() {
    let api = FakeApi::start();
    seed(&api);
    let mut harness = launch(&api, &[("Linked note", "body")]);

    harness.key(KeyCode::Tab);
    assert_eq!(rows(&harness), ["untitled", "Whiteboard"], "newest first");
    let header = harness.region(ratatui::layout::Rect { height: 1, ..harness.app.layout().page });
    assert!(header.contains("notes  [hnotes]") && header.contains("2 hnotes"), "{header}");
    let list = harness.explorer_text();
    assert!(list.contains("\u{f040} Whiteboard") && list.contains("\u{f040} untitled"), "{list}");

    open_hnote(&mut harness, "Whiteboard");
    assert_eq!(harness.app.focus, HNOTE);
    let pane = harness.app.layout().note;
    let title_row = harness.region(ratatui::layout::Rect { height: 1, ..pane });
    assert!(title_row.contains("‹ hnotes") && title_row.contains("Whiteboard"), "{title_row}");
    assert!(title_row.contains("page 1 / 2"), "where in the column, on the right: {title_row}");
    assert!(!title_row.contains("link"), "hnotes are view only: {title_row}");
    // Page 1 is drawn and fills the page, as a page fills the desktop's column; the writing
    // shows in half-blocks.
    assert!(!harness.coloured(PAPER).is_empty(), "the preview is on screen");
    assert_writing(&mut harness, "the hnote page");
    // Further down the column, page 2 has no preview yet. Pages are in position order.
    harness.key(KeyCode::End);
    let screen = harness.screen();
    assert!(screen.contains("page 2 — no preview yet"), "{screen}");
    let (_, caption) = harness.cell_of("page 1");
    let (_, second) = harness.cell_of("page 2 — no preview yet");
    assert!(caption < second, "{screen}");
    harness.key(KeyCode::Home);

    // `q` goes back to the list, still on the hnotes, the row kept; the pages now known.
    harness.key(KeyCode::Char('q'));
    assert_eq!(*shell::top(&harness.app), Page::List);
    assert_eq!(harness.app.focus, LIST);
    assert_eq!(harness.app.list.mode, ListMode::Hnotes);
    assert!(harness.explorer_text().contains("2 pages"), "{}", harness.explorer_text());

    open_hnote(&mut harness, "untitled");
    assert!(harness.screen().contains("no drawing yet"));
    assert!(harness.screen().contains("open this note on your ipad to add a drawing."));
    // A click on `‹ hnotes` goes back too.
    let (x, y) = harness.cell_in(harness.app.layout().note, "‹ hnotes");
    harness.click(x, y);
    assert_eq!(*shell::top(&harness.app), Page::List);

    // Tab again: the notes.
    harness.key(KeyCode::Tab);
    let notes = harness.explorer_text();
    assert!(notes.contains("Linked note") && !notes.contains("Whiteboard"), "{notes}");
    assert!(calls(&api, "POST", "/api/links").is_empty(), "nothing writes links");
    assert!(harness.blocked().is_empty(), "nothing left the machine");
}

#[test]
fn an_empty_mirror_says_where_handwritten_notes_come_from() {
    let api = FakeApi::start();
    let mut harness = launch(&api, &[]);
    harness.key(KeyCode::Tab);
    assert!(harness.explorer_text().contains(raven_tui::screens::list::EMPTY_HNOTES));
}

#[test]
fn slash_filters_the_hnotes_by_title_and_hnotes_are_view_only() {
    let api = FakeApi::start();
    seed(&api);
    let mut harness = launch(&api, &[("Text notebook", "body")]);
    harness.key(KeyCode::Tab);
    harness.key(KeyCode::Char('/'));
    harness.type_text("white");
    assert_eq!(rows(&harness), ["Whiteboard"]);
    harness.key(KeyCode::Enter);
    assert_eq!(rows(&harness), ["Whiteboard"], "Enter keeps the filter");
    assert!(harness.screen().contains("/white"));
    harness.key(KeyCode::Esc);
    assert_eq!(rows(&harness), ["untitled", "Whiteboard"], "Esc clears it");
    // `dd` does not touch an hnote.
    harness.key(KeyCode::Char('d'));
    harness.key(KeyCode::Char('d'));
    assert!(harness.screen().contains("hnotes are view only"));
    assert!(api.api_calls().iter().all(|call| call.method == "GET" || call.path().starts_with("/api/sync")));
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
    open_hnote(&mut harness, "Whiteboard");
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
    // Not once it is no longer shown: polling stops with its page.
    harness.key(KeyCode::Esc);
    harness.advance(60_000);
    assert_eq!(pages(&api), before + 2);
    assert!(harness.app.hnotes.pane.is_none(), "no note is shown, so none is polled");
}

#[test]
fn the_keyboard_walks_the_pages_and_the_viewer_stacks_on_top() {
    let api = FakeApi::start();
    seed(&api);
    let mut harness = launch(&api, &[]);
    open_hnote(&mut harness, "Whiteboard");
    assert_eq!(harness.app.focus, HNOTE);
    // PageDown (or `]`) brings page 2 to the top; Home goes back.
    harness.key(KeyCode::PageDown);
    assert!(harness.app.hnotes.pane.as_ref().is_some_and(|pane| pane.scroll > 0));
    harness.key(KeyCode::Home);
    assert_eq!(harness.app.hnotes.pane.as_ref().map(|pane| pane.scroll), Some(0));
    harness.key(KeyCode::Char(']'));
    assert!(harness.app.hnotes.pane.as_ref().is_some_and(|pane| pane.scroll > 0));
    harness.key(KeyCode::Home);
    // Enter (or `p`) previews page 1 in the attachment viewer, stacked over the hnote page;
    // Esc comes back to the pages.
    harness.key(KeyCode::Enter);
    assert_eq!(harness.app.shell.stack, [Page::List, Page::Hnote("hn-a".into()), Page::Viewer]);
    assert_eq!(harness.app.focus, ATTACH_VIEWER);
    assert_writing(&mut harness, "the preview");
    harness.key(KeyCode::Esc);
    assert_eq!(harness.app.focus, HNOTE);
    harness.key(KeyCode::Char('p'));
    assert!(shell::viewer_open(&harness.app));
    harness.key(KeyCode::Esc);
    // `o` writes the page to a temp .png and hands that to the system viewer (recorded by the
    // files thread here, never run).
    harness.key(KeyCode::Char('o'));
    assert_eq!(harness.files.opened.len(), 1);
    let opened = harness.files.opened[0].clone();
    assert!(opened.extension().is_some_and(|ext| ext == "png"), "{opened:?}");
    assert!(opened.starts_with(std::env::temp_dir()), "{opened:?}");
    assert_eq!(std::fs::read(&opened).ok(), Some(page_png()), "the copy is the page's picture");
    harness.key(KeyCode::Esc);
    assert_eq!(harness.app.focus, LIST);
}

/// Plan P7 → P9: in the graph's "everything" scope the handwritten notes are nodes and the
/// authored links (`/api/links`) are edges, as `GraphPane.svelte` builds them. A handwritten
/// node opens its pages over the graph (list → graph → hnote); back returns to the graph.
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
    harness.chord(KeyCode::Char('M'), crossterm::event::KeyModifiers::SHIFT);
    assert_eq!(*shell::top(&harness.app), Page::Graph);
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

    // A double click on the handwritten node opens its pages.
    let (column, row) = harness.graph_cell("Whiteboard");
    harness.click(column, row);
    harness.click(column, row);
    assert_eq!(harness.app.shell.stack, [Page::List, Page::Graph, Page::Hnote("hn-a".into())]);
    harness.key(KeyCode::Char('q'));
    assert_eq!(*shell::top(&harness.app), Page::Graph);
    assert!(harness.blocked().is_empty());
    let _ = Value::Null;
}

/// Owner 2026-11-16: the hnotes list folds under the desktop's date groups too (`HnoteList.svelte`
/// groups by `updatedAt`), and `j` / `k` step over the headers.
#[test]
fn the_hnotes_list_is_grouped_by_date_like_the_desktop() {
    let api = FakeApi::start();
    api.remote(|remote| {
        remote.set_hnotes(vec![
            hnote("hn-1", Some("Fresh sketch"), "2025-11-01T00:00:00Z", "2025-11-13T01:00:00Z"),
            hnote("hn-2", Some("Last week sketch"), "2025-11-01T00:00:00Z", "2025-11-04T10:00:00Z"),
            hnote("hn-3", Some("Old sketch"), "2024-03-01T00:00:00Z", "2024-03-02T00:00:00Z"),
        ]);
    });
    let mut harness = launch(&api, &[("n", "x")]);
    show_hnotes(&mut harness);
    harness.key(KeyCode::Char('g'));
    harness.key(KeyCode::Char('g'));
    let screen = harness.screen();
    let lines: Vec<&str> = screen.lines().map(str::trim).collect();
    let at = |needle: &str| {
        // Each header starts with its open group's caret (`Icon::Unfolded`).
        let header = format!("\u{f0d7} {needle}");
        lines
            .iter()
            .position(|line| line.starts_with(&header))
            .unwrap_or_else(|| panic!("{needle}: {screen}"))
    };
    assert_eq!(lines[at("today")], "\u{f0d7} today  1 note");
    assert_eq!(lines[at("last week")], "\u{f0d7} last week  1 note");
    assert_eq!(lines[at("2024")], "\u{f0d7} 2024  1 note");
    let row = |needle: &str| {
        lines.iter().position(|line| line.contains(needle)).unwrap_or_else(|| panic!("{needle}: {screen}"))
    };
    assert!(
        at("today") < row("\u{f040} Fresh sketch") && row("\u{f040} Fresh sketch") < at("last week"),
        "{screen}"
    );
    assert!(
        at("last week") < row("\u{f040} Last week sketch") && row("\u{f040} Last week sketch") < at("2024"),
        "{screen}"
    );
    // The keys step over the headers.
    assert_eq!(rows(&harness)[harness.app.list.selected], "Fresh sketch");
    harness.key(KeyCode::Char('j'));
    assert_eq!(rows(&harness)[harness.app.list.selected], "Last week sketch");
    harness.key(KeyCode::Char('j'));
    assert_eq!(rows(&harness)[harness.app.list.selected], "Old sketch");
}
