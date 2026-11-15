//! Phase 8: what a note with pictures costs on the frame path, and what the files thread
//! spends off it. The UI thread only paints what it has been handed: a frame with pictures on
//! screen has to stay inside the frame budget, and a keystroke in such a note inside the
//! keystroke budget. Decoding and scaling are printed for the record — they run on the files
//! thread and hold up no frame.

use std::sync::Arc;
use std::time::Instant;

use crossterm::event::{KeyCode, KeyModifiers};
use raven_store::BlobDir;
use raven_tui::Command;
use raven_tui::attach::worker::{FilesEvent, FilesRequest, Graphics, PictureKey, ZOOM_ONE};

use crate::support::Harness;
use crate::{HEADROOM, Timings, ms, release_only};

fn fixture(name: &str) -> Vec<u8> {
    let path = format!("{}/../../../desktop/e2e/fixtures/attachment.{name}", env!("CARGO_MANIFEST_DIR"));
    std::fs::read(path).expect("the desktop fixture exists")
}

fn line(what: &str, timings: &Timings, budget: &str) {
    println!(
        "{what}: median {:.3} ms, p99 {:.3} ms, worst {:.3} ms (budget {budget})",
        timings.median(),
        timings.percentile(0.99),
        timings.worst()
    );
}

#[test]
#[ignore = "release build only: npm run test:tui:perf"]
fn a_note_with_pictures_and_a_pdf() {
    release_only();
    let mut harness = Harness::new(160, 50);
    let blobs = BlobDir::new(harness.data.path().join("blobs"));
    let png = fixture("png");
    let picture =
        harness.store.create_file_from_bytes(&blobs, "photo.png", "image/png", &png).expect("cached");
    let pdf = harness
        .store
        .create_file_from_bytes(&blobs, "report.pdf", "application/pdf", &fixture("pdf"))
        .expect("cached");
    // Twelve pictures and a PDF among prose: three pictures are on screen at a time.
    let mut text = String::from("# pictures\n\n");
    for n in 0..12 {
        text.push_str(&format!(
            "Paragraph {n} of prose that is long enough to wrap once or twice at the width of the text \
             column, as the notes people really write do.\n\n![photo {n}|320](/api/files/{picture}/content)\n\n"
        ));
    }
    text.push_str(&format!(
        "![📄 report.pdf](/api/files/{pdf}/content \"open:/api/files/{pdf}/content\")\n\nend\n"
    ));
    harness.new_note();
    harness.paste(&text);
    harness.run(vec![Command::Files(FilesRequest::List)]);
    harness.chord(KeyCode::Home, KeyModifiers::CONTROL);
    // The first frames ask for what they lack; from here on everything is in memory.
    harness.draw();
    assert!(!harness.app.attach.pictures.is_empty(), "the pictures are cached");

    // A frame with pictures on screen.
    let frames = Timings::of(
        (0..300)
            .map(|_| {
                let began = Instant::now();
                harness.draw();
                ms(began.elapsed())
            })
            .collect(),
    );
    line("frame with three half-block pictures (160×50)", &frames, "≤ 2 ms average");
    assert!(frames.average() <= 2.0 * HEADROOM, "a frame takes {:.3} ms", frames.average());

    // A keystroke in the note: the edit, the embeds' rows asked again, the frame.
    let typing = Timings::of(
        (0..300)
            .map(|n| {
                let began = Instant::now();
                harness.key(KeyCode::Char(if n % 7 == 0 { ' ' } else { 'a' }));
                harness.draw();
                ms(began.elapsed())
            })
            .collect(),
    );
    line("keystroke to frame in that note", &typing, "≤ 4 ms p99");
    assert!(typing.percentile(0.99) <= 4.0 * HEADROOM);

    // Scrolling through the note: pictures come and go, clipped row by row.
    let scrolling = Timings::of(
        (0..300)
            .map(|n| {
                let began = Instant::now();
                harness.key(if n % 150 < 75 { KeyCode::PageDown } else { KeyCode::PageUp });
                harness.draw();
                ms(began.elapsed())
            })
            .collect(),
    );
    line("page down / up to frame", &scrolling, "≤ 4 ms p99");
    assert!(scrolling.percentile(0.99) <= 4.0 * HEADROOM);

    // Off the frame path: what the files thread spends on one picture, 1200×800 into a box of
    // 82×31 cells — decoded once, then scaled and encoded for each protocol.
    let src: Arc<str> = format!("file:{picture}").into();
    for graphics in [Graphics::Halfblocks, Graphics::Kitty, Graphics::Iterm2, Graphics::Sixel] {
        let mut samples = Vec::new();
        for round in 0..6u16 {
            // A different box each round, as a resize asks for.
            let key = PictureKey {
                src: src.clone(),
                cols: 82 - round,
                rows: 31,
                zoom: ZOOM_ONE,
                centre: (500, 500),
                graphics,
                cell: (8, 16),
            };
            let began = Instant::now();
            let answered = harness.files.answer(&mut harness.store, FilesRequest::Picture(key));
            samples.push(ms(began.elapsed()));
            assert!(matches!(answered.as_slice(), [FilesEvent::Picture { picture: Ok(_), .. }]));
        }
        let timings = Timings::of(samples);
        println!(
            "files thread, {} 1200×800 → 82×31 cells: median {:.2} ms, worst {:.2} ms (off the frame path)",
            graphics.name(),
            timings.median(),
            timings.worst()
        );
        assert!(timings.median() <= 250.0, "{} takes {:.1} ms", graphics.name(), timings.median());
    }
    // Read from the bytes each time (the thread keeps the last PDF it read).
    let bytes = fixture("pdf");
    let reads = Timings::of(
        (0..10)
            .map(|_| {
                let began = Instant::now();
                let text = raven_tui::attach::worker::pdf_text(&bytes).expect("the pdf is read");
                assert_eq!((text.pages.len(), text.outline.len()), (2, 2));
                ms(began.elapsed())
            })
            .collect(),
    );
    println!(
        "files thread, text and outline of the 2-page pdf: median {:.2} ms, worst {:.2} ms (off the frame path)",
        reads.median(),
        reads.worst()
    );
}
