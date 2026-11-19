import { expect, test } from "bun:test";
import { readdirSync, readFileSync, statSync } from "node:fs";
import { join } from "node:path";
import ts from "typescript";

const root = join(import.meta.dir, "..");

function sources(dir: string): string[] {
  const out: string[] = [];
  for (const name of readdirSync(dir)) {
    if (name === "node_modules" || name === "dist" || name === "golden" || name.startsWith(".")) {
      continue;
    }
    const path = join(dir, name);
    if (statSync(path).isDirectory()) {
      out.push(...sources(path));
    } else if (name.endsWith(".ts")) {
      out.push(path);
    }
  }
  return out;
}

function comments(name: string, text: string): string[] {
  const program = ts.createSourceFile(name, text, ts.ScriptTarget.ESNext, true);
  const seen = new Set<string>();
  const add = (ranges: ts.CommentRange[] | undefined): void => {
    for (const range of ranges ?? []) {
      seen.add(`${String(range.pos)}:${program.text.slice(range.pos, range.end)}`);
    }
  };
  const visit = (node: ts.Node): void => {
    add(ts.getLeadingCommentRanges(program.text, node.getFullStart()));
    add(ts.getTrailingCommentRanges(program.text, node.getEnd()));
    for (const child of node.getChildren(program)) {
      visit(child);
    }
  };
  visit(program);
  add(ts.getLeadingCommentRanges(program.text, program.endOfFileToken.getFullStart()));
  return [...seen];
}

test("no comments anywhere in the app or its tests", () => {
  const offenders: string[] = [];
  for (const file of sources(root)) {
    const seen = comments(file, readFileSync(file, "utf8"));
    if (seen.length > 0) {
      offenders.push(`${file.slice(root.length + 1)}: ${seen[0] ?? ""}`);
    }
  }
  expect(offenders).toEqual([]);
});

test("the comment finder sees both kinds", () => {
  expect(comments("x.ts", "const a = 1 // x\n/* y */ const b = 2\nfunction f() {\n  // z\n}\n").length).toBe(3);
});

function assertions(name: string, text: string): string[] {
  const program = ts.createSourceFile(name, text, ts.ScriptTarget.ESNext, true);
  const found: string[] = [];
  const visit = (node: ts.Node): void => {
    if (ts.isAsExpression(node) || ts.isTypeAssertionExpression(node) || ts.isNonNullExpression(node)) {
      found.push(node.getText(program));
    }
    ts.forEachChild(node, visit);
  };
  visit(program);
  return found;
}

test("no as, as const or non-null assertions anywhere", () => {
  const offenders: string[] = [];
  for (const file of sources(root)) {
    const seen = assertions(file, readFileSync(file, "utf8"));
    if (seen.length > 0) {
      offenders.push(`${file.slice(root.length + 1)}: ${seen[0] ?? ""}`);
    }
  }
  expect(offenders).toEqual([]);
});

test("the assertion finder sees every kind", () => {
  expect(assertions("x.ts", "const a = b as string\nconst c = [1] as const\nconst d = e!\nconst f = <number>g\n").length).toBe(4);
});
