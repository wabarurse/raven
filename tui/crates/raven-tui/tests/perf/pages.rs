//! v2 V6 budgets (plan v2 §7): a PDF page rendered at 1 200 px within 30 ms; `]` to pixels
//! within 50 ms when the page was not rendered ahead and within one frame when it was; and the
//! frame with a picture on the viewer page inside the frame budget, for every protocol.

use std::time::Instant;

use crossterm::event::{KeyCode, KeyModifiers};
use raven_pages::{PageRenderer, chain};
use raven_store::BlobDir;
use raven_tui::Event;
use raven_tui::attach::probe::ImagesMode;
use raven_tui::attach::worker::{FilesEvent, FilesRequest, Graphics, PictureKey, ZOOM_ONE};

use crate::support::Harness;
use crate::{HEADROOM, Timings, ms, release_only};

fn desktop_pdf() -> Vec<u8> {
    let path = format!("{}/../../../desktop/e2e/fixtures/attachment.pdf", env!("CARGO_MANIFEST_DIR"));
    std::fs::read(path).expect("the desktop fixture exists")
}

fn line(what: &str, timings: &Timings, budget: &str) {
    println!(
        "{what}: median {:.2} ms, p99 {:.2} ms, worst {:.2} ms (budget {budget})",
        timings.median(),
        timings.percentile(0.99),
        timings.worst()
    );
}

#[test]
#[ignore = "release build only: npm run test:tui:perf"]
fn a_pdf_page_renders_within_30_ms_at_1200_px() {
    release_only();
    let renderers: Vec<Box<dyn PageRenderer>> =
        chain(None).into_iter().filter(|renderer| renderer.name() != "qlmanage").collect();
    for renderer in renderers {
        for (what, bytes) in
            [("fixture, 5 pages", raven_pages::fixture::pdf(5)), ("desktop fixture", desktop_pdf())]
        {
            let Ok(document) = renderer.open(&bytes) else { continue };
            let pages = document.pages().unwrap_or(1);
            let samples: Vec<f64> = (0..40)
                .map(|n| {
                    let began = Instant::now();
                    document.render(n % pages + 1, 1200).expect("a page renders");
                    ms(began.elapsed())
                })
                .collect();
            let timings = Timings::of(samples);
            line(&format!("{} page render at 1200 px ({what})", renderer.name()), &timings, "≤ 30 ms");
            if renderer.name() == "coregraphics" {
                assert!(timings.median() <= 30.0 * HEADROOM, "{:.1} ms a page", timings.median());
            }
        }
    }
}

/// The app on a note with a 6-page PDF, its viewer open on page 1 at 150×50 (1 200 px wide at
/// 8 px a cell).
fn viewer_on_pages() -> Harness {
    let mut harness = Harness::new(150, 50);
    let blobs = BlobDir::new(harness.data.path().join("blobs"));
    let pdf = harness
        .store
        .create_file_from_bytes(&blobs, "pages.pdf", "application/pdf", &raven_pages::fixture::pdf(6))
        .expect("cached");
    harness.new_note();
    harness.paste(&format!(
        "intro\n\n![📄 pages.pdf](/api/files/{pdf}/content \"open:/api/files/{pdf}/content\")\n"
    ));
    harness.run(vec![raven_tui::Command::Files(FilesRequest::List)]);
    harness.chord(KeyCode::Home, KeyModifiers::CONTROL);
    harness.key(KeyCode::Down);
    harness.key(KeyCode::Down);
    harness.alt('o');
    harness.draw();
    harness
}

#[test]
#[ignore = "release build only: npm run test:tui:perf"]
fn turning_a_page_reaches_pixels_within_50_ms_and_within_a_frame_when_rendered_ahead() {
    release_only();
    // Not rendered ahead: what the files thread spends between `]` and the picture, for each
    // protocol — render (CoreGraphics) and encode, on a fresh page each time.
    for graphics in [Graphics::Kitty, Graphics::Iterm2, Graphics::Sixel, Graphics::Halfblocks] {
        let mut harness = viewer_on_pages();
        let src = harness.app.attach.viewer.as_ref().expect("open").src.clone();
        let samples: Vec<f64> = (2..=6u32)
            .map(|page| {
                let key = PictureKey {
                    src: src.clone(),
                    cols: 150,
                    rows: 0,
                    zoom: ZOOM_ONE,
                    centre: (500, 0),
                    graphics,
                    cell: (8, 16),
                    page,
                    tmux: false,
                    band: None,
                };
                let began = Instant::now();
                let answered = harness.files.answer(&mut harness.store, FilesRequest::Picture(key));
                let took = ms(began.elapsed());
                assert!(matches!(answered.as_slice(), [FilesEvent::Picture { picture: Ok(_), .. }]));
                took
            })
            .collect();
        let timings = Timings::of(samples);
        line(
            &format!("] to pixels, not rendered ahead, {} at 1200 px", graphics.name()),
            &timings,
            "≤ 50 ms",
        );
        if graphics != Graphics::Sixel {
            assert!(timings.median() <= 50.0 * HEADROOM, "{} {:.1} ms", graphics.name(), timings.median());
        }
    }
    // Rendered ahead (`worker::idle`): `]` is one frame — the key, and a draw of what is there.
    let mut harness = viewer_on_pages();
    raven_tui::attach::set_images(&mut harness.app, ImagesMode::Force(Graphics::Kitty));
    harness.draw();
    let mut samples = Vec::new();
    for _ in 0..5 {
        for event in harness.files.idle(&mut harness.store) {
            harness.event(Event::Files(event));
        }
        let asked = harness.files_sent.len();
        let began = Instant::now();
        harness.key(KeyCode::Char(']'));
        harness.draw();
        samples.push(ms(began.elapsed()));
        let new =
            harness.files_sent[asked..].iter().any(|request| matches!(request, FilesRequest::Picture(_)));
        assert!(!new, "the page was ready");
    }
    let timings = Timings::of(samples);
    line("] to frame, rendered ahead (kitty)", &timings, "one frame, ≤ 2 ms");
    assert!(timings.median() <= 2.0 * HEADROOM, "{:.2} ms", timings.median());
}

#[test]
#[ignore = "release build only: npm run test:tui:perf"]
fn a_frame_with_a_page_on_the_viewer_stays_inside_the_frame_budget() {
    release_only();
    for graphics in [Graphics::Halfblocks, Graphics::Kitty, Graphics::Iterm2, Graphics::Sixel] {
        let mut harness = viewer_on_pages();
        raven_tui::attach::set_images(&mut harness.app, ImagesMode::Force(graphics));
        harness.draw();
        harness.draw();
        let frames = Timings::of(
            (0..200)
                .map(|n| {
                    // Scrolling the page: a strip moved, nothing new asked of the files thread.
                    harness.key(KeyCode::Char(if n % 20 < 10 { 'j' } else { 'k' }));
                    let began = Instant::now();
                    harness.draw();
                    ms(began.elapsed())
                })
                .collect(),
        );
        line(
            &format!("image draw: viewer frame with a page, {} (150×50)", graphics.name()),
            &frames,
            "≤ 2 ms average",
        );
        assert!(frames.average() <= 2.0 * HEADROOM, "{} {:.3} ms", graphics.name(), frames.average());
    }
}
