//! The public link of a note (P1, WAB-45): the note menu's "public link" switch, "open in
//! browser" and — a terminal addition — "copy link".
//!
//! As on the desktop, a note is private until the switch is turned on, and the switch is the
//! only thing that publishes: nothing else in the app sets `is_public`. Turning it on or off is
//! the same one step (`updateNote(id, { is_public })`, no dialog — the desktop has none), so
//! unpublishing is exactly as reachable as publishing. The flag is a local write like any edit
//! and reaches the server with the next push; only then does the server's `/share/note/{id}`
//! page answer.

use raven_core::share_links::{self, LINK_COPIED, ToastKind};

use crate::app::App;
use crate::event::{Command, StoreRequest};
use crate::shell::toast;

/// Said instead of copying the link of a note that has not been published (the desktop has no
/// "copy link" for a note; the words follow its `NOTE_NOT_PUBLIC`).
pub const COPY_NOT_PUBLIC: &str = "this note is private. make it public to copy its link.";

/// The note with the keyboard, as the store last listed it: its id and whether it is public.
fn focused(app: &App) -> Option<(String, bool)> {
    let open = app.note.as_ref()?;
    let public = app.notes.iter().any(|note| note.id == open.id && note.is_public);
    Some((open.id.clone(), public))
}

/// The "public link" switch: publishes a private note, unpublishes a public one.
pub fn toggle_public(app: &mut App) -> Vec<Command> {
    let Some((id, public)) = focused(app) else { return Vec::new() };
    // `kickPush`: the flag is a local write that the next push carries to the server.
    app.sync.local_write(app.now);
    vec![Command::Store(StoreRequest::SetPublic { id, on: !public })]
}

fn say(app: &mut App, said: Option<share_links::Toast>) {
    if let Some(said) = said {
        match said.kind {
            ToastKind::Error => toast::error(app, said.message),
            _ => toast::success(app, said.message),
        }
    }
}

/// "open in browser": the note's read-only page on the server in use, after the draft is
/// saved (`flush().then(() => openNoteLink(note))`). A private note gets the explanation.
pub fn open_in_browser(app: &mut App) -> Vec<Command> {
    let Some((id, public)) = focused(app) else { return Vec::new() };
    let mut commands = app.flush_draft();
    let base = app.sync.server.clone();
    let mut opened = None;
    let said = share_links::open_note_link(&id, public, &base, |url| {
        // Without a server there is no page to open.
        if base.is_empty() {
            return Err(());
        }
        opened = Some(url.to_owned());
        Ok(())
    });
    say(app, said);
    commands.extend(opened.map(Command::OpenUrl));
    commands
}

/// "copy link": the same address on the clipboard.
pub fn copy_link(app: &mut App) -> Vec<Command> {
    let Some((id, public)) = focused(app) else { return Vec::new() };
    if !public {
        toast::error(app, COPY_NOT_PUBLIC);
        return Vec::new();
    }
    let base = app.sync.server.clone();
    if base.is_empty() {
        toast::error(app, share_links::LINK_COPY_FAILED);
        return Vec::new();
    }
    toast::success(app, LINK_COPIED);
    vec![Command::Copy(share_links::share_note_url(&id, &base))]
}

/// The note menu's switch shows the stored flag: a menu left open over the note is rebuilt
/// when a new list arrives (the store's answer to the switch).
pub fn after_update(app: &mut App) {
    let open = matches!(&app.shell.popup, Some(crate::shell::Popup::Menu(menu)) if menu.kind == crate::shell::MenuKind::Note);
    let list = std::sync::Arc::as_ptr(&app.notes) as usize;
    if open && app.links.seen_notes != list {
        crate::shell::menu::refresh(app);
    }
    app.links.seen_notes = list;
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::screens::explorer::Sort;
    use crate::screens::note::Open;
    use crate::theme::Theme;
    use raven_core::Note;
    use raven_core::share_links::NOTE_NOT_PUBLIC;
    use std::sync::Arc;

    fn app(public: bool) -> App {
        let mut app = App::new(Theme::truecolor(), Sort::default(), (100, 30));
        let note = Note {
            id: "n1".into(),
            title: "Shared subject".into(),
            content: "body".into(),
            is_bookmarked: false,
            is_public: public,
            created_at: String::new(),
            updated_at: String::new(),
        };
        app.notes = Arc::new(vec![note.clone()]);
        app.note = Some(Open::new(&note));
        app.sync.server = "http://127.0.0.1:9".into();
        app
    }

    #[test]
    fn the_switch_flips_the_flag_both_ways_and_does_nothing_else() {
        let mut private = app(false);
        assert_eq!(
            toggle_public(&mut private),
            vec![Command::Store(StoreRequest::SetPublic { id: "n1".into(), on: true })]
        );
        let mut public = app(true);
        assert_eq!(
            toggle_public(&mut public),
            vec![Command::Store(StoreRequest::SetPublic { id: "n1".into(), on: false })]
        );
    }

    #[test]
    fn a_private_note_is_neither_opened_nor_copied() {
        let mut app = app(false);
        assert!(open_in_browser(&mut app).is_empty());
        assert_eq!(app.shell.toasts.last().map(|t| t.text.as_str()), Some(NOTE_NOT_PUBLIC));
        assert!(copy_link(&mut app).is_empty());
        assert_eq!(app.shell.toasts.last().map(|t| t.text.as_str()), Some(COPY_NOT_PUBLIC));
    }

    #[test]
    fn a_public_note_opens_and_copies_its_page_on_the_server_in_use() {
        let mut app = app(true);
        assert_eq!(
            open_in_browser(&mut app),
            vec![Command::OpenUrl("http://127.0.0.1:9/share/note/n1".into())]
        );
        assert_eq!(copy_link(&mut app), vec![Command::Copy("http://127.0.0.1:9/share/note/n1".into())]);
        assert_eq!(app.shell.toasts.last().map(|t| t.text.as_str()), Some(LINK_COPIED));
    }
}
