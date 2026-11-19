import type { View } from "../../core/editor/core";
import type { Buffer, Rect } from "../../view/buffer";
import type { App } from "../app";
import type { Command, MouseButton } from "../event";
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
};
