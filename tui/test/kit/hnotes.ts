import type { Hnote, HnotePage } from "../../src/net/remote";
import { open as openHnote, previewStem } from "../../src/app/hnotes/flow";
import { event, key } from "./drive";
import { answerFiles, must, type Harness } from "./harness";
import { writtenPagePng } from "./pages";
import { region } from "./look";
import type { Rect } from "../../src/view/buffer";

export function hnote(id: string, title: string | null, pinned: boolean): Hnote {
  return { id, title, previewUrl: null, isPinned: pinned, layout: "pages", createdAt: "2025-11-12T09:00:00.000Z", updatedAt: "2025-11-12T09:00:00.000Z" };
}

export function hnotePage(id: string, position: number, preview: string | null, background: string | null = null): HnotePage {
  return { id, hnoteId: "hn-a", position, previewUrl: preview, drawingUrl: null, backgroundUrl: background, template: "blank", createdAt: "2025-11-12T09:00:00.000Z", updatedAt: "2025-11-12T09:00:00.000Z" };
}

export const THREE = (): Hnote[] => [hnote("hn-a", "Whiteboard", true), hnote("hn-b", null, false), hnote("hn-c", "Sketches", false)];

export async function whiteboard(h: Harness): Promise<void> {
  event(h, { t: "remote", event: { t: "hnotes", answer: { ok: true, data: THREE() } } });
  key(h, "tab");
  h.carryOut(openHnote(h.app, "hn-a"));
  const url = "http://127.0.0.1:9/api/hnotes/hn-a/pages/p1/blobs/preview?v=1";
  const pages = [hnotePage("p1", 0, url), hnotePage("p2", 1, null)];
  event(h, { t: "remote", event: { t: "pages", id: "hn-a", answer: { ok: true, data: pages } } });
  const stem = previewStem("hn-a", hnotePage("p1", 0, url), 0) ?? "";
  const rel = `${stem}.png`;
  must(h.blobs.write(rel, writtenPagePng(1224, 1584)));
  event(h, { t: "remote", event: { t: "preview", key: stem, answer: { ok: true, data: rel } } });
  await answerFiles(h);
}

export function explorerText(h: Harness): string {
  return region(h, h.app.layout().page).split(/\s+/u).filter((w) => w !== "").join(" ");
}

export function cellIn(h: Harness, area: Rect, needle: string): [number, number] {
  const lines = region(h, area).split("\n");
  for (let row = 0; row < lines.length; row++) {
    const line = lines[row] ?? "";
    const at = line.indexOf(needle);
    if (at >= 0) {
      return [area.x + [...line.slice(0, at)].length, area.y + row];
    }
  }
  throw new Error(`${needle} is not in the area`);
}
