//! Keys of phase 6: the inline title (E13), following a link (K3), folding (E12) and the cells
//! of a table (E14).

use crossterm::event::KeyCode::{
    Backspace, Delete, Down, End, Enter, Esc, Home, Left, PageDown, PageUp, Right, Tab, Up,
};

use super::Target::Command;
use super::{Binding, Chord, Context::Completion, Context::Editor, Context::Title};

pub const BINDINGS: &[Binding] = &[
    // The desktop's title is an input one clicks into; a terminal needs a key as well (F2 is
    // the settings', Alt-r is refine's): Alt-n, for "name".
    Binding::new(Editor, Chord::char('n').alt(), Command("note.rename")),
    // `inlineTitle.ts`: Enter leaves the field, and leaving it renames.
    Binding::new(Title, Chord::key(Enter), Command("title.commit")).desktop("Enter"),
    Binding::new(Title, Chord::key(Down), Command("title.commit")),
    Binding::new(Title, Chord::key(Tab), Command("title.commit")),
    Binding::new(Title, Chord::key(Esc), Command("title.cancel")),
    Binding::new(Title, Chord::key(Left), Command("title.left")),
    Binding::new(Title, Chord::key(Right), Command("title.right")),
    Binding::new(Title, Chord::key(Home), Command("title.home")),
    Binding::new(Title, Chord::key(End), Command("title.end")),
    Binding::new(Title, Chord::key(Backspace), Command("title.erase")),
    Binding::new(Title, Chord::key(Delete), Command("title.delete")),
    Binding::new(Title, Chord::ctrl('a'), Command("title.select_all")).desktop("⌘A"),
    // CodeMirror's `completionKeymap`, while the `[[` list is open.
    Binding::new(Completion, Chord::key(Down), Command("complete.next")).desktop("↓"),
    Binding::new(Completion, Chord::key(Up), Command("complete.prev")).desktop("↑"),
    Binding::new(Completion, Chord::key(PageDown), Command("complete.page_down")).desktop("PageDown"),
    Binding::new(Completion, Chord::key(PageUp), Command("complete.page_up")).desktop("PageUp"),
    Binding::new(Completion, Chord::key(Enter), Command("complete.accept")).desktop("Enter"),
    Binding::new(Completion, Chord::key(Esc), Command("complete.close")).desktop("Escape"),
];
