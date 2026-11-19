import type { Link } from "../net/remote";
import type { App } from "./app";
import type { Command } from "./event";
import type { RemoteEvent } from "./remote/types";

const STALE_MS = 30_000;

export class LinksState {
  all: Link[] | null = null;
  seenFiles = 0;
  allLoading = false;
  allAt: number | null = null;
  allError = false;
}

export function ensureAll(app: App): Command[] {
  const s = app.links;
  const fresh = s.allAt !== null && Math.max(0, app.now - s.allAt) < STALE_MS;
  if (s.allLoading || fresh || s.allError) {
    return [];
  }
  s.allLoading = true;
  return [{ t: "remote", request: { t: "links" } }];
}

export function onEvent(app: App, event: RemoteEvent): Command[] | null {
  if (event.t === "links") {
    app.links.allLoading = false;
    app.links.allAt = app.now;
    app.links.allError = !event.answer.ok;
    if (event.answer.ok) {
      app.links.all = [...event.answer.data];
      app.attachHooks.linksChanged(app);
    }
    return [];
  }
  if (event.t === "linksFor" || event.t === "linkCreated" || event.t === "linkDeleted") {
    return [];
  }
  return null;
}
