//! `desktop/e2e/video-attachments.spec.ts`: "video uses the image import, resize, reuse and
//! rename flow offline", with the spec's fixture (`tests/fixtures/video.mp4`). The rename step
//! went with the list's attachments section (v2 §6: attachments live in their notes).
//!
//! What differs in a terminal: nothing plays (plan M9). The embed and the preview are the
//! video's card, and `o` hands the original to the system player — which a test records
//! instead of starting.

use crossterm::event::{KeyCode, KeyModifiers};
use raven_tui::attach::embed::VIDEO_HINT;
use raven_tui::attach::viewer::VIDEO_CARD;
use raven_tui::screens::{ATTACH_VIEWER, NOTE};
use raven_tui::shell::viewer_open;

use crate::support::Harness;

fn video() -> String {
    let path = format!("{}/../../../tests/fixtures/video.mp4", env!("CARGO_MANIFEST_DIR"));
    std::fs::canonicalize(path).expect("the shared fixture exists").to_string_lossy().into_owned()
}

#[test]
fn video_uses_the_image_import_resize_reuse_and_rename_flow_offline() {
    let mut harness = Harness::new(120, 40);
    harness.new_note();
    harness.type_text("Video note\n\n");
    harness.ex("attach");
    harness.type_text(&video());
    harness.key(KeyCode::Enter);
    let text = harness.text();
    let id = harness.app.attach.files[0].id.clone();
    assert!(text.contains(&format!("![video.mp4](/api/files/{id}/content \"video\")")), "{text}");
    assert_eq!(harness.app.attach.files[0].mime_type, "video/mp4");
    // The embed is the video's card: its name, and how to play it.
    let screen = harness.screen();
    assert!(screen.contains("\u{f1c8} video.mp4") && screen.contains(VIDEO_HINT), "{screen}");

    // Resize: the width is written into the markdown, the title stays.
    harness.key(KeyCode::Up);
    harness.alt('-');
    // A step is a tenth of the text's width, in whole cells of 8 px.
    let width = u32::from(harness.text_area().width) * 8 - 64;
    let sized = format!("![video.mp4|{width}](/api/files/{id}/content \"video\")");
    assert!(harness.text().contains(&sized), "{}", harness.text());

    // Reload: the note comes back with the embed at its size.
    harness.advance(800);
    let mut harness = harness.relaunch();
    harness.open("new note (1)");
    assert!(harness.text().contains(&sized), "{}", harness.text());
    assert!(harness.screen().contains(VIDEO_HINT), "{}", harness.screen());

    // Reuse: the video is in the note twice.
    harness.chord(KeyCode::End, KeyModifiers::CONTROL);
    harness.ex("reuse");
    assert!(harness.screen().contains("video.mp4"), "{}", harness.screen());
    harness.key(KeyCode::Enter);
    assert_eq!(harness.text().matches("\"video\")").count(), 2);
    assert_eq!(harness.screen().matches(VIDEO_HINT).count(), 2, "{}", harness.screen());

    // "open attachment": the preview is the card; `o` plays it elsewhere.
    harness.key(KeyCode::Up);
    harness.alt('o');
    assert!(viewer_open(&harness.app));
    assert_eq!(harness.app.focus, ATTACH_VIEWER);
    let screen = harness.screen();
    assert!(screen.contains("video.mp4") && screen.contains(VIDEO_CARD), "{screen}");
    assert!(screen.lines().next().is_some_and(|header| header.trim_end().ends_with("video")), "{screen}");
    harness.key(KeyCode::Char('o'));
    let opened = harness.files.opened.last().expect("the original was handed to the player");
    assert!(opened.ends_with(format!("files/{id}/original.mp4")), "{}", opened.display());
    assert!(opened.is_file());
    harness.key(KeyCode::Esc);
    assert_eq!(harness.app.focus, NOTE);
    assert!(harness.sync_sent.is_empty(), "offline: {:?}", harness.sync_sent);
}

#[test]
fn save_as_writes_the_original_and_asks_before_replacing() {
    let mut harness = Harness::new(120, 40);
    harness.new_note();
    harness.paste(&video());
    let id = harness.app.attach.files[0].id.clone();
    // The viewer's "save as…": offered in the home folder, under the file's name.
    harness.key(KeyCode::Up);
    harness.alt('o');
    assert!(viewer_open(&harness.app));
    harness.key(KeyCode::Char('s'));
    assert_eq!(super::attachments::field(&harness).as_deref(), Some("~/video.mp4"));
    harness.key(KeyCode::Enter);
    let saved = harness.data.path().join("video.mp4");
    assert_eq!(std::fs::read(&saved).expect("the copy").len(), 15_128);
    assert!(harness.flat().contains("saved to"), "{}", harness.flat());
    // Again to the same place: asked first; Enter on the same path replaces.
    std::fs::write(&saved, b"old").expect("the old file");
    harness.key(KeyCode::Char('s'));
    harness.key(KeyCode::Enter);
    assert!(harness.screen().contains("a file is already there"), "{}", harness.screen());
    assert_eq!(std::fs::read(&saved).expect("untouched"), b"old");
    harness.key(KeyCode::Enter);
    assert_eq!(std::fs::read(&saved).expect("replaced").len(), 15_128);
    assert!(harness.app.attach.dialog.is_none());
    assert_eq!(harness.app.focus, ATTACH_VIEWER, "the viewer is back with the keyboard");
    let _ = id;
}
