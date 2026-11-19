import type { AttachHooks } from "../attach/hooks";
import type { App } from "../app";
import type { CommandSpec } from "../commands/core";
import { registerCommands } from "../commands/registry";
import type { Command } from "../event";
import { HNOTE } from "../screens/ids";
import { registerScreens } from "../screens/registry";
import { hints, render } from "./pane";
import * as p from "./paneActions";

function spec(id: string, title: string, run: (app: App) => Command[]): CommandSpec {
  return { id, title, run };
}

export const HNOTE_COMMANDS: readonly CommandSpec[] = [
  spec("hnote.scroll_down", "scroll the pages down", p.scrollDown),
  spec("hnote.scroll_up", "scroll the pages up", p.scrollUp),
  spec("hnote.half_down", "half a screen down", (app) => p.halfScreen(app, true)),
  spec("hnote.half_up", "half a screen up", (app) => p.halfScreen(app, false)),
  spec("hnote.next_page", "next page", (app) => p.page(app, 1)),
  spec("hnote.previous_page", "previous page", (app) => p.page(app, -1)),
  spec("hnote.first_page", "first page", p.home),
  spec("hnote.last_page", "last page", p.end),
  spec("hnote.go", "page n (a count before g), or the last page", p.go),
  spec("hnote.zoom_in", "wider pages", p.zoomIn),
  spec("hnote.zoom_out", "narrower pages", p.zoomOut),
  spec("hnote.fit_page", "fit a whole page", p.fitPage),
  spec("hnote.fit_width", "fit the width", p.fitWidth),
  spec("hnote.copy_picture", "copy the page's picture", p.copyPicture),
  spec("hnote.quick_look", "quick look of every page", p.quickLook),
  spec("hnote.view", "preview the page full-screen (zoom and pan)", p.view),
  spec("hnote.open", "open the page in the system viewer", p.openExternally),
  spec("hnote.reveal", "show the page's picture in finder", p.reveal),
  spec("hnote.retry", "retry the page's preview", p.retry),
  spec("hnote.back", "back (closes quick look first)", p.back),
  spec("hnote.quick_look_row", "quick look of the hnote's pages", p.quickLookRow),
];

export function hnoteHooks(base: AttachHooks): AttachHooks {
  return { ...base, hnoteHints: hints };
}

let installed = false;

export function installHnotes(): void {
  if (installed) {
    return;
  }
  installed = true;
  registerCommands("hnotes", HNOTE_COMMANDS);
  registerScreens([{ id: HNOTE, context: "hnote", render, mouse: p.mouse, text: () => [] }]);
}
