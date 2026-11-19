import type { App } from "../app";
import type { Command } from "../event";

export function quickLook(app: App, srcs: string[]): Command[] {
  if (srcs.length === 0) {
    return [];
  }
  app.attach.quickLookOpen = true;
  return [{ t: "files", request: { t: "quickLook", srcs } }];
}

export function closeQuickLook(app: App): Command[] {
  if (!app.attach.quickLookOpen) {
    return [];
  }
  app.attach.quickLookOpen = false;
  return [{ t: "files", request: { t: "closeQuickLook" } }];
}
