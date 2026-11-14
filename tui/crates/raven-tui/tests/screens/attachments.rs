//! Attachments (phase 8): a picture in the note as half-blocks with the catalog open, the
//! reuse picker, and the PDF reader with a selection.

use std::io::Cursor;

use crossterm::event::{KeyCode, KeyModifiers};
use raven_store::BlobDir;
use raven_tui::Command;
use raven_tui::attach::worker::FilesRequest;
use raven_tui::screens::EXPLORER;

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
    harness.ctrl('n');
    harness.paste(&format!(
        "A picture, then a report.\n\n![quarters.png|160](/api/files/{picture}/content)\n\n\
         ![📄 report.pdf|600x80](/api/files/{report}/content \"open:/api/files/{report}/content\")\n\nafter"
    ));
    // The rows were written behind the app's back: it lists them again, as after a pull.
    harness.run(vec![Command::Files(FilesRequest::List)]);
}

#[test]
fn a_picture_in_half_blocks_with_the_catalog_open() {
    snapshot_at_both_sizes("attachments_halfblocks", &[], |harness| {
        with_attachments(harness);
        harness.app.set_focus(EXPLORER);
        harness.key(KeyCode::Char('a'));
    });
}

#[test]
fn the_reuse_picker() {
    snapshot_at_both_sizes("attachments_picker", &[], |harness| {
        with_attachments(harness);
        harness.alt('m');
        harness.choose("reuse attachment…");
        harness.type_text("r");
    });
}

#[test]
fn the_pdf_reader_with_a_selection() {
    snapshot_at_both_sizes("attachments_reader", &[], |harness| {
        with_attachments(harness);
        harness.chord(KeyCode::Home, KeyModifiers::CONTROL);
        for _ in 0..4 {
            harness.key(KeyCode::Down);
        }
        harness.alt('o');
        harness.draw();
        harness.key(KeyCode::Right);
        for _ in 0..8 {
            harness.key(KeyCode::Down);
        }
        harness.key(KeyCode::Char('v'));
        harness.key(KeyCode::Down);
    });
}
