//! Keys of phase 8 and v2 V6: attachments, images and the attachment viewer page (§1.5). On the desktop these are menu items, clicks, a
//! drag handle and native dialogs; a terminal needs keys. (The attachments section of the list
//! went with the explorer, v2 V3; attachments live in their notes.)

use crossterm::event::KeyCode::{Backspace, Down, Enter, Esc, Left, PageDown, PageUp, Right, Tab, Up};

use super::Context::{Dialog, Editor, Viewer};
use super::Mode;
use super::Target::Command;
use super::{Binding, Chord};

const fn key(code: crossterm::event::KeyCode) -> Chord {
    Chord::key(code)
}

/// A row of vim's visual mode (the lines selected in a PDF's text layer).
const fn visual(mut row: Binding) -> Binding {
    row.mode = Mode::Visual;
    row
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
    // The dialogs: path prompts, rename, the reuse picker, a row's actions, find in pdf.
    Binding::new(Dialog, key(Enter), Command("dialog.accept")),
    Binding::new(Dialog, key(Esc), Command("dialog.cancel")),
    Binding::new(Dialog, key(Up), Command("dialog.up")),
    Binding::new(Dialog, key(Down), Command("dialog.down")),
    Binding::new(Dialog, key(Backspace), Command("dialog.erase")),
    Binding::new(Dialog, key(Tab), Command("dialog.complete")),
    // The attachment viewer page (v2 §1.5, V6). No insert mode; `y` alone copies the link of
    // the lines selected in a PDF's text layer (`App::mode` is Visual then), `yy` otherwise.
    Binding::new(Viewer, key(Esc), Command("viewer.close")).desktop("Esc"),
    Binding::new(Viewer, Chord::char('q'), Command("viewer.close")),
    // The command row (`:q` goes back, `:qa` quits), as on every page.
    Binding::new(Viewer, Chord::char(':'), Command("row.command")),
    Binding::new(Viewer, Chord::char('?'), Command("help.open")),
    Binding::new(Viewer, Chord::char('j'), Command("viewer.down")),
    Binding::new(Viewer, Chord::char('k'), Command("viewer.up")),
    Binding::new(Viewer, Chord::char('h'), Command("viewer.left")),
    Binding::new(Viewer, Chord::char('l'), Command("viewer.right")),
    Binding::new(Viewer, key(Down), Command("viewer.down")),
    Binding::new(Viewer, key(Up), Command("viewer.up")),
    Binding::new(Viewer, key(Left), Command("viewer.left")),
    Binding::new(Viewer, key(Right), Command("viewer.right")),
    Binding::new(Viewer, Chord::ctrl('d'), Command("viewer.half_down")),
    Binding::new(Viewer, Chord::ctrl('u'), Command("viewer.half_up")),
    Binding::new(Viewer, Chord::char(']'), Command("viewer.next_page")),
    Binding::new(Viewer, Chord::char('['), Command("viewer.previous_page")),
    Binding::new(Viewer, key(PageDown), Command("viewer.next_page")),
    Binding::new(Viewer, key(PageUp), Command("viewer.previous_page")),
    Binding::new(Viewer, Chord::char('G'), Command("viewer.go")),
    Binding::new(Viewer, Chord::char('g'), Command("viewer.first")).after(Chord::char('g')),
    Binding::new(Viewer, Chord::char('+'), Command("viewer.zoom_in")),
    Binding::new(Viewer, Chord::char('='), Command("viewer.zoom_in")),
    Binding::new(Viewer, Chord::char('-'), Command("viewer.zoom_out")),
    Binding::new(Viewer, Chord::char('0'), Command("viewer.fit_page")),
    Binding::new(Viewer, Chord::char('w'), Command("viewer.fit_width")),
    Binding::new(Viewer, Chord::char('/'), Command("viewer.find")),
    Binding::new(Viewer, Chord::ctrl('f'), Command("viewer.find")).desktop("⌘F"),
    Binding::new(Viewer, Chord::char('n'), Command("viewer.find_next")),
    Binding::new(Viewer, Chord::char('N'), Command("viewer.find_previous")),
    Binding::new(Viewer, Chord::char('v'), Command("viewer.select")),
    Binding::new(Viewer, Chord::char('T'), Command("viewer.text_layer")),
    Binding::new(Viewer, Chord::char('t'), Command("viewer.outline")),
    Binding::new(Viewer, key(Enter), Command("viewer.accept")),
    visual(Binding::new(Viewer, Chord::char('y'), Command("viewer.copy_link"))),
    Binding::normal(Viewer, Chord::char('y'), Command("viewer.yank")).after(Chord::char('y')),
    Binding::new(Viewer, Chord::char('Y'), Command("viewer.copy_quote")),
    Binding::new(Viewer, Chord::char(' '), Command("viewer.quick_look")),
    Binding::new(Viewer, Chord::char('o'), Command("viewer.open")),
    Binding::new(Viewer, Chord::char('F'), Command("viewer.reveal")),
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
        // Plan v2 §1.5: `o` opens it in the default app, `F` in Finder, Space is Quick Look;
        // `q` and Esc go back; `]` `[` turn pages; `0` fits, `w` fits the width.
        assert_eq!(command(Context::Viewer, Chord::char('o')), Some("viewer.open"));
        assert_eq!(command(Context::Viewer, Chord::char('F')), Some("viewer.reveal"));
        assert_eq!(command(Context::Viewer, Chord::char(' ')), Some("viewer.quick_look"));
        assert_eq!(command(Context::Viewer, Chord::char('q')), Some("viewer.close"));
        assert_eq!(command(Context::Viewer, key(Esc)), Some("viewer.close"));
        assert_eq!(command(Context::Viewer, Chord::char(']')), Some("viewer.next_page"));
        assert_eq!(command(Context::Viewer, Chord::char('0')), Some("viewer.fit_page"));
        assert_eq!(command(Context::Viewer, Chord::char('w')), Some("viewer.fit_width"));
        // A letter typed into a dialog's field is text, not the viewer's command.
        assert_eq!(command(Context::Dialog, Chord::char('c')), None);
        assert_eq!(command(Context::Dialog, key(Enter)), Some("dialog.accept"));
    }
}
