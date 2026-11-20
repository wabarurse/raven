import { readFileSync } from "node:fs";
import { join, resolve } from "node:path";
import { label, mode } from "../../src/app/vim/session";
import { rgb } from "../../src/view/buffer";
import { flat, key, screen, vim } from "./drive";
import { answerFiles, type Harness } from "./harness";

export function fixture(name: string): string {
  return resolve(join(import.meta.dir, `../../../desktop/e2e/fixtures/attachment.${name}`));
}

export function fixtureBytes(name: string): Uint8Array {
  return new Uint8Array(readFileSync(fixture(name)));
}

export async function shown(h: Harness): Promise<string> {
  await answerFiles(h);
  return screen(h);
}

export async function flatShown(h: Harness): Promise<string> {
  await answerFiles(h);
  return flat(h);
}

export async function pictureRows(h: Harness): Promise<number> {
  return (await shown(h)).split("\n").filter((l) => l.includes("\u2580") || l.includes("\u2584")).length;
}

export function field(h: Harness): string | null {
  const d = h.app.attach.dialog;
  if (d === null) {
    return null;
  }
  if (d.t === "attach" || d.t === "save") {
    return d.path;
  }
  if (d.t === "rename") {
    return d.name;
  }
  return d.t === "actions" ? null : d.query;
}

export function append(h: Harness): void {
  for (let i = 0; i < 3 && label(mode(h.app)) !== "NORMAL"; i++) {
    key(h, "esc");
  }
  vim(h, "GA");
}

export async function coloured(h: Harness, c: [number, number, number]): Promise<[number, number, number][]> {
  await answerFiles(h);
  const buffer = h.frame.buffer;
  const colour = rgb(c[0], c[1], c[2]);
  const out: [number, number, number][] = [];
  for (let y = buffer.area.y; y < buffer.area.y + buffer.area.height; y++) {
    const cells: number[] = [];
    for (let x = buffer.area.x; x < buffer.area.x + buffer.area.width; x++) {
      const cell = buffer.cell(x, y);
      if (cell !== null && (cell.bg === colour || (cell.fg === colour && cell.symbol.trim() !== ""))) {
        cells.push(x);
      }
    }
    const first = cells[0];
    if (first !== undefined) {
      out.push([y, first, cells.length]);
    }
  }
  return out;
}
