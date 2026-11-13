//! `desktop/e2e/attachments.spec.ts`: "imports cached originals immediately, navigates PDF
//! pages, reuses and renames stable attachments, and exports snapshots offline".
//!
//! The spec aborts every request to the API, so attachment bytes can only come from the local
//! cache; here no server is configured at all. Its fixtures are used as they are
//! (`desktop/e2e/fixtures/attachment.{png,pdf}`). What differs in a terminal: the file dialog
//! is a path prompt (and a dropped file a pasted path), the PDF is read as text, and the last
//! step — the exported HTML with the PDF's page as a picture — is not reproduced: there is no
//! PDF rasteriser here (plan decision 5), see Appendix C "P8".

use crossterm::event::{KeyCode, KeyModifiers, MouseButton, MouseEventKind};
use raven_core::attachments::Kind;
use raven_core::editor::Mode;
use raven_tui::attach::dialog::{Dialog, REUSE_TITLE};
use raven_tui::attach::worker::{FilesRequest, Info};
use raven_tui::attach::{COLLAPSED_KEY, catalog};
use raven_tui::screens::{ATTACH_DIALOG, ATTACH_VIEWER, CATALOG, EXPLORER, NOTE};

use crate::support::Harness;

pub fn fixture(name: &str) -> String {
    let path = format!("{}/../../../desktop/e2e/fixtures/attachment.{name}", env!("CARGO_MANIFEST_DIR"));
    std::fs::canonicalize(path).expect("the desktop fixture exists").to_string_lossy().into_owned()
}

/// Rows of the screen that hold half-block cells: the rows of a picture.
pub fn picture_rows(harness: &mut Harness) -> usize {
    harness.screen().lines().filter(|line| line.contains('▀') || line.contains('▄')).count()
}

/// The page the viewer shows and the text of its cursor's line.
fn reader(harness: &Harness) -> (u32, String) {
    let viewer = harness.app.attach.viewer.as_ref().expect("the viewer is open");
    let Some(Ok(Info::Pdf(pdf))) = harness.app.attach.info.get(&viewer.src) else {
        panic!("the pdf was read")
    };
    let page = &pdf.pages[viewer.page as usize - 1];
    (viewer.page, page.split('\n').nth(viewer.line).unwrap_or_default().to_owned())
}

pub fn field(harness: &Harness) -> Option<String> {
    harness.app.attach.dialog.as_ref().and_then(Dialog::field).map(str::to_owned)
}

pub fn clear_field(harness: &mut Harness) {
    while field(harness).is_some_and(|field| !field.is_empty()) {
        harness.key(KeyCode::Backspace);
    }
}

#[test]
fn imports_cached_originals_navigates_pdf_pages_reuses_and_renames_stable_attachments() {
    let mut harness = Harness::new(120, 60);
    harness.ctrl('n');
    harness.type_text("Attachment test\n\n");

    // Note options → "attach files…": the path prompt stands in for the file dialog.
    harness.alt('m');
    harness.choose("attach files…");
    assert_eq!(harness.app.focus, ATTACH_DIALOG);
    assert!(harness.screen().contains("attach files"));
    harness.type_text(&fixture("png"));
    harness.key(KeyCode::Enter);
    assert_eq!(harness.app.focus, NOTE);
    // The second file is dropped on the terminal: it arrives as a pasted path.
    harness.paste(&fixture("pdf"));
    let text = harness.text();
    assert!(text.contains("\n![attachment.png](/api/files/"), "{text}");
    assert!(text.contains("\n![📄 attachment.pdf](/api/files/"), "{text}");
    assert!(!text.contains("desktop/e2e"), "the pasted path is not text: {text}");

    // The image is ready from the cache at once, at its natural size (`naturalWidth` 1200).
    assert!(picture_rows(&mut harness) > 10, "{}", harness.screen());
    let image = harness.app.attach.files.iter().find(|file| file.name == "attachment.png").expect("the png");
    let image_src: std::sync::Arc<str> = format!("file:{}", image.id).into();
    assert_eq!(harness.app.attach.info.get(&image_src), Some(&Ok(Info::Image { width: 1200, height: 800 })));
    assert!(image.cached);
    // Nothing was asked of a server: there is none, and sync is off.
    assert!(harness.sync_sent.is_empty(), "{:?}", harness.sync_sent);

    // The PDF embed: two pages, "next page" shows the second, whose text is there.
    harness.key(KeyCode::Up);
    assert!(harness.screen().contains("page 1 of 2"), "{}", harness.screen());
    harness.chord(KeyCode::PageDown, KeyModifiers::ALT);
    let screen = harness.screen();
    assert!(screen.contains("page 2 of 2"), "{screen}");
    assert!(screen.contains("aurora-on-page-2"), "{screen}");
    harness.chord(KeyCode::PageDown, KeyModifiers::ALT);
    assert!(harness.screen().contains("page 2 of 2"), "there is no third page");

    // "open preview": the reader opens on the page the embed shows.
    harness.alt('o');
    assert_eq!(harness.app.full_screen, Some(ATTACH_VIEWER));
    assert_eq!(harness.app.attach.viewer.as_ref().map(|viewer| viewer.kind), Some(Kind::Pdf));
    assert!(harness.screen().contains("attachment.pdf · page 2 of 2"), "{}", harness.screen());
    // "find in pdf": the page that holds the text is shown, "1 of 1 pages".
    harness.key(KeyCode::Char('/'));
    harness.type_text("aurora-on-page-1");
    assert_eq!(reader(&harness).0, 1);
    let screen = harness.screen();
    assert!(screen.contains("search pdf: aurora-on-page-1"), "{screen}");
    assert!(screen.contains("1 of 1 pages"), "{screen}");
    harness.key(KeyCode::Esc);
    assert_eq!(harness.app.focus, ATTACH_VIEWER, "the search closed, the reader did not");
    // The outline has two entries; the last goes to page 2.
    harness.key(KeyCode::Char('t'));
    let screen = harness.screen();
    assert!(screen.contains("outline") && screen.contains("p. 1") && screen.contains("p. 2"), "{screen}");
    harness.key(KeyCode::Down);
    harness.key(KeyCode::Enter);
    assert_eq!(reader(&harness).0, 2);

    // Select the sentence with the token and "copy quote with link".
    while !reader(&harness).1.contains("aurora-on-page-2") {
        let before = reader(&harness).1;
        harness.key(KeyCode::Down);
        assert_ne!(reader(&harness).1, before, "the token's line is on page 2");
    }
    harness.key(KeyCode::Char('v'));
    assert!(harness.screen().contains("1 line selected"), "{}", harness.screen());
    harness.key(KeyCode::Char('q'));
    let quote = harness.copied.last().expect("a quote was copied").clone();
    assert!(quote.contains("#page=2"), "{quote}");
    assert!(quote.contains("> Search token: aurora-on-page-2."), "{quote}");
    assert!(quote.contains("selection="), "{quote}");
    let link = quote.lines().last().expect("the link").to_owned();
    // "close preview".
    harness.key(KeyCode::Esc);
    harness.key(KeyCode::Esc);
    assert_eq!(harness.app.full_screen, None);
    assert_eq!(harness.app.focus, NOTE);

    // "reuse attachment…": the picker lists what is there; the image goes in a second time.
    harness.chord(KeyCode::End, KeyModifiers::CONTROL);
    harness.alt('m');
    harness.choose("reuse attachment…");
    let screen = harness.screen();
    assert!(screen.contains(REUSE_TITLE) && screen.contains("attachment.pdf"), "{screen}");
    harness.type_text("png");
    assert!(!harness.screen().contains("attachment.pdf  "), "the search narrows the list");
    harness.key(KeyCode::Enter);
    assert_eq!(harness.text().matches("![attachment.png](").count(), 2);
    assert_eq!(harness.app.attach.files.len(), 2, "reusing makes no new file");

    // WAB-236: the catalog starts collapsed, marks each row image / pdf, and has its actions
    // behind a key.
    assert!(harness.app.attach.catalog.collapsed);
    let explorer = harness.explorer_text();
    assert!(explorer.contains("▸ attachments"), "{explorer}");
    assert!(!explorer.contains("attachment.pdf"), "{explorer}");
    let (column, row) = harness.cell_of("▸ attachments");
    harness.click(column, row);
    assert!(!harness.app.attach.catalog.collapsed);
    assert_eq!(harness.settings.last(), Some(&(COLLAPSED_KEY, serde_json::Value::from("false"))));
    let pane = harness.app.layout().explorer.expect("the explorer is shown");
    let explorer = harness.region(pane);
    assert!(explorer.contains("▾ attachments"), "{explorer}");
    let row_of = |explorer: &str, name: &str| {
        explorer.lines().find(|line| line.contains(name)).unwrap_or_default().trim().to_owned()
    };
    let pdf_row = row_of(&explorer, "attachment.pdf");
    assert!(pdf_row.starts_with(catalog::mark(Kind::Pdf)) && pdf_row.ends_with("pdf"), "{pdf_row}");
    let png_row = row_of(&explorer, "attachment.png");
    assert!(png_row.starts_with(catalog::mark(Kind::Image)) && png_row.ends_with("image"), "{png_row}");
    // The actions of the PDF's row: "save original" is offered; "rename" opens the dialog.
    harness.app.set_focus(EXPLORER);
    harness.key(KeyCode::Char('a'));
    assert_eq!(harness.app.focus, CATALOG);
    assert_eq!(harness.app.attach.catalog.selected, 0, "attachment.pdf sorts first");
    harness.key(KeyCode::Char('m'));
    let screen = harness.screen();
    assert!(screen.contains("save original") && screen.contains("rename"), "{screen}");
    harness.key(KeyCode::Down);
    harness.key(KeyCode::Enter);
    assert!(harness.screen().contains("rename attachment"), "{}", harness.screen());
    clear_field(&mut harness);
    harness.type_text("Renamed report");
    harness.key(KeyCode::Enter);
    assert!(harness.app.attach.dialog.is_none(), "the dialog closed");
    assert!(harness.app.attach.files.iter().any(|file| file.name == "Renamed report"));
    assert!(harness.explorer_text().contains("Renamed report"));

    // A page link copied before the rename still resolves by id.
    harness.app.set_focus(NOTE);
    harness.chord(KeyCode::End, KeyModifiers::CONTROL);
    harness.type_text("\n\n");
    harness.paste(&link);
    harness.type_text("\n");
    harness.ctrl('e');
    assert_eq!(harness.app.note.as_ref().map(|open| open.editor.mode()), Some(Mode::Reading));
    let (column, row) = harness.find("attachment.pdf, page 2").expect("the link is on screen");
    harness.click(column, row);
    let screen = harness.screen();
    assert_eq!(harness.app.full_screen, Some(ATTACH_VIEWER), "{link}\n{screen}");
    harness.draw();
    let viewer = harness.app.attach.viewer.as_ref().expect("the reader");
    assert_eq!(viewer.page, 2);
    assert!(viewer.anchor.is_some(), "the link's selection is selected again");
    assert!(reader(&harness).1.contains("aurora-on-page-2"), "{:?}", reader(&harness));
    assert!(harness.screen().contains("Renamed report · page 2 of 2"), "{}", harness.screen());
    harness.key(KeyCode::Esc);
    harness.key(KeyCode::Esc);
    assert_eq!(harness.app.full_screen, None);

    // "open attachment Renamed report" from the catalog.
    harness.ctrl('e');
    harness.app.set_focus(EXPLORER);
    harness.key(KeyCode::Char('a'));
    let (column, row) = harness.cell_of("Renamed report");
    harness.mouse(MouseEventKind::Down(MouseButton::Left), column, row);
    assert_eq!(harness.app.full_screen, Some(ATTACH_VIEWER));
    assert!(harness.screen().contains("Renamed report · page 1 of 2"), "{}", harness.screen());
    harness.key(KeyCode::Esc);
    assert_eq!(harness.app.focus, CATALOG);

    // Every picture and page came from this device's cache: the files thread was never asked
    // to do anything but read it.
    assert!(harness.files_sent.iter().any(|request| matches!(request, FilesRequest::Attach { .. })));
    assert!(harness.sync_sent.is_empty(), "{:?}", harness.sync_sent);
    assert!(harness.opened.is_empty());
}

#[test]
fn a_path_prompt_completes_with_tab_and_says_what_it_could_not_import() {
    let mut harness = Harness::new(120, 40);
    harness.ctrl('n');
    let home = harness.data.path().to_path_buf();
    std::fs::create_dir(home.join("pictures")).expect("a folder");
    std::fs::copy(fixture("png"), home.join("pictures/cat.png")).expect("a picture");
    std::fs::write(home.join("pictures/notes.txt"), "text").expect("a text file");
    harness.alt('a');
    assert_eq!(field(&harness).as_deref(), Some("~/"));
    harness.type_text("pic");
    harness.key(KeyCode::Tab);
    assert_eq!(field(&harness).as_deref(), Some("~/pictures/"));
    harness.key(KeyCode::Tab);
    let screen = harness.screen();
    assert!(screen.contains("cat.png") && screen.contains("notes.txt"), "both are offered: {screen}");
    harness.type_text("c");
    harness.key(KeyCode::Tab);
    assert_eq!(field(&harness).as_deref(), Some("~/pictures/cat.png"));
    harness.key(KeyCode::Enter);
    assert!(harness.text().contains("![cat.png]("), "{}", harness.text());
    // The next prompt starts in the same folder; a file that is no attachment is refused.
    harness.alt('a');
    assert_eq!(field(&harness).as_deref(), Some("~/pictures/"));
    harness.type_text("notes.txt");
    harness.key(KeyCode::Enter);
    let flat = harness.flat();
    assert!(flat.contains("could not import: notes.txt"), "{flat}");
    assert_eq!(harness.app.attach.files.len(), 1);
    // Esc closes the prompt and the keyboard is back in the note.
    harness.alt('a');
    harness.key(KeyCode::Esc);
    assert!(harness.app.attach.dialog.is_none());
    assert_eq!(harness.app.focus, NOTE);
}

#[test]
fn a_pasted_path_that_is_no_file_is_pasted_as_text_and_reading_view_attaches_nothing() {
    let mut harness = Harness::new(120, 40);
    harness.ctrl('n');
    harness.paste("/no/such/place/cat.png");
    assert_eq!(harness.text(), "/no/such/place/cat.png");
    assert!(harness.app.attach.files.is_empty());
    harness.ctrl('e');
    harness.alt('m');
    let screen = harness.screen();
    assert!(screen.contains("attach files…"), "{screen}");
    harness.key(KeyCode::Esc);
    harness.app.run_command("note.attach");
    assert!(harness.app.attach.dialog.is_none(), "reading view cannot attach");
}

#[test]
fn an_attachment_that_is_not_on_this_device_says_so_and_retries_with_a_sync() {
    let mut harness = Harness::new(120, 40);
    // A file row whose bytes are not in the cache: what a pull leaves when the blob's
    // download failed.
    let blobs = raven_store::BlobDir::new(harness.data.path().join("blobs"));
    let id = harness.store.create_file_from_bytes(&blobs, "far.png", "image/png", b"x").expect("a file row");
    blobs.remove(&raven_store::blobs::original_rel(&id, "png")).expect("the blob is removed");
    harness.ctrl('n');
    harness.paste(&format!("![far.png](/api/files/{id}/content)\n\nafter"));
    let screen = harness.screen();
    assert!(screen.contains(raven_core::attachments::UNAVAILABLE), "{screen}");
    // The viewer says the same and offers the retry, which is a sync run.
    harness.key(KeyCode::Up);
    harness.key(KeyCode::Up);
    harness.alt('o');
    let screen = harness.screen();
    assert!(
        screen.contains(raven_core::attachments::UNAVAILABLE) && screen.contains("r retries"),
        "{screen}"
    );
    harness.key(KeyCode::Char('r'));
    assert_eq!(harness.sync_sent.last(), Some(&raven_tui::SyncRequest::Run));
    // The bytes arrive (a pull would have fetched them): the picture is shown.
    let png = std::fs::read(fixture("png")).expect("the fixture");
    blobs.write(&raven_store::blobs::original_rel(&id, "png"), &png).expect("the blob is written");
    harness.event(raven_tui::Event::Sync(raven_tui::SyncEvent::Finished));
    assert!(harness.screen().contains("far.png · 1200×800"), "{}", harness.screen());
    harness.key(KeyCode::Esc);
    assert!(picture_rows(&mut harness) > 5, "{}", harness.screen());
}
