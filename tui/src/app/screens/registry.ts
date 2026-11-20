import type { Rect } from "../../view/buffer";
import type { Frame } from "../../view/frame";
import type { App } from "../app";
import type { Command, MouseEvent } from "../event";
import { typeText as exportType } from "../export";
import type { Context } from "../keymap/types";
import { text as overlayText } from "../shell/overlay";
import { typeText as rowType } from "../shell/row";
import { COMMAND_ROW, EXPORT_PROMPT, LIST, NOTE, PAGE_HEADER, POPUP, STATUS_ROW, TITLE, type ScreenId } from "./ids";
import { mouse as listMouse } from "./listMouse";
import { render as listRender } from "./listRender";
import { mouse as noteMouse, text as noteText } from "./note";
import { render as noteRender } from "./noteView";
import { headerMouse, renderCommand, renderHeader, renderStatus } from "./rowsView";
import { text as titleText } from "./title";

export type ScreenSpec = {
  id: ScreenId;
  context: Context | null;
  render: (app: App, frame: Frame, area: Rect) => void;
  mouse: (app: App, event: MouseEvent, area: Rect) => Command[];
  text: (app: App, text: string) => Command[];
};

const noRender = (): void => undefined;
const noMouse = (): Command[] => [];
const noText = (): Command[] => [];

function base(): ScreenSpec[] {
  return [
    { id: LIST, context: "list", render: listRender, mouse: listMouse, text: noText },
    { id: NOTE, context: "editor", render: noteRender, mouse: noteMouse, text: noteText },
    { id: PAGE_HEADER, context: null, render: renderHeader, mouse: headerMouse, text: noText },
    { id: STATUS_ROW, context: null, render: renderStatus, mouse: noMouse, text: noText },
    { id: COMMAND_ROW, context: "commandRow", render: renderCommand, mouse: noMouse, text: rowType },
    { id: POPUP, context: "popup", render: noRender, mouse: noMouse, text: overlayText },
    { id: EXPORT_PROMPT, context: "prompt", render: noRender, mouse: noMouse, text: exportType },
    { id: TITLE, context: "title", render: noRender, mouse: noMouse, text: titleText },
  ];
}

const extra: ScreenSpec[] = [];
let cached: ScreenSpec[] | null = null;

export function registerScreens(specs: readonly ScreenSpec[]): void {
  for (const s of specs) {
    if (!extra.some((e) => e.id === s.id)) {
      extra.push(s);
    }
  }
  cached = null;
}

export function screens(): ScreenSpec[] {
  if (cached === null) {
    cached = [...base(), ...extra];
  }
  return cached;
}

export function findScreen(id: ScreenId): ScreenSpec {
  return screens().find((s) => s.id === id) ?? { id, context: null, render: noRender, mouse: noMouse, text: noText };
}
