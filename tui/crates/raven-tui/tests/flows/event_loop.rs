//! The loop's contract: frames only when something changed, resize at any size, and leaving
//! saves first.

use crossterm::event::{KeyCode, KeyEvent, KeyEventKind, KeyModifiers, MouseEventKind};
use raven_tui::{Command, Event, StoreRequest};

use crate::support::Harness;

#[test]
fn nothing_is_drawn_while_nothing_changes() {
    let mut harness = Harness::with_notes(120, 40, &[("a", "body")]);
    harness.settle();
    assert_eq!(harness.frames, 1, "the first frame");

    // Events that change nothing ask for no frame.
    harness.event(Event::Tick);
    harness.mouse(MouseEventKind::Moved, 30, 10);
    let mut release = KeyEvent::new(KeyCode::Char('x'), KeyModifiers::NONE);
    release.kind = KeyEventKind::Release;
    harness.event(Event::Key(release));
    harness.chord(KeyCode::F(9), KeyModifiers::NONE);
    harness.settle();
    assert_eq!(harness.frames, 1);
    assert_eq!(harness.app.next_deadline(), None, "idle: no timer, so the loop sleeps until an event");

    harness.key(KeyCode::Enter);
    harness.settle();
    assert_eq!(harness.frames, 2);
    harness.settle();
    assert_eq!(harness.frames, 2);
}

#[test]
fn an_unhandled_event_does_not_swallow_a_frame_that_is_owed() {
    let mut harness = Harness::with_notes(120, 40, &[("a", "body")]);
    harness.settle();
    harness.key(KeyCode::Enter);
    // Something changed, then an event that changes nothing arrives before the frame.
    harness.event(Event::Tick);
    assert!(harness.app.needs_draw());
}

#[test]
fn the_terminal_can_be_any_size() {
    let mut harness = Harness::with_notes(120, 40, &[("a", "some text that wraps at small widths")]);
    harness.open("a");
    for (width, height) in [(1, 1), (2, 3), (5, 2), (20, 1), (47, 10), (48, 10), (300, 100), (0, 0)] {
        harness.resize(width, height);
        if width > 0 && height > 0 {
            harness.screen();
        }
        harness.type_text("x");
        harness.click(0, 0);
    }
    harness.resize(120, 40);
    assert!(harness.screen().contains("live preview"));
}

#[test]
fn a_signal_saves_and_then_leaves() {
    let mut harness = Harness::new(120, 40);
    harness.new_note();
    harness.type_text("unsaved");
    let commands = harness.app.update(Event::Terminate, 5);
    // The text is saved (and its undo file, v2 V5), then where the note was left (W10, phase
    // 5), and leaving comes last.
    assert!(
        matches!(
            commands.as_slice(),
            [
                Command::Store(StoreRequest::Save { content, .. }),
                Command::Store(StoreRequest::SaveUndo { .. }),
                Command::SaveSetting { key, .. },
                Command::Quit
            ]
                if &**content == "unsaved" && *key == "twozero.notes.positions"
        ),
        "{commands:?}"
    );
}

#[test]
fn update_does_no_io() {
    // The app is given no store, clipboard or terminal: everything it wants done comes back as
    // a command, and it gets on with nothing but the events it is handed.
    let mut app = raven_tui::App::new(raven_tui::theme::Theme::truecolor(), (80, 24));
    assert_eq!(app.init(), [Command::Store(StoreRequest::Load)]);
    let commands = app.update(Event::Key(KeyEvent::new(KeyCode::Char('A'), KeyModifiers::SHIFT)), 1);
    assert_eq!(commands, [Command::Store(StoreRequest::Create)]);
    assert!(app.note.is_none(), "the note opens when the store says it exists");
}
