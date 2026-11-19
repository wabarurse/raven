import { readFileSync } from "node:fs";
import { join, resolve } from "node:path";
import { label, mode } from "../../src/app/vim/session";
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
