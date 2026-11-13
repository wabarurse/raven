//! Keys of phase 8: attachments and images. On the desktop these are menu items, clicks, a
//! drag handle and native dialogs; a terminal needs keys. The note menu (Alt-m) lists
//! "attach files…" and "reuse attachment…" too.

use crossterm::event::KeyCode::{Backspace, Down, Enter, Esc, Left, PageDown, PageUp, Right, Tab, Up};

use super::Context::{Catalog, Dialog, Editor, Explorer, Viewer};
use super::Target::Command;
use super::{Binding, Chord};

const fn key(code: crossterm::event::KeyCode) -> Chord {
    Chord::key(code)
}

pub const BINDINGS: &[Binding] = &[
    // In the note (M1, M2, M6, M7).
    Binding::new(Editor, Chord::char('a').alt(), Command("note.attach")),
    Binding::new(Editor, Chord::char('v').alt(), Command("note.paste_image")),
    Binding::new(Editor, Chord::char('o').alt(), Command("attachment.open")),
    Binding::new(Editor, Chord::char('c').alt(), Command("attachment.copy_image")),
    // M6: the desktop drags a handle; here the embed under the caret steps wider or narrower.
    Binding::new(Editor, Chord::char('+').alt(), Command("attachment.wider")),
    Binding::new(Editor, Chord::char('=').alt(), Command("attachment.wider")),
    Binding::new(Editor, Chord::char('-').alt(), Command("attachment.narrower")),
    Binding::new(Editor, key(PageDown).alt(), Command("attachment.next_page")),
    Binding::new(Editor, key(PageUp).alt(), Command("attachment.previous_page")),
    // The catalog (M4).
    Binding::new(Explorer, Chord::char('a'), Command("catalog.focus")),
    Binding::new(Catalog, key(Up), Command("catalog.up")),
    Binding::new(Catalog, key(Down), Command("catalog.down")),
    Binding::new(Catalog, key(Enter), Command("catalog.open")),
    Binding::new(Catalog, key(Esc), Command("catalog.leave")),
    Binding::new(Catalog, Chord::char('a'), Command("catalog.leave")),
    Binding::new(Catalog, Chord::char(' '), Command("catalog.toggle")),
    Binding::new(Catalog, Chord::char('m'), Command("catalog.actions")),
    Binding::new(Catalog, Chord::char('r'), Command("catalog.rename")),
    Binding::new(Catalog, Chord::char('s'), Command("catalog.save")),
    // The dialogs: path prompts, rename, the reuse picker, a row's actions, find in pdf.
    Binding::new(Dialog, key(Enter), Command("dialog.accept")),
    Binding::new(Dialog, key(Esc), Command("dialog.cancel")),
    Binding::new(Dialog, key(Up), Command("dialog.up")),
    Binding::new(Dialog, key(Down), Command("dialog.down")),
    Binding::new(Dialog, key(Backspace), Command("dialog.erase")),
    Binding::new(Dialog, key(Tab), Command("dialog.complete")),
    // The viewer (M7, M8, M9).
    Binding::new(Viewer, key(Esc), Command("viewer.close")).desktop("Esc"),
    Binding::new(Viewer, key(Left), Command("viewer.left")),
    Binding::new(Viewer, key(Right), Command("viewer.right")),
    Binding::new(Viewer, key(Up), Command("viewer.up")),
    Binding::new(Viewer, key(Down), Command("viewer.down")),
    Binding::new(Viewer, Chord::char('k'), Command("viewer.up")),
    Binding::new(Viewer, Chord::char('j'), Command("viewer.down")),
    Binding::new(Viewer, key(PageDown), Command("viewer.next_page")),
    Binding::new(Viewer, key(PageUp), Command("viewer.previous_page")),
    Binding::new(Viewer, Chord::char('n'), Command("viewer.next_page")),
    Binding::new(Viewer, Chord::char('p'), Command("viewer.previous_page")),
    Binding::new(Viewer, Chord::char('+'), Command("viewer.zoom_in")),
    Binding::new(Viewer, Chord::char('='), Command("viewer.zoom_in")),
    Binding::new(Viewer, Chord::char('-'), Command("viewer.zoom_out")),
    Binding::new(Viewer, Chord::char('0'), Command("viewer.zoom_reset")),
    Binding::new(Viewer, Chord::char('v'), Command("viewer.select")),
    Binding::new(Viewer, Chord::char('/'), Command("viewer.find")),
    Binding::new(Viewer, Chord::ctrl('f'), Command("viewer.find")).desktop("⌘F"),
    Binding::new(Viewer, Chord::char('t'), Command("viewer.outline")),
    Binding::new(Viewer, key(Enter), Command("viewer.accept")),
    Binding::new(Viewer, Chord::char('y'), Command("viewer.copy_link")),
    Binding::new(Viewer, Chord::char('q'), Command("viewer.copy_quote")),
    Binding::new(Viewer, Chord::char('o'), Command("viewer.open")),
    Binding::new(Viewer, Chord::char('s'), Command("viewer.save")),
    Binding::new(Viewer, Chord::char('c'), Command("viewer.copy_image")),
    Binding::new(Viewer, Chord::char('r'), Command("viewer.retry")),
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
    fn the_embed_under_the_caret_has_its_keys() {
        // Plan M6: Alt-+ and Alt-- resize the embed.
        assert_eq!(command(Context::Editor, Chord::char('+').alt()), Some("attachment.wider"));
        assert_eq!(command(Context::Editor, Chord::char('-').alt()), Some("attachment.narrower"));
        assert_eq!(command(Context::Editor, Chord::char('o').alt()), Some("attachment.open"));
        assert_eq!(command(Context::Editor, Chord::char('a').alt()), Some("note.attach"));
    }

    #[test]
    fn the_viewer_has_the_plans_letters() {
        // Plan M7: `c` copies the image, `o` opens it in the system viewer; Esc closes.
        assert_eq!(command(Context::Viewer, Chord::char('c')), Some("viewer.copy_image"));
        assert_eq!(command(Context::Viewer, Chord::char('o')), Some("viewer.open"));
        assert_eq!(command(Context::Viewer, key(Esc)), Some("viewer.close"));
        // A letter typed into a dialog's field is text, not the viewer's command.
        assert_eq!(command(Context::Dialog, Chord::char('c')), None);
        assert_eq!(command(Context::Dialog, key(Enter)), Some("dialog.accept"));
    }
}
