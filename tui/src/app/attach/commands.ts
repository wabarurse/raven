import type { CommandSpec } from "../commands/core";
import type { App } from "../app";
import type { Command } from "../event";
import * as a from "./actions";
import * as dialog from "./dialog";
import * as v from "./viewer";

function spec(id: string, title: string, run: (app: App) => Command[]): CommandSpec {
  return { id, title, run };
}

export const ATTACH_COMMANDS: readonly CommandSpec[] = [
  spec("note.attach", "attach files\u2026", a.attach),
  spec("note.reuse_attachment", "reuse attachment\u2026", a.reuse),
  spec("note.paste_image", "paste image from the clipboard", a.pasteImage),
  spec("attachment.open", "open the attachment under the caret", a.openAtCaret),
  spec("attachment.wider", "make the attachment wider", (app) => a.resize(app, true)),
  spec("attachment.narrower", "make the attachment narrower", (app) => a.resize(app, false)),
  spec("attachment.next_page", "next page of the pdf under the caret", (app) => a.embedPage(app, 1)),
  spec("attachment.previous_page", "previous page of the pdf under the caret", (app) => a.embedPage(app, -1)),
  spec("attachment.copy_image", "copy image", a.copyEmbed),
  spec("attachment.quick_look", "quick look of the attachment under the caret", a.quickLookAtCaret),
  spec("images.cycle", "images: auto, off, half-blocks, kitty, iterm2, sixel", a.cycleImages),
  spec("attachments.retry", "retry unavailable attachments", a.retry),
  spec("dialog.accept", "confirm the dialog", dialog.accept),
  spec("dialog.cancel", "close the dialog", dialog.cancel),
  spec("dialog.up", "previous row of the dialog", (app) => dialog.step(app, -1)),
  spec("dialog.down", "next row of the dialog", (app) => dialog.step(app, 1)),
  spec("dialog.erase", "erase in the dialog", dialog.erase),
  spec("dialog.complete", "complete the path", dialog.complete),
  spec("viewer.close", "back (closes quick look, a search or a selection first)", v.close),
  spec("viewer.left", "pan left", (app) => v.step(app, -1, 0)),
  spec("viewer.right", "pan right", (app) => v.step(app, 1, 0)),
  spec("viewer.up", "scroll up (the page before at the top)", (app) => v.step(app, 0, -1)),
  spec("viewer.down", "scroll down (the next page at the bottom)", (app) => v.step(app, 0, 1)),
  spec("viewer.half_down", "half a screen down", (app) => v.halfScreen(app, true)),
  spec("viewer.half_up", "half a screen up", (app) => v.halfScreen(app, false)),
  spec("viewer.next_page", "next page", (app) => v.page(app, 1)),
  spec("viewer.previous_page", "previous page", (app) => v.page(app, -1)),
  spec("viewer.go", "page n (a count before g), or the last page", v.go),
  spec("viewer.first", "first page", v.first),
  spec("viewer.zoom_in", "zoom in", (app) => v.zoom(app, v.KEY_ZOOM)),
  spec("viewer.zoom_out", "zoom out", (app) => v.zoom(app, 1 / v.KEY_ZOOM)),
  spec("viewer.fit_page", "fit the whole page", v.fitPage),
  spec("viewer.fit_width", "fit the width", v.fitWidth),
  spec("viewer.select", "select lines of the pdf's text", v.select),
  spec("viewer.text_layer", "the pdf's text layer, or its page", v.toggleText),
  spec("viewer.find", "find in pdf", v.find),
  spec("viewer.find_next", "next page with the search", (app) => v.findStep(app, true)),
  spec("viewer.find_previous", "previous page with the search", (app) => v.findStep(app, false)),
  spec("viewer.outline", "pdf outline", v.outline),
  spec("viewer.accept", "go to the chosen outline entry", v.accept),
  spec("viewer.copy_link", "copy link to page or selection", v.copyLink),
  spec("viewer.yank", "copy the picture, or the link to the page", v.yank),
  spec("viewer.copy_quote", "copy quote with link", v.copyQuote),
  spec("viewer.quick_look", "quick look (space again closes it)", v.quickLookViewer),
  spec("viewer.open", "open in the default app", v.openExternal),
  spec("viewer.reveal", "show in finder", v.reveal),
  spec("viewer.save", "save as\u2026", v.save),
  spec("viewer.copy_image", "copy image", v.copyImage),
  spec("viewer.retry", "retry when connected", a.retry),
];
