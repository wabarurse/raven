//! Attachments (phase 8, v2 V6): a picture and a PDF's first page in the note as half-blocks,
//! the reuse picker, the PDF's text layer with a selection, and the attachment viewer page on a
//! PDF page (fit width, zoomed out to the whole page) and on a picture.

use std::io::Cursor;

use crossterm::event::{KeyCode, KeyModifiers};
use raven_store::BlobDir;
use raven_tui::Command;
use raven_tui::attach::worker::FilesRequest;

use crate::snapshot_at_both_sizes;
use crate::support::Harness;

/// Four fields of colour, 16×8: red and green over blue and yellow. In half-blocks every
/// cell is two pixels, so the snapshot's colours can be checked by eye.
fn quarters() -> Vec<u8> {
    let image = image::RgbImage::from_fn(16, 8, |x, y| match (x < 8, y < 4) {
        (true, true) => image::Rgb([220, 40, 40]),
        (false, true) => image::Rgb([40, 180, 80]),
        (true, false) => image::Rgb([40, 80, 220]),
        (false, false) => image::Rgb([230, 200, 40]),
    });
    let mut png = Vec::new();
    image.write_to(&mut Cursor::new(&mut png), image::ImageFormat::Png).expect("a png is written");
    png
}

fn pdf() -> Vec<u8> {
    let path = format!("{}/../../../desktop/e2e/fixtures/attachment.pdf", env!("CARGO_MANIFEST_DIR"));
    std::fs::read(path).expect("the desktop fixture exists")
}

/// A note with a picture 160 px wide (20 cells, 5 rows) and a PDF, both in the blob cache.
pub(crate) fn with_attachments(harness: &mut Harness) {
    let blobs = BlobDir::new(harness.data.path().join("blobs"));
    let picture = harness
        .store
        .create_file_from_bytes(&blobs, "quarters.png", "image/png", &quarters())
        .expect("the picture is cached");
    let report = harness
        .store
        .create_file_from_bytes(&blobs, "report.pdf", "application/pdf", &pdf())
        .expect("the pdf is cached");
    harness.new_note();
    harness.paste(&format!(
        "A picture, then a report.\n\n![quarters.png|160](/api/files/{picture}/content)\n\n\
         ![📄 report.pdf|600x80](/api/files/{report}/content \"open:/api/files/{report}/content\")\n\nafter"
    ));
    // The rows were written behind the app's back: it lists them again, as after a pull.
    harness.run(vec![Command::Files(FilesRequest::List)]);
}

#[test]
fn a_picture_in_half_blocks_in_the_editor() {
    snapshot_at_both_sizes("attachments_halfblocks", &[], |harness| {
        with_attachments(harness);
    });
}

#[test]
fn the_reuse_picker() {
    snapshot_at_both_sizes("attachments_picker", &[], |harness| {
        with_attachments(harness);
        harness.ex("reuse");
        harness.type_text("r");
    });
}

#[test]
fn the_pdf_reader_with_a_selection() {
    snapshot_at_both_sizes("attachments_reader", &[], |harness| {
        with_attachments(harness);
        // The PDF's line: two up from the last ("after").
        harness.chord(KeyCode::End, KeyModifiers::CONTROL);
        harness.key(KeyCode::Up);
        harness.key(KeyCode::Up);
        harness.alt('o');
        harness.draw();
        harness.key(KeyCode::Char(']'));
        harness.key(KeyCode::Char('T'));
        for _ in 0..8 {
            harness.key(KeyCode::Down);
        }
        harness.key(KeyCode::Char('v'));
        harness.key(KeyCode::Down);
    });
}

/// A note with a 3-page PDF made byte by byte (`raven_pages::fixture`: a black square that moves
/// from page to page, a red bar, a line of text) and a picture, both cached.
fn with_pages(harness: &mut Harness) {
    let blobs = BlobDir::new(harness.data.path().join("blobs"));
    let report = harness
        .store
        .create_file_from_bytes(&blobs, "pages.pdf", "application/pdf", &raven_pages::fixture::pdf(3))
        .expect("the pdf is cached");
    harness.new_note();
    harness.paste(&format!(
        "pages\n\n![📄 pages.pdf](/api/files/{report}/content \"open:/api/files/{report}/content\")\n\nend"
    ));
    harness.run(vec![Command::Files(FilesRequest::List)]);
}

#[test]
fn the_viewer_on_a_pdf_page() {
    // Page 2 at fit width, then zoomed out to the whole page (`0`): half-blocks of the page's
    // pixels (CoreGraphics), the square at page 2's place.
    snapshot_at_both_sizes("viewer_pdf_page", &[], |harness| {
        with_pages(harness);
        harness.chord(KeyCode::Home, KeyModifiers::CONTROL);
        harness.key(KeyCode::Down);
        harness.key(KeyCode::Down);
        harness.alt('o');
        harness.draw();
        harness.key(KeyCode::Char(']'));
        harness.draw();
    });
    snapshot_at_both_sizes("viewer_pdf_whole_page", &[], |harness| {
        with_pages(harness);
        harness.chord(KeyCode::Home, KeyModifiers::CONTROL);
        harness.key(KeyCode::Down);
        harness.key(KeyCode::Down);
        harness.alt('o');
        harness.draw();
        harness.key(KeyCode::Char('0'));
        harness.draw();
    });
}

#[test]
fn the_viewer_on_a_picture() {
    snapshot_at_both_sizes("viewer_picture", &[], |harness| {
        with_attachments(harness);
        harness.chord(KeyCode::Home, KeyModifiers::CONTROL);
        harness.key(KeyCode::Down);
        harness.key(KeyCode::Down);
        harness.alt('o');
        harness.draw();
    });
}
