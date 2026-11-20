import type { View } from "../../core/editor/core";
import type { Buffer, Rect } from "../../view/buffer";
import type { Frame } from "../../view/frame";
import type { Settings } from "../../store/settings";
import type { App } from "../app";
import type { Command, MouseButton, MouseEvent, FilesEventLike, SyncEvent } from "../event";
import type { Open } from "../screens/open";

export type AttachHooks = {
  quickLookLine(app: App, line: string): Command[] | null;
  enterLine(app: App, line: string): Command[] | null;
  quickLook(app: App, srcs: string[]): Command[];
  closeQuickLook(app: App): Command[];
  paint(app: App, open: Open, view: View, buffer: Buffer, text: Rect): void;
  press(app: App, button: MouseButton, row: number): Command[] | null;
  hnotesChanged(app: App): void;
  graphStatusLeft(app: App): string;
  graphHints(app: App): string[];
  hnoteHints(app: App): string[];
  viewerHints(app: App): string[];
  dialogRender(app: App, frame: Frame, area: Rect): void;
  dialogMouse(app: App, event: MouseEvent): Command[] | null;
  paste(app: App, text: string): Command[] | null;
  afterUpdate(app: App, commands: Command[]): void;
  graphAfterUpdate(app: App, commands: Command[]): void;
  graphHover(app: App, event: MouseEvent): boolean;
  onSync(app: App, event: SyncEvent): Command[];
  extraEvent(app: App, event: FilesEventLike): Command[] | null;
  linksChanged(app: App): void;
  graphFilter(app: App, text: string): Command[];
  applySettings(app: App, settings: Settings, images: string | null, commands: Command[]): void;
};

export const NO_ATTACH: AttachHooks = {
  quickLookLine: () => null,
  enterLine: () => null,
  quickLook: () => [],
  closeQuickLook: () => [],
  paint: () => undefined,
  press: () => null,
  hnotesChanged: () => undefined,
  graphStatusLeft: () => "GRAPH",
  graphHints: () => [],
  hnoteHints: () => [],
  viewerHints: () => [],
  dialogRender: () => undefined,
  dialogMouse: () => null,
  paste: () => null,
  afterUpdate: () => undefined,
  graphAfterUpdate: () => undefined,
  graphHover: () => false,
  onSync: () => [],
  extraEvent: () => null,
  linksChanged: () => undefined,
  graphFilter: () => [],
  applySettings: () => undefined,
};
