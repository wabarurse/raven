import type { App } from "../app";
import { store, type Command } from "../event";
import * as exportFlow from "../export";
import * as refine from "../refine/flow";
import { followAtCaret, setMode } from "../screens/note";
import * as share from "../share";
import { scroll as helpScroll } from "../shell/help";
import { accept as popupAccept, step as popupStep } from "../shell/overlay";
import { back, pageScreen, top } from "../shell/pages";
import * as row from "../shell/row";
import { closePopup, openPopup } from "../shell/update";
import { feedKey } from "../vim/feed";
import { mode as vimMode } from "../vim/session";

export type CommandSpec = { id: string; title: string; run: (app: App) => Command[] };

function spec(id: string, title: string, run: (app: App) => Command[]): CommandSpec {
  return { id, title, run };
}

function newNote(app: App): Command[] {
  app.vim.insertNew = true;
  const commands = app.flushDraft();
  commands.push(store({ t: "create" }));
  return commands;
}

function paste(app: App): Command[] {
  if (app.note === null) {
    return [];
  }
  app.vim.pasteWanted = true;
  return [{ t: "readClipboard" }];
}

function redo(app: App): Command[] {
  const m = vimMode(app).t;
  return feedKey(app, { t: "ctrl", c: m === "insert" || m === "replace" ? "y" : "r" });
}

function toggleHelp(app: App): Command[] {
  const p = app.shell.popup;
  if (p !== null && p.t === "help") {
    closePopup(app);
  } else {
    openPopup(app, { t: "help", scroll: 0, page: pageScreen(top(app)) });
    helpScroll(app, 0);
  }
  return [];
}

function close(app: App): Command[] {
  closePopup(app);
  return [];
}

export const CORE_COMMANDS: readonly CommandSpec[] = [
  spec("app.quit", "quit", (app) => app.quit()),
  spec("note.new", "new note", newNote),
  spec("editor.paste", "paste", paste),
  spec("editor.follow-link", "follow link", followAtCaret),
  spec("editor.redo", "redo", redo),
  spec("note.mode_live", "live preview", (app) => setMode(app, "live")),
  spec("note.mode_source", "source mode", (app) => setMode(app, "source")),
  spec("note.mode_reading", "reading view", (app) => setMode(app, "reading")),
  spec("settings.edit", "edit settings.toml", () => [{ t: "editSettings" }]),
  spec("sync.now", "sync now", (app) => app.sync.syncNow()),
  spec("note.refine", "refine note or selection", refine.refineNote),
  spec("refine.dismiss", "cancel or close the refine", refine.dismissOpen),
  spec("refine.revert", "revert the refine", refine.revertOpen),
  spec("note.export_pdf", "export pdf…", exportFlow.openPrompt),
  spec("export.confirm", "export to this path", exportFlow.confirm),
  spec("export.cancel", "cancel the export", exportFlow.cancel),
  spec("export.erase", "erase in the path", exportFlow.erase),
];

export const PAGE_COMMANDS: readonly CommandSpec[] = [
  spec("page.back", "back", back),
  spec("help.open", "keys of this page", toggleHelp),
  spec("popup.up", "previous item", (app) => popupStep(app, -1)),
  spec("popup.down", "next item", (app) => popupStep(app, 1)),
  spec("popup.page_up", "a page up", (app) => popupStep(app, -8)),
  spec("popup.page_down", "a page down", (app) => popupStep(app, 8)),
  spec("popup.accept", "open", popupAccept),
  spec("popup.close", "close", close),
  spec("row.command", "command row (:)", (app) => row.open(app, "command")),
  spec("row.search", "search this list (/)", (app) => row.open(app, "search")),
  spec("row.accept", "run / keep the search", row.accept),
  spec("row.cancel", "cancel", row.cancel),
  spec("row.erase", "erase", row.erase),
  spec("row.clear", "erase the line", row.clear),
  spec("row.erase_word", "erase the word before the cursor", row.eraseWord),
  spec("row.older", "earlier command", (app) => row.browse(app, true)),
  spec("row.newer", "later command", (app) => row.browse(app, false)),
  spec("row.complete", "complete the command", row.complete),
];

export const SHARE_COMMANDS: readonly CommandSpec[] = [
  spec("note.share", "share settings: public / private, open in browser, export pdf", share.openMenu),
  spec("note.toggle_public", "public link", share.togglePublic),
  spec("note.open_in_browser", "open in browser", share.openInBrowser),
  spec("note.copy_link", "copy link", share.copyLink),
];

export { spec };
