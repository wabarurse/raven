//! `desktop/e2e/note-images.spec.ts` (WAB-192, WAB-198): an image in a note is the width of
//! the text, a resize is written into the markdown as `![alt|width](src)` and survives the
//! caret landing on the line and reopening the note, and a click opens a zoomable preview.
//! A PDF embed gets the same treatment (`|WxH`), and "copy image" copies the full picture
//! from a `data:` embed and from a cached one, in the note and in the preview.
//!
//! What differs in a terminal: the corner handle is Alt-- / Alt-+ on the embed's line (a step
//! of a tenth of the text's width instead of a drag by pixels), the context menu with its one
//! item is a right click that copies at once, and the spec's SVG is a PNG here — the app
//! decodes no SVG (plan A.3), see Appendix C "P8".

use std::io::Cursor;

use base64::Engine as _;
use crossterm::event::{KeyCode, KeyModifiers, MouseButton, MouseEventKind};
use raven_core::attachments::Kind;
use raven_tui::attach::worker::{FilesRequest, Info};
use raven_tui::attach::{IMAGE_COPIED, embed};
use raven_tui::screens::NOTE;

use super::attachments::fixture;
use crate::support::Harness;

const TOKEN: &str = "wab192";
/// `#4ade80`, the spec's green.
const GREEN: [u8; 4] = [74, 222, 128, 255];

/// The spec's picture: 400×300 of one green, packed tight so that its `data:` address is a
/// few rows of text and not a screenful.
fn green_png() -> Vec<u8> {
    use image::ImageEncoder as _;
    use image::codecs::png::{CompressionType, FilterType, PngEncoder};
    let image = image::RgbaImage::from_pixel(400, 300, image::Rgba(GREEN));
    let mut png = Vec::new();
    PngEncoder::new_with_quality(Cursor::new(&mut png), CompressionType::Best, FilterType::NoFilter)
        .write_image(image.as_raw(), 400, 300, image::ExtendedColorType::Rgba8)
        .expect("a png is written");
    png
}

fn data_uri(png: &[u8]) -> String {
    format!("data:image/png;base64,{}", base64::engine::general_purpose::STANDARD.encode(png))
}

const GREEN_RGB: (u8, u8, u8) = (GREEN[0], GREEN[1], GREEN[2]);

/// How wide the green picture on screen is, in cells.
fn picture_width(harness: &mut Harness) -> usize {
    harness.coloured(GREEN_RGB).iter().map(|(_, _, cells)| *cells).max().unwrap_or(0)
}

/// How many rows the green picture takes on screen.
fn green_rows(harness: &mut Harness) -> usize {
    harness.coloured(GREEN_RGB).len()
}

/// A cell in the middle of the green picture on screen.
fn on_the_picture(harness: &mut Harness) -> (u16, u16) {
    let rows = harness.coloured(GREEN_RGB);
    let (row, first, cells) = rows[rows.len() / 2];
    (first + (cells / 2) as u16, row)
}

fn zoom(harness: &Harness) -> String {
    format!("{:.4}", harness.app.attach.viewer.as_ref().expect("the preview is open").zoom)
}

#[test]
fn an_attached_image_is_text_width_resizes_into_the_markdown_survives_the_cursor_and_reopening_and_previews_on_click()
 {
    let mut harness = Harness::new(120, 60);
    // The desktop's picture is as tall as its width makes it; here that is past the default
    // `inline_max_rows` (24), which `the_inline_cap_limits_a_picture_s_height` covers.
    let display =
        raven_store::settings::Display { inline_max_rows: 200, ..raven_store::Settings::default().display };
    raven_tui::attach::apply_display(&mut harness.app, &display);
    harness.new_note();
    harness.type_text(&format!("{TOKEN} intro"));
    let src = data_uri(&green_png());
    harness.paste(&format!("\n\n![cat]({src})\n\nafter"));

    // 1. A freshly attached image is the width of the text (not a fixed thumbnail), and its
    //    markdown collapses onto it: the line shows the card, the picture is under it.
    let text_width = usize::from(harness.text_area().width);
    assert!(text_width > 40);
    assert_eq!(picture_width(&mut harness), text_width, "{}", harness.screen());
    // 4:3 at the text's width, in cells of 8×16 px (82 cells: 656×492 px, 31 rows).
    assert_eq!(green_rows(&mut harness), (text_width * 8 * 300).div_ceil(400 * 16));
    let screen = harness.screen();
    assert!(screen.contains("\u{f1c5} cat") && !screen.contains("![cat"), "{screen}");
    assert!(screen.contains("after"), "{screen}");

    // 2. Clicking the image opens a zoomable preview; the markdown stays hidden.
    let (column, row) = on_the_picture(&mut harness);
    harness.click(column, row);
    assert!(raven_tui::shell::viewer_open(&harness.app));
    assert_eq!(harness.app.attach.viewer.as_ref().map(|viewer| viewer.kind), Some(Kind::Image));
    let screen = harness.screen();
    assert!(screen.contains("400×300 · fit") && !screen.contains("![cat"), "{screen}");
    assert!(green_rows(&mut harness) > 30, "the preview fills the page");
    // Ctrl + one wheel notch is a gentle ~10% (WAB-198); a key press is the full 25% step
    // (v2 §1.5: the wheel alone scrolls).
    let fit: f64 = zoom(&harness).parse().expect("a zoom");
    harness.event(raven_tui::Event::Mouse(crossterm::event::MouseEvent {
        kind: MouseEventKind::ScrollUp,
        column,
        row,
        modifiers: KeyModifiers::CONTROL,
    }));
    assert_eq!(zoom(&harness), format!("{:.4}", fit * 1.105_170_918_075_647_7));
    harness.key(KeyCode::Char('+'));
    assert_eq!(zoom(&harness), format!("{:.4}", fit * 1.105_170_918_075_647_7 * 1.25));
    let percent = format!("{}%", (fit * 1.105_170_918_075_647_7 * 1.25 * 100.0).round());
    assert!(harness.screen().contains(&percent), "{percent}: {}", harness.screen());
    // `0` fits it again; `q` goes back as Esc does.
    harness.key(KeyCode::Char('0'));
    assert!(harness.screen().contains("400×300 · fit"), "{}", harness.screen());
    harness.key(KeyCode::Char('q'));
    assert!(!raven_tui::shell::viewer_open(&harness.app));
    assert_eq!(harness.app.focus, NOTE);
    assert_eq!(picture_width(&mut harness), text_width);

    // 3. Narrowing the image writes `|width` into the note, and the store gets it.
    harness.key(KeyCode::Up);
    harness.key(KeyCode::Up);
    harness.alt('-');
    let expected = text_width * 8 - 64;
    assert!(harness.text().contains(&format!("![cat|{expected}](")), "{}", harness.text());
    assert_eq!(picture_width(&mut harness), expected / 8, "{}", harness.screen());
    harness.advance(800);
    let stored = harness.stored("new note (1)").expect("the note is stored");
    assert!(stored.contains(TOKEN) && stored.contains(&format!("![cat|{expected}](")), "{stored}");

    // 4. The caret on the image line reveals the source but keeps the image at its saved
    //    size; leaving the line keeps it too.
    assert!(harness.screen().contains(&format!("![cat|{expected}]")), "{}", harness.screen());
    assert_eq!(picture_width(&mut harness), expected / 8);
    harness.chord(KeyCode::End, KeyModifiers::CONTROL);
    assert!(!harness.screen().contains("![cat"), "{}", harness.screen());
    assert_eq!(picture_width(&mut harness), expected / 8);

    // 5. Reopening the note (switch away, come back) restores the saved size.
    harness.new_note();
    assert_eq!(green_rows(&mut harness), 0, "the new note has no picture");
    harness.open("new note (1)");
    assert_eq!(picture_width(&mut harness), expected / 8);
    assert!(harness.text().contains(&format!("![cat|{expected}](")));

    // Wider again, step by step, up to the text's width and no further.
    harness.chord(KeyCode::Home, KeyModifiers::CONTROL);
    harness.key(KeyCode::Down);
    harness.key(KeyCode::Down);
    harness.alt('+');
    assert!(harness.text().contains(&format!("![cat|{}](", text_width * 8)), "{}", harness.text());
    let before = harness.text();
    harness.alt('+');
    assert_eq!(harness.text(), before);
}

#[test]
fn a_pdf_embed_gets_the_same_treatment_text_width_wxh_persisted_preview() {
    let mut harness = Harness::new(120, 60);
    harness.new_note();
    harness.type_text(&format!("{TOKEN} pdf\n\n"));
    harness.paste(&fixture("pdf"));
    let text = harness.text();
    let id = harness.app.attach.files[0].id.clone();
    assert!(
        text.contains(&format!(
            "![\u{1f4c4} attachment.pdf](/api/files/{id}/content \"open:/api/files/{id}/content\")"
        )),
        "{text}"
    );

    // The embed is its first page as a picture at half the text's width (v2 §3), as tall as
    // the page makes it up to `inline_max_rows` (24), with its name and page beside it.
    harness.key(KeyCode::Up);
    harness.draw();
    let text_width = harness.text_area().width;
    let line = text.lines().find(|line| line.contains("![\u{1f4c4}")).expect("the embed's line");
    let first = raven_core::attachments::embeds_in(line).remove(0);
    let block = harness.app.attach.sizer.block(&first, text_width);
    assert_eq!(block.cols, text_width / 2);
    assert!(block.picture == block.rows && block.rows <= embed::INLINE_MAX_ROWS, "{block:?}");
    harness.chord(KeyCode::End, KeyModifiers::CONTROL);
    let screen = harness.screen();
    assert!(
        screen.contains("\u{f1c1} attachment.pdf") && screen.contains("attachment.pdf · page 1 of 2"),
        "{screen}"
    );
    assert!(screen.contains(embed::PDF_PICTURE_HINT), "{screen}");
    assert!(harness.app.attach.pictures.keys().any(|key| key.page == 1), "page 1 was drawn");

    // A size written as `|WxH` is honoured: 600 px are 75 cells, 96 px are 6 rows.
    harness.vim("<Esc>ggdGi");
    harness.paste(&format!(
        "{TOKEN} pdf\n\n![\u{1f4c4} report.pdf|600x96](/api/files/{id}/content \"open:/api/files/{id}/content\")\n"
    ));
    let line = harness
        .text()
        .lines()
        .find(|line| line.contains("![\u{1f4c4}"))
        .expect("the embed's line")
        .to_owned();
    let sized = raven_core::attachments::embeds_in(&line).remove(0);
    let block = harness.app.attach.sizer.block(&sized, text_width);
    assert_eq!((block.cols, block.rows), (75, 6));
    // A resize keeps the height and writes both: `|WxH`.
    harness.key(KeyCode::Up);
    harness.alt('-');
    assert!(harness.text().contains("![\u{1f4c4} report.pdf|536x96]("), "{}", harness.text());
    harness.advance(800);
    assert!(
        harness
            .stored("new note (1)")
            .is_some_and(|stored| stored.contains("![\u{1f4c4} report.pdf|536x96]("))
    );

    // "open preview": the reader, with the source hidden; Esc closes it.
    harness.alt('o');
    assert!(raven_tui::shell::viewer_open(&harness.app));
    assert_eq!(harness.app.attach.viewer.as_ref().map(|viewer| viewer.kind), Some(Kind::Pdf));
    let screen = harness.screen();
    assert!(
        screen.contains("attachment.pdf") && screen.contains("page 1 / 2") && !screen.contains("![\u{1f4c4}"),
        "{screen}"
    );
    assert!(
        matches!(harness.app.attach.info.values().next(), Some(Ok(Info::Pdf(pdf))) if pdf.pages.len() == 2)
    );
    harness.key(KeyCode::Esc);
    assert!(!raven_tui::shell::viewer_open(&harness.app));
}

/// "Copy Image copies full image pixels from a {data, cached} note embed and its preview".
fn copy_image(cached: bool) {
    let mut harness = Harness::new(120, 60);
    let png = green_png();
    let src = if cached {
        let blobs = raven_store::BlobDir::new(harness.data.path().join("blobs"));
        let id = harness
            .store
            .create_file_from_bytes(&blobs, "copy-image.png", "image/png", &png)
            .expect("the picture is in the blob cache");
        format!("/api/files/{id}/content")
    } else {
        data_uri(&png)
    };
    harness.new_note();
    let source = if cached { "cached" } else { "data" };
    harness.paste(&format!("{TOKEN} copy {source}\n\n![green|120]({src})\n\nafter"));
    // `|120`: 15 cells wide.
    assert_eq!(picture_width(&mut harness), 15, "{}", harness.screen());
    let before = harness.text();
    let copied = |harness: &Harness| harness.pictures.copied.lock().expect("clipboard lock").clone();

    for preview in [false, true] {
        let (column, row) = on_the_picture(&mut harness);
        if preview {
            harness.click(column, row);
            assert!(raven_tui::shell::viewer_open(&harness.app));
        }
        let (column, row) = on_the_picture(&mut harness);
        let had = copied(&harness).len();
        // The desktop's context menu on a picture has one item, "copy image".
        harness.mouse(MouseEventKind::Down(MouseButton::Right), column, row);
        let pictures = copied(&harness);
        assert_eq!(pictures.len(), had + 1, "preview: {preview}");
        // The full picture, not what is on screen: 400×300, the spec's green.
        let (width, height, rgba) = pictures.last().expect("a picture was copied");
        assert_eq!((*width, *height), (400, 300));
        assert_eq!(rgba.len(), 400 * 300 * 4);
        assert_eq!(rgba[..4], GREEN);
        assert_eq!(rgba[rgba.len() - 4..], GREEN);
        assert!(harness.flat().contains(IMAGE_COPIED), "{}", harness.flat());
        assert_eq!(harness.text(), before, "copying changes nothing in the note");
        if preview {
            // The key does the same as the menu item.
            harness.key(KeyCode::Char('c'));
            assert_eq!(copied(&harness).len(), had + 2);
            harness.key(KeyCode::Esc);
        }
        assert!(!raven_tui::shell::viewer_open(&harness.app));
    }
    // The key in the note, with the caret on the embed's line.
    harness.key(KeyCode::Up);
    harness.key(KeyCode::Up);
    harness.alt('c');
    assert_eq!(copied(&harness).len(), 4);
    assert!(harness.files_sent.iter().any(|request| matches!(request, FilesRequest::CopyImage { .. })));
    harness.advance(800);
    assert_eq!(harness.stored("new note (1)").as_deref(), Some(before.as_str()));
}

#[test]
fn copy_image_copies_full_image_pixels_from_a_data_note_embed_and_its_preview() {
    copy_image(false);
}

#[test]
fn copy_image_copies_full_image_pixels_from_a_cached_note_embed_and_its_preview() {
    copy_image(true);
}

#[test]
fn the_image_on_the_clipboard_is_pasted_as_an_attachment() {
    let mut harness = Harness::new(120, 40);
    harness.new_note();
    // Nothing on the clipboard: said, and nothing is made.
    harness.alt('v');
    assert!(harness.flat().contains("there is no image on the clipboard"), "{}", harness.flat());
    assert!(harness.app.attach.files.is_empty());
    let image = image::RgbaImage::from_pixel(64, 32, image::Rgba(GREEN));
    *harness.pictures.holds.lock().expect("clipboard lock") = Some((64, 32, image.into_raw()));
    harness.alt('v');
    assert!(harness.text().contains("![image.png](/api/files/"), "{}", harness.text());
    assert_eq!(harness.app.attach.files.len(), 1);
    assert_eq!(harness.app.attach.files[0].mime_type, "image/png");
    assert!(green_rows(&mut harness) > 0, "{}", harness.screen());
    let info = harness.app.attach.info.values().next().cloned();
    assert_eq!(info, Some(Ok(Info::Image { width: 64, height: 32 })));
}

#[test]
fn images_switched_off_leave_a_card_with_the_picture_size() {
    let mut harness = Harness::new(120, 40);
    harness.new_note();
    harness.paste(&format!("intro\n\n![cat]({})\n\nafter", data_uri(&green_png())));
    assert!(green_rows(&mut harness) > 0);
    // "images: …" in the command list: auto → off.
    let commands = harness.app.run_command("images.cycle");
    harness.run(commands);
    assert_eq!(green_rows(&mut harness), 0, "{}", harness.screen());
    assert!(harness.screen().contains("\u{f1c5} cat · 400×300"), "{}", harness.screen());
    assert_eq!(harness.settings.last(), Some(&("twozero.tui.images", serde_json::Value::from("off"))));
    // The viewer says so too, and still opens the file elsewhere.
    harness.key(KeyCode::Up);
    harness.key(KeyCode::Up);
    harness.alt('o');
    assert!(harness.screen().contains(raven_tui::attach::viewer::IMAGES_OFF), "{}", harness.screen());
    harness.key(KeyCode::Esc);
    // The choice is kept for the next launch.
    harness.advance(800);
    let mut harness = harness.relaunch();
    harness.open("new note (1)");
    assert_eq!(green_rows(&mut harness), 0);
    assert!(harness.screen().contains("\u{f1c5} cat · 400×300"), "{}", harness.screen());
}
