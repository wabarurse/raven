import { expect, test } from "bun:test";
import { readFileSync } from "node:fs";
import { join } from "node:path";
import { RESET, rgb, rgbOf } from "../../src/view/buffer";
import { lightBackground, nearest256, Theme, TOKENS } from "../../src/view/theme";

test("the tokens are the desktop's", () => {
  const css = readFileSync(join(import.meta.dir, "../../../shared/ui/src/styles/workspace.css"), "utf8");
  const hex = (c: number): string => `#${rgbOf(c).map((v) => v.toString(16).padStart(2, "0")).join("")}`;
  const t = Theme.truecolor();
  expect([t.bg, t.panel]).toEqual([RESET, RESET]);
  expect(Theme.indexed().bg).toBe(RESET);
  const tok = (i: number): number => {
    const v = TOKENS[i] ?? [0, 0, 0];
    return rgb(v[0], v[1], v[2]);
  };
  const rows: Array<[string, number, string | null]> = [
    ["--workspace-bg", tok(0), null],
    ["--workspace-panel", tok(1), null],
    ["--workspace-hover", t.hover, "#333"],
    ["--workspace-text", t.text, null],
    ["--workspace-muted", t.muted, "#999"],
    ["--workspace-border", t.border, null],
    ["--workspace-accent", t.accent, null],
  ];
  for (const [token, color, short] of rows) {
    expect(css).toContain(`${token}:${short ?? hex(color)};`);
  }
});

test("a 256 colour terminal gets the nearest palette entry", () => {
  expect(nearest256([0x1e, 0x1e, 0x1e])).toBe(234);
  expect(nearest256([0xda, 0xda, 0xda])).toBe(253);
  expect(nearest256([0xa8, 0x8b, 0xfa])).toBe(141);
  expect(nearest256([0xdc, 0x26, 0x26])).toBe(160);
  expect(Theme.detect("truecolor").equals(Theme.truecolor())).toBe(true);
  expect(Theme.detect("24bit").equals(Theme.truecolor())).toBe(true);
  expect(Theme.detect(null).equals(Theme.indexed())).toBe(true);
  expect(Theme.detect("").equals(Theme.indexed())).toBe(true);
});

test("COLORFGBG names a light background", () => {
  expect(lightBackground("0;15")).toBe(true);
  expect(lightBackground("15;0")).toBe(false);
  expect(lightBackground("0;7")).toBe(true);
  expect(lightBackground(null)).toBe(false);
});
