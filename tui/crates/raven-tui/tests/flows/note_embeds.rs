//! Note embeds (K8), the transclusion steps of `desktop/e2e/notes-core.spec.ts`: reading view
//! shows the embedded section, source mode shows `![[…]]`, and after the target is renamed the
//! embed shows the new title. Beyond the spec: the title opens the note, the caret's line keeps
//! its source, and an embed beside a picture or a table keeps both drawn.

use crossterm::event::KeyCode;

use crate::support::Harness;

const REFERENCE: &str = "# Formatting\n\n| Feature | Value |\n| --- | --- |\n| Mobile | Test |\n\n[[TZ Target#Destination|Heading alias]]\n\n![[TZ Target#Destination]]\n\nBody-only needle.";
const TARGET: &str = "# Destination\n\nTarget content.\n\nReferenceable paragraph. ^target-block";

fn open_title(harness: &Harness) -> String {
    harness.app.note.as_ref().expect("a note is open").title.clone()
}

#[test]
fn reading_view_shows_the_embedded_section_and_source_mode_its_text() {
    let mut harness = Harness::with_notes(120, 40, &[("TZ Reference", REFERENCE), ("TZ Target", TARGET)]);
    harness.open("TZ Reference");
    harness.run_command("note.toggle_reading");
    let screen = harness.screen();
    assert!(screen.contains("reading"), "{screen}");
    assert!(screen.contains("│ TZ Target"), "the block's title:\n{screen}");
    assert!(screen.contains("│ Target content."), "{screen}");
    assert!(!screen.contains("![[TZ Target#Destination]]"), "{screen}");
    // The table above it is still a grid.
    assert!(screen.contains("│ Mobile"), "{screen}");

    // Source mode (reading → live → source): the embed is its text again.
    harness.app.set_focus(raven_tui::screens::NOTE);
    harness.alt('e');
    harness.alt('e');
    let screen = harness.screen();
    assert!(screen.contains("source"), "{screen}");
    assert!(screen.contains("![[TZ Target#Destination]]"), "{screen}");
    assert!(!screen.contains("Target content."), "{screen}");
}

#[test]
fn the_title_opens_the_note_and_a_rename_shows_in_the_embed() {
    let mut harness = Harness::with_notes(120, 40, &[("TZ Reference", REFERENCE), ("TZ Target", TARGET)]);
    harness.open("TZ Reference");
    harness.run_command("note.toggle_reading");
    let (x, y) = harness.cell_of("│ TZ Target");
    harness.click(x + 3, y);
    assert_eq!(open_title(&harness), "TZ Target");

    harness.alt('n');
    for _ in 0.."TZ Target".len() {
        harness.key(KeyCode::Backspace);
    }
    harness.type_text("TZ Renamed");
    harness.key(KeyCode::Enter);
    harness.settle();
    let stored = harness.stored("TZ Reference").expect("the reference is kept");
    assert!(stored.contains("![[TZ Renamed#Destination]]"), "{stored}");

    harness.open("TZ Reference");
    let screen = harness.screen();
    assert!(screen.contains("│ TZ Renamed"), "{screen}");
    assert!(screen.contains("│ Target content."), "{screen}");
}

#[test]
fn the_caret_line_keeps_its_source_with_the_block_under_it() {
    let mut harness =
        Harness::with_notes(100, 40, &[("Home", "intro\n![[Plan]]\nafter"), ("Plan", "plan text")]);
    harness.open("Home");
    harness.app.set_focus(raven_tui::screens::NOTE);
    let rows = harness.editor_rows();
    assert_eq!(rows[1], "│Plan", "rendered: the block stands in for the line ({rows:?})");
    harness.key(KeyCode::Down);
    let screen = harness.screen();
    assert!(screen.contains("![[Plan]]"), "{screen}");
    assert!(screen.contains("│ Plan"), "{screen}");
    assert!(screen.contains("│ plan text"), "{screen}");
}
