//! The key map: ONE table for the whole app (plan §4, decision 3).
//!
//! Desktop chords keep their letters with Ctrl for ⌘. Every key the app answers to is a row in
//! [`bindings`]; nothing else matches on key codes. A phase that adds keys adds a file with its
//! rows next to this one and lists it in [`TABLES`] — it does not write a handler.
//!
//! Terminals differ in what they can send. With the kitty keyboard protocol a chord arrives as
//! written. A legacy terminal folds some chords onto others (Ctrl-I is Tab, Ctrl-Shift-Z is
//! Ctrl-Z, Ctrl-\ arrives as Ctrl-4 …); [`legacy_form`] is that folding, and each row says what
//! it falls back to there ([`Legacy`]). The tests at the bottom walk every row through both
//! kinds of terminal.

mod attach;
mod chord;
mod editor;
mod explorer;
mod global;
mod graph;
mod hnotes;
mod links;
mod preview;
mod refine;
mod settings;
mod workspace;

use crossterm::event::KeyEvent;
use raven_core::editor::Action;

pub use chord::{Chord, legacy_form};

/// Where a row applies. A focused screen names its context; `Global` rows apply everywhere and
/// lose to the focused screen's rows.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum Context {
    Global,
    Explorer,
    Editor,
    /// The find bar of the note pane.
    Find,
    /// The settings screen.
    Settings,
    /// A popup: the quick switcher, the spotlight, a menu, the key overlay.
    Popup,
    /// The refine bar of the note with the keyboard: its rows come before the editor's.
    Refine,
    /// The path prompt of "export pdf…".
    Prompt,
    /// The graph tab's canvas (phase 7).
    Graph,
    /// The graph's settings pane.
    GraphPane,
    /// The note's title field while it is being edited (E13).
    Title,
    /// The `[[` completion list while it is open over the editor (K2); the editor's rows apply
    /// to every key it does not take.
    Completion,
    /// A dialog of attachments (phase 8): a path prompt, rename, the reuse picker.
    Dialog,
    /// The attachment viewer.
    Viewer,
    /// The "attachments" section of the explorer.
    Catalog,
    /// A handwritten note in the main pane (phase 9).
    Hnote,
    /// The handwritten list's search field.
    HnoteSearch,
}

/// What a key does.
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Target {
    /// A command from the registry (`commands::find`), by id.
    Command(&'static str),
    /// An edit or motion, handed to the editor core.
    Edit(Action),
}

/// What a row does on a terminal without the kitty keyboard protocol.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Legacy {
    /// The chord as such a terminal sends it ([`legacy_form`]).
    Auto,
    /// Another chord, because the folded one already means something else.
    Chord(Chord),
    /// Not reachable there; another row gives the same action.
    Unreachable,
}

#[derive(Clone, Debug)]
pub struct Binding {
    pub context: Context,
    pub chord: Chord,
    pub legacy: Legacy,
    pub target: Target,
    /// The desktop shortcut this mirrors, as its menus print it; empty for terminal-only keys.
    pub desktop: &'static str,
}

impl Binding {
    pub const fn new(context: Context, chord: Chord, target: Target) -> Self {
        Self { context, chord, legacy: Legacy::Auto, target, desktop: "" }
    }
    pub const fn legacy(mut self, legacy: Legacy) -> Self {
        self.legacy = legacy;
        self
    }
    pub const fn desktop(mut self, shortcut: &'static str) -> Self {
        self.desktop = shortcut;
        self
    }
}

/// Every file of rows. Order matters only between rows of one context: the first match wins.
const TABLES: &[&[Binding]] = &[
    global::BINDINGS,
    explorer::BINDINGS,
    editor::BINDINGS,
    preview::BINDINGS,
    settings::BINDINGS,
    workspace::BINDINGS,
    refine::BINDINGS,
    graph::BINDINGS,
    links::BINDINGS,
    attach::BINDINGS,
    hnotes::BINDINGS,
];

pub fn bindings() -> impl Iterator<Item = &'static Binding> {
    TABLES.iter().flat_map(|table| table.iter())
}

/// The row a key press selects, trying `contexts` in order (the focused screen first, then
/// `Global`). An exact chord wins over a legacy folding, so a terminal that can tell
/// Ctrl-Shift-Z from Ctrl-Z always gets the right one.
pub fn resolve(contexts: &[Context], key: KeyEvent) -> Option<&'static Binding> {
    let chord = Chord::from_event(key);
    contexts.iter().find_map(|context| {
        let rows = || bindings().filter(move |row| row.context == *context);
        rows()
            .find(|row| row.chord == chord || row.legacy == Legacy::Chord(chord))
            .or_else(|| rows().find(|row| row.legacy == Legacy::Auto && legacy_form(row.chord) == chord))
    })
}

#[cfg(test)]
mod tests {
    use std::collections::HashSet;

    use crossterm::event::{KeyCode, KeyModifiers};

    use super::*;
    use crate::commands;

    const CONTEXTS: [Context; 17] = [
        Context::Global,
        Context::Explorer,
        Context::Editor,
        Context::Find,
        Context::Settings,
        Context::Popup,
        Context::Refine,
        Context::Prompt,
        Context::Graph,
        Context::GraphPane,
        Context::Title,
        Context::Completion,
        Context::Dialog,
        Context::Viewer,
        Context::Catalog,
        Context::Hnote,
        Context::HnoteSearch,
    ];

    fn stack(context: Context) -> Vec<Context> {
        if context == Context::Global { vec![Context::Global] } else { vec![context, Context::Global] }
    }

    /// The row a focused screen ends up with for a chord, as the app asks.
    fn target(context: Context, chord: Chord) -> Option<&'static Target> {
        resolve(&stack(context), chord.to_event()).map(|row| &row.target)
    }

    #[test]
    fn a_kitty_protocol_terminal_reaches_every_row_with_the_chord_as_written() {
        for row in bindings() {
            assert_eq!(
                target(row.context, row.chord),
                Some(&row.target),
                "{:?} in {:?}",
                row.chord,
                row.context
            );
        }
    }

    #[test]
    fn a_legacy_terminal_reaches_every_row_or_the_row_says_what_replaces_it() {
        for row in bindings() {
            let sent = match row.legacy {
                Legacy::Auto => legacy_form(row.chord),
                Legacy::Chord(chord) => {
                    assert_eq!(
                        legacy_form(chord),
                        chord,
                        "{chord:?} is itself not sendable by a legacy terminal"
                    );
                    chord
                }
                Legacy::Unreachable => {
                    let twin = bindings().any(|other| {
                        other.context == row.context
                            && other.target == row.target
                            && other.legacy != Legacy::Unreachable
                    });
                    assert!(
                        twin,
                        "{:?} in {:?} has no row a legacy terminal can reach",
                        row.chord, row.context
                    );
                    continue;
                }
            };
            assert_eq!(
                target(row.context, sent),
                Some(&row.target),
                "{:?} in {:?} arrives as {sent:?} on a legacy terminal and does something else",
                row.chord,
                row.context
            );
        }
    }

    #[test]
    fn no_chord_is_listed_twice_in_a_context() {
        for context in CONTEXTS {
            let mut seen = HashSet::new();
            for row in bindings().filter(|row| row.context == context) {
                assert!(seen.insert(row.chord), "{:?} is bound twice in {context:?}", row.chord);
            }
        }
    }

    #[test]
    fn every_command_a_row_names_is_registered() {
        for row in bindings() {
            if let Target::Command(id) = row.target {
                assert!(commands::find(id).is_some(), "{:?} names the unknown command {id:?}", row.chord);
            }
        }
    }

    #[test]
    fn the_desktop_shortcuts_keep_their_letters_with_ctrl() {
        // Plan §4 "Key map": the rows this phase owns.
        for (desktop, chord, context, command) in [
            ("⌘Q", Chord::ctrl('q'), Context::Global, "app.quit"),
            ("⌘N", Chord::ctrl('n'), Context::Global, "note.new"),
            ("⌘\\", Chord::ctrl('\\'), Context::Global, "explorer.toggle"),
        ] {
            let row = resolve(&stack(context), chord.to_event()).expect("bound");
            assert_eq!(row.target, Target::Command(command));
            assert_eq!(row.desktop, desktop);
        }
        for (chord, action) in [
            (Chord::ctrl('a'), Action::SelectAll),
            (Chord::ctrl('z'), Action::Undo),
            (Chord::ctrl('y'), Action::Redo),
            (Chord::ctrl('z').shift(), Action::Redo),
            (Chord::key(KeyCode::Tab), Action::Indent),
            (Chord::key(KeyCode::BackTab), Action::Outdent),
        ] {
            assert_eq!(target(Context::Editor, chord), Some(&Target::Edit(action)), "{chord:?}");
        }
    }

    #[test]
    fn the_emacs_meanings_of_ctrl_keys_are_not_used() {
        // Decision 3: Ctrl-A selects the note; it does not go to the start of the line.
        assert_eq!(target(Context::Editor, Chord::ctrl('a')), Some(&Target::Edit(Action::SelectAll)));
        // The desktop's meanings win over end-of-line, kill-line, forward and back a character.
        use raven_core::editor::Format;
        for (key, target_of) in [
            ('e', Target::Command("note.toggle_reading")),
            ('k', Target::Edit(Action::Format(Format::Link))),
            ('f', Target::Command("editor.find")),
            ('b', Target::Edit(Action::Format(Format::Bold))),
            ('l', Target::Edit(Action::ToggleTask)),
        ] {
            assert_eq!(target(Context::Editor, Chord::ctrl(key)), Some(&target_of), "Ctrl-{key}");
        }
        // Phase 5: ⌘W closes the tab and ⌘O opens the quick switcher, from the editor too.
        for (key, command) in [('w', "tab.close"), ('o', "switcher.open")] {
            assert_eq!(
                target(Context::Editor, Chord::ctrl(key)),
                Some(&Target::Command(command)),
                "Ctrl-{key}"
            );
        }
        // ⌘K is the spotlight everywhere but in the editor, where it stays "link".
        assert_eq!(target(Context::Explorer, Chord::ctrl('k')), Some(&Target::Command("spotlight.toggle")));
    }

    #[test]
    fn what_terminals_actually_send_is_understood() {
        // Legacy terminals send Ctrl-\ as 0x1C, which crossterm reports as Ctrl-4.
        let ctrl_4 = KeyEvent::new(KeyCode::Char('4'), KeyModifiers::CONTROL);
        assert_eq!(
            resolve(&[Context::Global], ctrl_4).map(|row| &row.target),
            Some(&Target::Command("explorer.toggle"))
        );
        // Shift-Tab arrives as BackTab with the shift flag set.
        let back_tab = KeyEvent::new(KeyCode::BackTab, KeyModifiers::SHIFT);
        assert_eq!(
            resolve(&stack(Context::Editor), back_tab).map(|row| &row.target),
            Some(&Target::Edit(Action::Outdent))
        );
        // The kitty protocol reports Ctrl-Shift-Z with an upper-case letter.
        let redo = KeyEvent::new(KeyCode::Char('Z'), KeyModifiers::CONTROL | KeyModifiers::SHIFT);
        assert_eq!(
            resolve(&stack(Context::Editor), redo).map(|row| &row.target),
            Some(&Target::Edit(Action::Redo))
        );
        // A plain letter is text, not a chord, whatever the shift state.
        let letter = KeyEvent::new(KeyCode::Char('Q'), KeyModifiers::SHIFT);
        assert!(resolve(&stack(Context::Editor), letter).is_none());
    }
}
