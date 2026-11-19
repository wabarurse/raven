import type { App } from "../app";
import type { Command } from "../event";

export function setFilter(app: App, text: string): Command[] {
  return app.attachHooks.graphFilter(app, text);
}
