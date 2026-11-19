import { bottom, type Rect } from "../../view/buffer";
import type { App } from "../app";
import { wanted } from "./strip";

export const NO_FILE = "no file is open";
const TEXT_COLUMNS = 88;
const SIDE_PADDING = 4;

export type Chrome = { strip: boolean };

export function chrome(app: App): Chrome {
  const open = app.note;
  return { strip: open !== null && wanted(app, open) };
}

export type Areas = { title: Rect; text: Rect; strip: Rect | null };

export function areas(areaIn: Rect, c: Chrome): Areas {
  let padding: number;
  if (areaIn.width >= TEXT_COLUMNS + 2 * SIDE_PADDING) {
    padding = Math.floor((areaIn.width - TEXT_COLUMNS) / 2);
  } else if (areaIn.width >= 40) {
    padding = SIDE_PADDING;
  } else {
    padding = Math.min(1, Math.floor(areaIn.width / 2));
  }
  const strip = c.strip && areaIn.height >= 4 ? { ...areaIn, y: bottom(areaIn) - 1, height: 1 } : null;
  const bottomRows = strip === null ? 0 : 1;
  const area = { ...areaIn, height: areaIn.height - bottomRows };
  const column = { ...area, x: area.x + padding, width: area.width - 2 * padding };
  const [titleRow, textRowIn] = area.height >= 8 ? [1, 3] : [0, 1];
  const textRow = Math.min(textRowIn, area.height);
  return {
    title: { ...column, y: area.y + Math.min(titleRow, Math.max(0, area.height - 1)), height: Math.min(1, area.height) },
    text: { ...column, y: area.y + textRow, height: area.height - textRow },
    strip,
  };
}
