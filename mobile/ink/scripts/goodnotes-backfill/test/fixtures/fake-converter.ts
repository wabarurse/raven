#!/usr/bin/env bun
import { createHash } from "node:crypto";
import { mkdir, readFile, writeFile } from "node:fs/promises";
import { join, basename } from "node:path";

const args = process.argv.slice(2);
const file = args[0] ?? "";
const valueOf = (flag: string): string => args[args.indexOf(flag) + 1] ?? "";
const out = valueOf("--out");
const title = valueOf("--title");
const text = await readFile(file, "utf8");

if (text.startsWith("FAIL")) {
  console.log(`== ${basename(file)}\n  FAILED: ${text.trim()}\n  result: FAILED`);
  process.exit(1);
}

const sha = (data: string): string => createHash("sha256").update(data).digest("hex");
const idFrom = (seed: string): string => {
  const h = sha(seed);
  return `${h.slice(0, 8)}-${h.slice(8, 12)}-5${h.slice(13, 16)}-8${h.slice(17, 20)}-${h.slice(20, 32)}`;
};

const [documentId = "", ...rest] = text.trim().split("\n");
const name = title.replaceAll("/", "-");
const pkg = join(out, `${name}.inkbook`);
await mkdir(join(pkg, "pages"), { recursive: true });
await mkdir(join(pkg, "assets"), { recursive: true });
await writeFile(join(pkg, "manifest.rinkm"), `manifest of ${documentId}\n${rest.join("\n")}`);
const pageId = idFrom(`${documentId}/page`).toUpperCase();
await writeFile(join(pkg, "pages", `${pageId}.rinkp`), `page of ${documentId}\n${rest.join("\n")}`);
const asset = `asset of ${documentId}`;
await writeFile(join(pkg, "assets", `${sha(asset)}.img`), asset);
const leftOut = text.includes("LEFTOUT") ? 2 : 0;
if (leftOut > 0) await writeFile(join(out, `${name}.unknown-records.json`), JSON.stringify({ entries: [{}, {}] }));
await writeFile(
  join(out, `${name}.backfill.json`),
  JSON.stringify({
    version: 2,
    source: basename(file),
    goodnotesDocumentId: documentId,
    notebookId: idFrom(documentId),
    title,
    package: `${name}.inkbook`,
    pageCount: 2,
    coverTone: "light",
    createdAt: "2023-11-14T22:13:20Z",
    editedAt: "2023-11-14T22:15:02Z",
    stats: { strokes: 10, pictures: 1, pdfPages: 2, pdfFiles: 1, leftOut },
  }),
);
console.log(`== ${basename(file)}\n  title: ${title}\n  result: ok`);
