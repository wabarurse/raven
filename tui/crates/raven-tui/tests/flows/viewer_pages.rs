//! v2 V6: the attachment viewer page (§1.5) on PDF pages and pictures, Quick Look, D7, the
//! inline cap, the renderers' fallbacks and the hnote column (background check, Quick Look of
//! every page) — keys into the real `App`, the files thread answering on the test's store with
//! the real page renderers (CoreGraphics on macOS, pdftoppm where installed). Quick Look is
//! recorded by the files thread and never launched here (the opener is `None`).

use std::sync::Arc;

use crossterm::event::KeyCode;
use raven_core::attachments::Kind;
use raven_net::remote::{Hnote, HnotePage};
use raven_store::BlobDir;
use raven_tui::Event;
use raven_tui::attach::probe::ImagesMode;
use raven_tui::attach::viewer::Fit;
use raven_tui::attach::worker::{FilesEvent, FilesRequest, Graphics, PictureKey, ZOOM_ONE};
use raven_tui::remote_worker::{RemoteEvent, RemoteRequest};
use raven_tui::shell::viewer_open;

use crate::support::Harness;

/// A note with a `pages`-page PDF made byte by byte (`raven_pages::fixture`) and a 400×300
/// picture; returns the PDF's file id.
fn with_pdf(harness: &mut Harness, pages: u32) -> String {
    let blobs = BlobDir::new(harness.data.path().join("blobs"));
    let pdf = harness
        .store
        .create_file_from_bytes(&blobs, "pages.pdf", "application/pdf", &raven_pages::fixture::pdf(pages))
        .expect("the pdf is cached");
    let mut png = Vec::new();
    image::RgbImage::from_pixel(400, 300, image::Rgb([74, 222, 128]))
        .write_to(&mut std::io::Cursor::new(&mut png), image::ImageFormat::Png)
        .expect("a png");
    let picture =
        harness.store.create_file_from_bytes(&blobs, "green.png", "image/png", &png).expect("cached");
    harness.new_note();
    harness.paste(&format!(
        "intro\n\n![\u{1f4c4} pages.pdf](/api/files/{pdf}/content \"open:/api/files/{pdf}/content\")\n\n\
         ![green.png](/api/files/{picture}/content)\n\nend"
    ));
    harness.run(vec![raven_tui::Command::Files(FilesRequest::List)]);
    pdf
}

/// The viewer on the PDF (Alt-o on its line).
fn open_pdf(harness: &mut Harness) {
    harness.chord(KeyCode::Home, crossterm::event::KeyModifiers::CONTROL);
    harness.key(KeyCode::Down);
    harness.key(KeyCode::Down);
    harness.alt('o');
    harness.draw();
    assert!(viewer_open(&harness.app));
    assert_eq!(harness.app.attach.viewer.as_ref().map(|viewer| viewer.kind), Some(Kind::Pdf));
}

fn page(harness: &Harness) -> u32 {
    harness.app.attach.viewer.as_ref().map_or(0, |viewer| viewer.page)
}

/// The last picture the viewer asked for.
fn last_key(harness: &Harness) -> PictureKey {
    harness
        .files_sent
        .iter()
        .rev()
        .find_map(|request| match request {
            FilesRequest::Picture(key) if key.rows == 0 => Some(key.clone()),
            _ => None,
        })
        .expect("the viewer asked for a picture")
}

fn keys(harness: &mut Harness, text: &str) {
    for c in text.chars() {
        harness.key(KeyCode::Char(c));
    }
    harness.draw();
}

#[test]
fn pdf_pages_turn_jump_and_zoom_re_rendering_at_the_new_width() {
    let mut harness = Harness::new(120, 40);
    with_pdf(&mut harness, 5);
    open_pdf(&mut harness);
    let screen = harness.screen();
    assert!(screen.contains("pages.pdf") && screen.contains("page 1 / 5 · fit width"), "{screen}");
    assert!(screen.contains("VIEW") && screen.contains("]/[ page"), "{screen}");
    let first = last_key(&harness);
    assert_eq!((first.page, first.zoom, first.cols), (1, ZOOM_ONE, 120));
    // Rendered at the page's width in pixels: 120 cells of 8 px.
    assert!(harness.files.rendered.contains(&(1, 960)), "{:?}", harness.files.rendered);

    keys(&mut harness, "]");
    assert_eq!(page(&harness), 2);
    keys(&mut harness, "[");
    assert_eq!(page(&harness), 1);
    // `{n}G` goes to page n (past the end: the last), `G` the last, `gg` the first.
    keys(&mut harness, "3G");
    assert_eq!(page(&harness), 3);
    keys(&mut harness, "12G");
    assert_eq!(page(&harness), 5);
    keys(&mut harness, "gg");
    assert_eq!(page(&harness), 1);
    keys(&mut harness, "G");
    assert_eq!(page(&harness), 5);
    keys(&mut harness, "2[");
    assert_eq!(page(&harness), 3, "a count turns that many pages");
    assert!(harness.screen().contains("page 3 / 5"), "{}", harness.screen());

    // Zoom re-renders sharp at the new width (never a scaled picture): 960 → 1200 px.
    keys(&mut harness, "+");
    let zoomed = last_key(&harness);
    assert_eq!((zoomed.page, zoomed.zoom), (3, 12_500));
    assert!(harness.files.rendered.contains(&(3, 1200)), "{:?}", harness.files.rendered);
    assert!(harness.screen().contains("page 3 / 5 · 125%"), "{}", harness.screen());
    keys(&mut harness, "-");
    assert_eq!(
        harness.app.attach.viewer.as_ref().map(|viewer| format!("{:.3}", viewer.zoom)).as_deref(),
        Some("1.000")
    );
    // `0`: the whole page; `w`: its width again.
    keys(&mut harness, "0");
    let whole = last_key(&harness);
    assert!(whole.zoom < ZOOM_ONE, "the whole page is narrower than the width: {}", whole.zoom);
    assert!(harness.screen().contains("page 3 / 5 · fit"), "{}", harness.screen());
    assert_eq!(harness.app.attach.viewer.as_ref().map(|viewer| viewer.fit), Some(Fit::Page));
    keys(&mut harness, "w");
    assert_eq!(harness.app.attach.viewer.as_ref().map(|viewer| viewer.fit), Some(Fit::Width));
}

#[test]
fn j_scrolls_through_a_page_and_on_to_the_next_and_k_comes_back_to_its_end() {
    let mut harness = Harness::new(120, 40);
    with_pdf(&mut harness, 3);
    open_pdf(&mut harness);
    // At fit width a page is taller than the view (960 px wide, 1280 tall: 80 rows of 16).
    let viewer = harness.app.attach.viewer.as_ref().expect("open");
    assert!(viewer.strip_rows > viewer.view_rows, "{} rows in {}", viewer.strip_rows, viewer.view_rows);
    let mut steps = 0;
    while page(&harness) == 1 {
        let before = harness.app.attach.viewer.as_ref().map(|viewer| viewer.scroll);
        keys(&mut harness, "j");
        steps += 1;
        assert!(steps < 200, "j never reached page 2");
        if page(&harness) == 1 {
            assert!(harness.app.attach.viewer.as_ref().map(|viewer| viewer.scroll) > before);
        }
    }
    assert_eq!(
        harness.app.attach.viewer.as_ref().map(|viewer| viewer.scroll),
        Some(0),
        "page 2 from its top"
    );
    keys(&mut harness, "k");
    assert_eq!(page(&harness), 1, "k at the top: the page before");
    let viewer = harness.app.attach.viewer.as_ref().expect("open");
    assert_eq!(viewer.scroll, viewer.strip_rows - viewer.view_rows, "at its end");
    // Ctrl-d / Ctrl-u: half a screen.
    harness.ctrl('u');
    harness.draw();
    let viewer = harness.app.attach.viewer.as_ref().expect("open");
    assert_eq!(viewer.scroll, viewer.strip_rows - viewer.view_rows - viewer.view_rows / 2);
}

#[test]
fn the_pages_either_side_are_drawn_ahead_so_turning_needs_nothing_new() {
    let mut harness = Harness::new(120, 40);
    with_pdf(&mut harness, 3);
    open_pdf(&mut harness);
    keys(&mut harness, "]");
    assert_eq!(page(&harness), 2);
    // While nothing is asked, the files thread renders and draws the pages either side.
    let ahead = harness.files.idle(&mut harness.store);
    let pages: Vec<u32> = ahead
        .iter()
        .filter_map(|event| match event {
            FilesEvent::Picture { key, picture: Ok(_) } => Some(key.page),
            _ => None,
        })
        .collect();
    // Page 1 was handed over already (it was shown): only page 3 is new.
    assert_eq!(pages, [3]);
    for event in ahead {
        harness.event(Event::Files(event));
    }
    let asked = harness.files_sent.len();
    keys(&mut harness, "]");
    assert_eq!(page(&harness), 3);
    let new: Vec<&FilesRequest> = harness.files_sent[asked..]
        .iter()
        .filter(|request| matches!(request, FilesRequest::Picture(_)))
        .collect();
    assert!(new.is_empty(), "page 3 was drawn from what was ready: {new:?}");
    assert!(harness.screen().contains("page 3 / 3"));
}

#[test]
fn space_opens_quick_look_and_space_esc_or_q_close_it_before_going_back() {
    let mut harness = Harness::new(120, 40);
    let id = with_pdf(&mut harness, 2);
    open_pdf(&mut harness);
    keys(&mut harness, " ");
    assert_eq!(harness.files.quick_looks.len(), 1);
    assert!(harness.files.quick_looks[0][0].ends_with(format!("files/{id}/original.pdf")));
    assert!(harness.app.attach.quick_look_open);
    assert!(harness.screen().contains("␣ close quick look"), "{}", harness.screen());
    keys(&mut harness, " ");
    assert_eq!(harness.files.quick_looks_closed, 1);
    assert!(!harness.app.attach.quick_look_open);
    // Esc and q close Quick Look first; the viewer stays.
    keys(&mut harness, " ");
    harness.key(KeyCode::Esc);
    assert_eq!(harness.files.quick_looks_closed, 2);
    assert!(viewer_open(&harness.app));
    keys(&mut harness, " ");
    keys(&mut harness, "q");
    assert_eq!(harness.files.quick_looks_closed, 3);
    assert!(viewer_open(&harness.app));
    // Leaving the viewer with Quick Look open (a click on `‹`) closes it too.
    keys(&mut harness, " ");
    assert!(harness.app.attach.quick_look_open);
    let (x, y) = (1, 0);
    harness.click(x, y);
    assert!(!viewer_open(&harness.app), "a click on ‹ goes back");
    assert_eq!(harness.files.quick_looks_closed, 4);
}

#[test]
fn enter_on_an_attachment_opens_quick_look_on_half_blocks_and_the_viewer_on_pixels() {
    let mut harness = Harness::new(120, 40);
    with_pdf(&mut harness, 2);
    let line = harness.text().lines().find(|line| line.contains("![\u{1f4c4}")).expect("the line").to_owned();
    assert!(raven_tui::attach::enter_line(&mut harness.app, "plain words").is_none(), "not an attachment");
    // Half-blocks (Apple Terminal, tmux without passthrough): Quick Look, on a Mac (D7).
    let commands = raven_tui::attach::enter_line(&mut harness.app, &line).expect("an attachment");
    if cfg!(target_os = "macos") {
        assert!(matches!(commands.as_slice(), [raven_tui::Command::Files(FilesRequest::QuickLook { .. })]));
        harness.run(commands);
        assert!(!viewer_open(&harness.app));
        assert_eq!(harness.files.quick_looks.len(), 1);
        let close = raven_tui::attach::close_quick_look(&mut harness.app);
        harness.run(close);
    } else {
        harness.run(commands);
        assert!(viewer_open(&harness.app));
        harness.key(KeyCode::Esc);
    }
    // Real pixels (kitty here): the viewer.
    raven_tui::attach::set_images(&mut harness.app, ImagesMode::Force(Graphics::Kitty));
    let commands = raven_tui::attach::enter_line(&mut harness.app, &line).expect("an attachment");
    harness.run(commands);
    assert!(viewer_open(&harness.app));
    harness.key(KeyCode::Esc);
    // `[display] enter_on_attachment` decides otherwise.
    let display = |enter: &str| raven_store::settings::Display {
        enter_on_attachment: enter.to_owned(),
        ..raven_store::Settings::default().display
    };
    raven_tui::attach::apply_display(&mut harness.app, &display("quicklook"));
    let commands = raven_tui::attach::enter_line(&mut harness.app, &line).expect("an attachment");
    assert!(matches!(commands.as_slice(), [raven_tui::Command::Files(FilesRequest::QuickLook { .. })]));
    harness.run(commands);
    let close = raven_tui::attach::close_quick_look(&mut harness.app);
    harness.run(close);
    raven_tui::attach::set_images(&mut harness.app, ImagesMode::Force(Graphics::Halfblocks));
    raven_tui::attach::apply_display(&mut harness.app, &display("viewer"));
    let commands = raven_tui::attach::enter_line(&mut harness.app, &line).expect("an attachment");
    harness.run(commands);
    assert!(viewer_open(&harness.app));
    // Space on the line (the editor's seam): Quick Look, and Space again closes it.
    harness.key(KeyCode::Esc);
    let commands = raven_tui::attach::quick_look_line(&mut harness.app, &line).expect("an attachment");
    harness.run(commands);
    assert!(harness.app.attach.quick_look_open);
    let commands = raven_tui::attach::quick_look_line(&mut harness.app, "anything").expect("closes");
    harness.run(commands);
    assert!(!harness.app.attach.quick_look_open);
}

#[test]
fn yy_copies_the_page_link_or_the_picture_and_f_reveals_o_opens() {
    let mut harness = Harness::new(120, 40);
    let id = with_pdf(&mut harness, 2);
    open_pdf(&mut harness);
    keys(&mut harness, "]yy");
    let link = harness.copied.last().expect("a link was copied").clone();
    assert!(link.contains(&id) && link.contains("#page=2"), "{link}");
    keys(&mut harness, "Y");
    assert!(harness.screen().contains(raven_tui::attach::viewer::SELECT_FIRST), "{}", harness.screen());
    keys(&mut harness, "F");
    assert!(
        harness.files.revealed.last().is_some_and(|path| path.ends_with(format!("files/{id}/original.pdf")))
    );
    keys(&mut harness, "o");
    assert!(
        harness.files.opened.last().is_some_and(|path| path.ends_with(format!("files/{id}/original.pdf")))
    );
    harness.key(KeyCode::Esc);
    // The picture: `yy` copies its pixels.
    harness.chord(KeyCode::End, crossterm::event::KeyModifiers::CONTROL);
    harness.key(KeyCode::Up);
    harness.key(KeyCode::Up);
    harness.alt('o');
    harness.draw();
    assert_eq!(harness.app.attach.viewer.as_ref().map(|viewer| viewer.kind), Some(Kind::Image));
    keys(&mut harness, "yy");
    assert!(harness.files_sent.iter().any(|request| matches!(request, FilesRequest::CopyImage { .. })));
    assert!(harness.flat().contains("image copied"), "{}", harness.flat());
    // `hjkl` pan only what is bigger than the page: zoomed in, `l` moves the middle right.
    keys(&mut harness, "w++");
    let before = harness.app.attach.viewer.as_ref().map(|viewer| viewer.centre_x);
    keys(&mut harness, "l");
    assert!(harness.app.attach.viewer.as_ref().map(|viewer| viewer.centre_x) > before);
    keys(&mut harness, "j");
    assert!(harness.app.attach.viewer.as_ref().is_some_and(|viewer| viewer.scroll > 0));
}

#[test]
fn inline_max_rows_caps_a_picture_in_the_note() {
    let mut harness = Harness::new(120, 60);
    with_pdf(&mut harness, 2);
    harness.draw();
    let text_width = harness.text_area().width;
    let line = harness.text().lines().find(|line| line.contains("green.png")).expect("the line").to_owned();
    let embed = raven_core::attachments::embeds_in(&line).remove(0);
    // 400×300 at the text's width: as tall as the default cap allows (24 rows).
    let block = harness.app.attach.sizer.block(&embed, text_width);
    assert_eq!(block.rows, raven_tui::attach::embed::INLINE_MAX_ROWS);
    let display =
        raven_store::settings::Display { inline_max_rows: 6, ..raven_store::Settings::default().display };
    raven_tui::attach::apply_display(&mut harness.app, &display);
    assert_eq!(harness.app.attach.sizer.block(&embed, text_width).rows, 6);
}

#[test]
fn a_pdf_no_renderer_can_draw_is_its_text_layer() {
    // As on Linux without poppler: the text, in the note and in the viewer.
    let mut harness = Harness::new(120, 40);
    harness.files.use_renderers(Some("none"));
    with_pdf(&mut harness, 2);
    harness.chord(KeyCode::Home, crossterm::event::KeyModifiers::CONTROL);
    harness.key(KeyCode::Down);
    harness.key(KeyCode::Down);
    harness.draw();
    assert!(harness.screen().contains("token-1"), "the page's text in the note: {}", harness.screen());
    harness.alt('o');
    harness.draw();
    let screen = harness.screen();
    assert!(screen.contains("page 1 / 2 · text") && screen.contains("page 1 token-1"), "{screen}");
    // Esc goes straight back: there are no pictures to return to.
    harness.key(KeyCode::Esc);
    assert!(!viewer_open(&harness.app));
}

#[test]
fn pdftoppm_draws_the_pages_where_coregraphics_is_not_and_keeps_them_on_disk() {
    let installed = std::env::var_os("PATH")
        .is_some_and(|path| std::env::split_paths(&path).any(|dir| dir.join("pdftoppm").is_file()));
    if !installed {
        println!("pdftoppm is not installed: the text layer covers this machine");
        return;
    }
    let mut harness = Harness::new(120, 40);
    harness.files.use_renderers(Some("pdftoppm"));
    let id = with_pdf(&mut harness, 2);
    open_pdf(&mut harness);
    keys(&mut harness, "]");
    assert!(harness.screen().contains("page 2 / 2 · fit width"), "{}", harness.screen());
    assert!(harness.files.rendered.contains(&(2, 960)), "{:?}", harness.files.rendered);
    let cached = harness.data.path().join(format!("blobs/files/{id}/pages/2-960.png"));
    assert!(cached.is_file(), "a page pdftoppm made is kept on disk: {}", cached.display());
}

fn hnote() -> Hnote {
    Hnote {
        id: "hn-a".to_owned(),
        title: Some("Imported".to_owned()),
        preview_url: None,
        is_pinned: false,
        layout: "pages".to_owned(),
        created_at: "2025-11-12T09:00:00.000Z".to_owned(),
        updated_at: "2025-11-12T09:00:00.000Z".to_owned(),
    }
}

fn hnote_page(background: bool) -> HnotePage {
    HnotePage {
        id: "p1".to_owned(),
        hnote_id: "hn-a".to_owned(),
        position: 0,
        preview_url: Some("http://127.0.0.1:9/api/hnotes/hn-a/pages/p1/blobs/preview?v=1".to_owned()),
        drawing_url: None,
        background_url: background
            .then(|| "http://127.0.0.1:9/api/hnotes/hn-a/pages/p1/blobs/background?v=1".to_owned()),
        template: "blank".to_owned(),
        created_at: "2025-11-12T09:00:00.000Z".to_owned(),
        updated_at: "2025-11-12T09:00:00.000Z".to_owned(),
    }
}

/// Answers every preview fetch the app asked for with `bytes(key)`, written into the cache.
fn answer_previews(harness: &mut Harness, bytes: impl Fn(&str) -> Vec<u8>) {
    let asked: Vec<String> = harness
        .remote_sent
        .iter()
        .filter_map(|request| match request {
            RemoteRequest::Preview { key, .. } => Some(key.clone()),
            _ => None,
        })
        .collect();
    let blobs = BlobDir::new(harness.data.path().join("blobs"));
    for key in asked {
        let rel = format!("{key}.png");
        blobs.write(&rel, &bytes(&key)).expect("cached");
        harness.event(Event::Remote(RemoteEvent::Preview { key, answer: Ok(rel) }));
    }
}

fn png(image: &image::RgbaImage) -> Vec<u8> {
    let mut out = Vec::new();
    image.write_to(&mut std::io::Cursor::new(&mut out), image::ImageFormat::Png).expect("a png");
    out
}

#[test]
fn an_ink_only_preview_is_drawn_on_its_imported_background() {
    let mut harness = Harness::new(100, 40);
    harness.event(Event::Remote(RemoteEvent::Hnotes(Ok(vec![hnote()]))));
    harness.key(KeyCode::Tab);
    let commands = raven_tui::hnotes::open(&mut harness.app, "hn-a");
    harness.run(commands);
    harness.event(Event::Remote(RemoteEvent::Pages {
        id: "hn-a".to_owned(),
        answer: Ok(vec![hnote_page(true)]),
    }));
    // The preview and the background are both asked for.
    let previews =
        harness.remote_sent.iter().filter(|request| matches!(request, RemoteRequest::Preview { .. })).count();
    assert_eq!(previews, 2);
    // The preview is ink on transparency (as older clients exported it); the background is an
    // imported PDF page, here a flat orange.
    const PAPER: [u8; 4] = [240, 160, 60, 255];
    answer_previews(&mut harness, |key| {
        if key.ends_with("-bg") {
            png(&image::RgbaImage::from_pixel(300, 400, image::Rgba(PAPER)))
        } else {
            png(&image::RgbaImage::from_fn(300, 400, |x, _| {
                if (140..160).contains(&x) {
                    image::Rgba([20, 20, 30, 255])
                } else {
                    image::Rgba([0, 0, 0, 0])
                }
            }))
        }
    });
    harness.draw();
    let src = harness
        .app
        .attach
        .pictures
        .keys()
        .find(|key| key.src.starts_with("hnote:"))
        .map(|key| key.src.clone())
        .expect("the page was drawn");
    assert!(src.contains("|bg="), "drawn with its background: {src}");
    let paper = harness.coloured((PAPER[0], PAPER[1], PAPER[2]));
    assert!(
        !paper.is_empty(),
        "the background shows where the preview is transparent:\n{}",
        harness.screen()
    );
    // An opaque preview already holds its background: it is drawn as it is.
    let opaque =
        image::DynamicImage::ImageRgba8(image::RgbaImage::from_pixel(4, 4, image::Rgba([1, 2, 3, 255])));
    let paper = image::DynamicImage::ImageRgba8(image::RgbaImage::from_pixel(4, 4, image::Rgba(PAPER)));
    let kept = raven_tui::attach::worker::on_background(opaque.clone(), &paper);
    assert_eq!(kept.to_rgba8(), opaque.to_rgba8());
}

#[test]
fn the_hnote_column_zooms_goes_by_page_and_space_shows_every_page_in_quick_look() {
    let mut harness = Harness::new(100, 40);
    harness.event(Event::Remote(RemoteEvent::Hnotes(Ok(vec![hnote()]))));
    harness.key(KeyCode::Tab);
    // Space on the list: the pages are asked for, and Quick Look opens once they are here.
    harness.key(KeyCode::Char(' '));
    assert!(
        harness
            .remote_sent
            .iter()
            .any(|request| matches!(request, RemoteRequest::Pages { id } if id == "hn-a"))
    );
    let pages = vec![hnote_page(false), HnotePage { id: "p2".to_owned(), position: 1, ..hnote_page(false) }];
    let pages: Vec<HnotePage> = pages
        .into_iter()
        .enumerate()
        .map(|(n, page)| HnotePage {
            preview_url: Some(format!(
                "http://127.0.0.1:9/api/hnotes/hn-a/pages/p{}/blobs/preview?v=1",
                n + 1
            )),
            ..page
        })
        .collect();
    harness.event(Event::Remote(RemoteEvent::Pages { id: "hn-a".to_owned(), answer: Ok(pages) }));
    assert!(harness.files.quick_looks.is_empty(), "not before the pictures are here");
    let paper = png(&image::RgbaImage::from_pixel(300, 400, image::Rgba([250, 250, 240, 255])));
    answer_previews(&mut harness, |_| paper.clone());
    assert_eq!(harness.files.quick_looks.len(), 1);
    let shown = &harness.files.quick_looks[0];
    assert_eq!(shown.len(), 2, "every page: {shown:?}");
    assert!(shown.iter().all(|path| path.extension().is_some_and(|ext| ext == "png")));
    harness.key(KeyCode::Char(' '));
    assert_eq!(harness.files.quick_looks_closed, 1);

    // The page: `0` fits a whole page, `-` narrows, `w` the width; `]` / `2G` / `gg` by page.
    harness.key(KeyCode::Enter);
    harness.draw();
    assert!(harness.screen().contains("page 1 / 2"), "{}", harness.screen());
    let width = |harness: &Harness| {
        harness
            .app
            .attach
            .pictures
            .keys()
            .filter(|key| key.src.starts_with("hnote:"))
            .map(|key| key.cols)
            .max()
    };
    let full = width(&harness).expect("drawn");
    keys(&mut harness, "0");
    let fitted = harness
        .app
        .attach
        .pictures
        .keys()
        .filter(|key| key.src.starts_with("hnote:"))
        .map(|key| key.cols)
        .min()
        .expect("drawn");
    assert!(fitted < full, "a whole page is narrower: {fitted} < {full}");
    keys(&mut harness, "w]");
    assert!(harness.screen().contains("page 2 / 2"), "{}", harness.screen());
    keys(&mut harness, "gg");
    assert!(harness.screen().contains("page 1 / 2"), "{}", harness.screen());
    keys(&mut harness, "2G");
    assert!(harness.screen().contains("page 2 / 2"), "{}", harness.screen());
    // `yy` copies the page's picture; `F` shows it in Finder; Space shows every page.
    keys(&mut harness, "yy");
    assert!(
        harness
            .files_sent
            .iter()
            .any(|request| matches!(request, FilesRequest::CopyImage { src } if src.starts_with("hnote:")))
    );
    keys(&mut harness, "F");
    assert_eq!(harness.files.revealed.len(), 1);
    keys(&mut harness, " ");
    assert_eq!(harness.files.quick_looks.len(), 2);
    keys(&mut harness, "q");
    assert_eq!(harness.files.quick_looks_closed, 2, "q closes Quick Look first");
    assert!(harness.screen().contains("page 2 / 2"));
    keys(&mut harness, "q");
    assert!(harness.screen().contains("[hnotes]"), "{}", harness.screen());
    let _ = Arc::<str>::from("");
}
