//! The key map: ONE table for the whole app (plan §4, decision 3; v2 §1.2–§1.6).
//!
//! Every key the app answers to is a row in [`bindings`]; nothing else matches on key codes. A
//! phase that adds keys adds a file with its rows next to this one and lists it in [`TABLES`] —
//! it does not write a handler. A row has a [`Context`] (the page or field that has the
//! keyboard), a [`Mode`] (v2 V3: the list page is vim's normal mode; the editor stays modeless
//! until V5 brings the vim engine) and, for two-key sequences such as `gg` / `dd` / `ZZ`, the key
//! typed before it ([`Binding::after`]). Counts (`5j`) are read by the app before the table is
//! asked (`App::on_key`).
//!
//! Terminals differ in what they can send. With the kitty keyboard protocol a chord arrives as
//! written. A legacy terminal (Apple Terminal) folds some chords onto others (Ctrl-I is Tab,
//! Ctrl-Shift-Z is Ctrl-Z, Ctrl-\ arrives as Ctrl-4 …); [`legacy_form`] is that folding, and each
//! row says what it falls back to there ([`Legacy`]). The tests at the bottom walk every row
//! through both kinds of terminal.

mod attach;
mod chord;
mod editor;
mod global;
mod graph;
mod hnotes;
mod links;
mod list;
mod preview;
mod refine;

use crossterm::event::KeyEvent;
use raven_core::editor::Action;

pub use chord::{Chord, legacy_form};

/// Where a row applies. A focused screen names its context; `Global` rows apply everywhere and
/// lose to the focused screen's rows.
#[derive(Clone, Copy, Debug, PartialEq, Eq, Hash)]
pub enum Context {
    Global,
    /// The list page (v2 §1.2): notes, hnotes, trash.
    List,
    /// The editor page: the vim editor (V5). Its rows are what the page answers before the
    /// engine (`vim_editor`).
    Editor,
    /// The find bar of the note pane.
    Find,
    /// A popup over the page: ⌥Space search, the page's keys (`?`).
    Popup,
    /// The command row while `:` or `/` is being typed.
    CommandRow,
    /// The refine bar of the note with the keyboard: its rows come before the editor's.
    Refine,
    /// The path prompt of "export pdf…".
    Prompt,
    /// The graph page's canvas.
    Graph,
    /// The note's title field while it is being edited (E13).
    Title,
    /// The `[[` completion list while it is open over the editor (K2); the editor's rows apply
    /// to every key it does not take.
    Completion,
    /// A dialog of attachments (phase 8): a path prompt, rename, the reuse picker.
    Dialog,
    /// The attachment viewer page.
    Viewer,
    /// The hnote viewer page (the pages of a handwritten note).
    Hnote,
}

/// The vim mode a row belongs to. `Any` rows apply whatever the mode (popups, the command row).
/// The list page is always in `Normal`; the editor page in the engine's mode.
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Hash)]
pub enum Mode {
    #[default]
    Any,
    Normal,
    Insert,
    Visual,
}

impl Mode {
    /// The name the status row shows.
    pub const fn label(self) -> &'static str {
        match self {
            Mode::Insert => "INSERT",
            Mode::Any => "NORMAL",
            Mode::Normal => "NORMAL",
            Mode::Visual => "VISUAL",
        }
    }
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
    pub mode: Mode,
    /// The key typed just before this one (`g` of `gg`); `None` for a single key.
    pub after: Option<Chord>,
    pub chord: Chord,
    pub legacy: Legacy,
    pub target: Target,
    /// The desktop shortcut this mirrors, as its menus print it; empty for terminal-only keys.
    pub desktop: &'static str,
}

impl Binding {
    pub const fn new(context: Context, chord: Chord, target: Target) -> Self {
        Self { context, mode: Mode::Any, after: None, chord, legacy: Legacy::Auto, target, desktop: "" }
    }
    /// A row of vim's normal mode.
    pub const fn normal(context: Context, chord: Chord, target: Target) -> Self {
        let mut row = Self::new(context, chord, target);
        row.mode = Mode::Normal;
        row
    }
    /// The second key of a two-key sequence: `first` then this row's chord.
    /// The row applies in `mode` only.
    pub const fn mode(mut self, mode: Mode) -> Self {
        self.mode = mode;
        self
    }
    pub const fn after(mut self, first: Chord) -> Self {
        self.after = Some(first);
        self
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
    list::BINDINGS,
    editor::BINDINGS,
    preview::BINDINGS,
    refine::BINDINGS,
    graph::BINDINGS,
    links::BINDINGS,
    attach::BINDINGS,
    hnotes::BINDINGS,
];

pub fn bindings() -> impl Iterator<Item = &'static Binding> {
    TABLES.iter().flat_map(|table| table.iter())
}

/// What a key press selects.
#[derive(Clone, Copy, Debug)]
pub enum Resolved {
    Row(&'static Binding),
    /// The first key of a sequence: wait for the next one.
    Pending(Chord),
    None,
}

fn matches(row: &Binding, chord: Chord) -> bool {
    row.chord == chord || row.legacy == Legacy::Chord(chord)
}

fn in_mode(row: &Binding, mode: Mode) -> bool {
    row.mode == Mode::Any || row.mode == mode
}

/// The row a key press selects in `mode`, trying `contexts` in order (the focused screen first,
/// then `Global`), after the first key of a sequence when `pending` holds one. An exact chord
/// wins over a legacy folding, so a terminal that can tell Ctrl-Shift-Z from Ctrl-Z always gets
/// the right one.
pub fn resolve_in(contexts: &[Context], mode: Mode, pending: Option<Chord>, key: KeyEvent) -> Resolved {
    let chord = Chord::from_event(key);
    for context in contexts {
        let rows = || {
            bindings()
                .filter(move |row| row.context == *context && row.after == pending && in_mode(row, mode))
        };
        let found = rows()
            .find(|row| matches(row, chord))
            .or_else(|| rows().find(|row| row.legacy == Legacy::Auto && legacy_form(row.chord) == chord));
        if let Some(row) = found {
            return Resolved::Row(row);
        }
        let starts = pending.is_none()
            && bindings()
                .any(|row| row.context == *context && row.after == Some(chord) && in_mode(row, mode));
        if starts {
            return Resolved::Pending(chord);
        }
    }
    Resolved::None
}

/// The single-key row a key press selects, in any mode (the v1 contexts, tests).
pub fn resolve(contexts: &[Context], key: KeyEvent) -> Option<&'static Binding> {
    let chord = Chord::from_event(key);
    contexts.iter().find_map(|context| {
        let rows = || bindings().filter(move |row| row.context == *context && row.after.is_none());
        rows()
            .find(|row| matches(row, chord))
            .or_else(|| rows().find(|row| row.legacy == Legacy::Auto && legacy_form(row.chord) == chord))
    })
}

#[cfg(test)]
mod tests {
    use std::collections::HashSet;

    use crossterm::event::{KeyCode, KeyModifiers};

    use super::*;
    use crate::commands;

    const CONTEXTS: [Context; 14] = [
        Context::Global,
        Context::List,
        Context::Editor,
        Context::Find,
        Context::Popup,
        Context::CommandRow,
        Context::Refine,
        Context::Prompt,
        Context::Graph,
        Context::Title,
        Context::Completion,
        Context::Dialog,
        Context::Viewer,
        Context::Hnote,
    ];

    fn stack(context: Context) -> Vec<Context> {
        if context == Context::Global { vec![Context::Global] } else { vec![context, Context::Global] }
    }

    /// The mode a row is reached in.
    fn mode_of(row: &Binding) -> Mode {
        if row.mode == Mode::Any { Mode::Normal } else { row.mode }
    }

    /// What a focused screen ends up with for `first` (if any) then `chord`, as the app asks.
    fn target_seq(
        context: Context,
        mode: Mode,
        first: Option<Chord>,
        chord: Chord,
    ) -> Option<&'static Target> {
        let pending = match first {
            Some(first) => match resolve_in(&stack(context), mode, None, first.to_event()) {
                Resolved::Pending(chord) => Some(chord),
                _ => return None,
            },
            None => None,
        };
        match resolve_in(&stack(context), mode, pending, chord.to_event()) {
            Resolved::Row(row) => Some(&row.target),
            _ => None,
        }
    }

    fn target(context: Context, chord: Chord) -> Option<&'static Target> {
        target_seq(context, Mode::Normal, None, chord)
    }

    #[test]
    fn a_kitty_protocol_terminal_reaches_every_row_with_the_chord_as_written() {
        for row in bindings() {
            assert_eq!(
                target_seq(row.context, mode_of(row), row.after, row.chord),
                Some(&row.target),
                "{:?} then {:?} in {:?}",
                row.after,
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
            let first = row.after.map(legacy_form);
            assert_eq!(
                target_seq(row.context, mode_of(row), first, sent),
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
                assert!(
                    seen.insert((row.after, row.chord, row.mode)),
                    "{:?} then {:?} is bound twice in {context:?}",
                    row.after,
                    row.chord
                );
            }
        }
    }

    #[test]
    fn a_sequence_never_starts_with_a_key_that_is_bound_alone() {
        for row in bindings() {
            let Some(first) = row.after else { continue };
            // In a mode the sequence is typed in (a visual-mode `y` beside normal mode's `yy` is fine).
            let shares_mode =
                |other: &Binding| other.mode == Mode::Any || row.mode == Mode::Any || other.mode == row.mode;
            let alone = bindings().any(|other| {
                other.context == row.context
                    && other.after.is_none()
                    && other.chord == first
                    && shares_mode(other)
            });
            assert!(!alone, "{first:?} starts a sequence in {:?} but is bound on its own", row.context);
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
    fn the_editor_is_vim_with_the_desktop_chords_in_insert_and_visual_mode() {
        use raven_core::editor::Format;
        let editor = |mode: Mode, chord: Chord| target_seq(Context::Editor, mode, None, chord);
        // Insert mode keeps the desktop's formatting chords and the task box (v2 §1.3).
        for (key, action) in [
            ('b', Action::Format(Format::Bold)),
            ('k', Action::Format(Format::Link)),
            ('/', Action::Format(Format::Comment)),
            ('l', Action::ToggleTask),
        ] {
            assert_eq!(
                editor(Mode::Insert, Chord::ctrl(key)),
                Some(&Target::Edit(action.clone())),
                "Ctrl-{key}"
            );
        }
        // Visual mode wraps the selection with them.
        assert_eq!(editor(Mode::Visual, Chord::ctrl('b')), Some(&Target::Edit(Action::Format(Format::Bold))));
        // Undo / redo: Ctrl-R (Normal) and Ctrl-Y (Insert) everywhere, Ctrl-Shift-Z with kitty;
        // `u` and Ctrl-Z are the engine's, so no row takes them.
        assert_eq!(editor(Mode::Normal, Chord::ctrl('r')), Some(&Target::Command("editor.redo")));
        assert_eq!(editor(Mode::Insert, Chord::ctrl('y')), Some(&Target::Command("editor.redo")));
        assert_eq!(editor(Mode::Normal, Chord::ctrl('z').shift()), Some(&Target::Command("editor.redo")));
        assert_eq!(editor(Mode::Normal, Chord::ctrl('z')), None);
        assert_eq!(editor(Mode::Normal, Chord::char('u')), None);
        // Ctrl-R in Insert mode is vim's register insert, Ctrl-B in Normal mode a page up.
        assert_eq!(editor(Mode::Insert, Chord::ctrl('r')), None);
        assert_eq!(editor(Mode::Normal, Chord::ctrl('b')), None);
        // The modeless editor's way out and command row went with it.
        assert_eq!(editor(Mode::Normal, Chord::key(KeyCode::Esc)), None);
        assert_eq!(editor(Mode::Normal, Chord::char('x').alt()), None);
        // v2 §6: the desktop's workspace chords are gone with the tabs.
        for key in ['q', 'n', 'w', 'o', 'e', '\\', 'j', 'k'] {
            assert!(
                target(Context::List, Chord::ctrl(key)).is_none(),
                "Ctrl-{key} still does something on the list"
            );
        }
    }

    #[test]
    fn option_space_is_search_on_every_page_in_both_encodings() {
        // ESC SP: Option as Meta (the owner's Apple Terminal profile), and every kitty terminal.
        let meta = KeyEvent::new(KeyCode::Char(' '), KeyModifiers::ALT);
        // U+00A0: what Apple Terminal sends for ⌥Space with "Use Option as Meta key" off.
        let nbsp = KeyEvent::new(KeyCode::Char('\u{a0}'), KeyModifiers::NONE);
        for context in [Context::List, Context::Editor, Context::Graph, Context::Hnote, Context::Viewer] {
            for key in [meta, nbsp] {
                let Resolved::Row(row) = resolve_in(&stack(context), Mode::Normal, None, key) else {
                    panic!("{key:?} does nothing in {context:?}");
                };
                assert_eq!(row.target, Target::Command("search.open"), "{key:?} in {context:?}");
            }
        }
    }

    #[test]
    fn what_terminals_actually_send_is_understood() {
        // Shift-Tab arrives as BackTab with the shift flag set (the list's `Tab` is not it).
        let back_tab = KeyEvent::new(KeyCode::BackTab, KeyModifiers::SHIFT);
        assert_eq!(Chord::from_event(back_tab), Chord::key(KeyCode::BackTab));
        // The kitty protocol reports Ctrl-Shift-Z with an upper-case letter: redo.
        let redo = KeyEvent::new(KeyCode::Char('Z'), KeyModifiers::CONTROL | KeyModifiers::SHIFT);
        assert!(matches!(
            resolve_in(&stack(Context::Editor), Mode::Insert, None, redo),
            Resolved::Row(row) if row.target == Target::Command("editor.redo")
        ));
        // A capital letter is the engine's in the editor (`R` refine, `Q` back), not a row.
        let letter = KeyEvent::new(KeyCode::Char('Q'), KeyModifiers::SHIFT);
        assert!(matches!(resolve_in(&stack(Context::Editor), Mode::Normal, None, letter), Resolved::None));
        // On the list a capital is a command: `G`, with the shift flag a kitty terminal sets.
        let last = KeyEvent::new(KeyCode::Char('G'), KeyModifiers::SHIFT);
        assert!(matches!(
            resolve_in(&stack(Context::List), Mode::Normal, None, last),
            Resolved::Row(row) if row.target == Target::Command("list.last")
        ));
        // `g` waits for the next key; `gg` is the first row; `gx` is nothing.
        let g = Chord::char('g').to_event();
        assert!(matches!(resolve_in(&stack(Context::List), Mode::Normal, None, g), Resolved::Pending(_)));
        assert!(matches!(
            resolve_in(&stack(Context::List), Mode::Normal, Some(Chord::char('g')), g),
            Resolved::Row(row) if row.target == Target::Command("list.first")
        ));
        let x = Chord::char('x').to_event();
        assert!(matches!(
            resolve_in(&stack(Context::List), Mode::Normal, Some(Chord::char('g')), x),
            Resolved::None
        ));
    }
}
