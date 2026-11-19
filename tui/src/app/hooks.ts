import type { View } from "../core/editor/core";
import type { Follow } from "../core/editor/links";
import type { Buffer, Rect } from "../view/buffer";
import type { App, Layout } from "./app";
import { findCommand } from "./commands/registry";
import type { Command, MouseButton } from "./event";
import { afterUndo as refineAfterUndo } from "./refine/flow";
import { follow as noteFollow } from "./screens/note";
import type { Open } from "./screens/open";
import { showBacklinks as listBacklinks } from "./screens/listActions";
import { compute } from "./shell/layout";
import { back as shellBack, open as shellOpen } from "./shell/pages";

export function layout(app: App): Layout {
  return compute(app);
}

export function openNote(app: App, id: string): Command[] {
  return shellOpen(app, id);
}

export function runCommand(app: App, id: string): Command[] {
  const spec = findCommand(id);
  return spec === null ? [] : spec.run(app);
}

export function back(app: App): Command[] {
  return shellBack(app);
}

export function afterUndo(app: App): Command[] {
  return refineAfterUndo(app);
}

export function follow(app: App, f: Follow): Command[] {
  return noteFollow(app, f);
}

export function showBacklinks(app: App, id: string): Command[] {
  return listBacklinks(app, id);
}

export function quickLookLine(app: App, line: string): Command[] | null {
  return app.attachHooks.quickLookLine(app, line);
}

export function enterAttachment(app: App, line: string): Command[] | null {
  return app.attachHooks.enterLine(app, line);
}

export function quickLook(app: App, srcs: string[]): Command[] {
  return app.attachHooks.quickLook(app, srcs);
}

export function closeQuickLook(app: App): Command[] {
  return app.attachHooks.closeQuickLook(app);
}

export function paintEmbeds(app: App, open: Open, view: View, buffer: Buffer, text: Rect): void {
  app.attachHooks.paint(app, open, view, buffer, text);
}

export function embedPress(app: App, button: MouseButton, row: number): Command[] | null {
  return app.attachHooks.press(app, button, row);
}

export function hnotesChanged(app: App): void {
  app.attachHooks.hnotesChanged(app);
}
