//! Commands of phase 8: attachments and images (M1–M11). `note.attach` and
//! `note.reuse_attachment` are the ids the note menu lists.

use super::CommandSpec;
use crate::attach::viewer::{KEY_ZOOM, close as close_viewer};
use crate::attach::{self, dialog, viewer};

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
        id: "attachment.quick_look",
        title: "quick look of the attachment under the caret",
        run: attach::quick_look_at_caret,
    },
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
    // The attachment viewer page (v2 §1.5).
    CommandSpec {
        id: "viewer.close",
        title: "back (closes quick look, a search or a selection first)",
        run: close_viewer,
    },
    CommandSpec { id: "viewer.left", title: "pan left", run: |app| viewer::step(app, -1, 0) },
    CommandSpec { id: "viewer.right", title: "pan right", run: |app| viewer::step(app, 1, 0) },
    CommandSpec {
        id: "viewer.up",
        title: "scroll up (the page before at the top)",
        run: |app| viewer::step(app, 0, -1),
    },
    CommandSpec {
        id: "viewer.down",
        title: "scroll down (the next page at the bottom)",
        run: |app| viewer::step(app, 0, 1),
    },
    CommandSpec {
        id: "viewer.half_down",
        title: "half a screen down",
        run: |app| viewer::half_screen(app, true),
    },
    CommandSpec {
        id: "viewer.half_up",
        title: "half a screen up",
        run: |app| viewer::half_screen(app, false),
    },
    CommandSpec { id: "viewer.next_page", title: "next page", run: |app| viewer::page(app, 1) },
    CommandSpec { id: "viewer.previous_page", title: "previous page", run: |app| viewer::page(app, -1) },
    CommandSpec { id: "viewer.go", title: "page n (a count before g), or the last page", run: viewer::go },
    CommandSpec { id: "viewer.first", title: "first page", run: viewer::first },
    CommandSpec { id: "viewer.zoom_in", title: "zoom in", run: |app| viewer::zoom(app, KEY_ZOOM) },
    CommandSpec { id: "viewer.zoom_out", title: "zoom out", run: |app| viewer::zoom(app, 1.0 / KEY_ZOOM) },
    CommandSpec { id: "viewer.fit_page", title: "fit the whole page", run: viewer::fit_page },
    CommandSpec { id: "viewer.fit_width", title: "fit the width", run: viewer::fit_width },
    CommandSpec { id: "viewer.select", title: "select lines of the pdf's text", run: viewer::select },
    CommandSpec {
        id: "viewer.text_layer",
        title: "the pdf's text layer, or its page",
        run: viewer::toggle_text,
    },
    CommandSpec { id: "viewer.find", title: "find in pdf", run: viewer::find },
    CommandSpec {
        id: "viewer.find_next",
        title: "next page with the search",
        run: |app| viewer::find_step(app, true),
    },
    CommandSpec {
        id: "viewer.find_previous",
        title: "previous page with the search",
        run: |app| viewer::find_step(app, false),
    },
    CommandSpec { id: "viewer.outline", title: "pdf outline", run: viewer::outline },
    CommandSpec { id: "viewer.accept", title: "go to the chosen outline entry", run: viewer::accept },
    CommandSpec { id: "viewer.copy_link", title: "copy link to page or selection", run: viewer::copy_link },
    CommandSpec { id: "viewer.yank", title: "copy the picture, or the link to the page", run: viewer::yank },
    CommandSpec { id: "viewer.copy_quote", title: "copy quote with link", run: viewer::copy_quote },
    CommandSpec {
        id: "viewer.quick_look",
        title: "quick look (space again closes it)",
        run: viewer::quick_look,
    },
    CommandSpec { id: "viewer.open", title: "open in the default app", run: viewer::open_external },
    CommandSpec { id: "viewer.reveal", title: "show in finder", run: viewer::reveal },
    CommandSpec { id: "viewer.save", title: "save as…", run: viewer::save },
    CommandSpec { id: "viewer.copy_image", title: "copy image", run: viewer::copy_image },
    CommandSpec { id: "viewer.retry", title: "retry when connected", run: attach::retry },
];
