import { expect } from "bun:test";
import { existsSync, readFileSync, writeFileSync } from "node:fs";
import { join } from "node:path";
import { answerFiles, Harness } from "../kit/harness";
import { snapshot } from "../kit/drive";

const DIR = join(import.meta.dir, "snapshots");

export const SIZES: [number, number][] = [
  [120, 40],
  [80, 24],
];

export function expectedSnap(name: string): string {
  const path = join(DIR, `screens__${name}.snap`);
  if (!existsSync(path)) {
    throw new Error(`no snapshot ${name}`);
  }
  const text = readFileSync(path, "utf8");
  const start = text.indexOf("---\n", 4);
  const body = text.slice(start + 4);
  return body.endsWith("\n") ? body.slice(0, -1) : body;
}

function update(name: string, got: string): void {
  if (process.env.SNAP_UPDATE !== "1") {
    return;
  }
  const path = join(DIR, `screens__${name}.snap`);
  const text = readFileSync(path, "utf8");
  const start = text.indexOf("---\n", 4);
  writeFileSync(path, `${text.slice(0, start + 4)}${got}\n`);
}

export function snapshotAtBothSizes(name: string, notes: [string, string][], arrange: (h: Harness) => void): void {
  for (const [width, height] of SIZES) {
    const h = Harness.withNotes(width, height, notes);
    arrange(h);
    const got = snapshot(h).replace(/\n+$/, "");
    update(`${name}@${width}x${height}`, got);
    const want = expectedSnap(`${name}@${width}x${height}`).replace(/\n+$/, "");
    if (got !== want && process.env.SNAP_DIFF === "1") {
      const g = got.split("\n");
      const w = want.split("\n");
      for (let i = 0, shown = 0; i < Math.max(g.length, w.length) && shown < 6; i++) {
        if (g[i] !== w[i]) {
          shown += 1;
          process.stdout.write(`${name}@${width} line ${i}\n got  ${JSON.stringify(g[i])}\n want ${JSON.stringify(w[i])}\n`);
        }
      }
    }
    expect(snapshot(h).replace(/\n+$/, "")).toBe(expectedSnap(`${name}@${width}x${height}`).replace(/\n+$/, ""));
  }
}

export async function snapshotAtBothSizesAsync(name: string, notes: [string, string][], arrange: (h: Harness) => Promise<void>): Promise<void> {
  for (const [width, height] of SIZES) {
    const h = Harness.withNotes(width, height, notes);
    await arrange(h);
    await answerFiles(h);
    const got = snapshot(h).replace(/\n+$/, "");
    update(`${name}@${width}x${height}`, got);
    const want = expectedSnap(`${name}@${width}x${height}`).replace(/\n+$/, "");
    if (got !== want && process.env.SNAP_DIFF === "1") {
      const g = got.split("\n");
      const w = want.split("\n");
      for (let i = 0, shown = 0; i < Math.max(g.length, w.length) && shown < 8; i++) {
        if (g[i] !== w[i]) {
          shown += 1;
          process.stdout.write(`${name}@${width} line ${String(i)}\n got  ${JSON.stringify(g[i])}\n want ${JSON.stringify(w[i])}\n`);
        }
      }
    }
    expect(got).toBe(want);
  }
}
