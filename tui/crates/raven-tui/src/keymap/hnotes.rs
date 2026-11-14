//! Keys of phase 9: a handwritten note in the main pane and the handwritten list's search
//! field. The list itself answers to the explorer's keys (`commands/explorer.rs` hands them to
//! `hnotes::list` while the handwritten view is shown). The desktop's pane is pointer-only;
//! these letters are free in their contexts.

use crossterm::event::KeyCode::{BackTab, Backspace, Down, End, Enter, Esc, Home, PageDown, PageUp, Tab, Up};

use super::Context::{Hnote, HnoteSearch};
use super::Target::Command;
use super::{Binding, Chord};

const fn key(code: crossterm::event::KeyCode) -> Chord {
    Chord::key(code)
}

pub const BINDINGS: &[Binding] = &[
    Binding::new(Hnote, key(Down), Command("hnote.scroll_down")),
    Binding::new(Hnote, Chord::char('j'), Command("hnote.scroll_down")),
    Binding::new(Hnote, key(Up), Command("hnote.scroll_up")),
    Binding::new(Hnote, Chord::char('k'), Command("hnote.scroll_up")),
    Binding::new(Hnote, key(PageDown), Command("hnote.next_page")),
    Binding::new(Hnote, key(PageUp), Command("hnote.previous_page")),
    Binding::new(Hnote, key(Home), Command("hnote.first_page")),
    Binding::new(Hnote, key(End), Command("hnote.last_page")),
    Binding::new(Hnote, Chord::char('l'), Command("hnote.link")),
    Binding::new(Hnote, key(Enter), Command("hnote.view")),
    Binding::new(Hnote, Chord::char('p'), Command("hnote.view")),
    Binding::new(Hnote, Chord::char('o'), Command("hnote.open")),
    Binding::new(Hnote, Chord::char('r'), Command("hnote.retry")),
    Binding::new(Hnote, key(Esc), Command("hnote.leave")),
    Binding::new(HnoteSearch, key(Esc), Command("hnotes.leave_search")),
    Binding::new(HnoteSearch, key(Enter), Command("hnotes.leave_search")),
    Binding::new(HnoteSearch, key(Down), Command("hnotes.leave_search")),
    Binding::new(HnoteSearch, key(Backspace), Command("hnotes.erase")),
    Binding::new(HnoteSearch, key(Tab), Command("explorer.next_section")),
    Binding::new(HnoteSearch, key(BackTab), Command("explorer.previous_section")),
];

#[cfg(test)]
mod tests {
    use super::*;
    use crate::keymap::{Context, Target, resolve};

    fn command(context: Context, chord: Chord) -> Option<&'static str> {
        match resolve(&[context, Context::Global], chord.to_event()).map(|row| &row.target) {
            Some(Target::Command(id)) => Some(id),
            _ => None,
        }
    }

    #[test]
    fn the_pane_and_the_field_have_their_keys_and_leave_the_global_ones_alone() {
        assert_eq!(command(Context::Hnote, Chord::char('l')), Some("hnote.link"));
        assert_eq!(command(Context::Hnote, key(Enter)), Some("hnote.view"));
        assert_eq!(command(Context::HnoteSearch, key(Backspace)), Some("hnotes.erase"));
        // Typing in the field is text: no letter is a key there.
        assert_eq!(command(Context::HnoteSearch, Chord::char('s')), None);
        // The workspace's chords still work from the pane (Ctrl-J hides the explorer, as ⌘J).
        assert_eq!(command(Context::Hnote, Chord::ctrl('j')), Some("explorer.toggle"));
        assert_eq!(command(Context::Hnote, Chord::ctrl('k')), Some("spotlight.toggle"));
    }
}
