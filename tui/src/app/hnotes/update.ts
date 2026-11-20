import type { App } from "../app";
import type { Command } from "../event";
import type { RemoteEvent } from "../remote/types";
import { rebuild, selectedId } from "../screens/list";
import * as toast from "../shell/toast";
import { afterPageChange, ensureList, refetchList, refreshPane, shownId, tryQuickLook, wantPreviews } from "./flow";

export function afterUpdate(app: App, commands: Command[]): void {
  if (app.quitting) {
    return;
  }
  const extra = afterPageChange(app);
  const wantsList = app.list.mode === "hnotes" || shownId(app) !== null;
  if (wantsList && app.hnotes.error === null) {
    extra.push(...ensureList(app));
  }
  const pane = app.hnotes.pane;
  if (pane !== null && pane.nextRefresh !== null && pane.nextRefresh <= app.now) {
    extra.push(...refreshPane(app));
  }
  if (extra.length > 0) {
    const quitAt = commands.findIndex((c) => c.t === "quit");
    commands.splice(quitAt === -1 ? commands.length : quitAt, 0, ...extra);
  }
}

export function nextDeadline(app: App): number | null {
  return app.hnotes.pane === null ? null : app.hnotes.pane.nextRefresh;
}

export function focusGained(app: App): Command[] {
  const commands = refreshPane(app);
  if (app.hnotes.loaded()) {
    commands.push(...ensureList(app));
  }
  return commands;
}

export function onEvent(app: App, event: RemoteEvent): Command[] | null {
  const s = app.hnotes;
  if (event.t === "hnotes") {
    s.loading = false;
    const kept = app.list.mode === "hnotes" ? selectedId(app) : null;
    if (event.answer.ok) {
      s.list = [...event.answer.data];
      s.error = null;
      s.loadedAt = app.now;
    } else {
      s.error = event.answer.error;
    }
    rebuild(app, kept, false);
    app.hnotesChanged();
    return [];
  }
  if (event.t === "hnote") {
    if (s.pane !== null && s.pane.id === event.id) {
      s.pane.detailLoading = false;
    }
    if (event.answer.ok) {
      s.details.set(event.id, event.answer.data);
    }
    return [];
  }
  if (event.t === "pages") {
    if (s.pane !== null && s.pane.id === event.id) {
      s.pane.pagesLoading = false;
    }
    const old = s.pages.get(event.id);
    const keep = !event.answer.ok && old !== undefined && old.ok;
    if (!keep) {
      s.pages.set(event.id, event.answer);
    }
    const commands = wantPreviews(app, event.id);
    if (!event.answer.ok && s.quickLook === event.id) {
      s.quickLook = null;
    }
    commands.push(...tryQuickLook(app));
    return commands;
  }
  if (event.t === "preview") {
    s.previews.set(event.key, event.answer.ok ? { t: "ready", path: event.answer.data } : { t: "failed", why: event.answer.error.message });
    return tryQuickLook(app);
  }
  if (event.t === "bookmarked") {
    if (!event.answer.ok) {
      toast.error(app, event.answer.error.message);
    }
    return refetchList(app);
  }
  return null;
}
