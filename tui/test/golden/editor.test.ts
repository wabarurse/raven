import { expect, test } from "bun:test";
import { z } from "zod";
import { INDENT_UNIT, caret } from "../../src/core/editor/core";
import { Editor } from "../../src/core/editor/editor";
import { listPrefixLen } from "../../src/core/editor/inline";
import { isListLine } from "../../src/core/editor/scan";
import { ALL_FORMATS, type Action } from "../../src/core/editor/types";
import { expected } from "./load";

const Case = z.object({ doc: z.string(), result: z.string() });
const Golden = z.object({
  format: z.array(z.object({ command: z.string(), cases: z.array(Case) })),
  task: z.array(Case),
  indentUnit: z.string(),
  indent: z.array(Case),
  dedent: z.array(Case),
  enter: z.array(Case),
  backspace: z.array(Case),
  exitCodeBlock: z.array(Case),
  autoCloseFence: z.array(Case),
  hollowBullets: z.array(z.object({ doc: z.string(), result: z.array(z.number()) })),
  listPrefix: z.array(z.object({ line: z.string(), length: z.number(), isListLine: z.boolean() })),
});
const golden = expected("editor", Golden);

function parse(marked: string): Editor {
  const cs = Array.from(marked);
  const doc = cs.filter((c) => c !== "¦" && c !== "⟦" && c !== "⟧").join("");
  const c = cs.indexOf("¦");
  const a = cs.indexOf("⟦");
  const h = cs.indexOf("⟧");
  const sel = c >= 0 ? caret(c) : a < h ? { anchor: a, head: h - 1 } : { anchor: a - 1, head: h };
  const e = new Editor(doc);
  e.setMode("source");
  e.setViewport(200, 50);
  e.setSelection(sel);
  return e;
}

function render(e: Editor): string {
  const cs = Array.from(e.text());
  const { anchor, head } = e.selection();
  let out = "";
  cs.forEach((ch, at) => {
    if (anchor === head && at === head) {
      out += "¦";
    } else if (at === anchor) {
      out += "⟦";
    } else if (at === head) {
      out += "⟧";
    }
    out += ch;
  });
  if (head === cs.length) {
    out += anchor === head ? "¦" : "⟧";
  } else if (anchor === cs.length) {
    out += "⟦";
  }
  return out;
}

function check(cases: Array<z.infer<typeof Case>>, label: string, run: (e: Editor) => void): string[] {
  const failures: string[] = [];
  for (const c of cases) {
    const e = parse(c.doc);
    run(e);
    const got = render(e);
    if (got !== c.result) {
      failures.push(`${label}: ${JSON.stringify(c.doc)}\n  expected ${JSON.stringify(c.result)}\n       got ${JSON.stringify(got)}`);
    }
  }
  return failures;
}

function section(cases: Array<z.infer<typeof Case>>, label: string, action: Action): void {
  expect(cases.length).toBeGreaterThan(0);
  const failures = check(cases, label, (e) => {
    e.applyAction(action, 0);
  });
  if (failures.length > 0) {
    console.log(failures.join("\n"));
  }
  expect(failures.length).toBe(0);
}

test("the formatting commands do what CodeMirror does", () => {
  const failures: string[] = [];
  const seen = new Set<string>();
  for (const group of golden.format) {
    const format = ALL_FORMATS.find((f) => f === group.command);
    expect(format).toBeDefined();
    if (format === undefined) {
      continue;
    }
    seen.add(format);
    failures.push(...check(group.cases, group.command, (e) => e.applyAction({ t: "format", format }, 0)));
  }
  expect(seen.size).toBe(ALL_FORMATS.length);
  if (failures.length > 0) {
    console.log(failures.join("\n"));
  }
  expect(failures.length).toBe(0);
});

test("the task shortcut does what CodeMirror does", () => {
  section(golden.task, "task", { t: "toggleTask" });
});

test("tab and shift-tab do what CodeMirror does", () => {
  expect(golden.indentUnit).toBe(INDENT_UNIT);
  section(golden.indent, "indent", { t: "indent" });
  section(golden.dedent, "dedent", { t: "outdent" });
});

test("enter continues markup as CodeMirror does", () => {
  section(golden.enter, "enter", { t: "newline" });
});

test("backspace takes markup away as CodeMirror does", () => {
  section(golden.backspace, "backspace", { t: "backspace" });
});

test("leaving a code block does what the desktop does", () => {
  section(golden.exitCodeBlock, "exitCodeBlock", { t: "exitCodeBlock" });
});

test("a typed fence is closed as on the desktop", () => {
  const failures = check(golden.autoCloseFence, "autoCloseFence", (e) => {
    e.autoCloseFence(0);
  });
  expect(failures).toEqual([]);
});

test("bullets are hollow where the desktop draws them hollow", () => {
  for (const c of golden.hollowBullets) {
    const e = new Editor(c.doc);
    const hollow: number[] = [];
    for (let line = 0; line < e.lineCount(); line++) {
      const after = e.lineText(line).trimStart().replace(/^[> ]+/, "");
      const depth = e.listDepth(line);
      if (depth > 0 && depth % 2 === 0 && /^[-*+]/.test(after)) {
        hollow.push(line);
      }
    }
    expect(hollow).toEqual(c.result);
  }
});

test("the hanging indent prefix and list line test match the TypeScript", () => {
  for (const c of golden.listPrefix) {
    expect(listPrefixLen(c.line)).toBe(c.length);
    expect(isListLine(c.line)).toBe(c.isListLine);
  }
});
