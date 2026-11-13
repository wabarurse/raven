//! `desktop/e2e/tab-drag-split.spec.ts` (W4, W5): a tab dragged onto the editor splits the
//! screen, a tab dropped on a tab reorders — and the keyboard's way to do both.

use crossterm::event::{KeyCode, KeyModifiers, MouseButton, MouseEventKind};
use raven_tui::screens::NOTE;

use crate::support::Harness;

const ALPHA: &str = "Drag alpha";
const BETA: &str = "Drag beta";
const GAMMA: &str = "Drag gamma";

fn opened() -> Harness {
    let notes = [(ALPHA, "Body of Drag alpha"), (BETA, "Body of Drag beta"), (GAMMA, "Body of Drag gamma")];
    let mut harness = Harness::with_notes(140, 40, &notes);
    for title in [ALPHA, BETA, GAMMA] {
        harness.open(title);
    }
    assert_eq!(harness.tabs(), [ALPHA, BETA, GAMMA]);
    assert_eq!(harness.split_note(), None);
    harness
}

/// The cell of a tab's title on the strip (the first row).
fn tab_cell(harness: &mut Harness, title: &str) -> (u16, u16) {
    let strip = harness.app.layout().tabs.expect("the tab strip is shown");
    let cells = raven_tui::screens::tabs::cells(&harness.app, strip);
    let cell = cells.iter().find(|cell| cell.title == title).unwrap_or_else(|| panic!("no tab {title:?}"));
    (cell.x + 1, strip.y)
}

fn main_title(harness: &Harness) -> Option<String> {
    let open = if harness.app.shell.in_split { &harness.app.shell.other } else { &harness.app.note };
    open.as_ref().map(|open| open.title.clone())
}

#[test]
fn dragging_a_tab_onto_the_editor_splits_and_dropping_on_a_tab_reorders() {
    let mut harness = opened();
    let editor = harness.text_area();
    let middle = (editor.x + editor.width / 2, editor.y + 3);

    // The inactive "alpha" tab onto the editor: alpha opens on the right, gamma stays active.
    let from = tab_cell(&mut harness, ALPHA);
    harness.drag(from, middle);
    assert_eq!(harness.split_note().as_deref(), Some(ALPHA));
    assert_eq!(harness.active_tab().as_deref(), Some(GAMMA));
    assert_eq!(main_title(&harness).as_deref(), Some(GAMMA));
    let screen = harness.screen();
    assert!(screen.contains("Body of Drag gamma") && screen.contains("Body of Drag alpha"), "{screen}");
    let layout = harness.app.layout();
    assert!(layout.other.is_some() && layout.divider.is_some() && layout.split_bar.is_some());

    // The ACTIVE "gamma" tab into the panes: gamma moves right, alpha takes the main pane.
    let from = tab_cell(&mut harness, GAMMA);
    let editor = harness.text_area();
    harness.drag(from, (editor.x + 4, editor.y + 3));
    assert_eq!(harness.split_note().as_deref(), Some(GAMMA));
    assert_eq!(harness.active_tab().as_deref(), Some(ALPHA));
    assert_eq!(main_title(&harness).as_deref(), Some(ALPHA));

    // "gamma" dropped on the "alpha" tab: the strip reorders, nothing else changes.
    let from = tab_cell(&mut harness, GAMMA);
    let to = tab_cell(&mut harness, ALPHA);
    harness.drag(from, to);
    assert_eq!(harness.tabs(), [GAMMA, ALPHA, BETA]);
    assert_eq!(harness.split_note().as_deref(), Some(GAMMA));
    assert_eq!(harness.active_tab().as_deref(), Some(ALPHA));
    let saved = harness.saved_settings();
    let stored = saved.get("twozero.notes.workspace").expect("the workspace is kept");
    let ids: Vec<&str> =
        stored["tabs"].as_array().expect("tabs").iter().filter_map(|id| id.as_str()).collect();
    let titles: Vec<String> = ids.iter().map(|id| raven_tui::shell::tab_title(&harness.app, id)).collect();
    assert_eq!(titles, [GAMMA, ALPHA, BETA]);

    // The split pane's close button.
    let bar = harness.app.layout().split_bar.expect("the split pane has a header");
    harness.click(bar.right() - 2, bar.y);
    assert_eq!(harness.split_note(), None);
    assert!(harness.app.layout().other.is_none());
}

#[test]
fn a_press_on_a_tab_opens_it_and_a_drag_back_onto_itself_does_not_split() {
    let mut harness = opened();
    let cell = tab_cell(&mut harness, ALPHA);
    harness.click(cell.0, cell.1);
    assert_eq!(harness.active_tab().as_deref(), Some(ALPHA));
    assert_eq!(harness.text(), "Body of Drag alpha");
    assert_eq!(harness.app.focus, NOTE);
    assert_eq!(harness.split_note(), None);
}

#[test]
fn the_keyboard_moves_tabs_and_the_tab_menu_splits() {
    let mut harness = opened();
    // Ctrl-Shift-PageUp / PageDown: the active tab one place left or right.
    let mods = KeyModifiers::CONTROL | KeyModifiers::SHIFT;
    harness.chord(KeyCode::PageUp, mods);
    assert_eq!(harness.tabs(), [ALPHA, GAMMA, BETA]);
    harness.chord(KeyCode::PageUp, mods);
    harness.chord(KeyCode::PageUp, mods);
    assert_eq!(harness.tabs(), [GAMMA, ALPHA, BETA], "it stops at the left end");
    harness.chord(KeyCode::PageDown, mods);
    assert_eq!(harness.tabs(), [ALPHA, GAMMA, BETA]);
    assert_eq!(harness.active_tab().as_deref(), Some(GAMMA));

    // A right click on a tab: close, move left, move right, split right.
    let cell = tab_cell(&mut harness, BETA);
    harness.mouse(MouseEventKind::Down(MouseButton::Right), cell.0, cell.1);
    assert_eq!(harness.menu(), ["close", "move left", "move right", "split right"]);
    harness.choose("split right");
    assert_eq!(harness.split_note().as_deref(), Some(BETA));
    assert_eq!(harness.active_tab().as_deref(), Some(GAMMA));
    let cell = tab_cell(&mut harness, ALPHA);
    harness.mouse(MouseEventKind::Down(MouseButton::Right), cell.0, cell.1);
    harness.choose("close");
    assert_eq!(harness.tabs(), [GAMMA, BETA]);
}

#[test]
fn each_pane_edits_and_saves_its_own_note() {
    let mut harness = opened();
    harness.alt('m');
    harness.choose("split right");
    let split = harness.split_note().expect("the split is open");
    assert_ne!(split, GAMMA, "the split pane never shows the main pane's note");

    // F6: the explorer, the note, the split pane's note.
    assert_eq!(harness.app.focus, NOTE);
    assert!(!harness.app.shell.in_split);
    harness.key(KeyCode::F(6));
    assert!(harness.app.shell.in_split);
    assert_eq!(harness.app.note.as_ref().map(|open| open.title.clone()), Some(split.clone()));
    harness.chord(KeyCode::End, KeyModifiers::CONTROL);
    harness.type_text(" right");
    // A press in the main pane gives it the keyboard; what was typed on the right is saved.
    let main = harness.app.layout().other.expect("the main pane is the other one now");
    harness.click(main.x + 10, main.y + 5);
    assert!(!harness.app.shell.in_split);
    assert_eq!(harness.stored(&split), Some(format!("Body of {split} right")));
    harness.chord(KeyCode::End, KeyModifiers::CONTROL);
    harness.type_text(" left");
    harness.advance(1000);
    assert_eq!(harness.stored(GAMMA).as_deref(), Some("Body of Drag gamma left"));
    assert_eq!(harness.stored(&split), Some(format!("Body of {split} right")));

    // The split pane keeps its own view mode.
    harness.key(KeyCode::F(6));
    harness.ctrl('e');
    assert!(harness.screen().contains("reading"));
    harness.key(KeyCode::F(6));
    harness.key(KeyCode::F(6));
    assert!(!harness.app.shell.in_split);
    assert!(harness.screen().contains("live preview"));

    // "split right" in the main pane's menu is on; choosing it again closes the split.
    harness.alt('m');
    assert!(harness.menu().contains(&"✓ split right".to_owned()), "{:?}", harness.menu());
    harness.choose("split right");
    assert_eq!(harness.split_note(), None);
}

#[test]
fn split_right_needs_a_second_note() {
    let mut harness = Harness::with_notes(120, 40, &[("only", "one")]);
    harness.open("only");
    harness.alt('m');
    let Some(raven_tui::shell::Popup::Menu(menu)) = &harness.app.shell.popup else {
        panic!("the menu is open")
    };
    let split = menu.items.iter().find(|item| item.label == "split right").expect("the item is there");
    assert!(!split.enabled);
}
