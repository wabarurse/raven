//! Commands of phase 8: attachments and images (M1–M11). `note.attach` and
//! `note.reuse_attachment` are the ids the note menu lists.

use super::CommandSpec;
use crate::attach::viewer::{KEY_ZOOM, close as close_viewer};
use crate::attach::{self, catalog, dialog, viewer};

pub const COMMANDS: &[CommandSpec] = &[
    CommandSpec { id: "note.attach", title: "attach files…", run: attach::attach },
    CommandSpec { id: "note.reuse_attachment", title: "reuse attachment…", run: attach::reuse },
    CommandSpec { id: "note.paste_image", title: "paste image from the clipboard", run: attach::paste_image },
    CommandSpec {
        id: "attachment.open",
        title: "open the attachment under the caret",
        run: attach::open_at_caret,
    },
    CommandSpec {
        id: "attachment.wider",
        title: "make the attachment wider",
        run: |app| attach::resize(app, true),
    },
    CommandSpec {
        id: "attachment.narrower",
        title: "make the attachment narrower",
        run: |app| attach::resize(app, false),
    },
    CommandSpec {
        id: "attachment.next_page",
        title: "next page of the pdf under the caret",
        run: |app| attach::embed_page(app, 1),
    },
    CommandSpec {
        id: "attachment.previous_page",
        title: "previous page of the pdf under the caret",
        run: |app| attach::embed_page(app, -1),
    },
    CommandSpec { id: "attachment.copy_image", title: "copy image", run: attach::copy_embed },
    CommandSpec {
        id: "images.cycle",
        title: "images: auto, off, half-blocks, kitty, iterm2, sixel",
        run: attach::cycle_images,
    },
    CommandSpec { id: "attachments.retry", title: "retry unavailable attachments", run: attach::retry },
    // The dialogs: path prompts, rename, the reuse picker, a row's actions.
    CommandSpec { id: "dialog.accept", title: "confirm the dialog", run: dialog::accept },
    CommandSpec { id: "dialog.cancel", title: "close the dialog", run: dialog::cancel },
    CommandSpec { id: "dialog.up", title: "previous row of the dialog", run: |app| dialog::step(app, -1) },
    CommandSpec { id: "dialog.down", title: "next row of the dialog", run: |app| dialog::step(app, 1) },
    CommandSpec { id: "dialog.erase", title: "erase in the dialog", run: dialog::erase },
    CommandSpec { id: "dialog.complete", title: "complete the path", run: dialog::complete },
    // The viewer.
    CommandSpec { id: "viewer.close", title: "close the preview", run: close_viewer },
    CommandSpec {
        id: "viewer.left",
        title: "previous page, or pan left",
        run: |app| viewer::step(app, -1, 0),
    },
    CommandSpec { id: "viewer.right", title: "next page, or pan right", run: |app| viewer::step(app, 1, 0) },
    CommandSpec { id: "viewer.up", title: "line up, or pan up", run: |app| viewer::step(app, 0, -1) },
    CommandSpec { id: "viewer.down", title: "line down, or pan down", run: |app| viewer::step(app, 0, 1) },
    CommandSpec { id: "viewer.next_page", title: "next pdf page", run: |app| viewer::page(app, 1) },
    CommandSpec { id: "viewer.previous_page", title: "previous pdf page", run: |app| viewer::page(app, -1) },
    CommandSpec { id: "viewer.zoom_in", title: "zoom in", run: |app| viewer::zoom(app, KEY_ZOOM) },
    CommandSpec { id: "viewer.zoom_out", title: "zoom out", run: |app| viewer::zoom(app, 1.0 / KEY_ZOOM) },
    CommandSpec { id: "viewer.zoom_reset", title: "fit the picture", run: |app| viewer::zoom(app, 0.0) },
    CommandSpec { id: "viewer.select", title: "select lines of the pdf", run: viewer::select },
    CommandSpec { id: "viewer.find", title: "find in pdf", run: viewer::find },
    CommandSpec { id: "viewer.outline", title: "pdf outline", run: viewer::outline },
    CommandSpec { id: "viewer.accept", title: "go to the chosen outline entry", run: viewer::accept },
    CommandSpec { id: "viewer.copy_link", title: "copy link to page or selection", run: viewer::copy_link },
    CommandSpec { id: "viewer.copy_quote", title: "copy quote with link", run: viewer::copy_quote },
    CommandSpec { id: "viewer.open", title: "open in the system viewer", run: viewer::open_external },
    CommandSpec { id: "viewer.save", title: "save as…", run: viewer::save },
    CommandSpec { id: "viewer.copy_image", title: "copy image", run: viewer::copy_image },
    CommandSpec { id: "viewer.retry", title: "retry when connected", run: attach::retry },
    // The catalog at the bottom of the explorer.
    CommandSpec { id: "catalog.focus", title: "attachments", run: catalog::focus },
    CommandSpec { id: "catalog.toggle", title: "collapse or expand attachments", run: catalog::toggle },
    CommandSpec { id: "catalog.leave", title: "back to the notes", run: catalog::leave },
    CommandSpec { id: "catalog.up", title: "previous attachment", run: |app| catalog::step(app, -1) },
    CommandSpec { id: "catalog.down", title: "next attachment", run: |app| catalog::step(app, 1) },
    CommandSpec { id: "catalog.open", title: "open attachment", run: catalog::open },
    CommandSpec { id: "catalog.actions", title: "actions for the attachment", run: catalog::actions },
    CommandSpec { id: "catalog.rename", title: "rename attachment", run: catalog::rename },
    CommandSpec { id: "catalog.save", title: "save original", run: catalog::save },
];
