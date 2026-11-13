//! `desktop/e2e/note-bookmark.spec.ts`: a note is bookmarked from its row menu and listed under
//! bookmarks. (The spec names its notes through the title field; these are made with their
//! titles by the quick switcher — renaming is the inline title's, phase 6.)

use crossterm::event::KeyCode;
use raven_tui::screens::explorer::Section;

use crate::support::Harness;

fn create(harness: &mut Harness, title: &str) {
    harness.ctrl('o');
    harness.type_text(title);
    harness.chord(KeyCode::Enter, crossterm::event::KeyModifiers::SHIFT);
}

#[test]
fn a_note_is_bookmarked_from_its_row_menu_and_listed_under_bookmarks() {
    let mut harness = Harness::new(120, 40);
    create(&mut harness, "bookmark subject");
    assert_eq!(harness.row_flags("bookmark subject"), Some((false, false)));

    harness.select_row("bookmark subject");
    harness.key(KeyCode::Char('m'));
    // The word is "bookmark": nothing says "pin".
    assert_eq!(harness.menu(), ["bookmark", "move to trash"]);
    assert!(!harness.screen().contains("pin"));
    harness.choose("bookmark");
    assert_eq!(harness.row_flags("bookmark subject"), Some((true, false)));
    assert!(harness.screen().contains("★"));
    harness.key(KeyCode::Char('m'));
    assert_eq!(harness.menu(), ["remove bookmark", "move to trash"]);
    harness.key(KeyCode::Esc);

    create(&mut harness, "plain subject");
    // A bookmarked note leads the list, whatever was edited last.
    assert_eq!(harness.titles(), ["bookmark subject", "plain subject"]);
    harness.app.set_focus(raven_tui::screens::EXPLORER);
    harness.key(KeyCode::Tab);
    assert_eq!(harness.app.explorer.section, Section::Bookmarks);
    assert_eq!(harness.titles(), ["bookmark subject"]);

    harness.select_row("bookmark subject");
    harness.key(KeyCode::Char('m'));
    harness.choose("remove bookmark");
    assert_eq!(harness.row_flags("bookmark subject"), Some((false, false)));
    assert!(harness.explorer_text().contains("bookmark a note to see it here."));
}
