//! The workspace shell (phase 5): every section of the explorer and every popup, plus the tab
//! strip with the split pane, the ribbon's other views, toasts and the error view.

use crossterm::event::{KeyCode, MouseButton, MouseEventKind};
use raven_tui::{Event, StoreEvent};

use crate::support::Harness;
use crate::{NOTES, snapshot_at_both_sizes};

/// The harness clock stands at 2025-11-13T02:13:20Z, in UTC.
fn dated(harness: &mut Harness) {
    harness.set_times("groceries", None, Some("2025-11-13T01:00:00.000Z"));
    harness.set_times("reading list", None, Some("2025-11-12T12:00:00.000Z"));
    harness.set_times("standup", None, Some("2025-09-29T12:00:00.000Z"));
}

fn row_menu(harness: &mut Harness, title: &str, item: &str) {
    harness.select_row(title);
    harness.key(KeyCode::Char('m'));
    harness.choose(item);
}

#[test]
fn date_groups_with_one_folded() {
    snapshot_at_both_sizes("shell_date_groups", NOTES, |harness| {
        dated(harness);
        harness.select_row("reading list");
        harness.key(KeyCode::Up);
        harness.key(KeyCode::Enter);
    });
}

#[test]
fn the_sort_menu() {
    snapshot_at_both_sizes("shell_sort_menu", NOTES, |harness| {
        dated(harness);
        harness.key(KeyCode::Char('s'));
    });
}

#[test]
fn a_row_menu() {
    snapshot_at_both_sizes("shell_row_menu", NOTES, |harness| {
        harness.select_row("reading list");
        harness.key(KeyCode::Char('m'));
    });
}

#[test]
fn the_bookmarks_section() {
    snapshot_at_both_sizes("shell_bookmarks", NOTES, |harness| {
        row_menu(harness, "standup", "bookmark");
        harness.key(KeyCode::Tab);
    });
}

#[test]
fn the_bookmarks_section_when_empty() {
    snapshot_at_both_sizes("shell_bookmarks_empty", NOTES, |harness| harness.key(KeyCode::Tab));
}

#[test]
fn the_trash_section_with_a_row_menu() {
    snapshot_at_both_sizes("shell_trash", NOTES, |harness| {
        row_menu(harness, "standup", "move to trash");
        row_menu(harness, "groceries", "move to trash");
        harness.key(KeyCode::BackTab);
        harness.key(KeyCode::Enter);
    });
}

#[test]
fn the_trash_section_when_empty() {
    snapshot_at_both_sizes("shell_trash_empty", NOTES, |harness| harness.key(KeyCode::BackTab));
}

#[test]
fn three_tabs_and_the_split_pane() {
    snapshot_at_both_sizes("shell_tabs_split", NOTES, |harness| {
        for title in ["groceries", "standup", "reading list"] {
            harness.open(title);
        }
        harness.alt('m');
        harness.choose("split right");
    });
}

#[test]
fn the_split_pane_with_the_keyboard_in_it() {
    snapshot_at_both_sizes("shell_split_focused", NOTES, |harness| {
        harness.open("groceries");
        harness.alt('m');
        harness.choose("split right");
        harness.key(KeyCode::F(6));
    });
}

#[test]
fn the_note_menu() {
    snapshot_at_both_sizes("shell_note_menu", NOTES, |harness| {
        harness.open("reading list");
        harness.alt('m');
    });
}

#[test]
fn a_tab_menu() {
    snapshot_at_both_sizes("shell_tab_menu", NOTES, |harness| {
        harness.open("groceries");
        harness.open("standup");
        let strip = harness.app.layout().tabs.expect("the tab strip is shown");
        let cells = raven_tui::screens::tabs::cells(&harness.app, strip);
        harness.mouse(MouseEventKind::Down(MouseButton::Right), cells[0].x + 1, strip.y);
    });
}

#[test]
fn the_split_note_picker() {
    snapshot_at_both_sizes("shell_split_picker", NOTES, |harness| {
        harness.open("groceries");
        harness.alt('m');
        harness.choose("split right");
        if let Some(bar) = harness.app.layout().split_bar {
            harness.click(bar.x + 2, bar.y);
        }
    });
}

#[test]
fn the_quick_switcher_with_results() {
    snapshot_at_both_sizes("shell_switcher", NOTES, |harness| {
        harness.open("standup");
        harness.ctrl('o');
        harness.type_text("r");
        harness.key(KeyCode::Down);
    });
}

#[test]
fn the_quick_switcher_offering_to_create() {
    snapshot_at_both_sizes("shell_switcher_create", NOTES, |harness| {
        harness.ctrl('o');
        harness.type_text("meeting notes");
    });
}

#[test]
fn the_spotlight_with_results() {
    snapshot_at_both_sizes("shell_spotlight", NOTES, |harness| {
        harness.ctrl('k');
        harness.type_text("s");
    });
}

#[test]
fn the_spotlight_without_matches() {
    snapshot_at_both_sizes("shell_spotlight_empty", NOTES, |harness| {
        harness.ctrl('k');
        harness.type_text("zzz");
    });
}

#[test]
fn the_key_overlay() {
    snapshot_at_both_sizes("shell_help", NOTES, |harness| harness.key(KeyCode::Char('?')));
}

#[test]
fn toasts_over_a_note() {
    snapshot_at_both_sizes("shell_toasts", NOTES, |harness| {
        harness.open("standup");
        raven_tui::shell::toast::success(&mut harness.app, "saved diagram.png");
        raven_tui::shell::toast::info(&mut harness.app, "link copied");
        harness.event(Event::Store(StoreEvent::Failed(
            "could not move the note to trash: disk full".to_owned(),
        )));
    });
}

#[test]
fn the_error_view() {
    snapshot_at_both_sizes("shell_error_view", &[], |harness| {
        harness.app.loaded = false;
        harness.event(Event::Store(StoreEvent::Failed("twozero.db: database is locked".to_owned())));
    });
}

#[test]
fn the_handwritten_view() {
    snapshot_at_both_sizes("shell_view_handwritten", NOTES, |harness| harness.alt('2'));
}

#[test]
fn the_graph_tab() {
    snapshot_at_both_sizes("shell_view_graph", NOTES, |harness| {
        harness.open("standup");
        harness.alt('3');
    });
}
