import { registerCommands } from "../commands/registry";
import type { App } from "../app";
import type { Command } from "../event";
import { registerScreens } from "../screens/registry";
import { ATTACH_DIALOG, ATTACH_VIEWER } from "../screens/ids";
import * as actions from "./actions";
import { ATTACH_COMMANDS } from "./commands";
import { typeText } from "./dialog";
import { mouse as dialogMouse, render as dialogRender } from "./dialogView";
import { paint, press } from "./embedPaint";
import { afterUpdate, enterLine, onEvent, onSync, openLine, quickLookLine } from "./flow";
import type { AttachHooks } from "./hooks";
import { closeQuickLook, quickLook } from "./quick";
import { hints as viewerHints, mouse as viewerMouse, render as viewerRender } from "./viewerScreen";

const none = (): Command[] => [];

export function attachHooks(base: AttachHooks): AttachHooks {
  return {
    ...base,
    quickLookLine,
    enterLine,
    quickLook,
    closeQuickLook,
    paint: (app, open, view, buffer, text) => paint(app.attach, open, view, buffer, text, app.theme),
    press: (app, button, row) => press(app, button, row, openLine),
    viewerHints,
    dialogRender,
    dialogMouse,
    paste: actions.paste,
    afterUpdate,
    onSync,
    extraEvent: (app, event) => (event.t === "files" ? onEvent(app, event.event) : base.extraEvent(app, event)),
    applySettings: (app, settings, images, commands) => {
      base.applySettings(app, settings, images, commands);
      actions.applySettings(app, settings, images);
    },
  };
}

let installed = false;

export function installAttach(): void {
  if (installed) {
    return;
  }
  installed = true;
  registerCommands("attach", ATTACH_COMMANDS);
  registerScreens([
    { id: ATTACH_DIALOG, context: "dialog", render: () => undefined, mouse: none, text: typeText },
    { id: ATTACH_VIEWER, context: "viewer", render: viewerRender, mouse: (app: App, event) => viewerMouse(app, event), text: none },
  ]);
}
