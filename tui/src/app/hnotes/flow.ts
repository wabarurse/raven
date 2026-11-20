import { ensureAll as ensureLinks } from "../links";
import { hnoteLabel, pageShownUrl, type HnotePage } from "../../net/remote";
import type { App } from "../app";
import type { Command } from "../event";
import type { RemoteRequest } from "../remote/types";
import { HNOTE, POPUP } from "../screens/ids";
import { back, push, top } from "../shell/pages";
import * as toast from "../shell/toast";
import { BACKGROUND_MARK, newPane, PREVIEW_SOURCE, REFRESH_MS, STALE_MS, type Preview } from "./state";

export function remote(request: RemoteRequest): Command {
  return { t: "remote", request };
}

export function title(app: App, id: string): string {
  const h = app.hnotes.find(id);
  return h === null ? "untitled" : hnoteLabel(h);
}

export function shownId(app: App): string | null {
  const p = top(app);
  return p.t === "hnote" ? p.id : null;
}

export function ensureList(app: App): Command[] {
  const s = app.hnotes;
  const fresh = s.loadedAt !== null && Math.max(0, app.now - s.loadedAt) < STALE_MS;
  if (s.loading || fresh) {
    return [];
  }
  return refetchList(app);
}

export function refetchList(app: App): Command[] {
  app.hnotes.loading = true;
  return [remote({ t: "hnotes" })];
}

export function open(app: App, id: string): Command[] {
  const commands: Command[] = [];
  for (let t = top(app).t; t === "hnote" || t === "viewer" || t === "editor"; t = top(app).t) {
    commands.push(...back(app));
  }
  push(app, { t: "hnote", id });
  commands.push(...afterPageChange(app), ...ensureLinks(app));
  if (app.focus !== POPUP) {
    app.setFocus(HNOTE);
  }
  return commands;
}

export function bookmark(id: string, on: boolean): Command[] {
  return [remote({ t: "bookmarkHnote", id, on })];
}

function fnv1a(text: string): bigint {
  let hash = 0xcbf29ce484222325n;
  for (const byte of Buffer.from(text, "utf8")) {
    hash ^= BigInt(byte);
    hash = (hash * 0x100000001b3n) & 0xffffffffffffffffn;
  }
  return hash;
}

export function requestUrl(url: string, attempt: number): string {
  if (attempt > 0 && (url.startsWith("http://") || url.startsWith("https://"))) {
    return `${url}${url.includes("?") ? "&" : "?"}retry=${attempt}`;
  }
  return url;
}

export function previewStem(hnote: string, page: HnotePage, attempt: number): string | null {
  const url = pageShownUrl(page);
  if (url === null) {
    return null;
  }
  const safe = (id: string): string => [...id].filter((c) => /^[A-Za-z0-9-]$/.test(c)).join("");
  return `hnotes/${safe(hnote)}/${safe(page.id)}-${fnv1a(url).toString(16).padStart(16, "0")}-${attempt}`;
}

function backgroundStem(stem: string): string {
  return `${stem}-bg`;
}

export function wantPreviews(app: App, hnote: string): Command[] {
  const pages = app.hnotes.pages.get(hnote);
  if (pages === undefined || !pages.ok) {
    return [];
  }
  const commands: Command[] = [];
  for (const page of [...pages.data]) {
    const attempt = app.hnotes.attempts.get(page.id) ?? 0;
    const stem = previewStem(hnote, page, attempt);
    const url = pageShownUrl(page);
    if (stem === null || url === null) {
      continue;
    }
    if (page.previewUrl !== null && page.backgroundUrl !== null) {
      const key = backgroundStem(stem);
      if (!app.hnotes.previews.has(key)) {
        app.hnotes.previews.set(key, { t: "loading" });
        commands.push(remote({ t: "preview", key, url: requestUrl(page.backgroundUrl, attempt) }));
      }
    }
    if (app.hnotes.previews.has(stem)) {
      continue;
    }
    app.hnotes.previews.set(stem, { t: "loading" });
    commands.push(remote({ t: "preview", key: stem, url: requestUrl(url, attempt) }));
  }
  return commands;
}

export function pageSource(app: App, hnote: string, page: HnotePage): Preview | null {
  const attempt = app.hnotes.attempts.get(page.id) ?? 0;
  const stem = previewStem(hnote, page, attempt);
  if (stem === null) {
    return null;
  }
  const p = app.hnotes.previews.get(stem);
  if (p === undefined || p.t === "loading") {
    return { t: "loading" };
  }
  if (p.t === "failed") {
    return p;
  }
  const b = app.hnotes.previews.get(backgroundStem(stem));
  const background = b !== undefined && b.t === "ready" && page.previewUrl !== null ? `${BACKGROUND_MARK}${b.path}` : "";
  return { t: "ready", path: `${PREVIEW_SOURCE}${p.path}${background}` };
}

export function quickLook(app: App, id: string): Command[] {
  if (app.attach.quickLookOpen) {
    app.hnotes.quickLook = null;
    return app.closeQuickLook();
  }
  app.hnotes.quickLook = id;
  const pages = app.hnotes.pages.get(id);
  const commands = pages !== undefined && pages.ok ? wantPreviews(app, id) : [remote({ t: "pages", id })];
  commands.push(...tryQuickLook(app));
  return commands;
}

export function tryQuickLook(app: App): Command[] {
  const id = app.hnotes.quickLook;
  if (id === null) {
    return [];
  }
  const pages = app.hnotes.pages.get(id);
  if (pages === undefined || !pages.ok) {
    return [];
  }
  const srcs: string[] = [];
  for (const page of pages.data) {
    const source = pageSource(app, id, page);
    if (source !== null && source.t === "loading") {
      return [];
    }
    if (source !== null && source.t === "ready") {
      const at = source.path.indexOf(BACKGROUND_MARK);
      srcs.push(at === -1 ? source.path : source.path.slice(0, at));
    }
  }
  app.hnotes.quickLook = null;
  if (srcs.length === 0) {
    toast.info(app, "this hnote has no page pictures yet");
    return [];
  }
  return app.quickLook(srcs);
}

export function retry(app: App, hnote: string, page: string): Command[] {
  app.hnotes.attempts.set(page, (app.hnotes.attempts.get(page) ?? 0) + 1);
  return wantPreviews(app, hnote);
}

export function refreshPane(app: App): Command[] {
  const pane = app.hnotes.pane;
  if (pane === null) {
    return [];
  }
  pane.nextRefresh = app.now + REFRESH_MS;
  const commands: Command[] = [];
  if (!pane.detailLoading) {
    pane.detailLoading = true;
    commands.push(remote({ t: "hnote", id: pane.id }));
  }
  if (!pane.pagesLoading) {
    pane.pagesLoading = true;
    commands.push(remote({ t: "pages", id: pane.id }));
  }
  return commands;
}

export function afterPageChange(app: App): Command[] {
  const shown = shownId(app);
  const current = app.hnotes.pane === null ? null : app.hnotes.pane.id;
  if (current === shown) {
    return [];
  }
  app.hnotes.pane = shown === null ? null : newPane(shown);
  return refreshPane(app);
}
