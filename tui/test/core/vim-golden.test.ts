import { expect, test } from "bun:test";
import { readFileSync } from "node:fs";
import { join } from "node:path";
import { z } from "zod";
import { TextBuffer } from "../../src/core/vim/buffer";
import { DIFFERENCES } from "../../src/core/vim/differences";
import { Vim } from "../../src/core/vim/engine";
import { parseKeys } from "../../src/core/vim/key";
import { vimType } from "../../src/core/vim/registers";

const REGISTERS = "\"0123456789abcdefghijklmnopqrstuvwxyz-/";
const golden = join(import.meta.dir, "..", "..", "golden");

const Regs = z.record(z.string(), z.tuple([z.string(), z.string()]));
const Case = z.object({
  name: z.string(),
  text: z.string(),
  keys: z.string(),
  differs: z.string().optional(),
  ours: z.object({ text: z.string(), regs: Regs.optional() }).optional(),
});
const Cases = z.object({ cases: z.array(Case) });
const Expected = z.object({ cases: z.array(z.object({ name: z.string(), text: z.string(), regs: Regs })) });

const cases = Cases.parse(JSON.parse(readFileSync(join(golden, "cases", "vim.json"), "utf8"))).cases;
const expected = Expected.parse(JSON.parse(readFileSync(join(golden, "expected", "vim.json"), "utf8"))).cases;

function runCase(text: string, keys: string): { text: string; regs: Record<string, [string, string]> } {
  const at = text.indexOf("¦");
  const before = text.slice(0, at);
  const plain = text.replace("¦", "");
  const buf = new TextBuffer(plain);
  const vim = new Vim();
  vim.setCursorOffset(buf, Array.from(before).length);
  vim.feedKeys(buf, parseKeys(keys));
  const mode = vim.mode().t;
  if (mode === "insert" || mode === "replace") {
    vim.feed(buf, { t: "esc" });
  }
  const offset = vim.cursorOffset(buf);
  const out = Array.from(buf.text());
  const marked = [...out.slice(0, offset), "¦", ...out.slice(offset)].join("");
  const regs: Record<string, [string, string]> = {};
  for (const name of REGISTERS) {
    const r = vim.register(name);
    if (r !== null && r.text !== "") {
      regs[name] = [r.text, vimType(r.kind)];
    }
  }
  return { text: marked, regs };
}

test("the vim engine matches the real vim 9.1 on every golden case", () => {
  expect(cases.length).toBe(expected.length);
  expect(cases.length).toBeGreaterThanOrEqual(900);
  const failures: string[] = [];
  cases.forEach((c, i) => {
    const want0 = expected[i];
    if (want0 === undefined || want0.name !== c.name) {
      failures.push(`${c.name}: expected/vim.json is out of order`);
      return;
    }
    let got: { text: string; regs: Record<string, [string, string]> };
    try {
      got = runCase(c.text, c.keys);
    } catch (error) {
      failures.push(`${c.name} [${c.keys}] threw ${String(error)}`);
      return;
    }
    const want =
      c.differs !== undefined && c.ours !== undefined
        ? { text: c.ours.text, regs: c.ours.regs ?? got.regs }
        : { text: want0.text, regs: want0.regs };
    if (JSON.stringify(got) !== JSON.stringify(sortKeys(want, got))) {
      failures.push(`${c.name} [${c.keys}]\n   got: ${JSON.stringify(got)}\n  want: ${JSON.stringify(want)}`);
    }
  });
  if (failures.length > 0) {
    console.log(`${String(failures.length)} of ${String(cases.length)} differ:\n${failures.slice(0, 40).join("\n")}`);
  }
  expect(failures.length).toBe(0);
  expect(cases.length).toBe(914);
});

function sortKeys(
  want: { text: string; regs: Record<string, [string, string]> },
  got: { text: string; regs: Record<string, [string, string]> },
): { text: string; regs: Record<string, [string, string]> } {
  const regs: Record<string, [string, string]> = {};
  for (const name of REGISTERS) {
    const r = want.regs[name];
    if (r !== undefined) {
      regs[name] = r;
    }
  }
  for (const [k, r] of Object.entries(want.regs)) {
    if (!(k in regs)) {
      regs[k] = r;
    }
  }
  return { text: want.text, regs: got === want ? got.regs : regs };
}

test("every intentional difference is listed", () => {
  for (const c of cases) {
    if (c.differs !== undefined) {
      expect(DIFFERENCES.some(([k]) => k === c.differs)).toBe(true);
    }
  }
});
