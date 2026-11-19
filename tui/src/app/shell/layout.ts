import { rect } from "../../view/buffer";
import type { App, Layout } from "../app";
import type { Rect } from "../../view/buffer";
import type { ScreenId } from "../screens/ids";
import { pageScreen, top } from "./pages";

export const EDITOR_HEADER_ROWS = 2;

export function compute(app: App): Layout {
  const [width, height] = app.size;
  const bottom = height <= 2 ? 0 : height <= 7 ? 2 : 3;
  const commandRow = bottom > 0 ? rect(0, height - 1, width, 1) : null;
  const statusRow = bottom > 0 ? rect(0, height - bottom, width, bottom - 1) : null;
  const page = rect(0, 0, width, height - bottom);
  const onTop = top(app);
  const header = onTop.t === "editor" && page.height > 6 + EDITOR_HEADER_ROWS ? { ...page, height: EDITOR_HEADER_ROWS } : null;
  const note = header === null ? page : { ...page, y: page.y + header.height, height: page.height - header.height };
  return { page, header, note, content: pageScreen(onTop), statusRow, commandRow };
}

export function regions(layout: Layout): [ScreenId, Rect][] {
  const out: [ScreenId, Rect][] = [];
  if (layout.header !== null) {
    out.push(["page-header", layout.header]);
  }
  out.push([layout.content, layout.note]);
  if (layout.statusRow !== null) {
    out.push(["status-row", layout.statusRow]);
  }
  if (layout.commandRow !== null) {
    out.push(["command-row", layout.commandRow]);
  }
  return out;
}
